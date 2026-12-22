// The account of the disk in the released app, for test/shell/released-disk.sh: Sources built as build.sh builds the shipped
// binary, with MM_APP_PULSE_OBJECT and without MM_TESTS. It launches the shell headless, lets the app's own timer measure a
// made-up volume, and opens Observatory off screen through the icon's own click, so a released app that does not measure
// or does not show the line fails here.
//   released-disk measure <volume>   the first launch: nothing measured, then measured, then shown
//   released-disk quit <volume>      the process ends inside a walk
//   released-disk ways <volume>      every way to quit asks once, and no other link does
//   released-disk leave <volume>     minmacs://quit, with the window open and a walk that does not end
//   released-disk again <volume>     a later launch, with the app's own five minutes: the saved walk shows at once
//   released-disk cli <volume>       `minmacs status` and `minmacs clutter disk` with no app to answer
#import "Core/MMCore.h"
#import "Core/MMStabilization.h"
#import "Core/MMPace.h"
#import "Core/Know/MMDiskAccount.h"
#import "CLI/MMCLI.h"
#import "Shell/MMShell.h"
#import "UI/MMObservatoryWindow.h"
#import <libproc.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#ifdef MM_TESTS
#error The released app has no MM_TESTS
#endif
#ifndef MM_APP_PULSE_OBJECT
#error This checks the released variant
#endif

@interface MMShell (MMReleasedDisk)
@property BOOL headless;
@property (readonly) MMObservatoryWindow *observatoryWindow;
- (void)launch;
- (void)prepareObservatory;
- (void)clickObservatory:(NSButton *)button;
- (NSMenu *)observatoryMenu;
@end

@interface MMOffscreen : MMShell
@end
@implementation MMOffscreen
- (void)orderObservatory:(id)sender {}                  // the real panel, never ordered on screen
- (void)updateObservatorySymbol:(NSString *)symbol label:(NSString *)label {}
@end

static void Swap(Class c, SEL sel, id block) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { fprintf(stderr, "no method %s\n", sel_getName(sel)); exit(91); }
    method_setImplementation(m, imp_implementationWithBlock(block));
}
static void Never(Class c, SEL sel) {
    Swap(c, sel, ^(id me) { fprintf(stderr, "the released app called %s\n", sel_getName(sel)); _exit(101); });
}
static BOOL Until(NSTimeInterval seconds, BOOL (^ready)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!ready() && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return ready();
}

static BOOL Press(NSWindow *window, NSString *key, NSEventModifierFlags flags) {
    return [window performKeyEquivalent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:0 windowNumber:0 context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:12]];
}

/// Every way to quit, counted in place of ending the process.
static void Ways(MMOffscreen *shell) {
    __block int asked = 0;
    __block BOOL front = NO;
    Swap(NSApplication.class, @selector(terminate:), ^(id me, id sender) { asked++; });
    Swap(NSWindow.class, @selector(isKeyWindow), ^BOOL(id me) { return front; });
    int (^since)(void) = ^int { int n = asked; asked = 0; return n; };

    NSMutableArray *urls = [NSMutableArray new];
    for (NSString *link in @[@"minmacs://quit/now", @"minmacs://quit?x=1", @"minmacs://quit#x", @"minmacs://quit:1", @"minmacs://me@quit",
                             @"minmacs://quitter", @"minmacs://minmacs/quit", @"minmacs://locohost/quit", @"locohost://quit", @"insomnia://quit",
                             @"minmacs://login-on", @"minmacs://login-off", @"minmacs://run", @"minmacs://run-now", @"minmacs://restore",
                             @"minmacs://ask?q=quit", @"minmacs://workforest/clean-up", @"locohost://close-idle", @"https://quit"])
        [urls addObject:[NSURL URLWithString:link]];
    [shell application:NSApp openURLs:urls];
    printf("others links=%lu quit=%d window=%d\n", (unsigned long)urls.count, since(), shell.observatoryWindow != nil);
    [shell application:NSApp openURLs:@[[NSURL URLWithString:@"minmacs://quit"]]];
    printf("link quit=%d\n", since());

    NSMenu *menu = shell.observatoryMenu;
    NSMutableArray *titles = [NSMutableArray new];
    for (NSMenuItem *i in menu.itemArray) [titles addObject:i.separatorItem ? @"-" : i.title];
    NSMenuItem *last = menu.itemArray.lastObject;
    [NSApp sendAction:last.action to:last.target from:last];
    printf("menu %s key=%s%s enabled=%d quit=%d\n", [titles componentsJoinedByString:@"|"].UTF8String,
           last.keyEquivalentModifierMask == NSEventModifierFlagCommand ? "cmd-" : "", last.keyEquivalent.UTF8String, last.enabled, since());

    [shell clickObservatory:[NSButton new]];
    NSWindow *window = shell.observatoryWindow.window;
    Press(window, @"q", NSEventModifierFlagCommand);
    int behind = since();
    front = YES;
    Press(window, @"q", 0);
    Press(window, @"q", NSEventModifierFlagCommand | NSEventModifierFlagOption);
    Press(window, @"w", NSEventModifierFlagCommand);
    int others = since();
    BOOL took = Press(window, @"q", NSEventModifierFlagCommand);
    printf("keys behind=%d others=%d took=%d quit=%d\n", behind, others, took, since());
}

static atomic_bool gInside;

/// The real quit, by the link, while the walk stands still and the window is open. It never returns.
static void Leave(MMOffscreen *shell) {
    NSApp.delegate = shell;
    [shell clickObservatory:[NSButton new]];
    BOOL shown = Until(10, ^BOOL { return MMDiskAccount.published != nil; });
    MMDiskAccountMeasureNow();
    BOOL walking = Until(30, ^BOOL { return atomic_load(&gInside); });
    printf("before window=%d disk=%d pace=%d walking=%d\n", shell.observatoryWindow != nil, shown, MMPaceRunning(), walking);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    atexit_b(^{
        BOOL soon = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - t0 < 5 * NSEC_PER_SEC;
        printf("after window=%d disk=%d pace=%d soon=%d\n", shell.observatoryWindow != nil, MMDiskAccount.published != nil, MMPaceRunning(), soon);
    });
    [shell application:NSApp openURLs:@[[NSURL URLWithString:@"minmacs://quit"]]];
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc != 3 || MMLegacyEffectsAllowed()) return 64;
    NSString *mode = @(argv[1]), *volume = @(argv[2]);
    if (![NSHomeDirectory() hasPrefix:[volume stringByAppendingString:@"/"]] || ![MMSupportDir() hasPrefix:NSHomeDirectory()]) return 90;
    // The app's own answers, before any of them is replaced: no test home reads the disk, and nothing walks for 5 minutes.
    printf("own every=%.0f volume=%s\n", MMDiskAccount.every, MMDiskAccount.volume.UTF8String ?: "none");
    Class meta = object_getClass(MMDiskAccount.class);
    Swap(meta, @selector(volume), ^NSString *(id me) { return volume; });
    // A volume that says it uses 140 GB, so all but the small files here is out of sight.
    __block uint64_t grown = 0;
    Swap(meta, @selector(readVolume:into:), ^BOOL(id me, NSString *path, MMDiskReading *out) {
        *out = (MMDiskReading){ (140ull << 30) + grown, 14ull << 30, 20ull << 30, 500ull << 30 };
        return [path isEqualToString:volume];
    });
    if ([mode isEqualToString:@"cli"]) {                  // the CLI beside the app: it has no app to ask and never walks
        Swap(NSClassFromString(@"MMDiskWalker"), NSSelectorFromString(@"walk:length:depth:part:split:"), ^(id me) { _exit(104); });
        MMRegisterBuiltInExperts();                       // as main does for a verb; the app alone never registers them
        const char *status[] = {"minmacs", "status"}, *disk[] = {"minmacs", "clutter", "disk"};
        int r = MMRunCLI(2, status);
        return MMRunCLI(3, disk) || r;
    }
    if (![mode isEqualToString:@"again"]) Swap(meta, @selector(every), ^NSTimeInterval(id me) { return 2; });
    // Nothing else of MMCoreStart.
    Never(MMClutterCatalog.class, @selector(start));
    Never(MMClutterCatalog.class, @selector(scanDueWithin:));
    Never(MMReviewBroker.class, @selector(wake:expert:));
    Never(MMGraph.class, @selector(start));
    Never(MMGraph.class, @selector(rebuild:));
    Never(MMSenses.class, @selector(start));
    Never(MMHistory.class, @selector(start));
    Never(MMLog.class, @selector(append:rid:expert:subject:state:body:));
    __block int walks = 0;
    Class walker = NSClassFromString(@"MMDiskWalker");
    SEL walk = NSSelectorFromString(@"walk:length:depth:part:split:");
    BOOL quits = [mode isEqualToString:@"quit"], leaves = [mode isEqualToString:@"leave"];
    IMP was = method_getImplementation(class_getInstanceMethod(walker, walk));
    Swap(walker, walk, ^(id me, int fd, size_t len, int depth, id part, BOOL split) {
        if (!depth) { walks++; if (NSThread.isMainThread || qos_class_self() > QOS_CLASS_UTILITY) _exit(102); }
        if (quits && depth) _exit(0);
        if (leaves) { atomic_store(&gInside, true); sleep(80); }   // it looks at no stop, as in a folder that does not answer
        ((void (*)(id, SEL, int, size_t, int, id, BOOL))was)(me, walk, fd, len, depth, part, split);
    });

    [NSApplication sharedApplication];
    MMOffscreen *shell = [MMOffscreen new];
    shell.headless = YES;
    [shell launch];
    if (quits) { MMDiskAccountMeasureNow(); Until(30, ^BOOL { return NO; }); return 103; }
    [shell prepareObservatory];
    if ([mode isEqualToString:@"ways"]) { Ways(shell); return 0; }
    if (leaves) { Leave(shell); return 105; }
    [shell clickObservatory:[NSButton new]];
    MMObservatoryView *view = shell.observatoryWindow.observatory;
    if (!view) return 93;
    NSString *(^shown)(void) = ^NSString *{
        NSTextField *line = [view valueForKey:@"disk"], *why = [view valueForKey:@"diskWhy"];
        return line.hidden ? @"nothing" : [NSString stringWithFormat:@"%@ | %@", line.stringValue, why.stringValue];
    };
    if ([mode isEqualToString:@"measure"]) {
        Until(10, ^BOOL { return ![shown() isEqual:@"nothing"]; });
        printf("first %s\n", shown().UTF8String);
    }
    Until(30, ^BOOL { return [shown() hasPrefix:@"Ca. "]; });
    printf("then %s\n", shown().UTF8String);
    if ([mode isEqualToString:@"measure"]) {
        grown = 300ull << 30;
        Until(20, ^BOOL { return [shown() containsString:@"kommet til"]; });
        printf("grown %s\n", shown().UTF8String);
    }
    pid_t children[8];
    printf("walks=%d core=%d children=%d\n", walks, MMCoreRunning(),
           proc_listchildpids(getpid(), children, sizeof children));
    [shell.observatoryWindow close];
    return 0;
} }
