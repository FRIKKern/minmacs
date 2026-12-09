// MMTreeDisk, part of P16. See MMTreeDisk.h. Ported from WalkDisk in WorkForest's Trees.m, with an autorelease pool
// per walk and Core's queue in place of the global queues WorkForest 0.1 used.
#import "Core/Know/MMTreeDisk.h"
#import <stdatomic.h>
#import "Core/Know/MMSizer.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#include <errno.h>
#include <fts.h>
#include <sys/stat.h>
#include <unistd.h>

NSNotificationName const MMTreeDiskDidChangeNotification = @"MMTreeDiskDidChangeNotification";

static const NSTimeInterval kFresh = 15 * 60;

@interface MMTreeDiskFacts ()
@property (readwrite) uint64_t allocated, freed, cacheBytes;
@property (readwrite) NSInteger files;
@property (readwrite) NSDate *touched, *created, *at;
@end

@implementation MMTreeDiskFacts
static id Num(NSDate *d) { return d ? @(d.timeIntervalSince1970) : @0; }
static BOOL Number(id n) {
    return [n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n) != CFBooleanGetTypeID() && isfinite([n doubleValue]);
}
static NSDate *Date(id n) { return Number(n) && [n doubleValue] > 0 ? [NSDate dateWithTimeIntervalSince1970:[n doubleValue]] : nil; }
- (NSDictionary *)json {
    return @{@"allocated": @(self.allocated), @"freed": @(self.freed), @"cache": @(self.cacheBytes), @"files": @(self.files),
             @"touched": Num(self.touched), @"created": Num(self.created), @"at": Num(self.at)};
}
+ (instancetype)fromJSON:(NSDictionary *)j {
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[@"allocated", @"freed", @"cache", @"files"]) {
        NSNumber *n = j[key];
        if (!Number(n) || [n compare:@0] == NSOrderedAscending || ![n isEqualToNumber:@(n.unsignedLongLongValue)]) return nil;
    }
    if ([j[@"files"] compare:@(NSIntegerMax)] == NSOrderedDescending) return nil;
    NSDate *at = Date(j[@"at"]);
    if (!at) return nil;
    MMTreeDiskFacts *f = [MMTreeDiskFacts new];
    f.allocated = [j[@"allocated"] unsignedLongLongValue]; f.freed = [j[@"freed"] unsignedLongLongValue];
    f.cacheBytes = [j[@"cache"] unsignedLongLongValue]; f.files = [j[@"files"] integerValue];
    f.touched = Date(j[@"touched"]); f.created = Date(j[@"created"]); f.at = at;
    return f;
}
@end

/// One walk: allocated size, the part in cache folders, the file count and the newest change outside .git and caches.
/// Nested worktrees and repos are skipped, so a main checkout does not count the worktrees inside it.
static MMTreeDiskFacts *Walk(NSString *root, NSSet<NSString *> *caches) {
    char *paths[] = {(char *)root.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return nil;
    uint64_t disk = 0, cache = 0; NSInteger files = 0; double newest = 0;
    double limit = NSDate.date.timeIntervalSince1970 + 60;
    short cacheLevel = -1;
    BOOL sawRoot = NO, finished = NO;
    for (;;) {
        errno = 0;
        FTSENT *e = fts_read(fts);
        if (!e) { finished = errno == 0; break; }
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_NS || e->fts_info == FTS_ERR) break;
        if (e->fts_level == 0 && e->fts_info != FTS_D && e->fts_info != FTS_DP) break;
        if (e->fts_level > 0 && (!strcmp(e->fts_name, ".git") || !strncmp(e->fts_name, ".minmacs-staged-", 16))) {
            if (e->fts_info == FTS_D) fts_set(fts, e, FTS_SKIP);
            continue;
        }
        if (e->fts_info == FTS_D) {
            if (e->fts_level == 0) sawRoot = YES;
            else if (cacheLevel < 0) {
                char git[PATH_MAX]; struct stat st;
                int len = snprintf(git, sizeof git, "%s/.git", e->fts_path);
                if (len > 0 && (size_t)len < sizeof git && lstat(git, &st) == 0) { fts_set(fts, e, FTS_SKIP); continue; }
                NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_name length:e->fts_namelen];
                if (name && [caches containsObject:name]) cacheLevel = e->fts_level;
            }
            if (cacheLevel < 0 && e->fts_statp) {
                double m = e->fts_statp->st_mtimespec.tv_sec;
                if (m > newest && m <= limit) newest = m;
            }
            continue;
        }
        if (e->fts_info == FTS_DP) { if (e->fts_level == cacheLevel) cacheLevel = -1; continue; }
        if (!e->fts_statp) continue;
        uint64_t b = (uint64_t)e->fts_statp->st_blocks * 512;
        disk += b; files++;
        if (cacheLevel >= 0) cache += b;
        else if (e->fts_info == FTS_F || e->fts_info == FTS_SL) {
            double m = e->fts_statp->st_mtimespec.tv_sec;
            if (m > newest && m <= limit) newest = m;
        }
    }
    fts_close(fts);
    if (!sawRoot || !finished) return nil;
    MMSize size = [MMSizer quick:root];
    if (size.errors) return nil;
    MMTreeDiskFacts *f = [MMTreeDiskFacts new];
    f.allocated = disk; f.cacheBytes = cache; f.files = files;
    f.touched = newest > 0 ? [NSDate dateWithTimeIntervalSince1970:newest] : nil;
    f.created = [NSFileManager.defaultManager attributesOfItemAtPath:[root stringByAppendingPathComponent:@".git"] error:nil].fileCreationDate;
    f.freed = size.freedIfDeleted;
    f.at = NSDate.date;
    return f;
}

@implementation MMTreeDisk {
    MMFactCache *_cache;
    dispatch_queue_t _queue;
    NSMutableSet<NSString *> *_pending;
    NSArray<NSString *> *_caches;
    _Atomic uint64_t _generation;
}

static char kDiskQueue;
static dispatch_queue_t DiskQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = MMQueue(@"core", @"disk", QOS_CLASS_UTILITY);
        dispatch_queue_set_specific(q, &kDiskQueue, &kDiskQueue, NULL);
    });
    return q;
}

+ (instancetype)shared {
    static MMTreeDisk *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMTreeDisk new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _cache = [[MMFactCache alloc] initWithName:@"treedisk" maxAge:kFresh persist:YES];
        _queue = DiskQueue();
        _pending = [NSMutableSet new];
        _caches = @[@"node_modules", @".next", @".nuxt", @".svelte-kit", @".turbo", @".parcel-cache", @".vite", @".cache", @"dist",
                    @"build", @"out", @"coverage", @".output", @"target", @"_build", @"deps", @".venv", @"venv", @"__pycache__",
                    @".pytest_cache", @".mypy_cache", @".gradle", @"Pods", @"DerivedData", @".expo", @".angular", @".elixir_ls",
                    @".dart_tool"];
    }
    return self;
}

- (NSArray<NSString *> *)cacheNames { @synchronized (self) { return _caches; } }
- (void)setCacheNames:(NSArray<NSString *> *)names { @synchronized (self) { _caches = [names copy] ?: @[]; } }

/// The checkout's device, inode and mtime. A top-level add, removal or rename changes the mtime, so a walk older
/// than that change is stale at once, before the 15 minutes pass.
static NSString *Stamp(NSString *path, struct stat *details) {
    struct stat st;
    const char *name = path.fileSystemRepresentation;
    if (!name || lstat(name, &st) != 0 || !S_ISDIR(st.st_mode)) return nil;
    if (details) *details = st;
    return [NSString stringWithFormat:@"%d:%llu:%ld.%ld", st.st_dev, (unsigned long long)st.st_ino,
                                      (long)st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec];
}

static BOOL SameStampedRoot(NSString *stamp, NSString *cachedStamp) {
    // The device and inode precede the mtime in the stored fingerprint.
    NSRange separator = [stamp rangeOfString:@":" options:NSBackwardsSearch];
    return [cachedStamp hasPrefix:[stamp substringToIndex:NSMaxRange(separator)]];
}

static NSString *WalkPath(NSString *path) {
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    return path;
}

/// Walks now and keeps the answer. On the disk queue.
- (MMTreeDiskFacts *)walk:(NSString *)path {
    struct stat before, after;
    NSString *stamp = Stamp(path, &before);
    MMTreeDiskFacts *f = nil;
    if (stamp) {
        @autoreleasepool { f = Walk(path, [NSSet setWithArray:self.cacheNames]); }
        NSString *endStamp = Stamp(path, &after);
        if (![stamp isEqualToString:endStamp]) f = nil;
        // Keep the last complete totals only when both stats identify the cached checkout.
        if (!f && endStamp && before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
            SameStampedRoot(stamp, [_cache fingerprintFor:path])) return nil;
    }
    if (f || [_cache peek:path]) {
        [_cache setValue:f.json for:path fingerprint:stamp];
        atomic_fetch_add(&_generation, 1);
    }
    return f;
}

- (MMTreeDiskFacts *)fresh:(MMTreeDiskFacts *)old path:(NSString *)path stamp:(NSString *)stamp {
    NSTimeInterval age = -old.at.timeIntervalSinceNow;
    return old && stamp && age >= 0 && age < kFresh && ![_cache changed:path fingerprint:stamp] ? old : nil;
}

- (MMTreeDiskFacts *)factsFor:(NSString *)path read:(MMTreeDiskRead)read {
    path = WalkPath([path copy]);
    if (!path.length) return nil;
    if (read != MMTreeDiskCached) {
        __block MMTreeDiskFacts *facts;
        dispatch_block_t work = ^{
            if (read == MMTreeDiskFresh) facts = [self fresh:[self lastWalkOf:path] path:path stamp:Stamp(path, NULL)];
            if (!facts) facts = [self walk:path];
        };
        if (dispatch_get_specific(&kDiskQueue)) work();
        else dispatch_sync(_queue, work);
        return facts;
    }
    NSString *stamp = Stamp(path, NULL);
    if (!stamp) return nil;
    MMTreeDiskFacts *old = [self lastWalkOf:path];
    if ([self fresh:old path:path stamp:stamp]) return old;
    @synchronized (_pending) {
        if ([_pending containsObject:path]) return old;
        [_pending addObject:path];
    }
    dispatch_async(_queue, ^{
        uint64_t before = self.generation;
        if (![self fresh:[self lastWalkOf:path] path:path stamp:Stamp(path, NULL)]) [self walk:path];
        @synchronized (self->_pending) { [self->_pending removeObject:path]; }
        if (before != self.generation)
            [NSNotificationCenter.defaultCenter postNotificationName:MMTreeDiskDidChangeNotification object:self userInfo:@{@"path": path}];
    });
    return old;
}

- (MMTreeDiskFacts *)lastWalkOf:(NSString *)path {
    path = WalkPath(path);
    return path.length ? [MMTreeDiskFacts fromJSON:[_cache peek:path]] : nil;
}

- (void)forget:(NSSet<NSString *> *)livePaths { [_cache forget:livePaths ?: [NSSet set]]; }

- (uint64_t)generation { return atomic_load(&_generation); }

@end
