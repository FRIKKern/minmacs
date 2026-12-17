// Quiet Observatory. Caller-driven on the main thread, with no sampling or clock.
#import "MMObservatoryHUD.h"

NS_ASSUME_NONNULL_BEGIN

/// The exact text and review affordance shown for one immutable presenter card.
/// Formatting and review gating require no AppKit objects.
@interface MMObservatoryHUDCard : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithCard:(MMObservatoryCard *)card;
@property (nonatomic, readonly) NSString *title, *summary, *banner;
@property (nonatomic, readonly) NSArray<NSString *> *rows;
@property (nonatomic, readonly) BOOL reviewEnabled;
- (void)requestReview:(void (^)(void))review;
@end

/// One host per view. The callback opens review only, never performs an action.
@interface MMObservatoryView : NSView
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review;
@property (nonatomic, readonly) MMObservatoryHUDCard *card;

/// Supply the same clocks and optional matching inventory as MMObservatoryHUD.
/// A rejected snapshot returns NO and replaces the visible card with unavailable.
- (BOOL)presentData:(NSData *)data now:(uint64_t)now monotonicSec:(uint64_t)mono
            reclaim:(const MMHUDReclaim * _Nullable)reclaim
   completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion;
@end

NS_ASSUME_NONNULL_END
