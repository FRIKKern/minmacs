#pragma once
#include "MMDaemon.h"
#include <signal.h>
extern volatile sig_atomic_t MMStopping;
#include "Core/V2/MMRing.h"
#include "Probe/MMProbe.h"

typedef struct {
    MMReply index;
    uint64_t generation, measured, discoveryWall, pauseUntil, failures, lastCheck;
    bool dirty, busy, incomplete;
} MMInventory;

typedef struct {
    uint64_t owners[MMOwnerClasses], ownerWall[MMOwnerClasses], reclaim, age;
    unsigned trees, protectedCount;
    bool known, dirty;
} MMSummary;

uint64_t MMSeconds(void);
bool MMProbeRun(const char *root, const char *host, const char *job, const char *id, MMReply *result);
void MMWatchStart(const char *root, int dir);
void MMWatchStop(void);
void MMCoverage(char event);
void MMInventoryStart(const char *root, const char *host, int dir);
void MMInventoryStop(void);
void MMInventoryTick(bool allowed, MMKernelSample sample, MMDecision decision, bool stayQuiet);
const char *MMInventoryHome(void);
// Targets point into the supplied snapshot. Success holds the inventory
// lock until the socket thread finishes storing the plan.
bool MMInventoryLockTargets(const MMInventory *snapshot, const MMRow *const targets[], unsigned count,
                            uint64_t expiry);
void MMInventoryUnlockTargets(void);
void MMInventoryCopy(MMInventory *out);
void MMRequestProof(const char *id);
MMSummary MMInventorySummary(void);
void MMAttribution(MMSummary s, const MMRing *ring, uint64_t wall, char by[256], char retention[160], int64_t *rest);
const char *MMQuery(const MMState *state, const MMRequest *q, bool fresh, char result[64000]);
typedef enum { MMPreviewInvalid, MMPreviewComplete, MMPreviewTooLarge } MMPreviewResult;
MMPreviewResult MMPreparePreview(const MMInventory *, const MMRow **, unsigned, const char *const *,
                      char targets[8192], char preview[64000], char exclusions[64000]);
bool MMBridge(const MMState *, const MMRequest *, const char *, uint64_t, unsigned, char *);
