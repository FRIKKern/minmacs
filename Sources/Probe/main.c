#include "MMRead.h"
#include <errno.h>
#include <fcntl.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// The supervisor sends three unsigned decimal fields. Reject signs,
// whitespace, overflow and trailing bytes before selecting a Git binary.
static bool gitBinding(const char *s, unsigned *slot, MMProbe *p) {
    uint64_t fields[3];
    for (unsigned i = 0; i < 3; i++) {
        if (*s < '0' || *s > '9') return false;
        char *end;
        errno = 0;
        fields[i] = strtoull(s,&end,10);
        if (errno || *end != (i == 2 ? '\0' : ':')) return false;
        s = end+1;
    }
    if (fields[0] >= MMGitCount) return false;
    *slot = (unsigned)fields[0];
    p->gitDev = fields[1];
    p->gitIno = fields[2];
    return true;
}

int main(int argc, char **argv) {
    static MMProbe p;
    struct rlimit cpu = {1,1};
    if (setrlimit(RLIMIT_CPU,&cpu)) return 71;
    if (argc < 3 || argv[1][0] == '-' || !MMToken(argv[1],32) || !MMToken(argv[2],32)) return 64;
    strcpy(p.host,argv[1]);
    const char *job = argv[2];
    p.foreground = !strcmp(job,"github");
    bool tree = p.foreground || !strcmp(job,"tree");
    int next = 3;
    if (tree) {
        if (argc <= next || !MMToken(argv[next],32)) return 64;
        strcpy(p.select,argv[next++]);
    }
#if MM_TEST_MODE
    if (argc < next+2 || strcmp(argv[next],"--root") ||
        strlcpy(p.home,argv[next+1],sizeof p.home) >= sizeof p.home) return 64;
    strcpy(p.support,p.home);
    next += 2;
    if (argc == next+2 && !strcmp(argv[next],"--git")) {
        if (strlcpy(p.git,argv[next+1],sizeof p.git) >= sizeof p.git) return 64;
        next += 2;
    }
    if (!strcmp(job,"childrss") || !strcmp(job,"childcpu")) {
        bool memory = !strcmp(job,"childrss");
        for (unsigned i = 0; i < (memory ? 1u : 2u); i++) {
            pid_t child = fork();
            if (child < 0) return 71;
            if (!child) {
                if (memory) {
                    volatile unsigned char *pages = malloc(40*1024*1024);
                    if (!pages) _exit(71);
                    for (unsigned j = 0; j < 40*1024*1024; j += 4096) pages[j] = 1;
                    usleep(600000);
                } else {
                    uint64_t start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
                    while (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-start < 580000000) {}
                }
                _exit(0);
            }
            int status;
            if (waitpid(child,&status,0) != child || status) return 71;
        }
        usleep(200000);
        p.reply.version = 1;
        return fwrite(&p.reply,1,MMReplyBytes(0),stdout) == MMReplyBytes(0) ? 0 : 74;
    }
    if (!strcmp(job,"early-exit")) {
        pid_t child = fork();
        if (child < 0) return 71;
        if (!child) {
            pid_t grandchild = fork();
            if (grandchild < 0) _exit(71);
            if (!grandchild) { close(STDOUT_FILENO); sleep(60); _exit(1); }
            char file[PATH_MAX];
            if (snprintf(file,sizeof file,"%s/early-group",p.home) >= (int)sizeof file) _exit(71);
            int fd = open(file,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0600);
            if (fd < 0) _exit(71);
            dprintf(fd,"%d %d",getpgrp(),grandchild);
            close(fd);
            _exit(0);
        }
        int status;
        if (waitpid(child,&status,0) != child || status) return 71;
        p.reply.version = 1;
        return fwrite(&p.reply,1,MMReplyBytes(0),stdout) == MMReplyBytes(0) ? 0 : 74;
    }
    if (!strcmp(job,"hang")) {
        if (!fork() && !fork()) {
            char file[PATH_MAX];
            if (snprintf(file,sizeof file,"%s/group-%d",p.home,getpgrp()) < (int)sizeof file) {
                int fd = open(file,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0600);
                if (fd >= 0) {
                    dprintf(fd,"%d %d %d",getpgrp(),getppid(),getpid());
                    close(fd);
                }
            }
        }
        sleep(60);
        return 1;
    }
    if (!strcmp(job,"short")) return 0;
    if (!strcmp(job,"large")) {
        for (int i = 0; i < 3; i++) fwrite(&p.reply,1,sizeof p.reply,stdout);
        return 0;
    }
#else
    struct passwd *user = getpwuid(getuid());
    if (!user || strlcpy(p.home,user->pw_dir,sizeof p.home) >= sizeof p.home ||
        snprintf(p.support,sizeof p.support,"%s/Library/Application Support/MinMacs",p.home)
        >= (int)sizeof p.support) return 78;
#endif
    if (argc != next || p.home[0] != '/' || !strncasecmp(p.home,"/Volumes/",9)) return 64;
    if (!MMStartupVolumes()) return 78;
    p.homeFD = MMStartupDir(p.home);
    p.supportFD = MMStartupDir(p.support);
    struct stat st;
    if (p.homeFD < 0 || p.supportFD < 0 || fstat(p.homeFD,&st)) return 78;
    p.dev = st.st_dev;
    if (!MMExecutable(p.registry,"probe-registry")) return 78;
    p.reply.version = 1;
    if (tree || !strcmp(job,"discover")) {
        if (tree) {
            const char *binding = getenv("GIT_BIN");
            if (binding) {
                p.outputTargets=true;
                unsigned slot;
                if (gitBinding(binding,&slot,&p)) strcpy(p.git,MMGitPaths[slot]);
            }
#if MM_TEST_MODE
            else if (!*p.git) MMGitBinary(&p);
#endif
            if (!MMGitIdentity(&p)) *p.git = 0;
        }
        MMDiscover(&p,tree ? MMGitCheck : NULL);
    } else if (!strcmp(job,"sprint") || !strcmp(job,"sprint-roots")) {
        if (setiopolicy_np(IOPOL_TYPE_DISK,IOPOL_SCOPE_PROCESS,IOPOL_THROTTLE)) return 71;
        if (!strcmp(job,"sprint-roots")) MMDiscover(&p,NULL);
        MMOwners(&p,5);
        struct rusage u;
        if (getrusage(RUSAGE_SELF,&u) || u.ru_utime.tv_sec || u.ru_stime.tv_sec ||
            u.ru_utime.tv_usec + u.ru_stime.tv_usec > 50000) return 75;
    } else if (!strcmp(job,"resolve")) {
        if (MMGitBinary(&p)) {
            MMRow *r = MMAdd(&p,"binary",!strcmp(p.git,MMGitPaths[0]) ? "clt" : "xcode","apple");
            r->dev = p.gitDev;
            r->ino = p.gitIno;
        }
    } else if (!strcmp(job,"staged")) MMStaged(&p);
    else if (!strcmp(job,"ports")) MMPorts(&p);
    else if (strlen(job) == 5 && !strncmp(job,"disk",4) && job[4] >= '0' && job[4] <= '5')
        MMOwners(&p,job[4]-'0');
    else return 64;
    size_t size = MMReplyBytes(p.reply.count);
    return fwrite(&p.reply,1,size,stdout) == size && !fflush(stdout) ? 0 : 74;
}
