// Drive Welcome's AppKit animation groups on main, even when WindowServer is producing no frames.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

@interface MMFixtureWelcomeAnimation : NSAnimationContext
@property NSTimeInterval duration;
@end

@implementation MMFixtureWelcomeAnimation
@synthesize duration = _duration;
@end

static void MMFixtureWelcomeGroup(__unused id cls, __unused SEL cmd,
                                  void (^animate)(NSAnimationContext *), dispatch_block_t complete) {
    // Record the requested duration separately so the animator applies its targets with a zero-duration group.
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0;
    animate([MMFixtureWelcomeAnimation new]);
    [NSAnimationContext endGrouping];
    // The first completion runs the next group. The second schedules the real Start guard.
    if (complete) complete();
}

static void MMFixtureStartWelcome(dispatch_block_t press) {
    Method group = class_getClassMethod(NSAnimationContext.class, @selector(runAnimationGroup:completionHandler:));
    IMP original = method_setImplementation(group, (IMP)MMFixtureWelcomeGroup);
    @try {
        press();
    } @finally {
        method_setImplementation(group, original);
    }
}
