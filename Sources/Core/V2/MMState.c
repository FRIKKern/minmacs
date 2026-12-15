#include "MMState.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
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

static int privateDir(int parent, const char *name) {
    if (mkdirat(parent, name, 0700) && errno != EEXIST) return -1;
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat st;
    if (fd >= 0 && !fstat(fd, &st) && owned(st, S_IFDIR)) return fd;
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

// The lock holds a permanent random namespace. Never glob or remove arbitrary siblings.
static void tempName(const MMState *s, const char *name, char temp[96]) {
    snprintf(temp, 96, ".mm-%s-%s.tmp", s->host, name);
}

static bool sameTemp(int dir, const char *name, const struct stat *created) {
    struct stat current;
    return !fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) && owned(current, S_IFREG) &&
           current.st_dev == created->st_dev && current.st_ino == created->st_ino;
}

static bool replace(const MMState *s, const char *name, const void *bytes, size_t size, bool durable) {
    char temp[96];
    tempName(s, name, temp);
    int fd = MMOpenFile(s->dir, temp, O_CREAT | O_EXCL | O_WRONLY);
    if (fd < 0) return false;
    struct stat created;
    if (fstat(fd, &created)) { close(fd); return false; }
    bool ok = writeAll(fd, bytes, size) && (!durable || fcntl(fd, F_FULLFSYNC) == 0);
    if (close(fd)) ok = false;
    if (ok && MMPrivateFile(s->dir, name, S_IFREG, true) &&
        sameTemp(s->dir, temp, &created) && !renameat(s->dir, temp, s->dir, name))
        return !durable || fsync(s->dir) == 0;
    if (sameTemp(s->dir, temp, &created)) unlinkat(s->dir, temp, 0);
    return false;
}

bool MMStatePublish(const MMState *s, const char *name, const void *bytes, size_t size) {
    return size && ((!strcmp(name, MMPulseFile) && size <= 2048) ||
                    (!strcmp(name, MMHUDFile) && size < 65536)) && replace(s, name, bytes, size, false);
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
    int r = privateDir(parent, leaf);
    close(parent);
    if (r < 0) return false;
    s->dir = privateDir(r, "v2");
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
    if (!MMPrivateFile(s->dir, "telemetry.ring", S_IFREG, true) ||
        !MMPrivateFile(s->dir, "core.sock", S_IFSOCK, true)) goto fail;
    const char *files[] = {"epoch", MMPulseFile, MMHUDFile};
    for (unsigned i = 0; i < sizeof files / sizeof *files; i++) {
        char temp[96];
        tempName(s, files[i], temp);
        if (!MMPrivateFile(s->dir, files[i], S_IFREG, true)) goto fail;
        if (MMPrivateFile(s->dir, temp, S_IFREG, false) && unlinkat(s->dir, temp, 0)) goto fail;
    }
    if (!fstatat(s->dir, "epoch", &st, AT_SYMLINK_NOFOLLOW)) {
        int fd = MMOpenFile(s->dir, "epoch", O_RDONLY);
        if (fd < 0) goto fail;
        bool ok = st.st_size == sizeof s->epoch && read(fd, &s->epoch, sizeof s->epoch) == sizeof s->epoch;
        close(fd);
        if (!ok || !s->epoch || s->epoch == UINT64_MAX) goto fail;
    } else if (errno != ENOENT || !fstatat(s->dir, MMPulseFile, &st, AT_SYMLINK_NOFOLLOW)) goto fail;
    s->epoch++;
    identifier(s->run);
    if (replace(s, "epoch", &s->epoch, sizeof s->epoch, true)) return true;
fail:
    if (s->lock >= 0) close(s->lock);
    close(s->dir);
    return false;
}
