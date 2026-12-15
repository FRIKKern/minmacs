#pragma once
#include "MMState.h"
#include <stdbool.h>
#include <stdint.h>

#define MMRingBytes (4 * 1024 * 1024)
#define MMOwnerClasses 32
typedef struct {
    uint64_t time, freeBytes, usedBytes;
    uint32_t cpuPct, phase;
    uint8_t gap, reserved[7];
} MMPoint;

typedef struct {
    int fd;
    uint64_t generation, last, lastGap;
    uint8_t active[871];
} MMRing;

typedef struct {
    int64_t lossBytes;
    double gbPerDay;
    uint64_t span;
    bool gap;
} MMDrift;

bool MMRingOpen(MMRing *ring, int dir);
bool MMRingSlept(MMMinute previous, MMMinute current);
bool MMRingAppend(MMRing *ring, MMPoint point, const uint64_t owners[MMOwnerClasses]);
bool MMRingAppendMeasured(MMRing *ring, MMPoint point, const uint64_t owners[MMOwnerClasses],
                          const uint64_t measured[MMOwnerClasses]);
bool MMRingRead(const MMRing *ring, unsigned resolution, uint64_t time, MMPoint *point);
bool MMRingOwnerAt(const MMRing *ring, unsigned owner, uint64_t time, uint64_t *bytes);
bool MMRingOwner(const MMRing *ring, unsigned owner, uint64_t time, uint64_t *bytes);
bool MMRingDrift(const MMRing *ring, unsigned days, MMDrift *drift);
