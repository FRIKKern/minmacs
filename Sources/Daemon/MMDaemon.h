#pragma once
#include "Core/V2/MMState.h"
#include "Core/V2/MMPulse.h"
#include "Core/V2/MMPhaseEngine.h"

typedef struct {
    double idle;
    int battery; // -1 when unavailable
} MMInput;

typedef struct {
    MMObservation observation;
    uint64_t used, total;
    unsigned builds[MMBuildKinds], agents[MMAgentKinds];
    int battery;
} MMKernelSample;

double MMAgentCPU(uint64_t ticks, uint32_t numer, uint32_t denom, double elapsed);
bool MMReadInput(int fd, MMInput *result, unsigned timeoutMS);
MMKernelSample MMCollect(int dir, double now, uint64_t wall, bool indexAllowed);
int MMListen(int dir);
void MMServe(int listener, const MMState *state);
void MMSetPulse(const char *bytes, size_t length, uint64_t seq);
