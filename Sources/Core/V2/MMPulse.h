#pragma once
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

enum { MMBuildKinds = 6, MMAgentKinds = 3 };
extern const char *const MMBuildTokens[MMBuildKinds];
extern const char *const MMAgentTokens[MMAgentKinds];

typedef enum { MMInvalidPulse, MMFreshPulse, MMStalePulse, MMExpiredPulse } MMPulseAge;
typedef struct {
    uint64_t epoch, seq, ts;
    char run[33], host[33];
    char bytes[2049];
    size_t size;
    uint64_t observedMonoSec, ageSec;
} MMPulse;

// Keep one zero-initialized cursor per host. A rejected read leaves the cursor unchanged.
MMPulseAge MMPulseReadFile(int dir, const char *host, uint64_t now, MMPulse *cursor);
// Retain the exact validated wire bytes for lossless forwarding.
bool MMPulseValidate(const char *bytes, size_t size, MMPulse *pulse);
bool MMPulseRequest(const char *bytes, size_t size, const char *host, char id[67]);

typedef struct {
    char verb[10], domain[12], filter[65], mode[12], ids[64][33];
    uint64_t cursor, limit;
    unsigned count, keys;
} MMRequest;

bool MMParseRequest(const char *bytes, size_t size, const char *host, char id[67], MMRequest *request);
