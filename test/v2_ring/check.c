#include "Core/V2/MMRing.h"
#include <assert.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <string.h>
#include <unistd.h>

static bool interrupt;
static int fixtureTruncate(int fd, off_t size) {
    int result = ftruncate(fd, size);
    if (!result && interrupt && size == MMRingBytes) _exit(76);
    return result;
}

#define ftruncate fixtureTruncate
#include "Core/V2/MMRing.c"
#undef ftruncate

static void creation(int dir) {
    MMRing ring;
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        interrupt = true;
        MMRingOpen(&ring, dir);
        _exit(1);
    }
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 76);
    struct stat st;
    assert(fstatat(dir, ringName, &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT);
    assert(MMRingOpen(&ring, dir) && !ring.generation);
    assert(!fstat(ring.fd, &st) && st.st_size == MMRingBytes);
    Header h;
    for (int i = 0; i < 2; i++) {
        assert(pread(ring.fd, &h, sizeof h, i * Page) == sizeof h);
        assert(h.magic == Magic && h.crc == checksum(&h, sizeof h) && !h.generation);
    }
    assert(pwrite(ring.fd, "bad", 3, 0) == 3);
    close(ring.fd);
    assert(MMRingOpen(&ring, dir) && !ring.generation); // initial B alone
    assert(!ftruncate(ring.fd, 0));
    close(ring.fd);
    assert(MMRingOpen(&ring, dir));
    assert(pwrite(ring.fd, "bad", 3, Page) == 3);
    close(ring.fd);
    assert(MMRingOpen(&ring, dir) && !ring.generation); // initial A alone
    assert(!ftruncate(ring.fd, 0) && !ftruncate(ring.fd, MMRingBytes));
    close(ring.fd);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    int dir = open(argv[1], O_RDONLY | O_DIRECTORY);
    creation(dir);
    MMRing r;
    assert(MMRingOpen(&r, dir));
    struct stat st;
    assert(!fstat(r.fd, &st) && st.st_size == 4194304 && st.st_blocks * 512 >= st.st_size);
    const uint64_t base = 86400;
    uint64_t owners[32];
    for (int i = 0; i < 32; i++) owners[i] = i * 123;
    MMPoint p = {.time = base, .freeBytes = 50000000000};
    for (int i = 0; i <= 7 * 1440; i++) {
        p.time = base + i * 60;
        p.freeBytes = 50000000000LL - i * 1000000LL;
        assert(MMRingAppend(&r, p, owners));
        assert(MMRingAppend(&r, p, owners) && r.generation == (unsigned)i + 1);
    }
    MMDrift d;
    assert(MMRingDrift(&r, 1, &d) && !d.gap && d.lossBytes == 1440000000 && d.gbPerDay == 1.44);
    assert(MMRingDrift(&r, 7, &d) && !d.gap && d.lossBytes == 10080000000 && d.gbPerDay == 1.44);
    MMPoint readback;
    assert(!MMRingRead(&r, 60, p.time - 2880 * 60, &readback));
    assert(MMRingRead(&r, 60, p.time - 2879 * 60, &readback));
    for (int i = 0; i < 32; i++) {
        uint64_t value;
        assert(MMRingOwner(&r, i, base, &value) && value == owners[i]);
    }
    p.time += 3600;
    p.freeBytes += 2000000000;
    assert(MMRingAppend(&r, p, owners));
    assert(MMRingRead(&r, 60, p.time, &readback) && readback.gap);
    assert(MMRingDrift(&r, 1, &d) && d.gap && d.lossBytes < 0);
    for (int i = 9; i <= 366; i++) {
        p.time = i * base;
        assert(MMRingAppend(&r, p, owners));
    }
    assert(!MMRingRead(&r, 86400, base, &readback));
    assert(MMRingRead(&r, 86400, 2 * base, &readback));
    assert(!MMRingRead(&r, 3600, p.time - 35 * base, &readback));
    assert(!MMRingOwner(&r, 31, p.time - 90 * base, &owners[0]));
    assert(MMRingOwner(&r, 31, p.time - 89 * base, &owners[0]));
    assert(!fstat(r.fd, &st) && st.st_size == MMRingBytes);
    uint64_t previous = r.generation;
    uint64_t last = p.time;
    p.time += 3 * base;
    assert(MMRingAppend(&r, p, owners) && r.lastGap == p.time);
    p.time = last + 60;
    assert(MMRingAppend(&r, p, owners) && r.generation == previous + 2);
    assert(MMRingRead(&r, 60, p.time, &readback) && readback.gap);
    p.time += 10;
    assert(MMRingAppend(&r, p, owners) && r.generation == previous + 2);
    p.time += 50;
    assert(MMRingAppend(&r, p, owners) && r.generation == previous + 3);
    assert(MMRingRead(&r, 60, p.time, &readback) && !readback.gap);

    // Leave the newest header intact but tear the last owner point in its batch.
    previous = r.generation;
    p.time = last + base;
    assert(MMRingAppend(&r, p, owners));
    unsigned slot = 2880 + 840 + 365 + 31 * 90 + p.time / base % 90;
    unsigned copy = (r.active[slot / 8] >> (slot % 8)) & 1;
    off_t offset = 8192 + (2 * slot + copy) * 56 + 32;
    unsigned char byte;
    assert(pread(r.fd, &byte, 1, offset) == 1);
    byte ^= 1;
    assert(pwrite(r.fd, &byte, 1, offset) == 1);
    close(r.fd);
    assert(MMRingOpen(&r, dir) && r.generation == previous && r.last == last + 120);
    assert(!MMRingRead(&r, 60, p.time, &readback));
    assert(MMRingAppend(&r, p, owners));
    uint64_t generation = r.generation;
    unsigned char bad = 0xff;
    assert(pwrite(r.fd, &bad, 1, 4096 * (generation & 1) + 4) == 1);
    close(r.fd);
    assert(MMRingOpen(&r, dir) && r.generation == generation - 1);
    assert(MMRingRead(&r, 60, last + 120, &readback));
    // Flip one bit of the stored free-space value without changing the index,
    // timestamp or generation. Only the point CRC distinguishes this from a valid sample.
    uint64_t bytes = readback.freeBytes;
    unsigned char page[4096];
    bool flipped = false;
    for (int pos = 8192; pos < MMRingBytes; pos += sizeof page) {
        assert(pread(r.fd, page, sizeof page, pos) == sizeof page);
        for (unsigned i = 0; i < sizeof page; i += sizeof bytes) {
            if (memcmp(page + i, &bytes, sizeof bytes)) continue;
            page[i] ^= 1;
            assert(pwrite(r.fd, page + i, 1, pos + i) == 1);
            flipped = true;
        }
        if (!MMRingRead(&r, 60, last + 120, &readback)) break;
    }
    assert(flipped);
    assert(!MMRingRead(&r, 60, last + 120, &readback));
    assert(pwrite(r.fd, &bad, 1, 4096 * (r.generation & 1) + 4) == 1);
    close(r.fd);
    assert(!MMRingOpen(&r, dir));
    close(dir);
    return 0;
}
