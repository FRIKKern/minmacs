#include "MMInventory.h"
#include <limits.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <sys/wait.h>
#include <unistd.h>

static pthread_t thread;
static atomic_bool finished;
static bool started;
static int cursor;

// Only the watch thread reaps this child. SETPGROUP below gives each
// stream its own group, so a stopped helper cannot stall the next stream.
static bool reap(pid_t pid, unsigned polls) {
    for (unsigned i = 0; i <= polls; i++) {
        pid_t got = waitpid(pid,NULL,WNOHANG);
        if (got == pid || (got < 0 && errno == ECHILD)) return true;
        if (i < polls) usleep(10000);
    }
    return false;
}

static void retire(pid_t pid) {
    killpg(pid,SIGTERM);
    if (reap(pid,10)) return;
    killpg(pid,SIGKILL);
    reap(pid,50);
}

static void *watch(void *arg) {
    char path[PATH_MAX];
    if (!MMExecutable(path,"minmacs-events")) return NULL;
    while (!finished) {
        int pair[2];
        if (pipe(pair)) return NULL;
        char *args[] = {path,arg,NULL}, *env[] = {NULL};
        posix_spawn_file_actions_t actions;
        posix_spawnattr_t attr;
        posix_spawn_file_actions_init(&actions);
        posix_spawnattr_init(&attr);
        pid_t pid = 0;
        bool ok = !posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP) &&
            !posix_spawnattr_setpgroup(&attr,0) &&
            !posix_spawn_file_actions_adddup2(&actions,pair[1],STDOUT_FILENO) &&
            !posix_spawn_file_actions_adddup2(&actions,cursor,3) &&
            !posix_spawn(&pid,path,&actions,&attr,args,env);
        posix_spawn_file_actions_destroy(&actions);
        posix_spawnattr_destroy(&attr);
        close(pair[1]);
        uint64_t at = MMSeconds();
        struct pollfd fd = {.fd=pair[0],.events=POLLIN};
        while (ok && !finished && MMSeconds()-at < 4) {
            int rc = poll(&fd,1,100);
            if (!rc || (rc < 0 && errno == EINTR)) continue;
            char event;
            if (rc < 0 || read(fd.fd,&event,1) != 1) break;
            // Loss and EOF both retire this helper. Never accept another
            // heartbeat or readiness message from a stream that lost coverage.
            if (event != 'R' && event != 'C' && event != 'S') break;
            if (event != 'R') MMCoverage(event);
            at = MMSeconds();
        }
        MMCoverage('L');
        close(pair[0]);
        if (ok && pid > 1) retire(pid);
        for (unsigned i = 0; !finished && i < 10; i++) usleep(100000);
    }
    return NULL;
}

void MMWatchStart(const char *root, int dir) {
    cursor = MMOpenFile(dir,"inventory.cursor",O_RDWR | O_CREAT);
    if (cursor < 0) return;
    started = !pthread_create(&thread,NULL,watch,(void *)root);
    if (!started) close(cursor);
}

void MMWatchStop(void) {
    if (!started) return;
    finished = true;
    pthread_join(thread,NULL);
    close(cursor);
}
