// See MMRealPath.h. Issue #121.
#import "Core/Know/MMRealPath.h"
#include <os/lock.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <time.h>

static _Atomic uint64_t gCalls;

uint64_t MMRealPathCalls(void) { return atomic_load(&gCalls); }

NSString *MMRealPathFresh(NSString *path) {
    if (!path.length) return nil;
    char buf[PATH_MAX];
    atomic_fetch_add(&gCalls, 1);
    return realpath(path.fileSystemRepresentation, buf) ? @(buf) : nil;
}

/// One kept answer: the resolved form, the device and inode it names, and when it was read.
@interface MMRealPathEntry : NSObject {
@public
    NSString *real;
    dev_t dev;
    ino_t ino;
    uint64_t at;
}
@end
@implementation MMRealPathEntry
@end

static BOOL Names(const char *p, dev_t dev, ino_t ino) {
    struct stat st;
    return stat(p, &st) == 0 && st.st_dev == dev && st.st_ino == ino;
}

NSString *MMRealPathKnown(NSString *path) {
    if (!path.length) return nil;
    static NSMutableDictionary<NSString *, MMRealPathEntry *> *kept;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    const uint64_t maxAge = 600 * NSEC_PER_SEC;
    struct stat st;
    // Gone, or a folder on the way that cannot be searched: realpath would fail too.
    if (stat(path.fileSystemRepresentation, &st) != 0) return nil;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    MMRealPathEntry *e;
    os_unfair_lock_lock(&lock);
    e = kept[path];
    os_unfair_lock_unlock(&lock);
    // The path names the same file it named, and the answer still does: neither moved, relinked or mounted over.
    if (e && e->dev == st.st_dev && e->ino == st.st_ino && now - e->at < maxAge &&
        ([e->real isEqualToString:path] || Names(e->real.fileSystemRepresentation, st.st_dev, st.st_ino)))
        return e->real;
    NSString *real = MMRealPathFresh(path);
    if (!real) return nil;
    // Kept only when path and answer name one file after the read, so a change in between is not kept.
    struct stat rs;
    if (stat(real.fileSystemRepresentation, &rs) != 0 || rs.st_dev != st.st_dev || rs.st_ino != st.st_ino) return real;
    e = [MMRealPathEntry new];
    e->real = real; e->dev = st.st_dev; e->ino = st.st_ino; e->at = now;
    os_unfair_lock_lock(&lock);
    if (!kept || kept.count > 20000) kept = [NSMutableDictionary new];
    kept[path] = e;
    os_unfair_lock_unlock(&lock);
    return real;
}
