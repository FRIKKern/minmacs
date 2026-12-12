// MMFactCache, pattern P27. It starts from WorkForest's facts.json, keyed by HEAD, and LocoHost's LHIntel read,
// which returns the old answer now and computes a fresh one in the background.
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"

@implementation MMFactCache {
    NSTimeInterval _maxAge;
    BOOL _persist;
    NSMutableDictionary<NSString *, NSDictionary *> *_entries;   // key: {fp, at, value}
    NSMutableDictionary<NSString *, NSObject *> *_pending;
    dispatch_queue_t _queue;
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
        if (persist) [self load];
    }
    return self;
}

- (NSString *)path { return [MMSupportDir() stringByAppendingPathComponent:[_name stringByAppendingPathExtension:@"json"]]; }

- (void)load {
    NSData *d = MMReadPlain(self.path, 256u * 1024 * 1024, MMPlainWhole);
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) return;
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
    @synchronized (self) {
        if (!_persist || _saveQueued) return;
        _saveQueued = YES;
        double since = _savedAt ? (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _savedAt) / 1e9 : 1e9;
        if (self.saveEvery > 0) wait = MAX(wait, self.saveEvery - since);
        // 5 s after one failed write, doubling with each failure in a row, at most 10 minutes.
        if (_saveFailures) wait = MAX(wait, MIN(5.0 * (double)(1ULL << MIN(_saveFailures - 1, (NSUInteger)7)), 600.0));
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), _queue, ^{ [self save]; });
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
    NSMutableDictionary *out = [NSMutableDictionary new];
    @synchronized (self) {
        if (!_saveQueued) return;
        _saveQueued = NO;
        _savedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (NSString *k in _entries) {
            NSDictionary *e = _entries[k];
            if (![NSJSONSerialization isValidJSONObject:@[e[@"value"]]]) continue;
            out[k] = @{ @"fp": e[@"fp"], @"at": @([e[@"at"] timeIntervalSince1970]), @"value": e[@"value"] };
        }
    }
    BOOL ok = [[NSJSONSerialization dataWithJSONObject:out options:0 error:nil] writeToFile:self.path atomically:YES];
    @synchronized (self) { _saveFailures = ok ? 0 : _saveFailures + 1; }
    // A failed write is tried again, so the changes do not wait for the next one to reach the disk.
    if (!ok) [self saveSoon];
}

- (void)store:(id)value key:(NSString *)key fingerprint:(NSString *)fp {
    @synchronized (self) {
        [_pending removeObjectForKey:key];
        if (value) _entries[key] = @{ @"fp": fp ?: @"", @"at": NSDate.date, @"value": value };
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
    if (!key) return;
    @synchronized (self) {
        [_pending removeObjectForKey:key];
        if (!_entries[key]) return;
        [_entries removeObjectForKey:key];
        [self saveSoon];
    }
}

- (void)forget:(NSSet<NSString *> *)liveKeys {
    @synchronized (self) {
        NSUInteger before = _entries.count;
        for (NSString *k in _entries.allKeys) if (![liveKeys containsObject:k]) [_entries removeObjectForKey:k];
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
