// Exercise production entry points without launching the app, starting watchers or sampling real processes.
#import "Core/MMCore.h"
#import "Core/MMStabilization.h"
#import "Core/Store/MMMigrate.h"
#import "CLI/MMCLI.h"
#import "CLI/MMRouter.h"
#import "Experts/LocoHost/MMLocoHost.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Shell/MMPermsController.h"
#import "Shell/MMShell.h"
#import <objc/runtime.h>

#ifdef MM_TESTS
#error The M0 check must use production guards
#endif

#define REQUIRE(x) do { if (!(x)) { fprintf(stderr, "M0 check failed at line %d\n", __LINE__); return 1; } } while (0)

@interface FixtureFacts : NSObject <MMFactSource>
@end
@implementation FixtureFacts
- (MMFacts *)factsFor:(uint64_t)generation {
    return [MMFacts generation:generation sample:nil power:nil agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { _exit(93); }
@end

static int CheckMenuReviews(NSString *home) {
    // Publish the saved reviews with fixture facts before registering any live expert.
    MMGraph *graph = MMGraph.shared;
    [graph stop];
    NSArray *experts = @[@"locohost", @"workforest"];
    for (NSString *expert in experts) {
        MMReview *r = [MMReview new];
        r.expert = expert; r.at = NSDate.date; r.summary = @"Existing review";
        [r save];
        [graph saveReview:r forExpert:expert];
    }
    dispatch_queue_t queue = MMQueue(@"core", @"graph", QOS_CLASS_UTILITY);
    dispatch_sync(queue, ^{});
    graph.source = [FixtureFacts new];
    [graph start];
    dispatch_sync(queue, ^{});
    MMSnapshot *s = graph.latest;
    int64_t before = [MMLog.shared lastRow:@"review"];
    REQUIRE(s && before > 0);
    method_setImplementation(class_getInstanceMethod(MMGraph.class, @selector(saveReview:forExpert:)),
                             imp_implementationWithBlock(^(id g, MMReview *r, NSString *e) { _exit(94); }));

    MMLHView *lh = [MMLocoHost.shared viewFor:s];
    MMLHHost *host = [MMLHHost new];
    host.kind = @"dev"; host.findingID = @"fixture"; host.ports = @[@3000]; host.cwd = home;
    lh.hosts = @[host];
    MMWFView *wf = [MMWorkForestExpert.shared viewFor:s];
    MMWFTree *tree = [MMWFTree new];
    tree.repo = home; tree.path = [home stringByAppendingPathComponent:@"tree"]; tree.findingID = @"fixture";
    wf.trees = @[tree];
    // Catch even a wake that the broker would itself refuse.
    Method wake = class_getInstanceMethod(MMReviewBroker.class, @selector(wake:expert:));
    IMP original = method_setImplementation(wake, imp_implementationWithBlock(^(id b, NSString *why, NSString *e) { _exit(97); }));
    for (MMMenuSpec *menu in @[MMLHMenu(lh), MMWFMenu(wf)]) {
        MMActionSpec *review = menu.actions.lastObject;
        REQUIRE([review.title isEqual:@"Review Now"] && review.run);
        review.run(NO);
    }
    method_setImplementation(wake, original);
    REQUIRE(![MMLocoHost.shared viewFor:s].reviewing && ![MMWorkForestExpert.shared viewFor:s].reviewing);
    for (NSString *expert in experts) [MMReviewBroker.shared wake:@"manual" expert:expert];
    dispatch_sync(MMQueue(@"core", @"review.permission", QOS_CLASS_UTILITY), ^{});
    dispatch_sync(MMQueue(@"core", @"review", QOS_CLASS_UTILITY), ^{});
    for (NSString *expert in experts) {
        REQUIRE([[graph.latest reviewFor:expert].summary isEqual:@"Existing review"]);
        REQUIRE([[MMReview lastFor:expert].summary isEqual:@"Existing review"]);
    }
    REQUIRE([MMLog.shared lastRow:@"review"] == before);
    return 0;
}

static int CheckPermissions(void) {
    method_setImplementation(class_getClassMethod(MMPermsController.class, @selector(shared)),
                             imp_implementationWithBlock(^MMPermsController *(id cls) { _exit(98); }));
    MMVerbSpec *permissions = MMPermsVerbSpec();
    for (NSArray *words in @[@[@"open"], @[@"open", @"full-disk"]]) {
        MMArgs *a = [MMArgs verb:permissions.verb words:words usage:permissions.usage];
        a.inApp = YES; a.errBuffer = [NSMutableString new];
        REQUIRE(permissions.run(a) == MMExitNeedsApp && [a.errBuffer containsString:MMM0ReadOnlyReason]);
    }
    MMArgs *status = [MMArgs verb:permissions.verb words:@[@"--json"] usage:permissions.usage];
    status.outBuffer = [NSMutableString new];
    REQUIRE(permissions.run(status) == MMExitOK && [status.outBuffer containsString:@"permissions"]);
    MMArgs *preview = [MMArgs verb:permissions.verb words:@[@"open", @"--dry-run", @"--json"] usage:permissions.usage];
    preview.inApp = YES; preview.outBuffer = [NSMutableString new];
    REQUIRE(permissions.run(preview) == MMExitOK && [preview.outBuffer containsString:@"opened"]);
    return 0;
}

static int CheckInvestigateTools(NSString *home) {
    NSString *audit = [home stringByAppendingPathComponent:@"audit.jsonl"];
    MMVerbSpec *tools = MMFindVerb(@"minmacs", @"_investigate-tools");
    REQUIRE(tools.run);
    MMArgs *a = [MMArgs verb:tools.verb words:@[@"--folder", home, @"--audit", audit] usage:tools.usage];
    a.inApp = YES; a.errBuffer = [NSMutableString new];
    REQUIRE(tools.run(a) == MMExitNeedsApp && [a.errBuffer containsString:MMM0ReadOnlyReason]);
    REQUIRE(![NSFileManager.defaultManager fileExistsAtPath:audit]);
    REQUIRE(MMInvestigateServeTools(@[home], audit, ^NSString *{ _exit(99); }, ^(NSString *line) { _exit(99); }) == MMExitNeedsApp);
    REQUIRE(![NSFileManager.defaultManager fileExistsAtPath:audit]);
    return 0;
}

static int CheckReviewCommands(void) {
    // Both a socket client and a direct invocation of the registered handler
    // must be refused before they can replace an expert's current review.
    for (NSArray *command in @[@[@"locohost", @"review"], @[@"minmacs", @"trees", @"review"],
                                @[@"locohost", @"close-idle", @"--review"],
                                @[@"minmacs", @"review", @"--now"], @[@"minmacs", @"review", @"--model", @"opus"]]) {
        NSString *program = command[0];
        NSArray *words = [command subarrayWithRange:NSMakeRange(1, command.count - 1)];
        NSDictionary *reply = MMCLIReply(@{@"program": program, @"cli": words});
        REQUIRE([reply[@"status"] intValue] == MMExitNeedsApp && [reply[@"err"] containsString:MMM0ReadOnlyReason]);
        MMVerbSpec *spec = MMFindVerb(program, words.firstObject);
        MMArgs *args = [MMArgs verb:spec.verb words:[words subarrayWithRange:NSMakeRange(1, words.count - 1)] usage:spec.usage];
        args.program = program; args.inApp = YES; args.errBuffer = [NSMutableString new];
        REQUIRE(spec.run(args) == MMExitNeedsApp && [args.errBuffer containsString:MMM0ReadOnlyReason]);
    }
    return 0;
}

static int Check(NSString *home) {
    REQUIRE(!MMLegacyEffectsAllowed() && !MMModelExecutionAllowed());
    REQUIRE([MMPref(@"locohost.mode") isEqual:@"proactive"]);
    MMSetMode(@"locohost", MMModeEager, @"cli");
    REQUIRE([MMPref(@"locohost.mode") isEqual:@"proactive"]);
    NSString *item = [home stringByAppendingPathComponent:@"fixture"];
    NSString *gitError = nil;
    REQUIRE(!MMWorktreePrune(home, &gitError) && [gitError isEqual:MMM0ReadOnlyReason]);
    REQUIRE(!MMWorktreeRemove(home, item, @"fixture", @[], nil, &gitError) && [gitError isEqual:MMM0ReadOnlyReason]);
    MMRules *rules = [MMRules rulesFor:@"fixture" defaults:@{@"protect": @[@"initial"]}];
    [rules set:YES value:@"change" inList:@"protect" key:nil];
    REQUIRE([[rules entries:@"protect"] isEqual:@[@"initial"]]);
    REQUIRE(![NSFileManager.defaultManager fileExistsAtPath:[MMExpertDir(@"fixture") stringByAppendingPathComponent:@"rules.json"]]);
    MMUndoRecord *wrap = [MMUndo.shared begin:@"core" kind:@"wrapup" finding:@"fixture" subject:item why:@"fixture"
                                          by:@"manual" parent:nil payload:@{@"owner": @{@"pid": @(getpid()), @"start": @1}}];
    REQUIRE(wrap != nil);
    int64_t before = [MMLog.shared lastRow:@"undo"];
    MMCoreSettleStaging();
    REQUIRE(MMRemovalRecoverStaged() == 0 && MMRemovalSweepStaged(NULL) == 0 && MMWorktreeRecoverStagedDeletes() == 0);
    REQUIRE(MMImportLegacy(home).count == 0 && MMMigrateFollowUpUnasked(home).count == 0);
    MMRemovalDecision *d = MMRemovalDecide(MMRemovalClutter, [MMRemovalFacts new], @"proactive");
    NSError *e = nil;
    REQUIRE(!MMRemovalApply(item, d, wrap, &e) && [e.localizedDescription isEqual:MMM0ReadOnlyReason]);
    MMPaceTick();
    MMTrashPurgeResult *purge = MMTrashPurge(NSDate.date.timeIntervalSince1970 + 172800, 3600, YES, NO);
    REQUIRE(purge && !purge.deleted && !purge.ownDeleted && ![MMLog.shared lastRow:@"purge"]);
    REQUIRE([MMTrashPurge(NSDate.date.timeIntervalSince1970, 3600, NO, YES).json[@"dryRun"] boolValue]);
    for (NSString *by in @[@"manual", @"proactive", @"eager", @"url"]) {
        NSString *error = nil;
        REQUIRE(!MMRunAction(nil, nil, nil, by, @"fixture", &error) && [error isEqual:MMM0ReadOnlyReason]);
    }
    for (NSArray *words in @[@[@"clean"], @[@"insomnia", @"set", @"battery", @"200"], @[@"work", @"wrap-up"]]) {
        NSDictionary *reply = MMCLIReply(@{@"cli": words, @"noPerson": @YES});
        REQUIRE([reply[@"status"] intValue] == MMExitUsage && [reply[@"err"] containsString:@"usage:"]);
    }
    for (NSArray *words in @[@[@"clean", item], @[@"insomnia", @"set", @"battery", @"5"],
                              @[@"tidy", @"noonoo"], @[@"work", @"wrap-up", item], @[@"restore", wrap.rid],
                              @[@"removal", @"--waiting", @"--delete", @"fixture"], @[@"investigate", item, @"--yes"],
                              @[@"review", @"locohost", @"--now"], @[@"trees", @"remove", item]]) {
        NSDictionary *reply = MMCLIReply(@{@"cli": words, @"noPerson": @YES});
        REQUIRE([reply[@"status"] intValue] == MMExitNeedsApp && [reply[@"err"] containsString:MMM0ReadOnlyReason]);
    }
    REQUIRE([MMUndo.shared restore:wrap.rid] && [MMLog.shared lastRow:@"undo"] == before);
    REQUIRE([MMUndo.shared record:wrap.rid].state == MMUndoPending);
    MMReviewBroker *broker = MMReviewBroker.shared;
    for (NSString *wake in @[@"schedule", @"memory pressure", @"pace", @"manual"]) {
        MMReviewRequest *q = [MMReviewRequest new];
        q.expert = @"locohost"; q.mode = MMModeProactive; q.trigger = wake;
        REQUIRE(!MMReviewAutomatic(q.expert) && !MMReviewPermitted(q));
        [broker wake:wake expert:q.expert];
        REQUIRE(![broker run:q].calls.count);
    }
    NSString *why = nil;
    MMInvestigateSubject *subject = [MMInvestigateSubject folder:home];
    REQUIRE(subject && ![MMInvestigations.shared run:subject question:@"Fixture?" error:&why] && why.length);
    REQUIRE([MMModel askClaude:@"Fixture?" system:@"Fixture" timeout:1 stop:nil].error.length);
    REQUIRE(MMBudget.shared.listCostToday == 0 && MMBudget.shared.uncachedToday == 0 && ![MMLog.shared lastRow:@"usage"]);
    return 0;
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
    REQUIRE(home.length && [home.lastPathComponent hasPrefix:@"m0-"]);
    if (argc == 2 && [@(argv[1]) isEqual:@"check-menus"]) return CheckMenuReviews(home);
    MMRegisterBuiltInExperts();
    // Never let a regression open a browser, even when calling the handler directly.
    method_setImplementation(class_getInstanceMethod(NSWorkspace.class, @selector(openURL:)),
                             imp_implementationWithBlock(^BOOL(id workspace, NSURL *url) { _exit(92); }));
    if (argc > 1) {
        // Fail even on a ping to an older app.
        method_setImplementation(class_getClassMethod(MMCoreSocket.class, @selector(ask:timeout:)),
                                 imp_implementationWithBlock(^NSDictionary *(id socket, NSDictionary *request, double timeout) { _exit(91); }));
        if (argc == 2 && [@(argv[1]) isEqual:@"check-permissions"]) return CheckPermissions();
        if ([home.lastPathComponent hasPrefix:@"m0-reviews-"]) {
            // The empty review home needs no database, snapshot or cache flush.
            for (NSString *name in @[@"snapshot", @"settledSnapshot"])
                method_setImplementation(class_getInstanceMethod(MMArgs.class, NSSelectorFromString(name)),
                                         imp_implementationWithBlock(^MMSnapshot *(id args) { _exit(93); }));
            method_setImplementation(class_getInstanceMethod(MMGraph.class, @selector(saveReview:forExpert:)),
                                     imp_implementationWithBlock(^(id graph, MMReview *review, NSString *expert) { _exit(94); }));
            method_setImplementation(class_getInstanceMethod(MMRepoIndex.class, @selector(saveCaches)),
                                     imp_implementationWithBlock(^(id index) { _exit(95); }));
            method_setImplementation(class_getClassMethod(MMLog.class, @selector(shared)),
                                     imp_implementationWithBlock(^MMLog *(id log) { _exit(96); }));
            if (argc == 2 && [@(argv[1]) isEqual:@"check-reviews"]) return CheckReviewCommands();
            if (argc == 2 && [@(argv[1]) isEqual:@"check-tools"]) return CheckInvestigateTools(home);
        }
        return MMRunCLI(argc - 1, argv + 1);
    }
    MMVerbSpec *open = MMFindVerb(@"locohost", @"open");
    REQUIRE(open.run);
    MMArgs *preview = [MMArgs verb:open.verb words:@[@"3000", @"--dry-run=1"] usage:open.usage];
    preview.outBuffer = [NSMutableString new];
    REQUIRE(open.run(preview) == 0 && [preview.outBuffer containsString:@"would open"]);
    REQUIRE(open.run([MMArgs verb:open.verb words:@[@"3000"] usage:open.usage]) != 0);
    MMShell *shell = [MMShell new];
    for (NSString *link in @[@"locohost://close-idle", @"minmacs://workforest/clean-up", @"insomnia://lid-on",
                             @"locohost://review", @"minmacs://workforest/review", @"minmacs://run-now"]) {
        NSURL *url = [NSURL URLWithString:link];
        MMRoute *route = MMRouteURL(url, nil);
        id<MMExpert> expert = MMExpertNamed(route.expert);
        REQUIRE(expert && route.kind == MMRouteExpert);
        if ([expert respondsToSelector:@selector(openURL:)]) REQUIRE(![expert openURL:route.url]);
        [shell application:NSApp openURLs:@[url]];
    }
    __block int rc;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"m0-check", QOS_CLASS_UTILITY), ^{
        rc = Check(home);
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return rc;
}}
