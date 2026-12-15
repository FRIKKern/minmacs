#include "MMPhaseEngine.h"

static bool sustained(double *start, bool active, double now, double duration) {
    if (!active) *start = -1;
    else if (*start < 0) *start = now;
    return active && now - *start >= duration;
}

MMDecision MMPhaseStep(MMPhaseEngine *e, MMObservation s) {
    double now = s.monotonic;
    // A gap cannot establish continuous recovery or inactivity.
    if (!e->started || now < e->previous || now - e->previous > 7.5) {
        e->hotSince = e->safeSince = e->restSince = e->idleSince = -1;
        e->warning = e->busy = e->agentBusy = false;
    }
    e->started = true;
    e->previous = now;
    const uint64_t gib = 1ULL << 30;
    uint64_t limit = s.capacity / 100 * 8 + s.capacity % 100 * 8 / 100;
    if (limit < 10 * gib) limit = 10 * gib;
    if (limit > 20 * gib) limit = 20 * gib;
    bool disk = s.capacity && s.freeBytes <= s.capacity;
    bool cpu = s.cpu >= 0 && s.cpu <= 100;
    bool known = disk && cpu && s.memory != MMMissing;
    bool hot = sustained(&e->hotSince, cpu && s.cpu >= 95, now, 60);
    if ((disk && s.freeBytes <= limit) || s.memory == MMCritical ||
        (s.memory == MMWarning && e->warning) || hot) e->pressure = true;
    e->warning = s.memory == MMWarning;
    if (sustained(&e->safeSince, known && s.freeBytes > limit * 5 / 4 &&
                  s.memory == MMGreen && s.cpu < 85, now, 60)) e->pressure = false;

    known = known && s.activityKnown;
    bool work = s.builds || s.turns;
    bool agentBusy = s.activityKnown && s.agentCPU >= 5;
    bool busy = cpu && s.cpu >= 70;
    if (work || (busy && e->busy) || (agentBusy && e->agentBusy)) e->sprint = true;
    e->busy = busy;
    e->agentBusy = agentBusy;
    if (sustained(&e->restSince, known && !work && !busy && !agentBusy && s.cpu < 50, now, 30)) e->sprint = false;
    bool idle = sustained(&e->idleSince, known && s.cpu <= 10 && s.memory == MMGreen &&
                          !work && !s.unknownJobs && s.agentCPU >= 0 && s.agentCPU < 5 &&
                          s.hidIdle >= 0, now, 120) && s.hidIdle >= 120;
    MMPhase phase = e->pressure ? MMPressure : !known ? MMUnknown : e->sprint ? MMSprint :
                    idle ? MMIdle : MMNormal;
    return (MMDecision){phase, !s.quiet, !s.quiet && (phase == MMIdle || phase == MMNormal)};
}

void MMCheckBudget(MMResourceBudget *b, double now, uint64_t footprint, uint64_t rss) {
    const uint64_t mb = 1000000;
    b->exit = footprint >= 64 * mb;
    b->stopJobs = rss >= 15 * mb;
    if (rss >= 12 * mb && !b->dropped) {
        b->indexDrops++;
        b->dropped = true;
        b->droppedAt = now;
    } else if (b->dropped && now - b->droppedAt >= 600 && rss < 10 * mb) {
        b->dropped = false;
    }
}
