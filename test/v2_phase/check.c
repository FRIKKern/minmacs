#include "Daemon/MMDaemon.h"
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

int main(void) {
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
