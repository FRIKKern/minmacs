#include "MMRing.h"
#include "MMState.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Each logical slot has two copies. The other header remains a complete snapshot
// while new points are written, even when the minute ring wraps.
enum { Minutes = 2880, Hours = 840, Days = 365, Owners = Minutes + Hours + Days,
       Slots = Owners + 90 * MMOwnerClasses, Page = 4096, Magic = 0x4d4d5232 };
typedef struct { uint32_t index, crc; } Entry;
typedef struct {
    uint32_t crc, magic;
    uint64_t generation, last, lastGap;
    uint8_t active[sizeof(((MMRing *)0)->active)], count;
    Entry written[3 + MMOwnerClasses];
} Header;
typedef struct {
    uint32_t crc, index;
    uint64_t generation;
    MMPoint point;
} Block;
_Static_assert(sizeof(MMPoint) == 40 && sizeof(Block) == 56, "point layout");
_Static_assert(sizeof(Header) == 1184 && sizeof(Entry) == 8, "header layout");
_Static_assert(Slots * 2 * sizeof(Block) + Page * 2 <= MMRingBytes, "ring bounds");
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

static bool commit(const MMRing *r, Header h) {
    // The previous header must stay usable until every new copy is durable.
    if (fsync(r->fd)) return false;
    h.magic = Magic;
    h.generation = r->generation;
    h.last = r->last;
    h.lastGap = r->lastGap;
    memcpy(h.active, r->active, sizeof h.active);
    h.crc = checksum(&h, sizeof h);
    return pwrite(r->fd, &h, sizeof h, (h.generation & 1) * Page) == sizeof h && !fsync(r->fd);
}

static const char ringName[] = "telemetry.ring";

// Only a zero-length file or an entirely blank allocation can be left by
// the old in-place initializer. Preserve every other damaged ring for recovery.
static bool blank(int fd, off_t size) {
    if (!size) return true;
    if (size != MMRingBytes) return false;
    unsigned char bytes[Page];
    static const unsigned char zeros[Page];
    for (off_t pos = 0; pos < size; pos += Page)
        if (pread(fd, bytes, Page, pos) != Page || memcmp(bytes, zeros, Page)) return false;
    return true;
}

static bool initialize(int dir, const struct stat *empty) {
    char temp[64];
    snprintf(temp, sizeof temp, ".mm-ring-%08x%08x.tmp", arc4random(), arc4random());
    int fd = MMOpenFile(dir, temp, O_WRONLY | O_CREAT | O_EXCL);
    if (fd < 0) return false;
    // Extending a new file with ftruncate zero-fills the allocated range.
    fstore_t request = {.fst_flags = F_ALLOCATEALL, .fst_posmode = F_PEOFPOSMODE, .fst_length = MMRingBytes};
    Header h = {.magic = Magic};
    h.crc = checksum(&h, sizeof h);
    struct stat created, current;
    if (fstat(fd, &created)) { close(fd); return false; }
    bool ok = !fcntl(fd, F_PREALLOCATE, &request) && !ftruncate(fd, MMRingBytes) &&
              pwrite(fd, &h, sizeof h, 0) == sizeof h && pwrite(fd, &h, sizeof h, Page) == sizeof h && !fsync(fd);
    if (close(fd)) ok = false;
    if (fstatat(dir, temp, &current, AT_SYMLINK_NOFOLLOW) || current.st_ino != created.st_ino ||
        current.st_dev != created.st_dev) return false;
    if (ok && empty)
        ok = !fstatat(dir, ringName, &current, AT_SYMLINK_NOFOLLOW) && current.st_dev == empty->st_dev &&
             current.st_ino == empty->st_ino && current.st_size == empty->st_size &&
             current.st_ctimespec.tv_sec == empty->st_ctimespec.tv_sec &&
             current.st_ctimespec.tv_nsec == empty->st_ctimespec.tv_nsec;
    if (!ok || renameatx_np(dir, temp, dir, ringName, empty ? 0 : RENAME_EXCL)) {
        unlinkat(dir, temp, 0);
        return false;
    }
    return !fsync(dir);
}

static off_t offset(const uint8_t *active, unsigned i) {
    unsigned copy = (active[i / 8] >> (i % 8)) & 1;
    return 2 * Page + (2 * i + copy) * sizeof(Block);
}

// Check the entire transaction, including hourly, daily and owner points.
// Checking only the minute would accept a torn write in any other series.
static bool complete(int fd, const Header *h) {
    if (!h->generation) return !h->count && !h->last;
    if (!h->count || h->count > 3 + MMOwnerClasses || !h->last) return false;
    for (unsigned j = 0; j < h->count; j++) {
        Entry e = h->written[j];
        Block b;
        if (e.index >= Slots ||
            pread(fd, &b, sizeof b, offset(h->active, e.index)) != sizeof b ||
            b.generation != h->generation || b.index != e.index ||
            b.crc != e.crc || b.crc != checksum(&b, sizeof b)) return false;
        if (e.index < Owners) {
            if (b.point.time != h->last) return false;
        } else if (!b.point.time || b.point.time > h->last || b.point.time / 86400 != h->last / 86400 ||
                   (e.index-Owners) % 90 != b.point.time / 86400 % 90) return false;
    }
    return true;
}

bool MMRingOpen(MMRing *r, int dir) {
    *r = (MMRing){.fd = -1};
    struct stat st;
    if (fstatat(dir, ringName, &st, AT_SYMLINK_NOFOLLOW) && (errno != ENOENT || !initialize(dir, NULL)))
        return false;
    r->fd = MMOpenFile(dir, ringName, O_RDWR);
    if (r->fd < 0) return false;
    if (fstat(r->fd, &st)) goto fail;
    if (st.st_size && st.st_size != MMRingBytes) goto fail;
    bool found = false;
    for (unsigned i = 0; i < 2; i++) {
        Header h;
        if (pread(r->fd, &h, sizeof h, Page * i) != sizeof h || h.magic != Magic ||
            h.crc != checksum(&h, sizeof h) || (h.generation && (h.generation & 1) != i) ||
            h.generation < r->generation ||
            !complete(r->fd, &h)) continue;
        found = true;
        r->generation = h.generation;
        r->last = h.last;
        r->lastGap = h.lastGap;
        memcpy(r->active, h.active, sizeof r->active);
    }
    if (found) return true;
    if (blank(r->fd, st.st_size) && initialize(dir, &st)) {
        close(r->fd);
        r->fd = MMOpenFile(dir, ringName, O_RDWR);
        return r->fd >= 0;
    }
fail:
    close(r->fd);
    r->fd = -1;
    return false;
}

static bool put(MMRing *r, Header *h, unsigned i, MMPoint p) {
    if (h->count >= 3 + MMOwnerClasses) return false;
    Block b = {.index = i, .generation = r->generation, .point = p};
    b.crc = checksum(&b, sizeof b);
    h->written[h->count++] = (Entry){i, b.crc};
    r->active[i / 8] ^= 1 << (i % 8);
    return pwrite(r->fd, &b, sizeof b, offset(r->active, i)) == sizeof b;
}

static bool get(const MMRing *r, unsigned i, uint64_t time, unsigned period, MMPoint *p) {
    Block b;
    if (pread(r->fd, &b, sizeof b, offset(r->active, i)) != sizeof b || !b.generation ||
        b.generation > r->generation || b.index != i || b.crc != checksum(&b, sizeof b) ||
        b.point.time / period != time / period) return false;
    *p = b.point;
    return true;
}

// These immutable blocks are published by the offline mover before the
// completion marker. Their CRC, slot and timestamp also fence partial writes.
enum { Imported = 2*1024*1024, Volume = Hours, Mapped = Volume+Days };
_Static_assert(Imported > Slots*2*sizeof(Block)+2*Page &&
               Imported+(Mapped+90*MMOwnerClasses)*sizeof(Block)<=MMRingBytes,"import bounds");

static bool importBlock(MMRing *r,unsigned index,MMPoint p) {
    Block b={.index=index,.generation=1,.point=p};
    b.crc=checksum(&b,sizeof b);
    return p.time && pwrite(r->fd,&b,sizeof b,Imported+index*sizeof b)==sizeof b;
}

static bool imported(const MMRing *r,unsigned index,uint64_t time,unsigned period,MMPoint *p) {
    Block b;
    if (pread(r->fd,&b,sizeof b,Imported+index*sizeof b)!=sizeof b || b.generation!=1 ||
        b.index!=index || b.point.time/period!=time/period || b.crc!=checksum(&b,sizeof b)) return false;
    *p=b.point;
    return true;
}

bool MMRingImportHour(MMRing *r,MMPoint p) {
    return importBlock(r,p.time/3600%Hours,p);
}

static unsigned daySlot(unsigned slot,uint64_t time) {
    return slot ? Mapped+(slot-1)*90+time/86400%90 : Volume+time/86400%Days;
}

bool MMRingImportDay(MMRing *r,unsigned slot,uint64_t time,uint64_t bytes) {
    return slot<=MMOwnerClasses && importBlock(r,daySlot(slot,time),(MMPoint){.time=time,.usedBytes=bytes});
}

bool MMRingVolume(const MMRing *r,uint64_t t,uint64_t *bytes) {
    MMPoint p;
    if (!imported(r,daySlot(0,t),t,86400,&p)) return false;
    *bytes=p.usedBytes;
    return true;
}

bool MMRingImportedOwner(const MMRing *r,unsigned slot,uint64_t t,uint64_t *bytes) {
    MMPoint p;
    if (!slot || slot>MMOwnerClasses || !imported(r,daySlot(slot,t),t,86400,&p)) return false;
    *bytes=p.usedBytes;
    return true;
}

bool MMRingRead(const MMRing *r, unsigned period, uint64_t t, MMPoint *p) {
    switch (period) {
        case 60: return get(r, t / 60 % Minutes, t, period, p);
        case 3600: return get(r, Minutes + t / 3600 % Hours, t, period, p) ||
                          imported(r,t/3600%Hours,t,period,p);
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

bool MMRingOwnerAt(const MMRing *r, unsigned owner, uint64_t t, uint64_t *bytes) {
    MMPoint p;
    if (owner >= MMOwnerClasses || !get(r,ownerIndex(owner,t),t,86400,&p) || p.time != t) return false;
    *bytes = p.usedBytes;
    return true;
}

bool MMRingSlept(MMMinute previous, MMMinute current) {
    // CLOCK_MONOTONIC includes sleep, CLOCK_UPTIME_RAW excludes it. Allow
    // for clock slew and the interval between reading the two clocks.
    double elapsed = current.monotonic - previous.monotonic;
    double awake = current.awake - previous.awake;
    return previous.wall && (elapsed < 0 || awake < 0 || elapsed > 90 || elapsed - awake > 0.5);
}

bool MMRingAppend(MMRing *r, MMPoint p, const uint64_t owners[MMOwnerClasses]) {
    return MMRingAppendMeasured(r,p,owners,NULL);
}

bool MMRingAppendMeasured(MMRing *r, MMPoint p, const uint64_t owners[MMOwnerClasses],
                          const uint64_t measured[MMOwnerClasses]) {
    uint64_t t = p.time;
    if (!t || p.freeBytes > INT64_MAX || r->generation == UINT64_MAX) return false;
    if (r->last && t / 60 == r->last / 60) return true;
    p.gap |= r->last && (t < r->last || t / 60 > r->last / 60 + 1 || t - r->last > 90);
    MMRing next = *r;
    Header header = {0};
    next.generation++;
    next.last = t;
    if (p.gap) next.lastGap = t;
    if (!put(&next, &header, t / 60 % Minutes, p)) return false;
    if (!r->last || t < r->last || t / 3600 != r->last / 3600) {
        MMPoint hourly = p;
        hourly.gap |= r->lastGap && r->lastGap / 3600 == r->last / 3600;
        if (!put(&next, &header, Minutes + t / 3600 % Hours, hourly)) return false;
    }
    if (!r->last || t < r->last || t / 86400 != r->last / 86400) {
        MMPoint daily = p;
        daily.gap |= r->lastGap && r->lastGap / 86400 == r->last / 86400;
        if (!put(&next, &header, Minutes + Hours + t / 86400 % Days, daily)) return false;
    }
    // The first inventory may arrive after today's first pulse. Keep the first
    // complete reading for each owner independently, leaving unknowns absent.
    for (unsigned i = 0; owners && i < MMOwnerClasses; i++) {
        uint64_t previous;
        uint64_t at = measured ? measured[i] : t;
        if (!at || at > t || at / 86400 != t / 86400 || owners[i] == UINT64_MAX ||
            MMRingOwner(r,i,t,&previous)) continue;
        MMPoint own = {.time = at, .usedBytes = owners[i], .gap = p.gap};
        if (!put(&next, &header, ownerIndex(i, t), own)) return false;
    }
    if (!commit(&next, header)) return false;
    *r = next;
    return true;
}

bool MMRingDrift(const MMRing *r, unsigned days, MMDrift *out) {
    if (days != 1 && days != 7) return false;
    unsigned step = days == 1 ? 60 : 3600;
    uint64_t span = days * 86400;
    MMPoint start, end;
    if (r->last <= span || !MMRingRead(r, step, r->last, &end) || end.time <= span ||
        !MMRingRead(r, step, end.time - span, &start) ||
        ((start.missing | end.missing) & MMMissingDisk)) return false;
    int64_t loss = (int64_t)start.freeBytes - (int64_t)end.freeBytes;
    // The header tracks the most recent discontinuity, including short
    // sleeps inside a single hour. A query needs only its two endpoint reads.
    *out = (MMDrift){.lossBytes = loss, .gbPerDay = loss * 86400.0 / (end.time - start.time) / 1e9,
                     .gap = r->lastGap > start.time, .span = end.time - start.time};
    return true;
}
