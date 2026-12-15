// The fact cache. Pattern P27 of SYNTHESIS.md section 1.3.
// Git facts, sizes and review fingerprints all use this one object.
#import <Foundation/Foundation.h>

/// P27. Values keyed by a subject and checked against a fingerprint, such as HEAD for git facts.
/// Starts from WF facts.json, keyed by HEAD, with LocoHost's read that returns stale now and fresh later.
/// A value whose fingerprint still matches is used until maxAge. With wait NO a miss returns the old value,
/// or nil, and computes in the background on the cache's own queue. With wait YES it computes now.
/// persist YES keeps the cache in Store/<name>.json across launches.
@interface MMFactCache<V> : NSObject
- (instancetype)initWithName:(NSString *)name maxAge:(NSTimeInterval)maxAge persist:(BOOL)persist;
@property (readonly, copy) NSString *name;
/// A persisted cache writes its file at most this often, 0 for a write 0.2 s after each burst of changes.
@property NSTimeInterval saveEvery;
/// Writes the file soon, once per burst of changes and at most every saveEvery. A failed write queues its own retry,
/// 5 s after one failure, doubling with each failure in a row up to 600 s, and back to normal after a write succeeds.
- (void)saveSoon;
/// Writes the file now when it changed and the last write is at least saveEvery old, or there was none, else soon.
/// After a failed write it never writes now: the retry keeps its longer wait.
- (void)saveIfDue;
/// Writes the file now when it changed since the last write, and returns once it is written. A process that exits
/// before a write saveSoon queued loses what it learned, so a cold CLI run calls this before it ends. Not on the
/// cache's own queue.
/// NO if edits still need to be written.
- (BOOL)saveNow;
- (V)valueFor:(NSString *)key fingerprint:(NSString *)fingerprint orCompute:(V (^)(void))work wait:(BOOL)wait;
/// The cached value whatever its fingerprint, or nil.
- (V)peek:(NSString *)key;
/// Read the value and its original observation time together when reusing part of a cached answer.
- (V)peek:(NSString *)key observedAt:(NSTimeInterval *)observedAt;
/// The subjects currently in the cache, including any read from disk.
- (NSArray<NSString *> *)keys;
/// YES when key has no value, or its value was made for another fingerprint.
- (BOOL)changed:(NSString *)key fingerprint:(NSString *)fingerprint;
/// Stores value for key now, made for fingerprint. nil removes the key.
- (void)setValue:(V)value for:(NSString *)key fingerprint:(NSString *)fingerprint;
/// Take editTime just before sampling so a later invalidation wins even if the sample finishes last.
- (NSTimeInterval)editTime;
- (void)setValue:(V)value for:(NSString *)key fingerprint:(NSString *)fingerprint observedAt:(NSTimeInterval)observedAt;
/// Removes key, so the next read computes it again. A persisted cache forgets it across launches too.
- (void)drop:(NSString *)key;
/// Drops every key not in liveKeys, so the cache does not grow with subjects that are gone.
- (void)forget:(NSSet<NSString *> *)liveKeys;
@end
