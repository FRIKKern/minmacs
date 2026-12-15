#include "MMRead.h"
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <unistd.h>

// Walk components from an already admitted parent. The only allowed transition
// at startup is from the sealed root to the startup Data volume.
int MMDir(int parent, const char *relative, dev_t dev) {
    char path[PATH_MAX];
    if (parent < 0 || !*relative || strlcpy(path, relative, sizeof path) >= sizeof path) return -1;
    if (!dev && (!strncasecmp(relative,"Volumes/",8) ||
        !strncasecmp(relative,"System/Volumes/",15))) return -1;
    int fd = fcntl(parent,F_DUPFD_CLOEXEC,0);
    char *cursor = path, *name;
    while (fd >= 0 && (name = strsep(&cursor, "/"))) {
        struct stat st;
        struct statfs fs;
        int child = -1;
        errno = EINVAL;
        if (*name && strcmp(name, ".") && strcmp(name, "..") &&
            !fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode) &&
            (!dev || dev == st.st_dev)) {
            child = openat(fd, name, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            struct stat opened;
            if (child >= 0 && (fstat(child, &opened) || opened.st_dev != st.st_dev ||
                opened.st_ino != st.st_ino || fstatfs(child, &fs) || !(fs.f_flags & MNT_LOCAL) ||
                (fs.f_flags & MNT_REMOVABLE) || (strcmp(fs.f_mntonname, "/") &&
                strcmp(fs.f_mntonname, "/System/Volumes/Data")))) {
                close(child);
                child = -1;
                errno = EXDEV;
            }
        }
        int error = errno;
        close(fd);
        if (child < 0) errno = error;
        fd = child;
    }
    return fd;
}

bool MMAbsent(int dir, const char *name) {
    struct stat st;
    return fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT;
}

bool MMRead(int dir, const char *name, char *out, size_t cap) {
    struct stat st, parent;
    if (!cap || strchr(name, '/') || fstat(dir, &parent) ||
        fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
        st.st_dev != parent.st_dev || st.st_uid != getuid() || st.st_nlink != 1 || st.st_size < 0 || (size_t)st.st_size >= cap) return false;
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return false;
    struct stat end;
    ssize_t n = read(fd, out, cap);
    bool ok = n == st.st_size && !fstat(fd, &end) && end.st_ino == st.st_ino &&
        end.st_dev == st.st_dev && end.st_size == n && end.st_nlink == 1 &&
        end.st_uid == getuid() && !(end.st_mode & 022) && !memchr(out, 0, n);
    close(fd);
    if (ok) out[n] = 0;
    return ok;
}

// Descendants remain in the probe's group. No parent environment, shell,
// inherited stdin, credential helper or executable search.
int MMRun(char *argv[], char *out, size_t cap) {
    char *env[] = {"GIT_OPTIONAL_LOCKS=0", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
        "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "HOME=/dev/null", "LC_ALL=C", NULL};
    int pair[2];
    if (pipe(pair)) return -1;
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    pid_t pid;
    bool ok = !posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO) &&
        !posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) &&
        !posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) &&
        !posix_spawn(&pid, argv[0], &actions, &attr, argv, env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(pair[1]);
    size_t n = 0;
    while (ok && n < cap) {
        ssize_t got = read(pair[0], out+n, cap-n);
        if (got < 0 && errno == EINTR) continue;
        if (got < 0) n = cap;
        if (got <= 0) break;
        n += got;
    }
    close(pair[0]);
    if (!ok) return -1;
    int status;
    pid_t reaped;
    do reaped = waitpid(pid, &status, 0); while (reaped < 0 && errno == EINTR);
    // A short-lived helper may start and finish between group samples.
    // Darwin accumulates reaped descendants in RUSAGE_CHILDREN.
    struct rusage self, children;
    if (getrusage(RUSAGE_SELF,&self) || getrusage(RUSAGE_CHILDREN,&children)) _exit(75);
    struct timeval times[] = {self.ru_utime,self.ru_stime,children.ru_utime,children.ru_stime};
    uint64_t micros = 0;
    for (unsigned i = 0; i < 4; i++) micros += times[i].tv_sec*1000000ULL+times[i].tv_usec;
    if (micros > 1000000 || children.ru_maxrss > 32*1024*1024) _exit(75);
    if (reaped != pid || !WIFEXITED(status) || WEXITSTATUS(status) || n == cap) return -1;
    out[n] = 0;
    return (int)n;
}

// The build ships the validated agent and clutter rows beside this worker.
// Only reviewed identifiers can select files from those two directories.
bool MMRegistryHas(MMProbe *p, const char *kind, const char *key) {
    int fd = open(p->registry,O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    struct stat st;
    if (fd < 0) return false;
    int dir = fstat(fd,&st) ? -1 : MMDir(fd,kind,st.st_dev);
    close(fd);
    if (dir < 0) return false;
    char file[64], identifier[80], data[32768];
    snprintf(file,sizeof file,"%s.json",key);
    snprintf(identifier,sizeof identifier,"\"id\": \"%s\"",key);
    bool known = MMRead(dir,file,data,sizeof data) && strstr(data,identifier);
    close(dir);
    return known;
}
