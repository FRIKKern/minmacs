// Quiet Observatory host. Main thread only. The caller decides when to show and reload it.
#import "MMObservatoryView.h"

NS_ASSUME_NONNULL_BEGIN

/// Unrecognized or missing appearance matches use the light palette.
MMHUDMode MMObservatoryModeForAppearanceName(NSAppearanceName _Nullable name);

/// Build the hud.state.v1 path without file access. Return nil for a nil,
/// relative or NUL-containing home.
NSString * _Nullable MMObservatorySnapshotPathForHome(NSString * _Nullable home);

@interface MMObservatoryWindow : NSWindowController
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review;
@property (nonatomic, readonly) MMObservatoryView *observatory;

/// Every line remains selectable, including paths wider than the panel.
- (NSScrollView *)reviewDetails:(NSString *)details;

/// Reload the default snapshot for an absolute, NUL-free home. A nil or invalid home
/// clears the card and preserves the cursor without accessing the filesystem.
- (BOOL)reloadFromHome:(NSString * _Nullable)home now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim * _Nullable)reclaim
      completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion;

/// Read one hud.state.v1. The parent may contain links, but the file itself
/// must be a regular file, never a link. A failed read or rejected document
/// clears the visible card and preserves the cursor.
/// Only an enabled review press asks the caller to open review.
- (BOOL)reloadFromPath:(NSString *)path now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim * _Nullable)reclaim
      completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion;
@end

NS_ASSUME_NONNULL_END
