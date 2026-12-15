#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef enum { MMUnknown, MMNormal, MMIdle, MMSprint, MMPressure } MMPhase;
typedef enum { MMMissing, MMGreen, MMWarning, MMCritical } MMPressureLevel;

typedef struct {
    double monotonic;
    uint64_t wall, freeBytes, capacity;
    double cpu, agentCPU, hidIdle; // negative means unavailable
    MMPressureLevel memory;
    unsigned builds, turns, unknownJobs;
    bool activityKnown, quiet;
} MMObservation;

typedef struct {
    double previous, hotSince, safeSince, restSince, idleSince;
    bool started, pressure, sprint, warning, busy, agentBusy;
} MMPhaseEngine;

typedef struct {
    MMPhase phase;
    bool notices, background;
} MMDecision;

MMDecision MMPhaseStep(MMPhaseEngine *engine, MMObservation sample);

typedef struct {
    uint64_t indexDrops;
    double droppedAt;
    bool dropped, stopJobs, exit;
} MMResourceBudget;
void MMCheckBudget(MMResourceBudget *budget, double now, uint64_t footprint, uint64_t rss);
