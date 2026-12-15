// MMFactCache, pattern P27. It starts from WorkForest's facts.json, keyed by HEAD, and LocoHost's LHIntel read,
// which returns the old answer now and computes a fresh one in the background.
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"

#import <signal.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

// Each cache instance has its own queue. Two instances and a cold CLI can still share one file.
static BOOL WithCacheLock(NSString *path, BOOL (^body)(void)) {
    @synchronized (MMFactCache.class) {
        NSString *lock = [path stringByAppendingString:@".lock"];
        int fd = MMLockStoreFileWith(lock, LOCK_EX, YES, YES);  // O_NOFOLLOW and O_CLOEXEC
        if (fd < 0) return NO;
        BOOL ok = MMStoreFileStillAt(lock, fd) && body();
        close(fd);
        return ok;
    }
}

// Only exact names made by MMWriteCacheFile. A live or reused pid, a link, and Foundation's
// old .sb- files with no verifiable owner all stay put.
static void CleanAbortedWrites(NSString *path) {
    NSString *dir = path.stringByDeletingLastPathComponent;
    NSString *prefix = [path.lastPathComponent stringByAppendingString:@".tmp."];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if (![name hasPrefix:prefix]) continue;
        NSArray<NSString *> *parts = [[name substringFromIndex:prefix.length] componentsSeparatedByString:@"."];
        if (parts.count != 2 || ![[[NSUUID alloc] initWithUUIDString:parts[1]].UUIDString isEqual:parts[1]]) continue;
        NSInteger pid = parts[0].integerValue;
        if (pid <= 1 || pid > INT_MAX || ![parts[0] isEqual:@(pid).stringValue]) continue;
        if (kill((pid_t)pid, 0) != -1 || errno != ESRCH) continue;
        NSString *file = [dir stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(file.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_uid == getuid())
            unlink(file.fileSystemRepresentation);
    }
}

static NSDictionary *ReadCache(NSString *path) {
    int why = 0;
    NSData *data = MMReadOwnPlain(path, 256u * 1024 * 1024, &why);
    if (!data && why != ENOENT) return nil;   // do not replace an unreadable or linked file
    id j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [j isKindOfClass:NSDictionary.class] ? j : @{};
}

@implementation MMFactCache {
    NSTimeInterval _maxAge;
    BOOL _persist;
    NSMutableDictionary<NSString *, NSDictionary *> *_entries;   // key: {fp, at, value}
    NSMutableDictionary<NSString *, NSObject *> *_pending;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSDate *> *_changed;       // time of the last edit, including drops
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
        if (persist) { _changed = [NSMutableDictionary new]; [self load]; }
    }
    return self;
}

- (NSString *)path { return [MMSupportDir() stringByAppendingPathComponent:[_name stringByAppendingPathExtension:@"json"]]; }

- (void)load {
    NSString *path = self.path;
    WithCacheLock(path, ^BOOL{ CleanAbortedWrites(path); return YES; });
    NSDictionary *j = ReadCache(path);   // rename publishes a whole file
    for (NSString *k in j) {
        NSDictionary *e = j[k];
        if (![e isKindOfClass:NSDictionary.class] || ![e[@"fp"] isKindOfClass:NSString.class] || !e[@"value"]) continue;
        NSNumber *at = e[@"at"];
        if (![at isKindOfClass:NSNumber.class] || !isfinite(at.doubleValue)) continue;
        _entries[k] = @{ @"fp": e[@"fp"], @"at": [NSDate dateWithTimeIntervalSince1970:at.doubleValue], @"value": e[@"value"] };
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

- (void)saveNow {
    dispatch_sync(_queue, ^{ [self save]; });
}

/// Writes the cache now when it changed since the last write. Values that JSON cannot hold are left out.
- (void)save {
    if (!_persist) return;
    NSDictionary<NSString *, NSDate *> *changed;
    NSMutableDictionary *updates = [NSMutableDictionary new];
    @synchronized (self) {
        if (!_changed.count) return;
        _saveQueued = NO;
        ++_ticket;  // saveNow or saveIfDue may have beaten a timer
        _savedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        changed = [_changed copy];
        [_changed removeAllObjects];
        for (NSString *k in changed) {
            NSDictionary *e = _entries[k];
            if (e && [NSJSONSerialization isValidJSONObject:@[e[@"value"]]])
                updates[k] = @{@"fp": e[@"fp"], @"at": @([e[@"at"] timeIntervalSince1970]), @"value": e[@"value"]};
        }
    }
    NSString *path = self.path;
    BOOL ok = WithCacheLock(path, ^BOOL{
        // Merge only this writer's edits. An older process may have loaded before another writer
        // learned about a new worktree or invalidated a git status.
        NSMutableDictionary *out = [ReadCache(path) mutableCopy];
        if (!out) return NO;
        BOOL dirty = NO;
        for (NSString *key in changed) {
            NSDictionary *old = [out[key] isKindOfClass:NSDictionary.class] ? out[key] : nil;
            if ([old[@"at"] isKindOfClass:NSNumber.class] && [old[@"at"] doubleValue] > changed[key].timeIntervalSince1970) continue;
            NSDictionary *next = updates[key];
            if (!next && !out[key]) continue;
            if (self->_maxAge <= 0 && next && [old[@"fp"] isEqual:next[@"fp"]] && [old[@"value"] isEqual:next[@"value"]]) continue;
            out[key] = next;
            dirty = YES;
        }
        return !dirty || MMWriteCacheFile(path, [NSJSONSerialization dataWithJSONObject:out options:0 error:nil]);
    });
    @synchronized (self) {
        _saveFailures = ok ? 0 : _saveFailures + 1;
        if (!ok) {
            for (NSString *key in changed) if (!_changed[key]) _changed[key] = changed[key];
            [self saveSoon];
        }
    }
}

- (void)store:(id)value key:(NSString *)key fingerprint:(NSString *)fp {
    @synchronized (self) {
        [_pending removeObjectForKey:key];
        NSDictionary *old = _entries[key];
        if (!value && !old) return;
        if (_maxAge <= 0 && [old[@"fp"] isEqual:fp ?: @""] && [old[@"value"] isEqual:value]) return;
        NSDate *now = NSDate.date;
        _changed[key] = now;
        if (value) _entries[key] = @{ @"fp": fp ?: @"", @"at": now, @"value": value };
        else [_entries removeObjectForKey:key];
        [self saveSoon];
    }
}

- (id)valueFor:(NSString *)key fingerprint:(NSString *)fingerprint orCompute:(id (^)(void))work wait:(BOOL)wait {
    if (!key) return nil;
    NSDictionary *e;
    @synchronized (self) { e = _entries[key]; }
    BOOL fresh = e && [e[@"fp"] isEqualToString:fingerprint ?: @""] && (_maxAge <= 0 || -[e[@"at"] timeIntervalSinceNow] < _maxAge);
    if (fresh || !work) return e[@"value"];
    if (wait) {
        id v = work();
        [self store:v key:key fingerprint:fingerprint];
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
                    if (self->_pending[key] == pending) [self store:v key:key fingerprint:fp];
                }
            });
        }
    }
    return e[@"value"];
}

- (id)peek:(NSString *)key {
    @synchronized (self) { return key ? _entries[key][@"value"] : nil; }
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

- (void)setValue:(id)value for:(NSString *)key fingerprint:(NSString *)fingerprint {
    if (key) [self store:value key:key fingerprint:fingerprint];
}

- (void)drop:(NSString *)key {
    if (key) [self store:nil key:key fingerprint:nil];
}

- (void)forget:(NSSet<NSString *> *)liveKeys {
    @synchronized (self) {
        NSUInteger before = _entries.count;
        for (NSString *k in _entries.allKeys) if (![liveKeys containsObject:k]) {
            _changed[k] = NSDate.date;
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
