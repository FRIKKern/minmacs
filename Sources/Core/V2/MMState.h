#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define MMPulseFile "system.pulse.v1.json"
#define MMHUDFile "hud.state.json"
#define MMStayQuietFile "stay-quiet"
typedef struct {
    uint64_t wall;
    double monotonic, awake;
} MMMinute;

typedef struct {
    int dir, lock;
    uint64_t epoch;
    char host[33], run[33];
    MMMinute minute;
    char boot[37];
} MMState;

// A successful open holds the lock until both descriptors are closed.
bool MMStateOpen(MMState *state, const char *root);
// A cooldown is a wait before admission. Call again after waiting to count the resumed start.
typedef struct { unsigned delay; bool cooldown; } MMStartDecision;
bool MMStateStart(const MMState *state, uint64_t now, uint64_t wall, MMStartDecision *decision);
bool MMStateRecordMinute(MMState *state, MMMinute minute);
bool MMStatePublish(const MMState *state, const char *name, const void *bytes, size_t size);
bool MMPrivateFile(int dir, const char *name, mode_t type, bool allowMissing);
int MMOpenFile(int dir, const char *name, int flags);
