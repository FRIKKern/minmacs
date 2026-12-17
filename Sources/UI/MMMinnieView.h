// The Quiet Observatory face. Main-thread view, no sampling or clock.
#import <AppKit/AppKit.h>
#import "MMObservatory.h"

/// The presenter can suppress motion in addition to the system preference.
@protocol MMMinnieDisplaying <NSObject>
- (void)showMood:(MMMinnieMood)mood reduceMotion:(BOOL)reduceMotion;
@end

/// Square at one of the point sizes supported by MMMinnieStitches.
@interface MMMinnieView : NSView <MMMinnieDisplaying>
- (void)showFreshness:(MMHUDFreshness)freshness cleanable:(BOOL)cleanable completedReceipt:(BOOL)completed;
@end

/// Core Graphics images in display order, last one held. Only waking has
/// intermediate frames. No window or workspace required. Empty for unsupported sizes.
NSArray *MMMinnieFaceFrames(NSUInteger points, MMMinnieMood from, MMMinnieMood to, BOOL reduceMotion);
