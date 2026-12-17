// MMFactCache, pattern P27. It starts from WorkForest's facts.json, keyed by HEAD, and LocoHost's LHIntel read,
// which returns the old answer now and computes a fresh one in the background.
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"

#import <sys/file.h>
#import <unistd.h>

// Each cache instance has its own queue. Two instances and a cold CLI can still share one file.
static BOOL WithCacheLock(NSString *path, BOOL (^body)(void)) {
    // Independent opens of the same lock file serialize through flock, including
    // two instances in this process. Other caches need no shared mutex.
    NSString *lock = [path stringByAppendingString:@".lock"];
    int fd = MMLockStoreFileWith(lock, LOCK_EX, YES, YES);
    if (fd < 0) return NO;
    @try { return MMStoreFileStillAt(lock, fd) && body(); }
    @finally { close(fd); }
}

static NSDictionary *ReadCache(NSString *path) {
    int why = 0;
    NSData *data = MMReadOwnPlain(path, 256u * 1024 * 1024, &why);
    if (!data && why != ENOENT) return nil;   // do not replace an unreadable or linked file
    id j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [j isKindOfClass:NSDictionary.class] ? j : @{};
}

static BOOL HasStatus(NSDictionary *row) {
    return [row[@"value"] isKindOfClass:NSDictionary.class] && row[@"value"][@"sfp"];
}

// A prune only covers statuses observed by pruneAt. Keep the date even after discarding
// the payload, or a delayed writer could repopulate a seemingly empty slot.
static NSDictionary *GitPrunedRow(NSDictionary *row, NSNumber *pruneAt) {
    NSNumber *at = row[@"at"];
    if ([at isKindOfClass:NSNumber.class] && at.doubleValue > pruneAt.doubleValue) {
        if (HasStatus(row)) return row;
        pruneAt = at;
    }
    return @{@"deleted": @YES, @"at": pruneAt};
}

// Apply the same ordering before buffering and under the file lock. Only a live status
// can share its observation time with a history refresh. A drop wins even on clock rollback.
static NSDictionary *GitEdit(NSDictionary *old, NSDictionary *next) {
    NSNumber *at = old[@"at"];
    double incoming = [next[@"at"] doubleValue];
    if (![at isKindOfClass:NSNumber.class] || incoming > at.doubleValue) return next;
    if ([old[@"deleted"] isEqual:@YES]) return nil;
    if (HasStatus(next)) return incoming == at.doubleValue && HasStatus(old) ? next : nil;
    if (next[@"value"] && !HasStatus(old)) return nil;  // keep the existing status-only drop
    return @{@"deleted": @YES, @"at": at};
}

@implementation MMFactCache {
    NSTimeInterval _maxAge;
    BOOL _persist;
    NSMutableDictionary<NSString *, NSDictionary *> *_entries;   // key: {fp, at, value}
    NSMutableDictionary<NSString *, NSObject *> *_pending;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSDictionary *> *_changed; // live row, dated drop or prune, empty for non-git forget:
    NSMutableDictionary<NSString *, NSDictionary *> *_gitDrops; // full drops stay out of peek and keys
    NSUInteger _ticket;
    BOOL _saveQueued;
    uint64_t _savedAt;                                          // CLOCK_UPTIME_RAW ns of the last write
    NSUInteger _saveFailures;                                   // writes in a row that failed; each doubles the next wait
}

- (instancetype)initWithName:(NSString *)name maxAge:(NSTimeInterval)maxAge persist:(BOOL)persist {
    if ((self = [super init])) {
        _name = [name copy];
        _maxAge = maxAge;
        _persist = persist;
        _entries = [NSMutableDictionary new];
        _pending = [NSMutableDictionary new];
        _queue = MMQueue(@"core", [@"cache." stringByAppendingString:name], QOS_CLASS_UTILITY);
        if ([name isEqual:@"git"]) _gitDrops = [NSMutableDictionary new];
        if (persist) { _changed = [NSMutableDictionary new]; [self load]; }
    }
    return self;
}

- (NSString *)path { return [MMSupportDir() stringByAppendingPathComponent:[_name stringByAppendingPathExtension:@"json"]]; }

- (void)load {
    NSString *path = self.path;
    NSDictionary *j = ReadCache(path);   // rename publishes a whole file
    for (NSString *k in j) {
        NSDictionary *e = j[k];
        if (![e isKindOfClass:NSDictionary.class]) continue;
        NSNumber *at = e[@"at"];
        if (![at isKindOfClass:NSNumber.class] || !isfinite(at.doubleValue)) continue;
        if ([e[@"deleted"] isEqual:@YES]) { _gitDrops[k] = e; continue; }
        if (![e[@"fp"] isKindOfClass:NSString.class] || !e[@"value"]) continue;
        _entries[k] = e;
    }
}

/// Writes the cache once per burst of changes, on the cache's queue.
- (void)saveSoon {
    double wait = 0.2;
    NSUInteger ticket;
    @synchronized (self) {
        if (!_changed.count || _saveQueued) return;
        ticket = ++_ticket;
        _saveQueued = YES;
        double since = _savedAt ? (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _savedAt) / 1e9 : 1e9;
        if (self.saveEvery > 0) wait = MAX(wait, self.saveEvery - since);
        // 5 s after one failed write, doubling with each failure in a row, at most 10 minutes.
        if (_saveFailures) wait = MAX(wait, MIN(5.0 * (double)(1ULL << MIN(_saveFailures - 1, (NSUInteger)7)), 600.0));
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), _queue, ^{
        @synchronized (self) { if (ticket != self->_ticket) return; }
        [self save];
    });
}

- (void)saveIfDue {
    if (!_persist) return;
    dispatch_sync(_queue, ^{
        BOOL now;
        @synchronized (self) {
            // After a failed write the retry saveSoon queued keeps its longer wait.
            double since = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - self->_savedAt) / 1e9;
            now = !self->_saveFailures && (!self->_savedAt || since >= self.saveEvery);
        }
        if (now) [self save]; else [self saveSoon];
    });
}

- (BOOL)saveNow {
    __block BOOL saved;
    dispatch_sync(_queue, ^{
        [self save];
        @synchronized (self) { saved = !self->_changed.count; }
    });
    return saved;
}

/// Writes the cache now when it changed since the last write. Values that JSON cannot hold are left out.
- (void)save {
    if (!_persist) return;
    NSDictionary<NSString *, NSDictionary *> *changed;
    @synchronized (self) {
        if (!_changed.count) return;
        _saveQueued = NO;
        ++_ticket;  // saveNow or saveIfDue may have beaten a timer
        _savedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        changed = [_changed copy];
        [_changed removeAllObjects];
    }
    NSMutableArray *rejected = [NSMutableArray new];
    NSString *path = self.path;
    BOOL ok = WithCacheLock(path, ^BOOL{
        // Merge only this writer's edits. An older process may have loaded before another writer
        // learned about a new worktree or invalidated a git status.
        NSMutableDictionary *out = [ReadCache(path) mutableCopy];
        if (!out) return NO;
        BOOL dirty = NO;
        for (NSString *key in changed) {
            NSDictionary *old = [out[key] isKindOfClass:NSDictionary.class] ? out[key] : nil;
            NSDictionary *next = changed[key];
            NSNumber *oldAt = [old[@"at"] isKindOfClass:NSNumber.class] ? old[@"at"] : nil;
            BOOL dropped = [old[@"deleted"] isEqual:@YES];
            if (next[@"pruned"] || !next.count || ![NSJSONSerialization isValidJSONObject:next]) {
                if (self->_gitDrops) {
                    NSNumber *pruneAt = next[@"at"];
                    if (!pruneAt || !isfinite(pruneAt.doubleValue)) continue;
                    next = GitPrunedRow(old, pruneAt);
                    if ([next isEqual:old]) continue;
                } else {
                    if (dropped || !out[key]) continue;
                    next = nil;
                }
            } else if (self->_gitDrops) {
                NSDictionary *merged = GitEdit(old, next);
                if (merged != next && next[@"value"]) [rejected addObject:key];
                if (!merged) continue;
                next = merged;
            } else if (dropped && oldAt && oldAt.doubleValue >= [next[@"at"] doubleValue]) {
                if (next[@"value"]) [rejected addObject:key];
                continue;
            }
            if (self->_maxAge <= 0 && next[@"value"] &&
                (!self->_gitDrops || (HasStatus(old) && [next[@"at"] doubleValue] <= oldAt.doubleValue)) &&
                [old[@"fp"] isEqual:next[@"fp"]] && [old[@"value"] isEqual:next[@"value"]]) continue;
            if (next[@"value"] && oldAt.doubleValue > [next[@"at"] doubleValue]) continue;
            out[key] = next;
            dirty = YES;
        }
        return !dirty || MMWriteCacheFile(path, [NSJSONSerialization dataWithJSONObject:out options:0 error:nil]);
    });
    @synchronized (self) {
        _saveFailures = ok ? 0 : _saveFailures + 1;
        if (ok) {
            // Discard the rejected local answer too, unless another edit arrived during the save.
            for (NSString *key in rejected) if (_entries[key] == changed[key]) [_entries removeObjectForKey:key];
        } else {
            for (NSString *key in changed) if (!_changed[key]) _changed[key] = changed[key];
            [self saveSoon];
        }
    }
}

- (NSTimeInterval)editTime { return NSDate.date.timeIntervalSince1970; }

- (void)setValue:(id)value for:(NSString *)key fingerprint:(NSString *)fp {
    [self setValue:value for:key fingerprint:fp observedAt:self.editTime];
}

- (void)setValue:(id)value for:(NSString *)key fingerprint:(NSString *)fp observedAt:(NSTimeInterval)observedAt {
    if (!key) return;
    @synchronized (self) {
        [_pending removeObjectForKey:key];
        NSDictionary *old = _entries[key];
        // Even a local miss needs a drop in the locked merge. Another writer
        // may have added this key since we loaded the file.
        if (!value && !old && !_persist && !_gitDrops) return;
        // A newer Git observation must survive a stale prune even when its payload is unchanged.
        if (_maxAge <= 0 && (!_gitDrops || (HasStatus(old) && observedAt <= [old[@"at"] doubleValue])) &&
            [old[@"fp"] isEqual:fp ?: @""] && [old[@"value"] isEqual:value]) return;
        NSDictionary *edit = value ? @{@"fp": fp ?: @"", @"at": @(observedAt), @"value": value}
                                   : @{@"deleted": @YES, @"at": @(observedAt)};
        if (_gitDrops) {
            edit = GitEdit(_changed[key] ?: old ?: _gitDrops[key], edit);
            if (!edit) return;
            _gitDrops[key] = edit[@"deleted"] ? edit : nil;
        }
        _changed[key] = edit;
        _entries[key] = edit[@"value"] ? edit : nil;
        [self saveSoon];
    }
}

- (id)valueFor:(NSString *)key fingerprint:(NSString *)fingerprint orCompute:(id (^)(void))work wait:(BOOL)wait {
    if (!key) return nil;
    NSDictionary *e;
    @synchronized (self) { e = _entries[key]; }
    BOOL fresh = e && [e[@"fp"] isEqualToString:fingerprint ?: @""] &&
        (_maxAge <= 0 || NSDate.date.timeIntervalSince1970 - [e[@"at"] doubleValue] < _maxAge);
    if (fresh || !work) return e[@"value"];
    if (wait) {
        id v = work();
        [self setValue:v for:key fingerprint:fingerprint];
        return v;
    }
    @synchronized (self) {
        if (!_pending[key] && _entries[key] == e) {
            NSObject *pending = [NSObject new];
            _pending[key] = pending;
            NSString *fp = [fingerprint copy];
            dispatch_async(_queue, ^{
                id v = work();
                @synchronized (self) {
                    if (self->_pending[key] == pending) [self setValue:v for:key fingerprint:fp];
                }
            });
        }
    }
    return e[@"value"];
}

- (id)peek:(NSString *)key {
    return [self peek:key observedAt:NULL];
}

- (id)peek:(NSString *)key observedAt:(NSTimeInterval *)observedAt {
    @synchronized (self) {
        NSDictionary *entry = key ? _entries[key] : nil;
        if (observedAt) *observedAt = [entry[@"at"] doubleValue];
        return entry[@"value"];
    }
}

- (NSArray<NSString *> *)keys {
    @synchronized (self) { return _entries.allKeys; }
}

- (BOOL)changed:(NSString *)key fingerprint:(NSString *)fingerprint {
    @synchronized (self) {
        NSDictionary *e = key ? _entries[key] : nil;
        return !e || ![e[@"fp"] isEqualToString:fingerprint ?: @""];
    }
}

- (void)drop:(NSString *)key {
    [self setValue:nil for:key fingerprint:nil];
}

- (void)forget:(NSSet<NSString *> *)liveKeys {
    @synchronized (self) {
        NSUInteger before = _entries.count;
        NSNumber *pruneAt = _gitDrops ? @(self.editTime) : nil;
        for (NSString *k in _entries.allKeys) if (![liveKeys containsObject:k]) {
            if (_gitDrops) {
                NSDictionary *drop = GitPrunedRow(_entries[k], pruneAt);
                if (drop == _entries[k]) continue;
                _gitDrops[k] = drop;
                // A prune may yield to a newer live row under the lock. An explicit drop never does.
                _changed[k] = @{@"deleted": @YES, @"at": drop[@"at"], @"pruned": @YES};
            } else {
                _changed[k] = @{};
            }
            [_entries removeObjectForKey:k];
        }
        for (NSString *k in _pending.allKeys) if (![liveKeys containsObject:k]) [_pending removeObjectForKey:k];
        if (_entries.count != before) [self saveSoon];
    }
}

/// Waits until every background compute and save queued so far has finished. For tests and the CLI.
- (void)drain {
    dispatch_sync(_queue, ^{});
    usleep(250000);
    dispatch_sync(_queue, ^{});
}

@end
