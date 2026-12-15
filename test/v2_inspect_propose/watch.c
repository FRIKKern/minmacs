// The same executable runs as the watch driver and its private event helper.
#include "Daemon/MMInventory.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static atomic_uint starts, losses;

uint64_t MMSeconds(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC)/1000000000;
}

void MMCoverage(char event) {
    if (event == 'S') starts++;
    if (event == 'L') losses++;
}

static pid_t stopped(int dir, unsigned number) {
    for (unsigned i = 0; starts < number && i < 700; i++) usleep(10000);
    assert(starts == number);
    int fd = openat(dir,"inventory.cursor",O_RDONLY);
    pid_t pid;
    assert(fd >= 0 && read(fd,&pid,sizeof pid) == sizeof pid);
    close(fd);
    assert(pid > 1 && getpgid(pid) == pid);
    siginfo_t info = {0};
    for (unsigned i = 0; !info.si_pid && i < 100; i++) {
        assert(!waitid(P_PID,pid,&info,WSTOPPED | WNOHANG | WNOWAIT));
        if (!info.si_pid) usleep(10000);
    }
    assert(info.si_pid == pid && info.si_status == SIGSTOP);
    return pid;
}

static void retired(pid_t pid) {
    assert(waitpid(pid,NULL,WNOHANG) == -1 && errno == ECHILD);
    assert(killpg(pid,0) == -1 && errno == ESRCH);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    if (strstr(argv[0],"/minmacs-events")) {
        pid_t pid = getpid();
        assert(pwrite(3,&pid,sizeof pid,0) == sizeof pid);
        assert(write(STDOUT_FILENO,"S",1) == 1);
        raise(SIGSTOP);
        return 1;
    }
    int dir = open(argv[1],O_DIRECTORY | O_CLOEXEC);
    assert(dir >= 0);
    MMWatchStart(argv[1],dir);
    pid_t first = stopped(dir,1);
    pid_t second = stopped(dir,2);
    assert(losses == 1 && first != second);
    retired(first);
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    MMWatchStop();
    assert(clock_gettime_nsec_np(CLOCK_MONOTONIC)-start < 1500000000 && losses == 2);
    retired(second);
    close(dir);
    return 0;
}
