// Checks of the menu window that need an ordered-in window, issue #62. tools/render.m includes this file after
// render-window-look.m and uses its WelcomeHost, WelcomeWindow, WelcomeHit and WindowLists. It is not built on its own.
#import <objc/runtime.h>

#pragma mark In a window that is really ordered in

static NSView *ShownSettings(MMWindowView *v) {
    for (NSView *sub in v.subviews) if ([sub isKindOfClass:MMWindowSettingsView.class]) return sub;
    return nil;
}

// AppKit uses the current group's duration to drive the animator. Keep the requested duration and curve in a
// separate context so the fixture can check the fade's parameters while applying its targets without a display clock.
@interface RenderSettingsAnimation : NSAnimationContext
@property NSTimeInterval duration;
@property (strong) CAMediaTimingFunction *timingFunction;
@end

@implementation RenderSettingsAnimation
@synthesize duration = _duration, timingFunction = _timingFunction;
@end

static __weak MMWindowView *shownView;
static NSUInteger settingsCompletions;
static void (*originalSetShowsSettings)(MMWindowView *, SEL, BOOL);

static void RenderSettingsGroup(__unused id cls, __unused SEL cmd, void (^animate)(NSAnimationContext *), void (^complete)(void)) {
    MMWindowView *v = shownView;
    NSView *settings = ShownSettings(v), *main = WindowLists(v).firstObject.superview;
    NSView *incoming = v.showsSettings ? settings : main, *outgoing = v.showsSettings ? main : settings;
    CGFloat startY = NSMinY(incoming.frame), startAlpha = incoming.alphaValue, outgoingAlpha = outgoing.alphaValue;

    RenderSettingsAnimation *requested = [RenderSettingsAnimation new];
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0;
    animate(requested);
    [NSAnimationContext endGrouping];

    CGFloat endY = NSMinY(incoming.frame), endAlpha = incoming.alphaValue;
    Check(incoming && outgoing && !incoming.hidden && startY - endY == 6 && startAlpha == 0 && endAlpha == 1 &&
          outgoingAlpha == 0 && requested.duration == 0.3 && requested.timingFunction && complete,
          @"window transition: the arriving pane fades in and rises six points over 0.3 seconds",
          [NSString stringWithFormat:@"y %g to %g, alpha %g to %g, outgoing alpha %g, duration %g",
           startY, endY, startAlpha, endAlpha, outgoingAlpha, requested.duration]);
    // The production completion runs after the immediate press checks, even with no frames from WindowServer.
    if (complete) dispatch_async(dispatch_get_main_queue(), ^{ complete(); settingsCompletions++; });
}

static void RenderSetShowsSettings(MMWindowView *v, SEL cmd, BOOL on) {
    if (v != shownView) { originalSetShowsSettings(v, cmd, on); return; }
    Method group = class_getClassMethod(NSAnimationContext.class, @selector(runAnimationGroup:completionHandler:));
    IMP original = method_setImplementation(group, (IMP)RenderSettingsGroup);
    originalSetShowsSettings(v, cmd, on);
    method_setImplementation(group, original);
}

/// Order the fixture far off every screen so it takes the panel's animated path without appearing or taking input.
static NSWindow *ShownWindow(MMWindowView *v) {
    if (!originalSetShowsSettings) {
        Method setter = class_getInstanceMethod(MMWindowView.class, @selector(setShowsSettings:));
        originalSetShowsSettings = (void (*)(MMWindowView *, SEL, BOOL))method_setImplementation(setter, (IMP)RenderSetShowsSettings);
    }
    shownView = v;
    NSWindow *win = WelcomeWindow(v);
    v.wantsLayer = YES;
    win.ignoresMouseEvents = YES;
    [win setFrameOrigin:NSMakePoint(-30000, -30000)];
    [win orderBack:nil];
    return win;
}

static void Spin(NSTimeInterval seconds) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }

static NSArray<NSButton *> *Options(NSView *v) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSView *sub in v.subviews) {
        if ([NSStringFromClass(sub.class) isEqualToString:@"MMWindowOption"]) [out addObject:sub];
        [out addObjectsFromArray:Options(sub)];
    }
    return out;
}

/// What only shows in an ordered-in window: the turn to Settings, a close inside Start's guard, and a welcome that comes
/// after Settings was asked for. And the panel's hold for a window opened by a way to Settings.
static void WindowShownChecks(void) {
    NSRect frame = NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height);
    BOOL motion = !MMWindowReduceMotion();

    // Each turn holds both sides, then the arriving side takes presses.
    WelcomeHost *host = [WelcomeHost new];
    MMWindowView *v = [[MMWindowView alloc] initWithFrame:frame];
    v.host = host;
    NSWindow *win = ShownWindow(v);
    v.model = MMWindowFixture(@"removal");
    MMWindowDockView *dock = nil;
    for (NSView *sub in WindowLists(v).firstObject.superview.subviews) if ([sub isKindOfClass:MMWindowDockView.class]) dock = (MMWindowDockView *)sub;
    NSView *settings = ShownSettings(v);
    NSUInteger beforeTurn = settingsCompletions;
    v.showsSettings = YES;
    NSButton *option = nil;
    for (NSButton *o in Options(v)) if ([[o valueForKey:@"ownerID"] hasPrefix:@"rule:"]) { option = o; break; }
    BOOL heldOption = !MMWindowTakesPresses(option), heldFix = !MMWindowTakesPresses(dock.fix);
    [option performClick:nil]; [dock.fix performClick:nil];
    NSInteger during = host.rules + host.fixes;
    BOOL freeOption = SpinUntil(^BOOL {
        return (!motion || settingsCompletions > beforeTurn) && MMWindowTakesPresses(option) && dock.superview.hidden;
    });
    [option performClick:nil];
    Check(win.isVisible && option && dock && (!motion || (heldOption && heldFix)) && during == (motion ? 0 : 1) && freeOption && host.rules == (motion ? 1 : 2) && host.fixes == 0,
          @"window shown: while the window turns to Settings no rule's switch and no Fix Everything takes a press, and right after a switch does",
          [NSString stringWithFormat:@"visible %d, held %d %d, free %d, %ld during, %ld rules, %ld fixes", win.isVisible, heldOption, heldFix, freeOption, (long)during, (long)host.rules, (long)host.fixes]);
    // Back to the menu: the same hold, then Fix Everything takes its press.
    beforeTurn = settingsCompletions;
    v.showsSettings = NO;
    [dock.fix performClick:nil];
    NSInteger duringBack = host.fixes;
    BOOL freeFix = SpinUntil(^BOOL {
        return (!motion || settingsCompletions > beforeTurn) && MMWindowTakesPresses(dock.fix) && settings.hidden;
    });
    [dock.fix performClick:nil];
    Check(freeFix && duringBack == (motion ? 0 : 1) && host.fixes == (motion ? 1 : 2), @"window shown: turning back holds Fix Everything the same way, then lets it go",
          [NSString stringWithFormat:@"free %d, %ld during, %ld after", freeFix, (long)duringBack, (long)host.fixes]);
    [win close];

    // Start, the window closed inside the guard, opened again: the guard starts over, so no press runs a fix at once.
    host = [WelcomeHost new];
    v = [[MMWindowView alloc] initWithFrame:frame];
    v.host = host;
    win = ShownWindow(v);
    MMWindowModel *m = MMWindowFixture(@"busy");
    m.welcome = MMWindowFixture(@"welcome").welcome;
    v.model = m;
    v.welcomeView.arrival = 1;
    NSButton *start = v.welcomeView.controls.lastObject;
    NSRect at = start.frame;
    MMWindowWelcomeView *w = v.welcomeView;
    WelcomePress(WelcomeHit(v, at, w));
    [win orderOut:nil]; [v rest];                       // as the panel closes, at once: well inside the guard
    [v willOpen]; [win orderBack:nil]; [v opened];      // as it opens
    dock = nil;
    for (NSView *sub in WindowLists(v).firstObject.superview.subviews) if ([sub isKindOfClass:MMWindowDockView.class]) dock = (MMWindowDockView *)sub;
    NSView *hit = WelcomeHit(v, at, w);
    WelcomePress(hit); [dock.fix performClick:nil];
    NSInteger early = host.fixes;
    BOOL there = !dock.superview.hidden && dock.superview.alphaValue == 1 && !v.showsWelcome;
    SpinUntil(^BOOL { return WelcomeHit(v, dock.fix.frame, dock) == dock.fix; });
    WelcomePress(WelcomeHit(v, dock.fix.frame, dock));
    Check(host.starts == 1 && there && early == 0 && host.fixes == 1,
          @"window shown: closed inside the guard after Start and opened again, the menu is there and takes no press until the guard has run from the opening",
          [NSString stringWithFormat:@"%ld starts, there %d, %ld at once, %ld after", (long)host.starts, there, (long)early, (long)host.fixes]);
    [win close];

    // Settings asked for, then a welcome model: Settings is hidden at once, with nothing fading under the welcome.
    v = [[MMWindowView alloc] initWithFrame:frame];
    win = ShownWindow(v);
    beforeTurn = settingsCompletions;
    v.showsSettings = YES;
    settings = ShownSettings(v);
    BOOL was = settings && !settings.hidden && v.showsSettings;
    MMWindowModel *bare = [MMWindowModel new];
    bare.welcome = MMWindowFixture(@"welcome").welcome;
    v.model = bare;
    BOOL atOnce = settings.hidden && !v.showsSettings && v.showsWelcome;
    BOOL completed = !motion || SpinUntil(^BOOL { return settingsCompletions > beforeTurn; });
    Check(was && atOnce && completed && settings.hidden && settings.alphaValue == 1 && v.showsWelcome, @"window shown: a welcome that comes while Settings shows hides Settings at once, and it stays hidden",
          [NSString stringWithFormat:@"was %d, at once %d, completed %d, hidden %d", was, atOnce, completed, settings.hidden]);
    [win close];

    // A window opened by a way to Settings is held open for a moment, and a close ends the hold.
    MMWindowPanel *panel = [[MMWindowPanel alloc] initWithHost:nil];
    BOOL before = panel.held;
    [panel holdOpen:0.2];
    BOOL during2 = panel.held;
    SpinUntil(^BOOL { return !panel.held; });
    BOOL after = panel.held;
    [panel holdOpen:5]; [panel close];
    Check(!before && during2 && !after && !panel.held && !panel.isOpen, @"window shown: the panel's hold lasts as long as asked and no longer", [NSString stringWithFormat:@"%d %d %d", before, during2, after]);
}

