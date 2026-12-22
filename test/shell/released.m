// The released app's own launch, for test/shell/released.sh: Sources built as build.sh builds the shipped binary, with
// MM_APP_PULSE_OBJECT and without MM_TESTS, and this main in place of Sources/main.m. It starts the shell headless, waits
// for the disk's points, and exits as Quit does. Anything the launch may never do ends the process with a status of its own.
//   released <the test's user folder> <points noted after this time> <how many different times> [shut]
// With shut, a folder stands where the log belongs. It goes once the log has failed to open, and the same process must
// then open the log and measure.
#import "Core/MMCore.h"
#import "Core/MMStabilization.h"
#import "Shell/MMShell.h"
#import <libproc.h>
#import <objc/runtime.h>

#ifdef MM_TESTS
#error The released app has no MM_TESTS
#endif
#ifndef MM_APP_PULSE_OBJECT
#error This checks the released variant
#endif

static void Never(Class c, SEL sel, int status) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { fprintf(stderr, "no method %s to watch\n", sel_getName(sel)); exit(91); }
    // The process ends at the call, so the arguments and the result are never read.
    method_setImplementation(m, imp_implementationWithBlock(^(id me) {
        fprintf(stderr, "the released app called -[%s %s]\n", class_getName(object_getClass(me)), sel_getName(sel));
        _exit(status);
    }));
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) return 64;
        BOOL shut = argc > 4 && !strcmp(argv[4], "shut");
        // Before anything of MinMacs runs: the home folder and the support folder are both the test's.
        NSString *user = @(argv[1]);
        if (![NSHomeDirectory() isEqualToString:user] || ![MMSupportDir() hasPrefix:[user stringByAppendingString:@"/"]]) {
            fprintf(stderr, "the home folder is not the test's\n");
            return 90;
        }
        if (MMLegacyEffectsAllowed() || MMModelExecutionAllowed()) return 92;
        Never(MMClutterCatalog.class, @selector(start), 101);
        Never(MMClutterCatalog.class, @selector(scan), 102);
        Never(MMClutterCatalog.class, @selector(scanDueWithin:), 103);
        Never(MMReviewBroker.class, @selector(wake:expert:), 104);
        Never(MMGraph.class, @selector(start), 105);
        Never(MMGraph.class, @selector(rebuild:), 106);
        Never(MMSenses.class, @selector(start), 107);
        Never(MMLog.class, @selector(append:rid:expert:subject:state:body:), 108);

        id shell = MMShellStartHeadless();
        NSDate *after = [NSDate dateWithTimeIntervalSince1970:atof(argv[2])];
        NSInteger want = atoi(argv[3]);
        NSMutableSet<NSNumber *> *times = [NSMutableSet new];
        if (shut) {
            NSDate *failed = [NSDate dateWithTimeIntervalSinceNow:30];
            while (!MMLog.shared && failed.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
            // The first tick has run and found it shut before the way is clear.
            dispatch_sync(MMQueue(@"core", @"pace", QOS_CLASS_UTILITY), ^{});
            if (!MMLog.shared || MMLog.shared.isOpen) return 94;
            if (rmdir([MMSupportDir() stringByAppendingPathComponent:@"minmacs.sqlite"].fileSystemRepresentation) != 0) return 95;
        }
        // The timer turns once a minute with 10 seconds of leeway, so two times take over a minute.
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:200];
        while ((NSInteger)times.count < want && until.timeIntervalSinceNow > 0) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
            NSData *points = [MMLog.shared points:MMPaceSeries since:after];
            const MMTrendPoint *p = points.bytes;
            for (NSUInteger i = 0; i < points.length / sizeof *p; i++) if (p[i].at > after.timeIntervalSince1970) [times addObject:@(p[i].at)];
        }
        pid_t children[8];
        printf("times=%ld core=%d purge=%d children=%d mainOpens=%lu\n", (long)MIN((NSInteger)times.count, want), MMCoreRunning(),
               MMTrashPurgeLast() != nil, proc_listchildpids(getpid(), children, sizeof children), (unsigned long)MMLogMainThreadOpens());
        return shell ? 0 : 93;
    }
}
