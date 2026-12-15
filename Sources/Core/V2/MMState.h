#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define MMPulseFile "system.pulse.v1.json"
#define MMHUDFile "hud.state.json"
typedef struct {
    int dir, lock;
    uint64_t epoch;
    char host[33], run[33];
} MMState;

// A successful open holds the lock until both descriptors are closed.
bool MMStateOpen(MMState *state, const char *root);
bool MMStatePublish(const MMState *state, const char *name, const void *bytes, size_t size);
bool MMPrivateFile(int dir, const char *name, mode_t type, bool allowMissing);
int MMOpenFile(int dir, const char *name, int flags);
