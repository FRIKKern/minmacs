#pragma once
#include "MMState.h"
#include <stdbool.h>
#include <stdint.h>

#define MMRingBytes (4 * 1024 * 1024)
#define MMOwnerClasses 32
typedef struct {
    uint64_t time, freeBytes, usedBytes;
    uint32_t cpuPct, phase;
    uint8_t gap, missing, reserved[6];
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

// Legacy buckets use a disjoint region so live owner 0..4 and the fixed
// import map 1..32 can never alias. A missing reading is distinct from zero.
enum { MMMissingMemory=1, MMMissingDisk=2 };
bool MMRingImportHour(MMRing *ring, MMPoint point);
bool MMRingImportDay(MMRing *ring, unsigned slot, uint64_t time, uint64_t bytes);
bool MMRingVolume(const MMRing *ring, uint64_t time, uint64_t *bytes);
bool MMRingImportedOwner(const MMRing *ring, unsigned slot, uint64_t time, uint64_t *bytes);
