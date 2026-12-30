// The account of the disk in the released app, for test/shell/released-disk.sh: Sources built as build.sh builds the shipped
// binary, with MM_APP_PULSE_OBJECT and without MM_TESTS. It launches the shell headless, lets the app's own timer measure a
// made-up volume, and opens Observatory off screen through the icon's own click, so a released app that does not measure
// or does not show the line fails here.
//   released-disk measure <volume>   the first launch: nothing measured, then measured, then shown
//   released-disk quit <volume>      the process ends inside a walk
//   released-disk again <volume>     a later launch, with the app's own five minutes: the saved walk shows at once
//   released-disk focus <volume>     the person comes back from System Settings, with the access given and then taken away
//   released-disk index <volume>     no index yet: the person presses for one, and copies the command for Terminal
//   released-disk aged <volume>      an old index: it waits for Full Disk Access, then is updated with no press
//   released-disk broken <volume>    no index yet, and with RD_WORKER_FAILS the walk for checkouts gives no answer
//   released-disk shut <volume>      one of the project folders cannot be read
//   released-disk _walk              the app's own worker, which it starts as its own binary
//   released-disk lost <volume>      the checkouts cannot be found: a press leaves the index as it was
//   released-disk cli <volume>       `minmacs status` and `minmacs clutter disk` with no app to answer
#import "Core/MMCore.h"
#import "Core/MMStabilization.h"
#import "Core/Know/MMClutterIndex.h"
#import "Core/Know/MMDiskAccount.h"
#import "Core/Runtime/MMWorker.h"
#import "CLI/MMCLI.h"
#import "Shell/MMShell.h"
#import "Shell/MMPermsController.h"
#import "UI/MMObservatoryWindow.h"
#import <libproc.h>
#import <objc/runtime.h>
#include <stdatomic.h>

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
@property (readonly) NSPasteboard *commandPasteboard;
@end

@interface MMOffscreen : MMShell
@end
@implementation MMOffscreen
- (void)orderObservatory:(id)sender {}                  // the real panel, never ordered on screen
- (void)updateObservatorySymbol:(NSString *)symbol label:(NSString *)label {}
- (NSPasteboard *)commandPasteboard {                   // never the person's clipboard
    static NSPasteboard *board;
    if (!board) board = [NSPasteboard pasteboardWithUniqueName];
    return board;
}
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

static NSSet<NSNumber *> *Children(void) {
    pid_t pids[64];
    int n = proc_listchildpids(getpid(), pids, sizeof pids);
    NSMutableSet *out = [NSMutableSet new];
    for (int i = 0; i < n && i < 64; i++) [out addObject:@(pids[i])];
    return out;
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc == 2 && !strcmp(argv[1], "_walk")) return getenv("RD_WORKER_FAILS") ? 64 : MMWorkerChildMain();
    if (argc != 3 || MMLegacyEffectsAllowed()) return 64;
    NSString *mode = @(argv[1]), *volume = @(argv[2]);
    if (![NSHomeDirectory() hasPrefix:[volume stringByAppendingString:@"/"]] || ![MMSupportDir() hasPrefix:NSHomeDirectory()]) return 90;
    // The app's own answers, before any of them is replaced: no test home reads the disk, and nothing walks for 5 minutes.
    printf("own every=%.0f volume=%s\n", MMDiskAccount.every, MMDiskAccount.volume.UTF8String ?: "none");
    Class meta = object_getClass(MMDiskAccount.class);
    Swap(meta, @selector(volume), ^NSString *(id me) { return volume; });
    // A volume that says it uses 140 GB, so all but the small files here is out of sight.
    static _Atomic(uint64_t) grown = 0, available = 20ull << 30;
    Swap(meta, @selector(readVolume:into:), ^BOOL(id me, NSString *path, MMDiskReading *out) {
        *out = (MMDiskReading){ (140ull << 30) + grown, 14ull << 30, available, 500ull << 30 };
        return [path isEqualToString:volume];
    });
    if ([mode isEqualToString:@"cli"]) {                  // the CLI beside the app: it has no app to ask and never walks
        Swap(NSClassFromString(@"MMDiskWalker"), NSSelectorFromString(@"walk:length:depth:part:split:"), ^(id me) { _exit(104); });
        MMRegisterBuiltInExperts();                       // as main does for a verb; the app alone never registers them
        const char *status[] = {"minmacs", "status"}, *disk[] = {"minmacs", "clutter", "disk"};
        int r = MMRunCLI(2, status);
        return MMRunCLI(3, disk) || r;
    }
    if (![@[@"again", @"focus"] containsObject:mode]) Swap(meta, @selector(every), ^NSTimeInterval(id me) { return 2; });
    // Nothing else of MMCoreStart.
    Never(MMClutterCatalog.class, @selector(start));
    Never(MMClutterCatalog.class, @selector(scanDueWithin:));
    Never(MMReviewBroker.class, @selector(wake:expert:));
    Never(MMGraph.class, @selector(start));
    Never(MMGraph.class, @selector(rebuild:));
    Never(MMSenses.class, @selector(start));
    Never(MMHistory.class, @selector(start));
    // A project folder that cannot be read is a notice, and a notice is a log row.
    if ([mode isEqualToString:@"shut"]) Swap(MMLog.class, @selector(append:rid:expert:subject:state:body:), ^int64_t(id me) { return 0; });
    else Never(MMLog.class, @selector(append:rid:expert:subject:state:body:));
    // The test volume and index are so small that both could be done before the press has put its words up. While held, the
    // walk and the scan a press starts stand still, so what is read is what the press says.
    static _Atomic(BOOL) held = NO;
    void (^stand)(void) = ^{ while (held) usleep(1000); };
    Class indexMeta = object_getClass(MMClutterIndex.class);
    IMP scans = method_getImplementation(class_getInstanceMethod(indexMeta, @selector(scan)));
    Swap(indexMeta, @selector(scan), ^BOOL(id me) { stand(); return ((BOOL (*)(id, SEL))scans)(me, @selector(scan)); });
    __block int walks = 0;
    Class walker = NSClassFromString(@"MMDiskWalker");
    SEL walk = NSSelectorFromString(@"walk:length:depth:part:split:");
    BOOL quits = [mode isEqualToString:@"quit"];
    IMP was = method_getImplementation(class_getInstanceMethod(walker, walk));
    Swap(walker, walk, ^(id me, int fd, size_t len, int depth, id part, BOOL split) {
        if (!depth) { walks++; if (NSThread.isMainThread || qos_class_self() > QOS_CLASS_UTILITY) _exit(102); }
        if (quits && depth) _exit(0);
        if (!depth) stand();
        ((void (*)(id, SEL, int, size_t, int, id, BOOL))was)(me, walk, fd, len, depth, part, split);
    });

    [NSApplication sharedApplication];
    // The same saved walk must survive a grant. Never contact System Settings.
    static _Atomic(BOOL) granted = NO;
    Swap(object_getClass(MMPermProbeNow()), @selector(fullDiskAccess), ^NSInteger(id me) {
        if (NSThread.isMainThread) _exit(105);
        return granted ? 1 : 0;
    });
    __block NSString *opened = nil;
    Swap(object_getClass(MMPermsController.shared.actor), @selector(openPane:), ^(id me, NSString *url) {
        opened = url;
    });
    MMOffscreen *shell = [MMOffscreen new];
    shell.headless = YES;
    [shell launch];
    if (quits) { MMDiskAccountMeasureNow(); Until(30, ^BOOL { return NO; }); return 103; }
    [shell prepareObservatory];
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
    NSTextField *space = [view valueForKey:@"freeSpace"];
    NSButton *access = [view valueForKey:@"accessButton"];
    if (!access || !Until(3, ^BOOL { return !access.hidden && access.enabled; })) return 108;
    if (![view.card.title isEqual:@"Ingen måling"] || space.hidden ||
        ![space.stringValue isEqual:@"Ledig plass på disken · 20 GiB"] || opened) return 106;
    [access performClick:nil];
    if (![opened isEqual:@"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]) return 109;
    NSTextField *index = [view valueForKey:@"index"];
    NSButton *update = [view valueForKey:@"indexButton"], *copy = [view valueForKey:@"copyButton"];
    if (index.hidden || update.hidden || ![access.title isEqual:@"Gi disktilgang …"]) return 113;
    if ([mode isEqual:@"focus"]) {
        // The answer is read again at once, not after the minute the probe keeps one.
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        granted = YES;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp];
        if (!Until(4, ^BOOL { return access.hidden; })) return 114;
        granted = NO;
        [center postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp];
        if (!Until(4, ^BOOL { return !access.hidden; })) return 115;
        printf("focus given=hidden taken=shown\n");
    }
    if ([@[@"index", @"lost", @"broken", @"shut"] containsObject:mode]) {
        printf("before %s\n", index.stringValue.UTF8String);
        held = YES;
        [update performClick:nil];
        printf("pressed enabled=%d %s\n", update.enabled, index.stringValue.UTF8String);
        [update performClick:nil];                        // a second press while it runs starts nothing more
        held = NO;
        if (!Until(60, ^BOOL { return update.enabled && !MMDiskAccount.measuring && ![index.stringValue containsString:@"Disken"]; })) return 116;
        printf("after %s\n", index.stringValue.UTF8String);
    }
    if ([mode isEqual:@"index"]) {
        NSString *command = MMDiskAccount.published.diagnosticCommand;
        NSTextField *note = [view valueForKey:@"note"];
        if (copy.hidden || !note.hidden || !command) return 117;
        // The scan's own processes, the worker and git, settle first. Whatever starts after the press is then its doing.
        __block NSSet *before = Children();
        __block NSDate *since = NSDate.date;
        if (!Until(45, ^BOOL {
            NSSet *now = Children();
            if (![now isEqual:before]) { before = now; since = NSDate.date; }
            return -since.timeIntervalSinceNow > 1;
        })) return 118;
        [copy performClick:nil];
        NSMutableSet *started = [NSMutableSet new];
        Until(1, ^BOOL { [started unionSet:Children()]; return NO; });
        [started minusSet:before];
        NSString *copied = [shell.commandPasteboard stringForType:NSPasteboardTypeString];
        printf("copied same=%d started=%lu %s\ncommand %s\n", [copied isEqual:command], (unsigned long)started.count, note.hidden ? "" : note.stringValue.UTF8String, copied.UTF8String);
        [shell.commandPasteboard releaseGlobally];
    }
    if ([mode isEqual:@"aged"]) {
        Until(5, ^BOOL { return [index.stringValue hasPrefix:@"Indeksen er gammel"]; });
        printf("before %s\n", index.stringValue.UTF8String);
        Until(5, ^BOOL { return NO; });                   // two of the timer's looks
        printf("refused %s\n", index.stringValue.UTF8String);
        granted = YES;
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp];
        Until(60, ^BOOL { return [index.stringValue hasPrefix:@"Indeksen ble"] && ![index.stringValue containsString:@"Disken"]; });
        printf("after %s\n", index.stringValue.UTF8String);
    }
    if ([mode isEqual:@"again"]) {
        // Refresh the cached probe off main. Let the open panel's ordinary poll see the grant.
        MMDiskAccount *saved = MMDiskAccount.published;
        NSString *before = shown();
        granted = YES;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (MMPermFullDiskFresh() != 1) _exit(111);
        });
        if (!Until(12, ^BOOL { return access.hidden; })) return 107;
        if (!saved || MMDiskAccount.published != saved || ![shown() isEqual:before]) return 112;
    }
    if ([mode isEqualToString:@"measure"]) {
        // Same walk and same rounded words. The open panel still needs the latest free space.
        available += 1ull << 29;
        if (!Until(10, ^BOOL { return [space.stringValue containsString:@"20,5 GiB"]; })) return 110;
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
