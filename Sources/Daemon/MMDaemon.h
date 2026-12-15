#pragma once
#include "Core/V2/MMState.h"
#include "Core/V2/MMPhaseEngine.h"

typedef struct {
    double idle;
    int battery; // -1 when unavailable
} MMInput;

typedef struct {
    MMObservation observation;
    uint64_t used, total;
    int battery;
} MMKernelSample;

void MMStartInput(void);
MMKernelSample MMCollect(int dir, double now, uint64_t wall, bool indexAllowed);
int MMListen(int dir);
void MMServe(int listener, const MMState *state);
void MMSetPulse(const char *bytes, size_t length, uint64_t seq);
