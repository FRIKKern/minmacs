// Test-only barrier. The actor's sanitized environment, pid and descriptors
// carry through exec to the original, identity-checked Git command.
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static void signalled(int sig) {
    int fd=open("git-signal",O_WRONLY|O_CREAT,0600);
    if (fd>=0) close(fd);
    _exit(128+sig);
}

int main(int argc,char **argv) {
    if (argc<2) return 1;
    for (int i=1;i<NSIG;i++) if (i!=SIGKILL && i!=SIGSTOP) signal(i,signalled);
    int fd=open("git-pid.tmp",O_WRONLY|O_CREAT|O_EXCL,0600);
    if (fd<0 || dprintf(fd,"%d",getpid())<0 || close(fd) || rename("git-pid.tmp","git-pid")) return 1;
    for (int i=0;i<1000;i++) {
        if (!access("git-continue",F_OK)) {
            execv(argv[1],argv+1);
            return 1;
        }
        usleep(10000);
    }
    return 1;
}
