#include "Daemon/MMDaemon.h"
#include "Daemon/MMSample.c"
#include <assert.h>
#include <stdio.h>

static MMObservation s;
static MMPhaseEngine e;
static const uint64_t gib = 1ULL << 30;

static void reset(void) {
    s = (MMObservation){.freeBytes = 30 * gib, .capacity = 953 * gib, .memory = MMGreen,
                        .activityKnown = true, .cpu = 10, .hidIdle = 120, .wall = 10000};
    e = (MMPhaseEngine){0};
}

static void expect(MMPhase phase, int ticks) {
    for (int i = 0; i < ticks; i++) {
        MMDecision d = MMPhaseStep(&e, s);
        if (phase != d.phase) fprintf(stderr, "at %.0f expected %d got %d\n", s.monotonic, phase, d.phase);
        assert(d.phase == phase);
        assert(d.notices == !s.quiet);
        assert(d.background == (!s.quiet && (phase == MMIdle || phase == MMNormal)));
        s.monotonic += 5;
        s.wall -= 7; // backwards wall clock must never change the dwell time
    }
}

static void lowCPU(bool working) {
    reset();
    Agent old = {.usageKnown = true, .writes = 100};
    for (int tick = 0; tick < 50; tick++) {
        MMKernelSample sample = {.observation = s};
        sample.observation.turns = 0;
        Agent next = {.usageKnown = true, .writes = old.writes, .childTime = old.childTime};
        if (working && !tick) next.writes++;
        if (working && tick == 23) next.childTime++;
        agentStep(&sample, 0, &next, old, working ? 0.2 : 0.1);
        s = sample.observation;
        bool turn = working && tick < 47;
        assert(s.turns == turn && sample.agents[0] == turn);
        expect(working ? MMSprint : tick < 24 ? MMNormal : MMIdle, 1);
        old = next;
    }
}

static void hungInput(void) {
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    helper = fork();
    assert(helper >= 0);
    if (!helper) {
        close(pair[0]);
        signal(SIGTERM, SIG_IGN);
        alarm(5);
        assert(write(pair[1], "!", 1) == 1);
        for (;;) pause();
    }
    close(pair[1]);
    channel = pair[0];
    char ready;
    assert(read(channel, &ready, 1) == 1);
    pid_t stuck = helper;
    assert(input(0).idle == -1 && channel == -1);
    assert(input(4).battery == -1 && helper == stuck);
    assert(input(5).idle == -1);
    // Wait for exit without consuming the status the sampler must reap.
    siginfo_t info;
    assert(!waitid(P_PID, stuck, &info, WEXITED | WNOWAIT));
    assert(info.si_code == CLD_KILLED && info.si_status == SIGKILL);
    assert(input(14).idle == -1);
    MMInput reply = input(15);
    assert(reply.idle == 42 && reply.battery == 1);
    assert(waitpid(stuck, NULL, WNOHANG) < 0 && errno == ECHILD);
    close(channel);
    assert(helper > 1 && waitpid(helper, NULL, 0) == helper);
}

int main(int argc, char **argv) {
    assert(argc == 1);
    if (strstr(argv[0], "/minmacs-input")) {
        char request;
        MMInput reply = {.idle = 42, .battery = 1};
        while (read(0, &request, 1) == 1) assert(write(1, &reply, sizeof reply) == sizeof reply);
        return 0;
    }
    hungInput();
    lowCPU(true);
    lowCPU(false);
    reset();
    s.freeBytes = 18 * gib;
    s.builds = 1;
    expect(MMPressure, 1);
    s.freeBytes = 25 * gib;
    expect(MMPressure, 13);
    s.freeBytes++;
    expect(MMPressure, 12);
    expect(MMSprint, 1);
    s.builds = 0;
    s.cpu = 50;
    expect(MMSprint, 7);
    s.cpu = 49.99;
    expect(MMSprint, 6);
    expect(MMNormal, 1);
    reset();
    s.capacity = 100 * gib;
    s.freeBytes = 10 * gib;
    expect(MMPressure, 1);
    reset();
    s.capacity = 200 * gib;
    s.freeBytes = 16 * gib;
    expect(MMPressure, 1);
    reset();
    s.memory = MMWarning;
    expect(MMNormal, 1);
    expect(MMPressure, 1);
    s.memory = MMGreen;
    s.cpu = 85;
    expect(MMPressure, 15);
    s.cpu = 84.99;
    expect(MMPressure, 12);
    expect(MMSprint, 1);
    reset();
    s.cpu = 95;
    expect(MMNormal, 1);
    expect(MMSprint, 11);
    expect(MMPressure, 1);
    reset();
    s.cpu = 70;
    expect(MMNormal, 1);
    expect(MMSprint, 1);
    reset();
    s.agentCPU = 4.99; // sleeping or housekeeping, no verified turn
    expect(MMNormal, 3);
    s.turns = 1;
    expect(MMSprint, 1);
    reset();
    s.activityKnown = false;
    expect(MMUnknown, 3);
    s.memory = MMCritical;
    expect(MMPressure, 1);
    reset();
    s.agentCPU = 5;
    expect(MMNormal, 1);
    expect(MMSprint, 1);
    reset();
    s.quiet = true;
    expect(MMNormal, 24);
    expect(MMIdle, 1);
    s.hidIdle = 0;
    expect(MMNormal, 1);
    s.hidIdle = 125;
    s.unknownJobs = true;
    expect(MMNormal, 25);
    s.unknownJobs = false;
    expect(MMNormal, 24);
    expect(MMIdle, 1);
    s.cpu = 10.01;
    expect(MMNormal, 1);
    s.cpu = -1;
    s.turns = 1;
    expect(MMUnknown, 1);
    s.memory = MMCritical;
    expect(MMPressure, 1);
    reset();
    s.capacity = 0;
    expect(MMUnknown, 1);
    reset();
    s.memory = MMMissing;
    expect(MMUnknown, 1);
    s.freeBytes = 18 * gib;
    expect(MMPressure, 1);
    reset();
    s.memory = MMWarning;
    expect(MMNormal, 1);
    s.monotonic += 180;
    expect(MMNormal, 1);

    assert(MMAgentCPU(250000000, 1, 1, 5) == 5);
    assert(MMAgentCPU(6000000, 125, 3, 5) == 5);
    assert(MMAgentCPU(UINT64_MAX, 125, 3, 5) > 1e13);
    MMResourceBudget b = {0};
    MMCheckBudget(&b, 0, 16000000, 11999999);
    assert(!b.dropped);
    MMCheckBudget(&b, 1, 9000000, 12000000);
    assert(b.dropped && !b.stopJobs && b.indexDrops == 1);
    MMCheckBudget(&b, 2, 9000000, 15000000);
    assert(b.stopJobs && b.indexDrops == 1 && !b.exit);
    MMCheckBudget(&b, 600, 0, 0);
    assert(b.dropped);
    MMCheckBudget(&b, 601, 0, 10000000);
    assert(b.dropped);
    MMCheckBudget(&b, 602, 0, 9999999);
    assert(!b.dropped);
    MMCheckBudget(&b, 603, 65000000, 9000000);
    assert(b.exit && !b.stopJobs && b.indexDrops == 1);
    MMCheckBudget(&b, 604, 9000000, 16000000);
    assert(!b.exit && b.stopJobs && b.indexDrops == 2);
    return 0;
}
