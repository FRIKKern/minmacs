// The WorkForest CLI for test/workforest.sh. It links every .m under Sources except main.m, registers WorkForest,
// and runs each verb the way the app runs a verb handed over core.sock, so a verb that changes things runs too.
// The facts are the cold CLI's own, from Sources/CLI: Core's repo index walks $MINMACS_ROOTS in the worker and
// reads the git facts of the fixture repos itself. Processes come from Senses and sessions from Know.
// Nothing here runs git or hands facts over by hand.
// The name it runs under picks the program, so a symlink named workforest gets WorkForest 0.1's syntax.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import <objc/runtime.h>
#include <unistd.h>

int WFFreshKeep(int argc, const char **argv);   // test/workforest/freshkeep.m, issue #125

/// Issue #126. $WFCLI_BEFORE_FRESH: a sh command run once, after the plan and right before the cold source's fresh read
/// for the first removal, so a check can change what that read finds.
static IMP gFreshRead;
static MMFacts *ChangeThenRead(id self, SEL _cmd, MMFinding *f) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *command = NSProcessInfo.processInfo.environment[@"WFCLI_BEFORE_FRESH"];
        NSTask *t = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/sh"] arguments:@[@"-c", command] error:nil
                                       terminationHandler:nil];
        [t waitUntilExit];
        if (!t || t.terminationStatus != 0) { fprintf(stderr, "the change failed\n"); _exit(3); }
    });
    return ((MMFacts *(*)(id, SEL, MMFinding *))gFreshRead)(self, _cmd, f);
}

@interface MMWorkForestExpert (WFCLICleanUp)
- (void)cleanUpFromLink:(MMSnapshot *)s;
- (void)act:(NSString *)what key:(NSString *)key option:(BOOL)option snapshot:(MMSnapshot *)s present:(BOOL)present;
@end

static void Spin(void) { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; }

/// wfcli _cleanup menu|link: Clean Up as the menu's press or workforest://clean-up runs it, on a snapshot made now, with
/// nobody there to ask (MINMACS_UNATTENDED=1). Prints how many candidates it had, whether the first one's folder is
/// still there, and the notice that says why it stayed.
static int CleanUpRun(NSString *how) {
    NSDate *start = [NSDate date];
    MMWorkForestExpert *wf = MMWorkForestExpert.shared;
    __block MMSnapshot *s = nil;
    dispatch_semaphore_t made = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMWFReadNow = YES;   // the disk facts read now, as a verb with its own snapshot reads them
        s = MMCLISnapshot(NO);
        MMWFReadNow = NO;
        dispatch_semaphore_signal(made);
    });
    while (dispatch_semaphore_wait(made, DISPATCH_TIME_NOW)) Spin();
    NSArray<MMFinding *> *c = MMWFCandidates([s findingsFor:@"workforest"], s.facts, [s reviewFor:@"workforest"]);
    NSString *path = c.firstObject.path, *why = @"";
    if ([how isEqualToString:@"link"]) [wf cleanUpFromLink:s];
    else [wf act:@"clean-up" key:nil option:NO snapshot:s present:NO];
    while ([[wf valueForKey:@"removing"] boolValue]) Spin();
    // The notice is written right after, on the act queue.
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:20];
    while (path && [NSFileManager.defaultManager fileExistsAtPath:path] && !why.length && until.timeIntervalSinceNow > 0) {
        id text = [MMLog.shared latest:@"notice" expert:@"workforest" subject:nil since:start limit:1].firstObject.body[@"text"];
        if ([text isKindOfClass:NSString.class]) why = text;
        Spin();
    }
    NSDictionary *j = @{@"candidates": @(c.count), @"there": @(path && [NSFileManager.defaultManager fileExistsAtPath:path]), @"why": why};
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
    fflush(stdout);
    _exit(0);   // the walk and the build that follow a Clean Up may still run
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();   // the worker child is this same binary
        if (argc > 1 && !strcmp(argv[1], "_freshkeep")) return WFFreshKeep(argc - 2, argv + 2);
        // Independent review scenarios run outside the one-minute duplicate window.
        NSDate *tick = [NSDate dateWithTimeIntervalSinceNow:61 * [MMLog.shared lastRow:@"review"]];
        MMReviewBroker.shared.clock = ^NSDate *{ return tick; };
        MMRegisterExpert(MMWorkForestExpert.shared);
        if (getenv("WFCLI_BEFORE_FRESH")) {
            Method m = class_getInstanceMethod(NSClassFromString(@"MMColdFacts"), @selector(freshFactsFor:));
            if (!m) { fprintf(stderr, "no cold source\n"); return 3; }
            gFreshRead = method_setImplementation(m, (IMP)ChangeThenRead);
        }
        if (argc == 3 && !strcmp(argv[1], "_cleanup")) return CleanUpRun(@(argv[2]));
        if (argc > 1 && !strcmp(argv[1], "_verbs")) {
            for (MMVerbSpec *v in MMWorkForestExpert.shared.verbs) printf("%s\t%d\n", v.verb.UTF8String, v.mutates);
            printf("legacyName\t%s\n", MMWorkForestExpert.shared.legacyName.UTF8String);
            printf("registered\t%s\n", MMExpertNamed(@"workforest") == MMWorkForestExpert.shared ? "yes" : "no");
            NSArray *w = MMLegacyWords(@"workforest", @[@"remove", @"/x", @"--yes"]);
            printf("shim\t%s\n", [w componentsJoinedByString:@" "].UTF8String);
            return 0;
        }
        NSMutableArray *words = [NSMutableArray new];
        for (int i = 1; i < argc; i++) [words addObject:@(argv[i])];
        if (!words.count) [words addObject:@"list"];
        NSDictionary *req = @{@"cli": words, @"program": MMProgramName(argv[0]), @"cwd": NSFileManager.defaultManager.currentDirectoryPath,
                              // D3: as the CLI does, it says whether a person sits at this terminal.
                              @"noPerson": @(MMNoPersonAtTerminal())};
        __block NSDictionary *reply;
        // As in the app: the verb runs off main, where MMRunAction may gather fresh facts.
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ reply = MMCLIReply(req); dispatch_semaphore_signal(done); });
        while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW)) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        fputs([reply[@"out"] description].UTF8String ?: "", stdout);
        fputs([reply[@"err"] description].UTF8String ?: "", stderr);
        fflush(stdout);
        return [reply[@"status"] intValue];
    }
}
