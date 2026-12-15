#include "MMRead.h"
#include <fcntl.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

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
    int root = open("/",O_DIRECTORY | O_CLOEXEC);
    p.homeFD = MMDir(root,p.home+1,0);
    p.supportFD = MMDir(root,p.support+1,0);
    close(root);
    struct stat st;
    if (p.homeFD < 0 || p.supportFD < 0 || fstat(p.homeFD,&st)) return 78;
    p.dev = st.st_dev;
    if (!MMExecutable(p.registry,"probe-registry")) return 78;
    p.reply.version = 1;
    if (tree || !strcmp(job,"discover")) {
        if (tree && !*p.git) MMGitBinary(&p);
        MMDiscover(&p);
    } else if (!strcmp(job,"staged")) MMStaged(&p);
    else if (!strcmp(job,"ports")) MMPorts(&p);
    else if (strlen(job) == 5 && !strncmp(job,"disk",4) && job[4] >= '0' && job[4] <= '5')
        MMOwners(&p,job[4]-'0');
    else return 64;
    size_t size = MMReplyBytes(p.reply.count);
    return fwrite(&p.reply,1,size,stdout) == size && !fflush(stdout) ? 0 : 74;
}
