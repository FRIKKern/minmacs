// Quiet Observatory's read-only snapshot. No file access, sampling or action authority.
#import "MMObservatory.h"

NS_ASSUME_NONNULL_BEGIN

enum { MMHUDStateMaxBytes = 65535 };
MMHUDPhase MMHUDPhaseFromToken(id token);

@interface MMHUDRow : NSObject
@property (nonatomic, readonly) NSString *kind;
@property (nonatomic, readonly) uint64_t count;
- (instancetype)init NS_UNAVAILABLE;
@end

/// A single hud.state.v1 document. Unknown measurements are nil, distinct from zero and false.
@interface MMHUDState : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithData:(NSData *)data error:(NSError **)error;
/// Compact UTF-8 with sorted keys. The cursor compares the original bytes, including whitespace.
- (NSData *)canonicalJSON;

@property (nonatomic, readonly) NSString *host;
@property (nonatomic, readonly) NSString *run;
@property (nonatomic, readonly) uint64_t epoch, seq, ts;
@property (nonatomic, readonly) MMHUDPhase phase;
@property (nonatomic, readonly, nullable) NSNumber *cpuPct, *freeMiB, *battery;
@property (nonatomic, readonly) BOOL quiet;
@property (nonatomic, readonly) NSArray<MMHUDRow *> *rows;
@end

/// One cursor per host. Supply Unix and monotonic seconds (including sleep).
/// A rejected snapshot leaves the previous observation unchanged.
@interface MMHUDStateCursor : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithHost:(NSString *)host;
- (BOOL)acceptState:(MMHUDState *)state now:(uint64_t)now monotonicSec:(uint64_t)mono error:(NSError **)error;
@property (nonatomic, readonly) MMHUDFreshness freshness;
@end

NS_ASSUME_NONNULL_END
