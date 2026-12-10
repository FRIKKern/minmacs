// The fixture registry stores pid, start seconds and start microseconds, one complete line per process.
#pragma once

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

static inline int MMTestSpawnedOpen(int flags) {
    const char *home = getenv("MINMACS_HOME");
    if (!home || home[0] != '/') return -1;
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s/test-spawned", home);
    if (n < 0 || (size_t)n >= sizeof path) return -1;
    int fd = open(path, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_uid == getuid()) return fd;
    close(fd);
    return -1;
}

static inline int MMTestSpawnedLine(char *line, size_t size, pid_t pid, struct timeval start) {
    return snprintf(line, size, "%d %lld %d\n", pid, (long long)start.tv_sec, (int)start.tv_usec);
}

static inline int MMTestSpawnedContains(pid_t pid, struct timeval start) {
    int fd = MMTestSpawnedOpen(O_RDONLY);
    if (fd < 0) return 0;
    FILE *file = fdopen(fd, "r");
    if (!file) { close(fd); return 0; }
    char key[80], *line = NULL;
    size_t size = 0;
    int n = MMTestSpawnedLine(key, sizeof key, pid, start);
    int found = 0;
    ssize_t len;
    while ((len = getline(&line, &size, file)) >= 0) {
        if (len == n && memcmp(line, key, (size_t)n) == 0) { found = 1; break; }
    }
    free(line);
    fclose(file);
    return found;
}

// Call only for a process spawned by the fixture. O_APPEND keeps each record together across writers.
static inline int MMTestRegisterSpawned(pid_t pid) {
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    if (pid <= 1 || sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len != sizeof kp ||
        kp.kp_proc.p_stat == SZOMB || kp.kp_proc.p_starttime.tv_sec <= 0 ||
        kp.kp_eproc.e_ucred.cr_uid != getuid()) return 0;
    int fd = MMTestSpawnedOpen(O_WRONLY | O_CREAT | O_APPEND);
    if (fd < 0) return 0;
    char line[80];
    int n = MMTestSpawnedLine(line, sizeof line, pid, kp.kp_proc.p_starttime);
    int ok = write(fd, line, (size_t)n) == n;
    close(fd);
    return ok;
}
