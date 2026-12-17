#include "MMRead.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

// Darwin firmlinks can report the Data device even at the sealed root.
// Admit only the mounted startup pair, without probing other mount paths.
static dev_t devices[2];

bool MMStartupVolumes(void) {
    devices[0] = devices[1] = 0;
    int count = getfsstat(NULL,0,MNT_NOWAIT);
    if (count <= 0 || count > 4096) return false;
    struct statfs *fs = calloc(count+1,sizeof *fs);
    if (!fs) return false;
    int n = getfsstat(fs,(count+1)*sizeof *fs,MNT_NOWAIT);
    if (n <= 0 || n > count) { free(fs); return false; }
    for (int i = 0; i < n; i++) {
        if (!(fs[i].f_flags & MNT_LOCAL) || (fs[i].f_flags & MNT_REMOVABLE) ||
            strcmp(fs[i].f_fstypename,"apfs")) continue;
        if (!strcmp(fs[i].f_mntonname,"/")) devices[0] = fs[i].f_fsid.val[0];
        if (!strcmp(fs[i].f_mntonname,"/System/Volumes/Data")) devices[1] = fs[i].f_fsid.val[0];
    }
    free(fs);
    return devices[0] && devices[1];
}

static bool admitted(dev_t dev) {
    return dev && (dev == devices[0] || dev == devices[1]);
}

static int component(int parent, const char *name, const dev_t *fixed, bool directory) {
    struct stat st, opened;
    if (!*name || strchr(name,'/') || !strcmp(name,".") || !strcmp(name,"..")) {
        errno = EINVAL;
        return -1;
    }
    if (fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW)) return -1;
    if (!admitted(st.st_dev) || (fixed && st.st_dev != *fixed) ||
        !(directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode))) {
        errno = EXDEV;
        return -1;
    }
    int fd = openat(parent,name,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : O_NONBLOCK));
    if (fd >= 0 && (fstat(fd,&opened) || opened.st_dev != st.st_dev || opened.st_ino != st.st_ino ||
                    !(directory ? S_ISDIR(opened.st_mode) : S_ISREG(opened.st_mode)))) {
        close(fd);
        errno = EXDEV;
        return -1;
    }
    return fd;
}

int MMRegular(int dir, const char *name, dev_t dev) {
    return component(dir,name,&dev,false);
}

static int descend(int fd, char *path, const dev_t *fixed) {
    char *name;
    while (fd >= 0 && (name = strsep(&path,"/"))) {
        int child = component(fd,name,fixed,true);
        int error = errno;
        close(fd);
        if (child < 0) errno = error;
        fd = child;
    }
    return fd;
}

// Only startup paths can cross between the two admitted devices.
int MMStartupDir(const char *absolute) {
    char path[PATH_MAX];
    if (*absolute != '/' || !strncasecmp(absolute,"/Volumes/",9) ||
        !strncasecmp(absolute,"/System/Volumes/",16) ||
        strlcpy(path,absolute+1,sizeof path) >= sizeof path) return -1;
    return descend(open("/",O_DIRECTORY | O_CLOEXEC),path,NULL);
}

int MMDir(int parent, const char *relative, dev_t dev) {
    char path[PATH_MAX];
    if (!admitted(dev) || parent < 0 || strlcpy(path,relative,sizeof path) >= sizeof path) return -1;
    return descend(fcntl(parent,F_DUPFD_CLOEXEC,0),path,&dev);
}

bool MMHomePath(const MMProbe *p, const char *path) {
    size_t n = strlen(p->home);
    if (strncmp(path,p->home,n) || path[n] != '/') return false;
    const char *blocked[] = {"Desktop/","Documents/","Downloads/","Library/Mobile Documents/","Library/CloudStorage/"};
    for (unsigned i = 0; i < sizeof blocked/sizeof *blocked; i++)
        if (!strncasecmp(path+n+1,blocked[i],strlen(blocked[i]))) return false;
    return true;
}

bool MMGitPathsForTree(const MMProbe *p, int tree, char admin[PATH_MAX], char common[PATH_MAX]) {
    char link[PATH_MAX];
    if (!MMRead(tree,".git",link,sizeof link) || strncmp(link,"gitdir: ",8)) return false;
    size_t n = strlen(link);
    if (link[n-1] == '\n') link[n-1] = 0;
    if (strchr(link,'\n') || !MMHomePath(p,link+8)) return false;
    strcpy(admin,link+8);
    char *part = strstr(link+8,"/.git/worktrees/");
    if (!part || strchr(part+16,'/') || !part[16]) return false;
    part[5] = 0;
    strcpy(common,link+8);
    return true;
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
    int fd = MMRegular(dir,name,parent.st_dev);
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
    return MMRunTimed(argv,out,cap,0);
}

static pid_t spawn(char *argv[],int output,int host,int repo) {
    char *env[] = {"GIT_OPTIONAL_LOCKS=0", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
        "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "HOME=/dev/null", "LC_ALL=C", NULL};
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    pid_t pid;
    bool ok = !posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) &&
        !posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) &&
        !posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) &&
        // Git must outlive neither lock, even if its parent dies in waitpid.
        (host<0 || (!posix_spawn_file_actions_addinherit_np(&actions,host) &&
                    !posix_spawn_file_actions_addinherit_np(&actions,repo))) &&
        !posix_spawn(&pid, argv[0], &actions, &attr, argv, env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    return ok ? pid : -1;
}

#ifdef MM_ACTOR_BUILD
// Removal has no stdout contract. A child can fill a pipe or close it
// early, so observe process exit independently and never signal it.
bool MMRunObserved(char *argv[],int host,int repo,uint64_t deadline,void (*overtime)(void *),void *context) {
    if (host<=STDERR_FILENO || repo<=STDERR_FILENO || host==repo) return false;
    int output=open("/dev/null",O_WRONLY|O_CLOEXEC);
    if (output<0) return false;
    pid_t pid=clock_gettime_nsec_np(CLOCK_MONOTONIC)<deadline ? spawn(argv,output,host,repo) : -1;
    close(output);
    if (pid<=0) return false;
    for (;;) {
        int status;
        pid_t result=waitpid(pid,&status,WNOHANG);
        if (result==pid) return WIFEXITED(status) && !WEXITSTATUS(status);
        if (result<0) {
            if (errno==EINTR) continue;
            return false;
        }
        uint64_t now=clock_gettime_nsec_np(CLOCK_MONOTONIC);
        int ms=10;
        if (overtime && now>=deadline) {
            overtime(context);
            overtime=NULL;
        } else if (overtime && deadline-now<10000000) {
            ms=(int)((deadline-now+999999)/1000000);
        }
        poll(NULL,0,ms);
    }
}
#endif

int MMRunTimed(char *argv[], char *out, size_t cap, unsigned timeoutMS) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + timeoutMS*1000000ULL;
    int pair[2];
    if (pipe(pair)) return -1;
    pid_t pid=spawn(argv,pair[1],-1,-1);
    close(pair[1]);
    bool ok=pid>0;
    size_t n = 0;
    while (ok && n < cap) {
        if (timeoutMS) {
            struct pollfd fd = {.fd=pair[0],.events=POLLIN};
            uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
            if (now >= deadline) { n = cap; break; }
            int ready = poll(&fd,1,(int)((deadline-now+999999)/1000000));
            if (ready < 0 && errno == EINTR) continue;
            if (ready <= 0) { n = cap; break; }
        }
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
#ifdef MM_ACTOR_BUILD
    do reaped = waitpid(pid,&status,0); while (reaped < 0 && errno == EINTR);
#else
    // Closing stdout is not proof of exit. Bound both waits so a stalled
    // chain reader can still report a partial batch within the slice.
    for (;;) {
        reaped = waitpid(pid,&status,timeoutMS ? WNOHANG : 0);
        if (reaped == pid || (reaped < 0 && errno != EINTR)) break;
        if (!timeoutMS) continue;
        if (n == cap || clock_gettime_nsec_np(CLOCK_MONOTONIC) >= deadline) {
            if (pid > 1) kill(pid,SIGKILL);
            for (unsigned i = 0; i < 50; i++) {
                if (waitpid(pid,NULL,WNOHANG) == pid) break;
                usleep(1000);
            }
            return -1;
        }
        usleep(1000);
    }
    // A short-lived helper may start and finish between group samples.
    // Darwin accumulates reaped descendants in RUSAGE_CHILDREN.
    struct rusage self, children;
    if (getrusage(RUSAGE_SELF,&self) || getrusage(RUSAGE_CHILDREN,&children)) _exit(75);
    struct timeval times[] = {self.ru_utime,self.ru_stime,children.ru_utime,children.ru_stime};
    uint64_t micros = 0;
    for (unsigned i = 0; i < 4; i++) micros += times[i].tv_sec*1000000ULL+times[i].tv_usec;
    if (micros > 1000000 || children.ru_maxrss > 32*1024*1024) _exit(75);
#endif
    if (reaped != pid || !WIFEXITED(status) || WEXITSTATUS(status) || n == cap) return -1;
    out[n] = 0;
    return (int)n;
}

// The build ships the validated agent and clutter rows beside this worker.
// Only reviewed identifiers can select files from those two directories.
bool MMRegistryHas(MMProbe *p, const char *kind, const char *key) {
    int fd = MMStartupDir(p->registry);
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
