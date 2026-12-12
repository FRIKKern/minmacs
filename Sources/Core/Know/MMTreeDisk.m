// MMTreeDisk, part of P16. See MMTreeDisk.h. Ported from WalkDisk in WorkForest's Trees.m, with an autorelease pool
// per walk and Core's queue in place of the global queues WorkForest 0.1 used.
#import "Core/Know/MMTreeDisk.h"
#import <stdatomic.h>
#import "Core/Know/MMSizer.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Senses/MMFolders.h"
#import "Core/Senses/MMVolumes.h"
#import <CoreServices/CoreServices.h>
#include <errno.h>
#include <fts.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

NSNotificationName const MMTreeDiskDidChangeNotification = @"MMTreeDiskDidChangeNotification";

static const NSTimeInterval kFresh = 15 * 60;
// Issue #352. A walk the watch vouches for, as nothing changed inside its folder since, is used this long. Past it the
// folder walks again all the same: a clone or hard link made from outside moves what deleting frees, and no event
// inside the folder says so.
static const NSTimeInterval kTrusted = 6 * 3600;
static const NSTimeInterval kWatchGap = 2;          // seconds from a new folder to the watch that covers it
// Issue #320: the wait after a short walk runs on a clock no change of the wall clock moves, and that counts sleep.
#ifdef MM_TESTS
NSTimeInterval MMTreeDiskTestSkew;
MMSize (*MMTreeDiskTestQuick)(NSString *root);
static NSTimeInterval Now(void) { return NSDate.date.timeIntervalSince1970 + MMTreeDiskTestSkew; }
static NSTimeInterval Clock(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9 + MMTreeDiskTestSkew; }
#else
static NSTimeInterval Now(void) { return NSDate.date.timeIntervalSince1970; }
static NSTimeInterval Clock(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9; }
#endif
static NSTimeInterval Age(NSDate *at) { return Now() - at.timeIntervalSince1970; }

@interface MMTreeDiskFacts ()
@property (readwrite) uint64_t allocated, freed, cacheBytes;
@property (readwrite) NSInteger files;
@property (readwrite) NSDate *touched, *created, *at;
// Kept by the walk alone, never in the JSON: the files whose freed share a file outside can move, and the earliest
// change time the walk left out as more than a minute ahead, 0 for none.
@property NSInteger sharedFiles;
@property double future;
@end

@implementation MMTreeDiskFacts
static id Num(NSDate *d) { return d ? @(d.timeIntervalSince1970) : @0; }
static NSDate *Date(id n) { return [n isKindOfClass:NSNumber.class] && [n doubleValue] > 0 ? [NSDate dateWithTimeIntervalSince1970:[n doubleValue]] : nil; }
- (NSDictionary *)json {
    return @{@"allocated": @(self.allocated), @"freed": @(self.freed), @"cache": @(self.cacheBytes), @"files": @(self.files),
             @"touched": Num(self.touched), @"created": Num(self.created), @"at": Num(self.at)};
}
+ (instancetype)fromJSON:(NSDictionary *)j {
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    MMTreeDiskFacts *f = [MMTreeDiskFacts new];
    f.allocated = [j[@"allocated"] unsignedLongLongValue]; f.freed = [j[@"freed"] unsignedLongLongValue];
    f.cacheBytes = [j[@"cache"] unsignedLongLongValue]; f.files = [j[@"files"] integerValue];
    f.touched = Date(j[@"touched"]); f.created = Date(j[@"created"]); f.at = Date(j[@"at"]);
    return f;
}
@end

/// One walk: allocated size, the part in cache folders, the file count and the newest change outside .git and caches.
/// Nested worktrees and repos are skipped, so a main checkout does not count the worktrees inside it.
/// nil unless the walk read the whole tree: a folder or file fts could not read, a root that is no folder, such as a
/// link to one, an fts_read that ends on an error, or a Sizer pass with errors each leave the totals short (#320).
static _Atomic uint64_t gStatEntries;   // the files and folders every walk read, both passes
static MMTreeDiskFacts *Walk(NSString *root, NSSet<NSString *> *caches) {
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:root isDirectory:&dir] || !dir) return nil;
    char *paths[] = {(char *)root.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    if (!fts) return nil;
    uint64_t disk = 0, cache = 0; NSInteger files = 0; double newest = 0, future = 0;
    double limit = NSDate.date.timeIntervalSince1970 + 60;
    short cacheLevel = -1;
    BOOL finished = NO;
    for (;;) {
        errno = 0;
        FTSENT *e = fts_read(fts);
        if (!e) { finished = errno == 0; break; }
        atomic_fetch_add(&gStatEntries, 1);
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_NS || e->fts_info == FTS_ERR) break;
        if (e->fts_level == 0 && e->fts_info != FTS_D && e->fts_info != FTS_DP) break;
        if (e->fts_info == FTS_D) {
            if (cacheLevel < 0 && e->fts_statp) {
                double m = e->fts_statp->st_mtimespec.tv_sec;
                if (m > newest && m <= limit) newest = m;
                if (m > limit && (!future || m < future)) future = m;
            }
            if (e->fts_level > 0) {
                // .git, and MinMacs's own staging folder beside a worktree, Act/MMRemoval.h, are no part of a checkout's size.
                if (!strcmp(e->fts_name, ".git") || !strncmp(e->fts_name, ".minmacs-staged-", 16)) { fts_set(fts, e, FTS_SKIP); continue; }
                char git[PATH_MAX];
                snprintf(git, sizeof git, "%s/.git", e->fts_path);
                if (cacheLevel < 0 && access(git, F_OK) == 0) { fts_set(fts, e, FTS_SKIP); continue; }
                if (cacheLevel < 0 && [caches containsObject:@(e->fts_name)]) cacheLevel = e->fts_level;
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
            if (m > limit && (!future || m < future)) future = m;
        }
    }
    fts_close(fts);
    if (!finished) return nil;
#ifdef MM_TESTS
    MMSize q = MMTreeDiskTestQuick ? MMTreeDiskTestQuick(root) : [MMSizer quick:root];
#else
    MMSize q = [MMSizer quick:root];
#endif
    atomic_fetch_add(&gStatEntries, (uint64_t)q.files);
    if (q.errors) return nil;
    MMTreeDiskFacts *f = [MMTreeDiskFacts new];
    f.allocated = disk; f.cacheBytes = cache; f.files = files;
    f.touched = newest > 0 ? [NSDate dateWithTimeIntervalSince1970:newest] : nil;
    f.created = [NSFileManager.defaultManager attributesOfItemAtPath:[root stringByAppendingPathComponent:@".git"] error:nil].fileCreationDate;
    f.freed = q.freedIfDeleted; f.sharedFiles = q.sharedFiles; f.future = future;
    f.at = NSDate.date;
    return f;
}

// Issue #320: one entry per folder, in Store/treedisk.json, holds all a walk decided of it, written at once and read at
// once. Its fingerprint is the folder's stamp as the last walk that decided it saw it. Its value is the last whole walk
// of that same folder that no change ran under, if any, as MMTreeDiskFacts's JSON, with the ticket of the walk that
// decided it, "short" when that walk could not read the whole folder, and "unsettled" when the folder changed while it
// ran. A value with the ticket alone is what is left of a folder gone, or dropped by forget:. An entry from before has
// no ticket and no flags.
static BOOL Flag(NSDictionary *v, NSString *key) {
    id x = [v isKindOfClass:NSDictionary.class] ? v[key] : nil;
    return [x isKindOfClass:NSNumber.class] && [x boolValue];
}
static uint64_t TicketIn(NSDictionary *v) {
    id x = [v isKindOfClass:NSDictionary.class] ? v[@"ticket"] : nil;
    return [x isKindOfClass:NSNumber.class] ? [x unsignedLongLongValue] : 0;
}
/// The walk an entry keeps, however it ended since, or nil.
static MMTreeDiskFacts *WalkIn(NSDictionary *v) {
    return ([v isKindOfClass:NSDictionary.class] && Date(v[@"at"])) ? [MMTreeDiskFacts fromJSON:v] : nil;
}
/// What a read gives for an entry: its walk, but none after a walk that ended short, since the folder then holds what
/// no walk counted.
static MMTreeDiskFacts *Shown(NSDictionary *v) { return Flag(v, @"short") ? nil : WalkIn(v); }
static BOOL IsTombstone(NSDictionary *v) { return !WalkIn(v) && !Flag(v, @"short") && !Flag(v, @"unsettled"); }
static NSDictionary *NewEntry(MMTreeDiskFacts *walk, uint64_t ticket, BOOL isShort, BOOL unsettled) {
    NSMutableDictionary *v = walk ? [walk.json mutableCopy] : [NSMutableDictionary new];
    v[@"ticket"] = @(ticket);
    if (isShort) v[@"short"] = @YES;
    if (unsettled) v[@"unsettled"] = @YES;
    return v;
}

@implementation MMTreeDisk {
    MMFactCache *_cache;
    dispatch_queue_t _queue;
    NSMutableSet<NSString *> *_pending;
    NSArray<NSString *> *_caches;
    _Atomic uint64_t _generation;
    _Atomic uint64_t _walks, _skips, _marked;
    // Issue #352: the watch. Under @synchronized (self) but for _watch itself, which only the watch queue touches.
    dispatch_queue_t _watchQueue;
    MMFolderWatch *_watch;
    BOOL _wantWatch, _watchSoon;
    NSMutableSet<NSString *> *_known;                              // every folder read, until forget: drops it
    NSSet<NSString *> *_watched;                                   // the folders the running watch covers
    NSDictionary<NSString *, NSArray<NSString *> *> *_byResolved;  // a covered folder as FSEvents names it: the folders read
    NSMutableDictionary<NSString *, NSNumber *> *_coveredFrom;     // folder: the event id from which the watch covers it
    NSMutableDictionary<NSString *, NSNumber *> *_marks;           // folder: how many changes the watch saw inside it
    NSMutableDictionary<NSString *, NSNumber *> *_trusted;         // folder: the earliest left-out change time, or 0
    // Issue #320, under @synchronized (self) too. All else a walk decides lives in the folder's entry, see NewEntry().
    uint64_t _tickets;                                             // the walks begun, each walk's ticket
    NSMutableDictionary<NSString *, NSArray *> *_held;             // folder: the stamp and Clock() a cached read waits from
}

+ (instancetype)shared {
    static MMTreeDisk *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMTreeDisk new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _cache = [[MMFactCache alloc] initWithName:@"treedisk" maxAge:kFresh persist:YES];
        _queue = MMQueue(@"core", @"disk", QOS_CLASS_UTILITY);
        _watchQueue = MMQueue(@"core", @"treedisk", QOS_CLASS_UTILITY);   // MMFolderWatch's own queue for the name treedisk
        _pending = [NSMutableSet new];
        _known = [NSMutableSet new];
        _watched = [NSSet set];
        _byResolved = @{};
        _coveredFrom = [NSMutableDictionary new];
        _marks = [NSMutableDictionary new];
        _trusted = [NSMutableDictionary new];
        _held = [NSMutableDictionary new];
        // Issue #320: tickets go on from the highest one kept, so a walk of this launch decides over what an earlier
        // launch or process kept. What is left of a folder gone or dropped protects nothing now: no walk of this
        // launch began before it.
        for (NSString *k in _cache.keys) {
            NSDictionary *v = [_cache peek:k];
            _tickets = MAX(_tickets, TicketIn(v));
            if (IsTombstone(v)) [_cache drop:k];
        }
        _caches = @[@"node_modules", @".next", @".nuxt", @".svelte-kit", @".turbo", @".parcel-cache", @".vite", @".cache", @"dist",
                    @"build", @"out", @"coverage", @".output", @"target", @"_build", @"deps", @".venv", @"venv", @"__pycache__",
                    @".pytest_cache", @".mypy_cache", @".gradle", @"Pods", @"DerivedData", @".expo", @".angular", @".elixir_ls",
                    @".dart_tool"];
    }
    return self;
}

- (NSArray<NSString *> *)cacheNames { @synchronized (self) { return _caches; } }
- (void)setCacheNames:(NSArray<NSString *> *)names {
    @synchronized (self) {
        NSArray *now = [names copy] ?: @[];
        if (![now isEqualToArray:_caches]) [_trusted removeAllObjects];   // the walks split cache bytes by the old names
        _caches = now;
    }
}

/// The checkout folder's device, inode and own change time. Adding, removing or renaming a file at its top moves the
/// time, so a walk older than that change is stale at once, before the 15 minutes pass. Issue #320: a folder put in
/// the place of the one walked has another inode, so it is stale at once too, even with the same change time.
static NSString *Stamp(NSString *path) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return @"";
    return [NSString stringWithFormat:@"%d:%llu:%ld.%ld", (int)st.st_dev, (unsigned long long)st.st_ino,
                                      (long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec];
}

/// The device and inode part of a stamp, with its colon, or nil for no folder.
static NSString *Identity(NSString *stamp) {
    NSRange r = [stamp rangeOfString:@":" options:NSBackwardsSearch];
    return r.location == NSNotFound ? nil : [stamp substringToIndex:NSMaxRange(r)];
}

static NSDictionary *Plain(NSDictionary *json) {
    if (![json isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *j = [json mutableCopy];
    [j removeObjectForKey:@"at"];
    return j;
}

/// Walks now and keeps the answer, and says in changed whether any fact but the time of the walk moved. Any queue
/// but main. Issue #352: the generation moves only when one did, so an expert's digest stays put and the graph
/// builds nothing new for a walk that found what the last one found. Issue #320: only a whole walk that no change ran
/// under is an answer, kept and returned. Any other returns nil and replaces no walk: one that ended short, which
/// leaves the folder with no size known until a whole walk, see Shown(), and one during which the folder's own stamp
/// moved or the watch saw a change inside it, which leaves the walk kept but no longer fresh. While the folder is the
/// one the kept walk measured, that walk stays for lastWalkOf:; a folder gone or put in its place drops it. Only the
/// newest walk begun decides an entry: one that a later walk overtook writes, drops and marks nothing.
- (MMTreeDiskFacts *)walk:(NSString *)path changed:(BOOL *)changed {
    // What the watch saw so far, before the walk, so a change it reports during the walk leaves the walk untrusted.
    FSEventStreamEventId eid = FSEventsGetCurrentEventId();
    NSNumber *marks; uint64_t ticket;
    @synchronized (self) { marks = _marks[path] ?: @0; ticket = ++_tickets; }
    NSString *stamp = Stamp(path);
    NSArray<NSString *> *names = self.cacheNames;
    MMTreeDiskFacts *f;
    @autoreleasepool { f = Walk(path, [NSSet setWithArray:names]); }
    atomic_fetch_add(&_walks, 1);
    NSString *end = Stamp(path), *identity = Identity(end);
    BOOL torn = ![end isEqualToString:stamp];
    BOOL moved = NO;
    @synchronized (self) {
        // A change of the folder's own stamp, or one the watch reported inside it, while the walk ran: its totals may
        // mix before and after, so they are no size, not even for the read that asked for this walk.
        BOOL unsettled = torn || ![(_marks[path] ?: @0) isEqualToNumber:marks];
        if (unsettled) f = nil;
        NSString *fp;
        NSDictionary *old = [_cache peek:path fingerprint:&fp];
        // Compare and swap: a walk begun before the one that last decided this folder's entry leaves it as it is.
        if (ticket > TicketIn(old)) {
            // The kept walk stays only while the folder is the one it measured.
            BOOL same = identity && [Identity(stamp) isEqualToString:identity] && [fp hasPrefix:identity];
            MMTreeDiskFacts *kept = same ? WalkIn(old) : nil;
            NSDictionary *now;
            if (f) now = NewEntry(f, ticket, NO, NO);                          // kept whatever the age of the last one
            else if (!identity) now = NewEntry(nil, ticket, NO, NO);           // gone
            else if (unsettled) now = NewEntry(kept, ticket, kept && Flag(old, @"short"), YES);
            else now = NewEntry(kept, ticket, YES, NO);                        // ended short of a folder still there
            [_cache setValue:now for:path fingerprint:end];
            MMTreeDiskFacts *before = Shown(old), *after = Shown(now);
            moved = (before == nil) != (after == nil) ||
                    (before && ![Plain(before.json) isEqualToDictionary:Plain(after.json)]);
            // After a walk that ended short, or one the watch saw a change during, a cached read waits before the next
            // walk, unless the folder's own stamp moves.
            if (f || !identity || torn) [_held removeObjectForKey:path];
            else _held[path] = @[end, @(Clock())];
            NSNumber *from = _coveredFrom[path];
            // Trusted when the watch covered the folder from before the walk began and saw no change in it since, and
            // no file in it shares blocks or links with a file outside it.
            if (f && from && eid >= from.unsignedLongLongValue && !f.sharedFiles && names == _caches)
                _trusted[path] = @(f.future);
            else [_trusted removeObjectForKey:path];
        }
    }
    if (moved) atomic_fetch_add(&_generation, 1);
    if (changed) *changed = moved;
    return f;
}

- (MMTreeDiskFacts *)walk:(NSString *)path { return [self walk:path changed:NULL]; }

/// YES when the watch vouches for the last walk of path at this age.
- (BOOL)trusts:(NSString *)path age:(NSTimeInterval)age {
    if (age >= kTrusted) return NO;
    @synchronized (self) {
        NSNumber *future = _trusted[path];
        if (!future) return NO;
        // A change time the walk left out as ahead of the clock counts once the clock is a minute from it.
        return !future.doubleValue || Now() + 60 < future.doubleValue;
    }
}

- (MMTreeDiskFacts *)factsFor:(NSString *)path read:(MMTreeDiskRead)read {
    if (!path.length) return nil;
    [self note:path];
    if (read == MMTreeDiskNow) return [self walk:path];
    NSString *stamp = Stamp(path);
    MMTreeDiskFacts *old; BOOL fresh = NO, held;
    @synchronized (self) {
        // Issue #320: the folder's one entry, read under the lock every walk decides under, so its stamp, its walk,
        // what the walk that decided it found, and the trust all come from that one walk. After a walk that ended
        // short the kept walk is no answer, see Shown(): the folder reads as not sized, as before any walk, until a
        // whole walk. Fresh takes a whole walk no change ran under, of the folder as it is now.
        NSString *fp;
        NSDictionary *v = [_cache peek:path fingerprint:&fp];
        old = Shown(v);
        if (old.at && !Flag(v, @"unsettled") && [fp isEqualToString:stamp]) {
            NSTimeInterval age = Age(old.at);
            fresh = age < kFresh || [self trusts:path age:age];
            if (fresh && age >= kFresh) atomic_fetch_add(&_skips, 1);
        }
        NSArray *h = _held[path];
        held = h && Clock() - [h[1] doubleValue] < kFresh && [stamp isEqualToString:h[0]];
    }
    if (fresh) return old;
    if (read == MMTreeDiskFresh) return [self walk:path];
    // Issue #320: a folder whose last walk ended short, as one with a folder it may not read, or saw a change while
    // it ran, walks again at the old 15 minutes, not at every cached read, unless its own stamp moved since.
    if (held) return old;
    @synchronized (_pending) {
        if ([_pending containsObject:path]) return old;
        [_pending addObject:path];
    }
    dispatch_async(_queue, ^{
        BOOL changed = NO;
        [self walk:path changed:&changed];
        @synchronized (self->_pending) { [self->_pending removeObject:path]; }
        if (changed)
            [NSNotificationCenter.defaultCenter postNotificationName:MMTreeDiskDidChangeNotification object:self userInfo:@{@"path": path}];
    });
    return old;
}

- (MMTreeDiskFacts *)lastWalkOf:(NSString *)path {
    return path.length ? WalkIn([_cache peek:path]) : nil;
}

- (void)forget:(NSSet<NSString *> *)livePaths {
    livePaths = livePaths ?: [NSSet set];
    @synchronized (self) {
        // Issue #320: a folder dropped keeps the ticket of the walk that last decided it, under the lock every walk
        // decides under, so a walk begun before that one and still running stores, drops and marks nothing when it
        // ends, even for a folder put in its place and walked since. The next launch drops what is left.
        for (NSString *p in _cache.keys) {
            if ([livePaths containsObject:p]) continue;
            NSDictionary *v = [_cache peek:p];
            if (!IsTombstone(v)) [_cache setValue:NewEntry(nil, TicketIn(v), NO, NO) for:p fingerprint:@""];
        }
        // The watch keeps a dropped folder until it starts again for a new one, so a folder read again costs no start.
        [_known intersectSet:livePaths];
        for (NSString *p in _trusted.allKeys) if (![livePaths containsObject:p]) [_trusted removeObjectForKey:p];
        for (NSString *p in _held.allKeys) if (![livePaths containsObject:p]) [_held removeObjectForKey:p];
    }
}

- (uint64_t)generation { return atomic_load(&_generation); }

- (NSDictionary *)stats {
    NSUInteger trusted, watched;
    @synchronized (self) { trusted = _trusted.count; watched = _watched.count; }
    return @{@"walks": @(atomic_load(&_walks)), @"entries": @(atomic_load(&gStatEntries)), @"skips": @(atomic_load(&_skips)),
             @"marks": @(atomic_load(&_marked)), @"trusted": @(trusted), @"watched": @(watched)};
}

#pragma mark The watch, issue #352

/// One FSEvents stream over every folder read, with no folder skipped: a change in node_modules moves the cache
/// bytes, and one in .git what deleting a main checkout frees. A change marks every folder read that holds it.
- (void)startWatching {
    @synchronized (self) { _wantWatch = YES; [self watchSoonLocked]; }
}

- (void)stopWatching {
    @synchronized (self) { _wantWatch = NO; }
    dispatch_sync(_watchQueue, ^{ [self rewatch]; });
}

/// A folder read: the watch covers it from its next start, at most kWatchGap later.
- (void)note:(NSString *)path {
    @synchronized (self) {
        if ([_known containsObject:path]) return;
        [_known addObject:path];
        [self watchSoonLocked];
    }
}

- (void)watchSoonLocked {
    if (!_wantWatch || _watchSoon) return;
    _watchSoon = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kWatchGap * NSEC_PER_SEC)), _watchQueue, ^{ [self rewatch]; });
}

static NSString *Resolved(NSString *path) {
    char buf[PATH_MAX];
    return realpath(path.fileSystemRepresentation, buf) ? @(buf) : nil;
}

/// On the watch queue. Starts the stream again over the folders read now, when they changed, or stops it.
- (void)rewatch {
    NSSet<NSString *> *want; NSSet<NSString *> *had;
    @synchronized (self) { _watchSoon = NO; want = _wantWatch ? [_known copy] : [NSSet set]; had = _watched; }
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *byResolved = [NSMutableDictionary new];
    for (NSString *p in want) {
        BOOL dir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&dir] || !dir) continue;
        if (MMBackgroundReadWhyNot(p)) continue;   // D3: FSEvents opens the folder, and macOS would ask first
        NSString *r = Resolved(p);
        if (!r) continue;
        if (!byResolved[r]) byResolved[r] = [NSMutableArray new];
        [byResolved[r] addObject:p];
    }
    NSMutableSet<NSString *> *covered = [NSMutableSet new];
    for (NSArray *ps in byResolved.allValues) [covered addObjectsFromArray:ps];
    if (_watch && [covered isEqualToSet:had]) return;
    [_watch stop]; _watch = nil;   // saves its event id, so the next stream replays from there
    __weak MMTreeDisk *weak = self;
    if (byResolved.count)
        _watch = [MMFolderWatch watch:[byResolved.allKeys sortedArrayUsingSelector:@selector(compare:)] name:@"treedisk" skip:@[]
                              changed:^(NSSet<NSString *> *dirs, BOOL rescan) { [weak changedIn:dirs rescan:rescan]; }];
    // From now on the stream reports every change in what it covers. A folder it covered already stays covered
    // from its old id: the stream replays from the id the last one saved.
    FSEventStreamEventId now = FSEventsGetCurrentEventId();
    @synchronized (self) {
        if (!_watch) { [covered removeAllObjects]; [byResolved removeAllObjects]; }
        for (NSString *p in _coveredFrom.allKeys) if (![covered containsObject:p]) [_coveredFrom removeObjectForKey:p];
        for (NSString *p in _trusted.allKeys) if (![covered containsObject:p]) [_trusted removeObjectForKey:p];
        for (NSString *p in covered) if (!_coveredFrom[p]) _coveredFrom[p] = @(now);
        _watched = covered;
        _byResolved = byResolved;
    }
}

/// On the watch queue. Marks every folder read that holds a changed folder, and with rescan every one inside it.
- (void)changedIn:(NSSet<NSString *> *)dirs rescan:(BOOL)rescan {
    @synchronized (self) {
        NSMutableSet<NSString *> *hit = [NSMutableSet new];
        for (NSString *d in dirs) {
            for (NSString *p = d; p.length > 1; p = p.stringByDeletingLastPathComponent) {
                NSArray *ps = _byResolved[p];
                if (ps) [hit addObjectsFromArray:ps];
            }
            if (rescan) {
                NSString *under = [d hasSuffix:@"/"] ? d : [d stringByAppendingString:@"/"];
                for (NSString *r in _byResolved) if ([r hasPrefix:under]) [hit addObjectsFromArray:_byResolved[r]];
            }
        }
        atomic_fetch_add(&_marked, hit.count);
        for (NSString *p in hit) {
            _marks[p] = @(_marks[p].unsignedLongLongValue + 1);
            [_trusted removeObjectForKey:p];
        }
    }
}

#ifdef MM_TESTS
- (void)waitForWalksForTesting { dispatch_sync(_queue, ^{}); }
- (void)saveForTesting { [_cache saveNow]; }
- (void)markForTesting:(NSString *)path {
    @synchronized (self) {
        _marks[path] = @(_marks[path].unsignedLongLongValue + 1);
        [_trusted removeObjectForKey:path];
    }
}
- (void)flushWatchForTesting {
    __block MMFolderWatch *w;
    dispatch_sync(_watchQueue, ^{
        if (self->_watchSoon) [self rewatch];
        w = self->_watch;
    });
    [w flushEventsForTesting];   // off the watch queue, where its callbacks run
    dispatch_sync(_watchQueue, ^{});
}
#endif

@end
