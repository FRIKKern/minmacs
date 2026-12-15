#include "MMRing.h"
#include "MMState.h"
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Each logical slot has two copies. The other header remains a complete snapshot
// while new points are written, even when the minute ring wraps.
enum { Minutes = 2880, Hours = 840, Days = 365, Owners = Minutes + Hours + Days,
       Slots = Owners + 90 * MMOwnerClasses, Page = 4096, Magic = 0x4d4d5231 };
typedef struct {
    uint32_t crc, magic;
    uint64_t generation, last, lastGap;
    unsigned char active[sizeof(((MMRing *)0)->active)];
} Header;
typedef struct {
    uint32_t crc, index;
    uint64_t generation;
    MMPoint point;
} Block;
_Static_assert(sizeof(Block) <= 256 && Slots * 2 * sizeof(Block) + Page * 2 <= MMRingBytes, "ring bounds");
_Static_assert(sizeof(Header) <= Page && sizeof(((Header *)0)->active) * 8 >= Slots, "header bounds");

static uint32_t checksum(const void *data, size_t n) {
    const unsigned char *bytes = data;
    uint32_t crc = UINT32_MAX;
    for (size_t i = 4; i < n; i++) {
        crc ^= bytes[i];
        for (int j = 0; j < 8; j++) crc = (crc >> 1) ^ (0xedb88320U & -(crc & 1));
    }
    return ~crc;
}

static bool commit(const MMRing *r) {
    Header h = {.magic = Magic, .generation = r->generation, .last = r->last, .lastGap = r->lastGap};
    memcpy(h.active, r->active, sizeof h.active);
    h.crc = checksum(&h, sizeof h);
    return pwrite(r->fd, &h, sizeof h, (h.generation & 1) * Page) == sizeof h;
}

static bool initialize(MMRing *r) {
    fstore_t request = {.fst_flags = F_ALLOCATEALL, .fst_posmode = F_PEOFPOSMODE, .fst_length = MMRingBytes};
    return !fcntl(r->fd, F_PREALLOCATE, &request) && !ftruncate(r->fd, MMRingBytes) && commit(r);
}

bool MMRingOpen(MMRing *r, int dir) {
    *r = (MMRing){.fd = MMOpenFile(dir, "telemetry.ring", O_RDWR | O_CREAT)};
    if (r->fd < 0) return false;
    struct stat st;
    if (fstat(r->fd, &st)) goto fail;
    if (st.st_size == 0 && initialize(r)) return true;
    if (st.st_size != MMRingBytes) goto fail;
    bool found = false;
    for (unsigned i = 0; i < 2; i++) {
        Header h;
        if (pread(r->fd, &h, sizeof h, Page * i) != sizeof h || h.magic != Magic ||
            h.crc != checksum(&h, sizeof h) || (h.generation & 1) != i || h.generation < r->generation) continue;
        found = true;
        r->generation = h.generation;
        r->last = h.last;
        r->lastGap = h.lastGap;
        memcpy(r->active, h.active, sizeof r->active);
    }
    if (found) return true;
fail:
    close(r->fd);
    r->fd = -1;
    return false;
}

static off_t offset(const MMRing *r, unsigned i) {
    unsigned copy = (r->active[i / 8] >> (i % 8)) & 1;
    return 2 * Page + (2 * i + copy) * sizeof(Block);
}

static bool put(MMRing *r, unsigned i, MMPoint p) {
    Block b = {.index = i, .generation = r->generation, .point = p};
    b.crc = checksum(&b, sizeof b);
    r->active[i / 8] ^= 1 << (i % 8);
    return pwrite(r->fd, &b, sizeof b, offset(r, i)) == sizeof b;
}

static bool get(const MMRing *r, unsigned i, uint64_t time, unsigned period, MMPoint *p) {
    Block b;
    if (pread(r->fd, &b, sizeof b, offset(r, i)) != sizeof b || !b.generation ||
        b.generation > r->generation || b.index != i || b.crc != checksum(&b, sizeof b) ||
        b.point.time / period != time / period) return false;
    *p = b.point;
    return true;
}

bool MMRingRead(const MMRing *r, unsigned period, uint64_t t, MMPoint *p) {
    switch (period) {
        case 60: return get(r, t / 60 % Minutes, t, period, p);
        case 3600: return get(r, Minutes + t / 3600 % Hours, t, period, p);
        case 86400: return get(r, Minutes + Hours + t / 86400 % Days, t, period, p);
        default: return false;
    }
}

static unsigned ownerIndex(unsigned owner, uint64_t t) {
    return Owners + owner * 90 + t / 86400 % 90;
}

bool MMRingOwner(const MMRing *r, unsigned owner, uint64_t t, uint64_t *bytes) {
    MMPoint p;
    if (owner >= MMOwnerClasses || !get(r, ownerIndex(owner, t), t, 86400, &p)) return false;
    *bytes = p.usedBytes;
    return true;
}

bool MMRingAppend(MMRing *r, MMPoint p, const uint64_t owners[MMOwnerClasses]) {
    uint64_t t = p.time;
    if (!t || p.freeBytes > INT64_MAX || r->generation == UINT64_MAX) return false;
    if (r->last && t / 60 <= r->last / 60) return true;
    p.gap |= r->last && (t / 60 > r->last / 60 + 1 || t - r->last > 90);
    MMRing next = *r;
    next.generation++;
    next.last = t;
    if (p.gap) next.lastGap = t;
    if (!put(&next, t / 60 % Minutes, p)) return false;
    if (!r->last || t / 3600 != r->last / 3600) {
        MMPoint hourly = p;
        hourly.gap |= r->lastGap && r->lastGap / 3600 == r->last / 3600;
        if (!put(&next, Minutes + t / 3600 % Hours, hourly)) return false;
    }
    if (!r->last || t / 86400 != r->last / 86400) {
        MMPoint daily = p;
        daily.gap |= r->lastGap && r->lastGap / 86400 == r->last / 86400;
        if (!put(&next, Minutes + Hours + t / 86400 % Days, daily)) return false;
        for (unsigned i = 0; owners && i < MMOwnerClasses; i++) {
            MMPoint own = {.time = t, .usedBytes = owners[i], .gap = daily.gap};
            if (!put(&next, ownerIndex(i, t), own)) return false;
        }
    }
    if (!commit(&next)) return false;
    *r = next;
    return true;
}

bool MMRingDrift(const MMRing *r, unsigned days, MMDrift *out) {
    if (days != 1 && days != 7) return false;
    unsigned step = days == 1 ? 60 : 3600;
    uint64_t span = days * 86400;
    MMPoint start, end;
    if (r->last <= span || !MMRingRead(r, step, r->last, &end) || end.time <= span ||
        !MMRingRead(r, step, end.time - span, &start)) return false;
    int64_t loss = (int64_t)start.freeBytes - (int64_t)end.freeBytes;
    // The header tracks the most recent discontinuity, including short
    // sleeps inside a single hour. A query needs only its two endpoint reads.
    *out = (MMDrift){.lossBytes = loss, .gbPerDay = loss * 86400.0 / (end.time - start.time) / 1e9,
                     .gap = r->lastGap > start.time, .span = end.time - start.time};
    return true;
}
