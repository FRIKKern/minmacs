// Quiet Observatory. Caller-driven on the main thread, with no sampling or clock.
#import "MMObservatoryHUD.h"

NS_ASSUME_NONNULL_BEGIN

/// The exact text and review affordance shown for one immutable presenter card.
/// Formatting and review gating require no AppKit objects.
@interface MMObservatoryHUDCard : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWaitingForPulse;
- (instancetype)initWithCard:(MMObservatoryCard *)card;
/// A validated local pulse is authoritative. Counts and power require a matching HUD.
/// Neither counts nor an estimate constitute a verified review list.
- (instancetype)initWithPulse:(nullable NSDictionary *)pulse state:(nullable MMHUDState *)state
                          age:(uint64_t)age kept:(NSArray<NSString *> *)kept;
@property (nonatomic, readonly) NSString *title, *summary, *banner;
@property (nonatomic, readonly) NSArray<NSString *> *rows;
@property (nonatomic, readonly) BOOL reviewEnabled;
@property (nonatomic, readonly) BOOL underPressure;
- (instancetype)initWithPulse:(nullable NSDictionary *)pulse state:(nullable MMHUDState *)state
                          age:(uint64_t)age kept:(NSArray<NSString *> *)kept canFix:(BOOL)canFix;
- (void)requestReview:(void (^)(void))review;
@end

/// One host per view. The callback opens review only, never performs an action.
@interface MMObservatoryView : NSView
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review;
@property (nonatomic, readonly) MMObservatoryHUDCard *card;
@property (nonatomic, copy, nullable) void (^onQuiet)(BOOL quiet);
@property (nonatomic, copy, nullable) void (^onChoice)(NSString *identifier, BOOL undo);
- (void)showChoices:(NSArray<NSDictionary *> *)choices returns:(NSArray<NSDictionary *> *)returns
             notice:(NSString *)notice;
- (void)showStatus:(MMObservatoryHUDCard *)card quiet:(BOOL)quiet canToggle:(BOOL)canToggle;

/// The volume reading and the settings shortcut do not require a pulse or a completed walk.
@property (nonatomic, copy, nullable) void (^onFullDiskAccess)(void);
- (void)showDisk:(nullable NSString *)line why:(nullable NSString *)why
       freeBytes:(nullable NSNumber *)freeBytes needsFullDiskAccess:(BOOL)denied;

/// Each cause of the space the disk line speaks of, apart: [{title, lines}], first in the list. command is offered for
/// copying and never run here, and note is shown once it is copied. Empty and nil take both away.
- (void)showExplanation:(NSArray<NSDictionary *> *)sections command:(nullable NSString *)command note:(nullable NSString *)note;
/// Puts the command where the person can paste it. NO when that failed.
@property (nonatomic, copy, nullable) BOOL (^onCopyCommand)(NSString *command);

/// When the index was last updated, with the button that updates it. The button waits while an update runs.
@property (nonatomic, copy, nullable) void (^onRefreshIndex)(void);
- (void)showIndex:(NSString *)words updating:(BOOL)updating;

/// Supply the same clocks and optional matching inventory as MMObservatoryHUD.
/// A rejected snapshot returns NO and replaces the visible card with unavailable.
- (BOOL)presentData:(NSData *)data now:(uint64_t)now monotonicSec:(uint64_t)mono
            reclaim:(const MMHUDReclaim * _Nullable)reclaim
   completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion;
@end

NS_ASSUME_NONNULL_END
