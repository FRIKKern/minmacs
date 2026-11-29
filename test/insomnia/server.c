// Test fixture: a remote host's server, such as Rex Server. test/insomnia.sh builds it under a name unique to the run,
// and a fixture row in registry form names it. SIGUSR1 forks a session child, which keeps the same name as a forked
// process does, as a client attaching would; SIGUSR2 ends the newest one. SIGTERM ends it and its sessions.
// Once its handlers are in place it writes its pid to <its path>.ready, which the test tool waits for: a signal before
// that would end it, and a freshly built binary can take seconds to start on a Mac whose antivirus scans it.
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

static pid_t kids[32];
static volatile sig_atomic_t attach, detach, done;
static void on(int sig) { if (sig == SIGUSR1) attach++; else if (sig == SIGUSR2) detach++; else done = 1; }

int main(int argc, char **argv) {
    int n = 0;
    signal(SIGUSR1, on); signal(SIGUSR2, on); signal(SIGTERM, on);
    char ready[1100];
    snprintf(ready, sizeof ready, "%s.ready", argv[0]);
    FILE *f = fopen(ready, "w");
    if (f) { fprintf(f, "%d\n", (int)getpid()); fclose(f); }
    (void)argc;
    for (int i = 0; i < 6000 && !done; i++) {
        while (attach > 0) {
            attach--;
            if (n >= 32) continue;
            pid_t p = fork();
            if (p == 0) { signal(SIGTERM, SIG_DFL); for (int j = 0; j < 600; j++) sleep(1); _exit(0); }
            if (p > 0) kids[n++] = p;
        }
        while (detach > 0) { detach--; if (n > 0) { kill(kids[--n], SIGTERM); waitpid(kids[n], NULL, 0); } }
        usleep(100000);
    }
    while (n > 0) { kill(kids[--n], SIGTERM); waitpid(kids[n], NULL, 0); }
    return 0;
}
