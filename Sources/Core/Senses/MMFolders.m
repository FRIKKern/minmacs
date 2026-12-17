// One FSEvents stream over a set of roots, with a saved event id. Pattern P15.
// The id lives in <support folder>/<name>.eventid. A watch with no usable id starts from now and saves
// the current id, after asking for a rescan if the saved id was ahead. The next watch replays from there.
#import "Core/Senses/MMFolders.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMStall.h"
#import "Core/Store/MMStore.h"
#import <CoreServices/CoreServices.h>
#import <os/lock.h>

static const CFTimeInterval kLatency = 0.5;
static const NSTimeInterval kSaveEvery = 2;   // seconds between event id writes while events flow
static char kQueueKey;                         // marks a watch queue, so stop can tell it runs on one
enum { kReplayKept = 256 };                    // how many of a replay's last event ids are kept, to tell a second delivery
// An event with one of these is passed on whatever its id: it asks for a rescan, or says a volume or the root moved.
static const FSEventStreamEventFlags kNeverFolded =
    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped |
    kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagRootChanged;

@interface MMFolderWatch ()
@property (readwrite, copy) NSString *name;
@property (readwrite) NSArray<NSString *> *roots;
@property (copy) NSArray<NSString *> *skip;
@property (copy) BOOL (^beforeSave)(void);
@property (copy) void (^changed)(NSSet<NSString *> *dirs, BOOL rescan);
- (void)handle:(size_t)n paths:(char **)paths flags:(const FSEventStreamEventFlags *)flags
           ids:(const FSEventStreamEventId *)ids;
@end

#ifdef MM_TESTS
static void (^gPassedOn)(NSString *dir, FSEventStreamEventId eid, FSEventStreamEventFlags flags);
static os_unfair_lock gPassedOnLock = OS_UNFAIR_LOCK_INIT;

static void PassedOnForTesting(NSArray<NSString *> *dirs, FSEventStreamEventId eid, FSEventStreamEventFlags flags) {
    os_unfair_lock_lock(&gPassedOnLock);
    void (^block)(NSString *, FSEventStreamEventId, FSEventStreamEventFlags) = gPassedOn;
    os_unfair_lock_unlock(&gPassedOnLock);
    if (block) for (NSString *dir in dirs) block(dir, eid, flags);
}
#endif

static void Changed(ConstFSEventStreamRef s, void *info, size_t n, void *paths,
                    const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    [(__bridge MMFolderWatch *)info handle:n paths:(char **)paths flags:flags ids:ids];
}

@implementation MMFolderWatch {
    FSEventStreamRef _stream;
    dispatch_queue_t _q;
    FSEventStreamEventId _lastId;
    NSDate *_savedAt;
    // Issue #84: FSEvents may deliver an event of the replay a second time, with the same id, one latency after the
    // replay ended. In 200 restarts right after one change it did so 16 times. Each delivery dropped the worktree's
    // status, so git status ran twice for one change.
    BOOL _replaying;                               // from a start with a saved id until HistoryDone
    FSEventStreamEventId _replayed[kReplayKept];   // the ids the replay delivered last, as a ring
    size_t _replayedCount;                         // how many it delivered; 0 once the stream is past them
    FSEventStreamEventId _replayedMax;
}

- (NSString *)idPath {
    return [MMSupportDir() stringByAppendingPathComponent:[self.name stringByAppendingPathExtension:@"eventid"]];
}

- (FSEventStreamEventId)savedId {
    NSString *s = [NSString stringWithContentsOfFile:self.idPath encoding:NSUTF8StringEncoding error:nil];
    const char *start = s.UTF8String;
    if (!start || *start < '0' || *start > '9' || strlen(start) != s.length) return 0;
    char *end;
    errno = 0;
    FSEventStreamEventId eid = strtoull(start, &end, 10);
    if (errno || (*end && strcmp(end, "\n") != 0) || eid == kFSEventStreamEventIdSinceNow) return 0;
    return eid;
}

- (void)saveId:(FSEventStreamEventId)eid {
    if (self.beforeSave && !self.beforeSave()) return;
    if ([[NSString stringWithFormat:@"%llu\n", eid] writeToFile:self.idPath atomically:YES encoding:NSUTF8StringEncoding error:nil])
        _savedAt = NSDate.date;
}

+ (instancetype)watch:(NSArray<NSString *> *)roots name:(NSString *)name skip:(NSArray<NSString *> *)skip
              changed:(void (^)(NSSet<NSString *> *dirs, BOOL rescan))changed {
    return [self watch:roots name:name skip:skip beforeSave:nil changed:changed];
}

+ (instancetype)watch:(NSArray<NSString *> *)roots name:(NSString *)name skip:(NSArray<NSString *> *)skip
           beforeSave:(BOOL (^)(void))beforeSave changed:(void (^)(NSSet<NSString *> *dirs, BOOL rescan))changed {
    MMFolderWatch *w = [MMFolderWatch new];
    w.roots = [roots copy] ?: @[]; w.name = name; w.skip = skip ?: @[]; w.beforeSave = beforeSave; w.changed = changed;
    return [w start] ? w : nil;
}

- (BOOL)start {
    if (!self.roots.count || !self.name.length) return NO;
    _q = MMQueue(@"core", self.name, QOS_CLASS_UTILITY);
    dispatch_queue_set_specific(_q, &kQueueKey, (__bridge void *)_q, NULL);
    FSEventStreamEventId since = [self savedId];
    FSEventStreamEventId current = FSEventsGetCurrentEventId();
    BOOL cursorAhead = since > current;
    if (cursorAhead) since = 0;
    _replaying = since != 0;
    _lastId = since ?: current;
    FSEventStreamContext ctx = { .info = (__bridge void *)self };
    // FSEvents opens each root here. A root macOS guards with a prompt holds the open() until someone answers, so
    // the start is marked, and a long one is named in a notice, D3. Callers leave such roots out, MMVolumes.h.
    MMStall *stall = [MMStall enter:[NSString stringWithFormat:@"The folder watch %@", self.name]];
    stall.path = self.roots.firstObject;
    _stream = FSEventStreamCreate(NULL, Changed, &ctx, (__bridge CFArrayRef)self.roots,
                                  since ?: kFSEventStreamEventIdSinceNow, kLatency,
                                  kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot);
    [stall leave];
    if (!_stream) return NO;
    FSEventStreamSetDispatchQueue(_stream, _q);
    __block BOOL started;
    dispatch_block_t start = ^{
        if (cursorAhead) {
            // Queue this before the stream can deliver events and save a cursor of its own.
            dispatch_async(self->_q, ^{
                if (!self->_stream) return;
                if (self.changed) self.changed([NSSet setWithArray:self.roots], YES);
                if (self->_stream) [self saveId:self->_lastId];
            });
        }
        started = FSEventStreamStart(self->_stream);
        if (started) {
            if (!since && !cursorAhead) [self saveId:self->_lastId];
        } else {
            FSEventStreamInvalidate(self->_stream);
            FSEventStreamRelease(self->_stream);
            self->_stream = NULL;
        }
    };
    if (dispatch_get_specific(&kQueueKey) == (__bridge void *)_q) start(); else dispatch_sync(_q, start);
    return started;
}

/// YES when the replay already delivered the event with this id, so this delivery is its second. Only the same id
/// counts, never a lower one, so no change is ever left out. The replay's own events are noted here, so the
/// caller asks for every event, and still passes on one that carries a flag of kNeverFolded.
/// A root change has id 0 and is never a second delivery.
- (BOOL)deliveredBefore:(FSEventStreamEventId)eid {
    if (!eid) return NO;
    if (_replaying) {
        _replayed[_replayedCount++ % kReplayKept] = eid;
        if (eid > _replayedMax) _replayedMax = eid;
        return NO;
    }
    if (!_replayedCount) return NO;
    if (eid > _replayedMax) { _replayedCount = 0; return NO; }   // the stream is past the replay
    for (size_t k = 0, n = MIN(_replayedCount, (size_t)kReplayKept); k < n; k++) if (_replayed[k] == eid) return YES;
    return NO;
}

/// YES when path lies inside a skipped folder, such as node_modules or .git/objects.
- (BOOL)skips:(NSString *)path {
    NSString *p = [path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"];
    for (NSString *s in self.skip)
        if ([p rangeOfString:[NSString stringWithFormat:@"/%@/", s]].location != NSNotFound) return YES;
    return NO;
}

- (void)handle:(size_t)n paths:(char **)paths flags:(const FSEventStreamEventFlags *)flags
           ids:(const FSEventStreamEventId *)ids {
    NSMutableSet *dirs = [NSMutableSet new];
    BOOL rescan = NO, wrapped = NO;
    for (size_t i = 0; i < n; i++) {
        FSEventStreamEventFlags f = flags[i];
        if (f & kFSEventStreamEventFlagEventIdsWrapped) {
            _lastId = _replayedCount = _replayedMax = 0;
            _replaying = NO;
            wrapped = rescan = YES;
            [dirs addObjectsFromArray:self.roots];
        }
        if (ids[i] != kFSEventStreamEventIdSinceNow && ids[i] > _lastId) _lastId = ids[i];
        if (f & kFSEventStreamEventFlagHistoryDone) { _replaying = NO; continue; }
        if ([self deliveredBefore:ids[i]] && !(f & kNeverFolded)) continue;
        const char *bytes = paths ? paths[i] : NULL;
        NSString *path = bytes ? [[NSString alloc] initWithUTF8String:bytes] : nil;
        if (![path hasPrefix:@"/"]) {
            [dirs addObjectsFromArray:self.roots];
            rescan = YES;
#ifdef MM_TESTS
            PassedOnForTesting(self.roots, ids[i], f);
#endif
            continue;
        }
        if (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
        if ([self skips:path]) continue;
        if (f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                 kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)) rescan = YES;
        [dirs addObject:path];
#ifdef MM_TESTS
        PassedOnForTesting(@[path], ids[i], f);
#endif
    }
    if (dirs.count && self.changed) self.changed(dirs, rescan);
    if (wrapped || (_lastId && (!_savedAt || -_savedAt.timeIntervalSinceNow >= kSaveEvery))) [self saveId:_lastId];
}

- (void)stop {
    if (!_q) return;
    // stop also runs during dealloc. The synchronous block uses the watch without retaining it.
    __unsafe_unretained MMFolderWatch *watch = self;
    dispatch_block_t finish = ^{
        FSEventStreamRef s = watch->_stream;
        if (!s) return;
        watch->_stream = NULL;
        FSEventStreamStop(s);
        FSEventStreamInvalidate(s);
        [watch saveId:watch->_lastId];
        FSEventStreamRelease(s);
    };
    if (dispatch_get_specific(&kQueueKey) == (__bridge void *)_q) finish(); else dispatch_sync(_q, finish);
}

- (void)dealloc { [self stop]; }

#ifdef MM_TESTS
- (void)flushEventsForTesting {
    if (_stream) FSEventStreamFlushSync(_stream);
}

+ (instancetype)replayingWatchNamed:(NSString *)name changed:(void (^)(NSSet<NSString *> *dirs, BOOL rescan))changed {
    MMFolderWatch *w = [MMFolderWatch new];
    w.roots = @[]; w.name = name; w.skip = @[]; w.changed = changed;
    w->_replaying = YES;
    return w;
}

+ (void)setPassedOnForTesting:(void (^)(NSString *dir, FSEventStreamEventId eid, FSEventStreamEventFlags flags))block {
    os_unfair_lock_lock(&gPassedOnLock);
    gPassedOn = [block copy];
    os_unfair_lock_unlock(&gPassedOnLock);
}
#endif

@end
