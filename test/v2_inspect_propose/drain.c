// Keep a real grandchild alive across the drain deadline by withholding
// SIGKILL. Once it exits, simulate reuse before the next daemon check.
#include <assert.h>
#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>

static pid_t held;
static unsigned signals, reuseChecks, launches;
static int reused;
static int delayKill(pid_t group, int sig) {
    assert(group > 1 && group != getpgrp());
    if (!held && sig == SIGKILL) held = group;
    if (group == held && sig) {
        signals++;
        return 0;
    }
    if (group == held && reused) {
        reuseChecks++;
        return 0;
    }
    return killpg(group,sig);
}
#define killpg delayKill
#define posix_spawn(...) (launches++, posix_spawn(__VA_ARGS__))
#include "Daemon/MMInventory.c"
#undef posix_spawn
#undef killpg

int main(int argc, char **argv) {
    assert(argc == 2);
    static MMReply reply;
    assert(!MMProbeRun(argv[1],"fixture","early-exit",NULL,&reply));
    char record[PATH_MAX];
    assert(snprintf(record,sizeof record,"%s/early-group",argv[1]) < (int)sizeof record);
    FILE *f = fopen(record,"r");
    pid_t group, child;
    assert(f && fscanf(f,"%d %d",&group,&child) == 2);
    fclose(f);
    assert(group == held && group > 1 && child > 1 && getpgid(child) == group);
    assert(waitpid(group,NULL,WNOHANG) == -1 && errno == ECHILD);
    assert(signals == 1);
    signals = 0;
    bool overlapped = MMProbeRun(argv[1],"fixture","discover",NULL,&reply);
    assert(getpgid(child) == group && !kill(child,SIGKILL));
    // Orphaned, the grandchild is reaped by launchd. Until then Darwin keeps its
    // group, and killpg(group,0) can fail with EPERM first: wait for ESRCH.
    for (unsigned i = 0; i < 300 && !(killpg(group,0) == -1 && errno == ESRCH); i++) usleep(10000);
    assert(killpg(group,0) == -1 && errno == ESRCH);
    assert(!overlapped && launches == 1 && !signals);
    reused = 1;
    assert(!MMProbeRun(argv[1],"fixture","discover",NULL,&reply));
    assert(reuseChecks && launches == 1 && !signals);
    reused = 0;
    assert(MMProbeRun(argv[1],"fixture","discover",NULL,&reply));
    assert(launches == 2 && !signals);
    return 0;
}
