#include "MMState.h"
#include <errno.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <unistd.h>

static bool owned(struct stat st, mode_t type) {
    return (st.st_mode & S_IFMT) == type && st.st_uid == getuid() &&
           (st.st_mode & 07777) == (type == S_IFDIR ? 0700 : 0600) &&
           (type == S_IFDIR || st.st_nlink == 1);
}

bool MMPrivateFile(int dir, const char *name, mode_t type, bool allowMissing) {
    struct stat st;
    if (fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) < 0) return allowMissing && errno == ENOENT;
    return owned(st, type);
}

int MMOpenFile(int dir, const char *name, int flags) {
    if (!MMPrivateFile(dir, name, S_IFREG, flags & O_CREAT)) return -1;
    int fd = openat(dir, name, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    struct stat st;
    if (fd >= 0 && !fstat(fd, &st) && owned(st, S_IFREG)) return fd;
    if (fd >= 0) close(fd);
    return -1;
}

typedef enum { SupportRoot, PrivateState } DirKind;

static int openDir(int parent, const char *name, DirKind kind) {
    if (mkdirat(parent, name, 0700) && errno != EEXIST) return -1;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (fd >= 0 && !fstat(fd, &st)) {
        // MMStore normally creates the support root as 0755. Only v2 must be private.
        if (kind == SupportRoot) {
            if (S_ISDIR(st.st_mode) && st.st_uid == getuid() && !(st.st_mode & 0022)) return fd;
        } else if (owned(st, S_IFDIR)) return fd;
    }
    if (fd >= 0) close(fd);
    return -1;
}

static bool writeAll(int fd, const void *bytes, size_t size) {
    const char *p = bytes;
    while (size) {
        ssize_t n = write(fd, p, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        p += n;
        size -= n;
    }
    return true;
}

static void identifier(char out[33]) {
    uint64_t random[2];
    arc4random_buf(random, sizeof random);
    snprintf(out, 33, "%016llx%016llx", random[0], random[1]);
}

typedef struct {
    uint64_t epoch, device, inode;
    char run[33], name[128];
} Pending;

static void tempName(const MMState *s, const char *run, uint64_t epoch, const char *name, char temp[128]) {
    snprintf(temp, 128, ".mm-%s-%s-%llu-%s.tmp", s->host, run, epoch, name);
}

static bool sameTemp(int dir, const Pending *p) {
    struct stat current;
    return !fstatat(dir, p->name, &current, AT_SYMLINK_NOFOLLOW) && owned(current, S_IFREG) &&
           (uint64_t)current.st_dev == p->device && current.st_ino == p->inode;
}

static bool matches(const MMState *s, const Pending *p) {
    if (p->run[32] || strspn(p->run, "0123456789abcdef") != 32 || p->name[127]) return false;
    const char *names[] = {"epoch", "starts", "minute", MMPulseFile, MMHUDFile};
    for (unsigned i = 0; i < sizeof names / sizeof *names; i++) {
        char expected[128];
        // The epoch replacement itself is the only pending write for the next epoch.
        if (p->epoch != s->epoch + !strcmp(names[i], "epoch")) continue;
        tempName(s, p->run, p->epoch, names[i], expected);
        if (!strcmp(expected, p->name)) return sameTemp(s->dir, p);
    }
    return false;
}

static bool recover(const MMState *s) {
    int fd = MMOpenFile(s->dir, "pending", O_RDWR | O_CREAT);
    if (fd < 0) return false;
    struct stat st;
    Pending p;
    bool ok = !fstat(fd, &st);
    if (ok && st.st_size) {
        if (st.st_size == sizeof p && read(fd, &p, sizeof p) == sizeof p && matches(s, &p))
            ok = !unlinkat(s->dir, p.name, 0);
        if (ok) ok = !ftruncate(fd, 0) && !fcntl(fd, F_FULLFSYNC);
    }
    if (close(fd) || !ok || fsync(s->dir)) return false;
    // A crash before the identity was recorded leaves an ambiguous file.
    // Report once, without copying a potentially private name into the log.
    int copy = dup(s->dir);
    if (copy < 0) return false;
    DIR *dir = fdopendir(copy);
    if (!dir) { close(copy); return false; }
    struct dirent *ent;
    while ((ent = readdir(dir))) {
        size_t len = strlen(ent->d_name);
        if (len > 8 && !strncmp(ent->d_name, ".mm-", 4) && !strcmp(ent->d_name + len - 4, ".tmp")) {
            fprintf(stderr, "minmacsd: retained unverified publication remnant\n");
            break;
        }
    }
    closedir(dir);
    return true;
}

static bool replace(const MMState *s, const char *name, const void *bytes, size_t size, bool durable) {
    Pending p = {.epoch = s->epoch};
    memcpy(p.run, s->run, sizeof p.run);
    tempName(s, p.run, p.epoch, name, p.name);
    int journal = MMOpenFile(s->dir, "pending", O_RDWR);
    if (journal < 0) return false;
    int fd = MMOpenFile(s->dir, p.name, O_CREAT | O_EXCL | O_WRONLY);
    struct stat created;
    if (fd < 0 || fstat(fd, &created)) {
        if (fd >= 0) close(fd);
        close(journal);
        return false;
    }
    p.device = created.st_dev;
    p.inode = created.st_ino;
    bool ok = writeAll(journal, &p, sizeof p) && !fcntl(journal, F_FULLFSYNC);
    if (ok) ok = writeAll(fd, bytes, size) && (!durable || !fcntl(fd, F_FULLFSYNC));
    if (close(fd)) ok = false;
    bool renamed = ok && MMPrivateFile(s->dir, name, S_IFREG, true) && sameTemp(s->dir, &p) &&
                   !renameat(s->dir, p.name, s->dir, name);
    if (!renamed && sameTemp(s->dir, &p)) unlinkat(s->dir, p.name, 0);
    bool cleared = !ftruncate(journal, 0) && !fsync(journal);
    if (close(journal)) cleared = false;
    // Rename is the publication point. A leftover journal cannot undo it.
    static bool warned;
    if (renamed && !cleared && !warned)
        fprintf(stderr, "minmacsd: published file but failed to clear pending journal\n");
    warned = !cleared;
    return renamed && (!durable || !fsync(s->dir));
}

// Ages survive a restart. Darwin CLOCK_MONOTONIC includes sleep. Only use
// bounded wall elapsed time when uptime reset across a reboot.
typedef struct {
    uint64_t monotonic, wall;
    // Retain the old four-slot layout on disk. New records hold only restarts.
    uint32_t age[4], count, cooldown;
} Starts;

bool MMStateStart(const MMState *s, uint64_t now, uint64_t wall, MMStartDecision *decision) {
    Starts prior = {0}, next = {.monotonic = now, .wall = wall};
    struct stat st;
    bool existing = !fstatat(s->dir, "starts", &st, AT_SYMLINK_NOFOLLOW);
    if (existing) {
        int fd = MMOpenFile(s->dir, "starts", O_RDONLY);
        if (fd < 0) return false;
        bool ok = st.st_size == sizeof prior && read(fd, &prior, sizeof prior) == sizeof prior;
        if (close(fd) || !ok || prior.count > 4 || prior.cooldown > 900) return false;
    } else if (errno != ENOENT) return false;
    uint64_t elapsed = now >= prior.monotonic ? now - prior.monotonic :
                       wall >= prior.wall ? wall - prior.wall : 0;
    if (elapsed > 900) elapsed = 900;
    for (unsigned i = 0; i < prior.count; i++) {
        uint64_t age = prior.age[i] + elapsed;
        if (age < 600) next.age[next.count++] = (uint32_t)age;
    }
    static const unsigned backoff[] = {10, 30, 60};
    if (prior.cooldown > elapsed || next.count >= 3) {
        next.cooldown = prior.cooldown > elapsed ? prior.cooldown - (unsigned)elapsed : 900;
        next.count = 0;
        *decision = (MMStartDecision){.delay = next.cooldown, .cooldown = true};
    } else if (!existing || prior.cooldown || elapsed >= 600) {
        // A clean launch establishes the baseline, never a restart slot.
        *decision = (MMStartDecision){0};
    } else {
        *decision = (MMStartDecision){.delay = backoff[next.count]};
        next.age[next.count++] = 0;
    }
    return replace(s, "starts", &next, sizeof next, true);
}

bool MMStatePublish(const MMState *s, const char *name, const void *bytes, size_t size) {
    return size && ((!strcmp(name, MMPulseFile) && size <= 2048) ||
                    (!strcmp(name, MMHUDFile) && size < 65536)) && replace(s, name, bytes, size, false);
}

// Uptime timestamps can be compared across daemon runs only on the same boot.
typedef struct { MMMinute minute; char boot[37]; } Checkpoint;

static void loadMinute(MMState *s) {
    size_t size = sizeof s->boot;
    if (sysctlbyname("kern.bootsessionuuid", s->boot, &size, NULL, 0)) {
        s->boot[0] = 0;
        return;
    }
    int fd = MMOpenFile(s->dir, "minute", O_RDONLY);
    if (fd < 0) return;
    Checkpoint saved;
    if (read(fd, &saved, sizeof saved) == sizeof saved && !memcmp(saved.boot, s->boot, sizeof s->boot))
        s->minute = saved.minute;
    close(fd);
}

bool MMStateRecordMinute(MMState *s, MMMinute minute) {
    s->minute = minute;
    Checkpoint saved = {.minute = minute};
    memcpy(saved.boot, s->boot, sizeof saved.boot);
    return s->boot[0] && replace(s, "minute", &saved, sizeof saved, true);
}

bool MMStateOpen(MMState *s, const char *root) {
    *s = (MMState){.dir = -1, .lock = -1};
    if (root[0] != '/' || strlen(root) + sizeof "/v2/core.sock" > sizeof(((struct sockaddr_un *)0)->sun_path))
        return false;
    char path[sizeof(((struct sockaddr_un *)0)->sun_path)];
    strcpy(path, root);
    char *leaf = strrchr(path, '/');
    *leaf++ = 0;
    if (!*leaf || !strcmp(leaf, ".") || !strcmp(leaf, "..")) return false;
    int parent = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (parent < 0) return false;
    int r = openDir(parent, leaf, SupportRoot);
    close(parent);
    if (r < 0) return false;
    s->dir = openDir(r, "v2", PrivateState);
    close(r);
    if (s->dir < 0) return false;
    s->lock = MMOpenFile(s->dir, "core.lock", O_RDWR | O_CREAT);
    if (s->lock < 0 || flock(s->lock, LOCK_EX | LOCK_NB)) goto fail;
    struct stat st;
    if (fstat(s->lock, &st)) goto fail;
    if (!st.st_size) {
        identifier(s->host);
        if (!writeAll(s->lock, s->host, 32) || fcntl(s->lock, F_FULLFSYNC) || fsync(s->dir)) goto fail;
    } else if (st.st_size != 32 || pread(s->lock, s->host, 32, 0) != 32 ||
               strspn(s->host, "0123456789abcdef") != 32) goto fail;
    if (!MMPrivateFile(s->dir, "core.sock", S_IFSOCK, true) ||
        !MMPrivateFile(s->dir, "epoch", S_IFREG, true) ||
        !MMPrivateFile(s->dir, MMPulseFile, S_IFREG, true) ||
        !MMPrivateFile(s->dir, MMHUDFile, S_IFREG, true)) goto fail;
    if (!fstatat(s->dir, "epoch", &st, AT_SYMLINK_NOFOLLOW)) {
        int fd = MMOpenFile(s->dir, "epoch", O_RDONLY);
        if (fd < 0) goto fail;
        bool ok = st.st_size == sizeof s->epoch && read(fd, &s->epoch, sizeof s->epoch) == sizeof s->epoch;
        close(fd);
        if (!ok || !s->epoch || s->epoch == UINT64_MAX) goto fail;
    } else if (errno != ENOENT || !fstatat(s->dir, MMPulseFile, &st, AT_SYMLINK_NOFOLLOW)) goto fail;
    if (!recover(s)) goto fail;
    loadMinute(s);
    s->epoch++;
    identifier(s->run);
    if (replace(s, "epoch", &s->epoch, sizeof s->epoch, true)) return true;
fail:
    if (s->lock >= 0) close(s->lock);
    close(s->dir);
    return false;
}
