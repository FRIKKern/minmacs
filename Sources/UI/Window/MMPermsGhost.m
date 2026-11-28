// The ghost of the icon, MMPermsUI.h: it shows the drag the person is asked to make. A faint copy of the icon, with
// the pointer on it, lifts off the panel's icon, travels in a soft arc into System Settings' list, and fades and
// shrinks a little as it lands, then waits and starts again. Layer animations only, in a window of its own that takes
// no clicks and sits over both windows, so no timer runs and nothing in System Settings is touched.
// Core Animation's classes are looked up by name, as MMWindowMotion.m does, so the render tool links Cocoa alone.
#import <QuartzCore/QuartzCore.h>
#import "UI/Window/MMPermsParts.h"

static const NSTimeInterval kCycle = 3.4;          // one trip and its rest
static const CGFloat kGhost = 72;                  // the ghost's size as it leaves, in points

NSPoint MMPermsGhostTarget(NSRect s) {
    // System Settings has its sidebar at the left, about a fifth of its width, and the pane's list beside it.
    CGFloat sidebar = MIN(260, s.size.width * 0.3);
    return NSMakePoint(round(NSMinX(s) + sidebar + (s.size.width - sidebar) * 0.5), round(NSMaxY(s) - s.size.height * 0.42));
}

@implementation MMPermsGhost {
    NSPanel *_window;
}

- (BOOL)playing { return _window != nil; }

- (void)stop {
    [_window orderOut:nil];
    _window = nil;
}

static CGFloat Smooth(CGFloat t) { return t * t * (3 - 2 * t); }

- (void)playFrom:(NSRect)from to:(NSPoint)to image:(NSImage *)image {
    [self stop];
    if (NSIsEmptyRect(from) || !image) return;
    NSPoint start = NSMakePoint(NSMidX(from), NSMidY(from));
    NSRect span = NSInsetRect(NSUnionRect(NSMakeRect(start.x, start.y, 1, 1), NSMakeRect(to.x, to.y, 1, 1)), -kGhost * 1.2, -kGhost * 1.6);
    NSPanel *w = [[NSPanel alloc] initWithContentRect:span styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO; w.opaque = NO; w.backgroundColor = NSColor.clearColor; w.hasShadow = NO;
    w.ignoresMouseEvents = YES;
    w.level = NSFloatingWindowLevel + 1;
    w.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSView *v = w.contentView;
    v.wantsLayer = YES;
    CGFloat scale = w.backingScaleFactor ?: 2;

    CALayer *carrier = [(Class)NSClassFromString(@"CALayer") layer];
    carrier.bounds = CGRectMake(0, 0, kGhost, kGhost);
    carrier.opacity = 0;
    CALayer *ghost = [(Class)NSClassFromString(@"CALayer") layer];
    ghost.frame = carrier.bounds;
    NSRect px = NSMakeRect(0, 0, kGhost * scale, kGhost * scale);
    ghost.contents = (__bridge id)[image CGImageForProposedRect:&px context:nil hints:nil];
    ghost.contentsScale = scale;
    ghost.shadowOpacity = 0.35; ghost.shadowRadius = 8; ghost.shadowOffset = CGSizeMake(0, -3);
    [carrier addSublayer:ghost];
    // The pointer on the ghost's lower right, as a hand that carries it.
    NSImage *arrow = NSCursor.arrowCursor.image;
    CALayer *pointer = [(Class)NSClassFromString(@"CALayer") layer];
    NSRect apx = NSMakeRect(0, 0, arrow.size.width * scale, arrow.size.height * scale);
    pointer.contents = (__bridge id)[arrow CGImageForProposedRect:&apx context:nil hints:nil];
    pointer.contentsScale = scale;
    pointer.frame = CGRectMake(kGhost * 0.55, kGhost * 0.3 - arrow.size.height, arrow.size.width, arrow.size.height);
    [carrier addSublayer:pointer];
    [v.layer addSublayer:carrier];

    // The trip: a soft arc that rises a little, eased at both ends, sampled into points the layer passes through.
    NSPoint a = NSMakePoint(start.x - span.origin.x, start.y - span.origin.y), b = NSMakePoint(to.x - span.origin.x, to.y - span.origin.y);
    NSPoint c = NSMakePoint((a.x + b.x) / 2, MAX(a.y, b.y) + 40);
    NSMutableArray *points = [NSMutableArray new], *times = [NSMutableArray new];
    const CGFloat leave = 0.1, land = 0.58;
    [points addObject:[NSValue valueWithPoint:a]]; [times addObject:@0];
    for (NSInteger k = 0; k <= 24; k++) {
        CGFloat t = Smooth(k / 24.0), u = 1 - t;
        NSPoint p = NSMakePoint(u * u * a.x + 2 * u * t * c.x + t * t * b.x, u * u * a.y + 2 * u * t * c.y + t * t * b.y);
        [points addObject:[NSValue valueWithPoint:p]];
        [times addObject:@(leave + (land - leave) * k / 24.0)];
    }
    [points addObject:[NSValue valueWithPoint:b]]; [times addObject:@1];
    CAKeyframeAnimation *move = [(Class)NSClassFromString(@"CAKeyframeAnimation") animationWithKeyPath:@"position"];
    move.values = points; move.keyTimes = times;
    CAKeyframeAnimation *fade = [(Class)NSClassFromString(@"CAKeyframeAnimation") animationWithKeyPath:@"opacity"];
    fade.values = @[@0, @0.9, @0.9, @0, @0]; fade.keyTimes = @[@0, @(leave), @(land), @0.74, @1];
    CAKeyframeAnimation *shrink = [(Class)NSClassFromString(@"CAKeyframeAnimation") animationWithKeyPath:@"transform.scale"];
    shrink.values = @[@1, @1, @0.82, @0.6, @0.6]; shrink.keyTimes = @[@0, @(leave), @(land), @0.74, @1];
    CAAnimationGroup *trip = [(Class)NSClassFromString(@"CAAnimationGroup") animation];
    trip.animations = @[move, fade, shrink];
    trip.duration = kCycle; trip.repeatCount = HUGE_VALF;
    trip.removedOnCompletion = NO;
    carrier.position = a;
    [carrier addAnimation:trip forKey:@"trip"];
    [w orderFrontRegardless];
    _window = w;
}

@end
