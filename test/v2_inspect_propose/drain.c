// Keep a real grandchild alive across the drain deadline by withholding
// SIGKILL. All existence checks and the eventual group kill go to Darwin.
#include <assert.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>

static pid_t held;
static unsigned attempts;
static int delayKill(pid_t group, int sig) {
    assert(group > 1 && group != getpgrp());
    if (sig == SIGKILL && (!held || group == held)) {
        held = group;
        attempts++;
        return 0;
    }
    return killpg(group,sig);
}
#define killpg delayKill
#include "Daemon/MMInventory.c"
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
    bool overlapped = MMProbeRun(argv[1],"fixture","discover",NULL,&reply);
    assert(!killpg(group,SIGKILL));
    for (unsigned i = 0; i < 100 && !killpg(group,0); i++) usleep(10000);
    assert(killpg(group,0) == -1 && errno == ESRCH);
    assert(!overlapped && attempts >= 2);
    assert(MMProbeRun(argv[1],"fixture","discover",NULL,&reply));
    return 0;
}
