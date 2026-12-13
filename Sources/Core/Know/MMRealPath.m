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

/// real is still a resolved path that names dev and ino: lstat(2) of each of its folders, and of itself, finds no link.
/// A stat of real alone follows links, so a folder moved away and a link to its new place left at its old name would
/// still give the same device and inode while realpath gives the new name.
static BOOL Resolved(NSString *real, dev_t dev, ino_t ino) {
    const char *p = real.fileSystemRepresentation;
    size_t n = p ? strlen(p) : 0;
    char buf[PATH_MAX];
    if (n == 0 || n >= sizeof buf || p[0] != '/') return NO;
    memcpy(buf, p, n + 1);
    struct stat st;
    for (size_t i = 1; i <= n; i++) {
        if (buf[i] != '/' && buf[i] != 0) continue;
        char c = buf[i];
        buf[i] = 0;
        BOOL plain = lstat(buf, &st) == 0 && !S_ISLNK(st.st_mode);
        buf[i] = c;
        if (!plain) return NO;
    }
    return st.st_dev == dev && st.st_ino == ino;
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
    // The path names the same file it named, and the answer still does with no link on the way: neither moved,
    // relinked or mounted over, and no link left in a moved folder's place. Also when path is its own answer.
    if (e && e->dev == st.st_dev && e->ino == st.st_ino && now - e->at < maxAge && Resolved(e->real, st.st_dev, st.st_ino))
        return e->real;
    NSString *real = MMRealPathFresh(path);
    if (!real) return nil;
    // Kept only when path and answer name one file after the read, so a change in between is not kept.
    if (!Resolved(real, st.st_dev, st.st_ino)) return real;
    e = [MMRealPathEntry new];
    e->real = real; e->dev = st.st_dev; e->ino = st.st_ino; e->at = now;
    os_unfair_lock_lock(&lock);
    if (!kept || kept.count > 20000) kept = [NSMutableDictionary new];
    kept[path] = e;
    os_unfair_lock_unlock(&lock);
    return real;
}
