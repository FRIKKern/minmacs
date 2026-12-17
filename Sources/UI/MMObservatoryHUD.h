// A caller-driven Quiet Observatory card. No sampling, clock or action authority.
#import "MMHUDState.h"
#import "MMMinnieView.h"

NS_ASSUME_NONNULL_BEGIN

/// Optional inventory facts from the same pulse as the HUD snapshot.
/// Age is measured at publication, UINT64_MAX when unknown. Rows never imply cleanability.
typedef struct {
    uint64_t ageSec;
    BOOL dirty, cleanable;
} MMHUDReclaim;

@interface MMObservatoryCard : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Summary and ordered rows remain visible while read-only. Expiry or error clears them.
@property (nonatomic, readonly, nullable) MMHUDState *state;
@property (nonatomic, readonly, nullable) NSError *error;
@property (nonatomic, readonly) MMHUDFreshness freshness;
@property (nonatomic, readonly) NSString *phaseLabel, *cpuLabel, *freeSpaceLabel;
@property (nonatomic, readonly) NSString *pulseNotice, *estimateNotice;
@property (nonatomic, readonly) BOOL canReview;
@property (nonatomic, readonly) MMMinnieMood mood;
@end

/// Main thread. One cursor per host. The caller owns the Minnie view.
@interface MMObservatoryHUD : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithHost:(NSString *)host minnie:(id<MMMinnieDisplaying>)minnie;
@property (nonatomic, readonly) MMObservatoryCard *card;

/// Supply Unix and continuous monotonic seconds on each presentation, including
/// replays after sleep. Pass NULL without matching inventory. A rejected update
/// presents an unavailable card with the error and leaves the cursor intact.
- (BOOL)presentData:(NSData *)data now:(uint64_t)now monotonicSec:(uint64_t)mono
            reclaim:(const MMHUDReclaim * _Nullable)reclaim
   completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion;
@end

NS_ASSUME_NONNULL_END
