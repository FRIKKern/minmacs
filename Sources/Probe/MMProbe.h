#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>

// Same-host pipe only. No paths or variable-length pointers cross this boundary.
enum { MMMaxRows = 640, MMReplyCap = 256 * 1024, MMUnknownSize = UINT64_MAX };
typedef struct {
    uint64_t bytes, dev, ino, expires, observed, measuredWall;
    char id[33], owner[24], kind[12], reason[48], fingerprint[65], rid[65], grade[2];
} MMRow;

typedef struct {
    uint32_t version, count, partial, quota;
    MMRow rows[MMMaxRows];
} MMReply;
_Static_assert(sizeof(MMReply) <= MMReplyCap, "bounded probe reply");

static inline size_t MMReplyBytes(unsigned count) {
    return offsetof(MMReply, rows) + count * sizeof(MMRow);
}

enum { MMGitCount = 2 };
extern const char *const MMGitPaths[MMGitCount];
void MMHash(const void *data, size_t size, char hex[65]);
bool MMActivity(const char *home, const MMRow *const rows[], unsigned count, bool occupied[]);
bool MMToken(const char *s, size_t max);
bool MMExecutable(char *path, const char *name);
