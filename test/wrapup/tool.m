// The Wrap Up test tool, issue #27. test/wrapup.sh builds it with every .m under Sources but main.m and the shell.
// It registers the four experts that own Wrap Up's parts and runs each verb the way the app runs a verb handed over
// core.sock, off main, so a verb that changes things runs too.
//   tool verb <words...>     one verb, as `minmacs <words...>` runs it in the app
//   tool card <path>         the WorkForest card of that worktree, as JSON: its title, status and actions
//   tool plan <path> <n>     the plan built on main n times, a second apart, as a menu builds it: step and title each
//   tool walks <path>        whether a plan off main on an older snapshot walks the worktree's disk, and a check does
//   tool helpers <path> <json>  the finding id and title each helper [process, argv...] in the json list would get
//   tool listening <port> [attempts]  elapsed milliseconds, exit 0 if any Wrap Up tab restore probe sees a ready port
//   tool _walk               the worker child of P4, which the repo index starts from this same binary
// Facts are real and fixture-scoped: the Senses sample, Know's sessions under $CLAUDE_CONFIG_DIR, the repo index
// under $MINMACS_ROOTS with git facts read now, and the clutter catalog scanned under $MINMACS_CLUTTER_ROOT.
// It refuses to run unless MINMACS_HOME, MINMACS_ROOTS and MINMACS_CLUTTER_ROOT are set and the last two sit inside
// the first, so it never reads or acts on anything outside the test's own folder.
// MinMacs sees one app only: the fixture browser WU_BROWSER, a bundle id unique to the run, at the pid in
// WU_BROWSER_PID. Its tabs live in the JSON file WU_TABS, read and changed by a fake tab bridge, so no Apple event
// ever reaches a real browser. With no WU_BROWSER_PID, MinMacs sees no app at all.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "Core/MMCore.h"
#import "Core/Store/MMLog.h"
#import "Core/Know/MMTreeDisk.h"
#import "CLI/MMCLI.h"
#import "Experts/LocoHost/MMLocoHost.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Experts/NooNoo/MMNooNoo.h"
#import "Experts/MinMacs/MMMinMacs.h"

static NSString *Env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }

/// The fake tab bridge: {"tabs": [{pid, window, id, url, title, mode}], "closed": [], "opened": [], "denied": false}.
/// A tab with mode incognito is a private window: it is handed over marked, so the check is the expert's own.
/// WU_MOVE_URL makes the tab on that URL navigate away right before it would close, as a person might.
/// "denied" true answers that reading would prompt, so a background read never happens.
@interface WUBridge : NSObject <MMMinMacsTabBridge>
@property (copy) NSString *path, *moveURL;
@end
@implementation WUBridge
- (NSMutableDictionary *)load {
    NSData *d = [NSData dataWithContentsOfFile:self.path];
    NSMutableDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
    if (![j isKindOfClass:NSMutableDictionary.class]) j = [NSMutableDictionary new];
    for (NSString *k in @[@"tabs", @"closed", @"opened", @"reads"]) if (![j[k] isKindOfClass:NSMutableArray.class]) j[k] = [NSMutableArray new];
    return j;
}
- (void)save:(NSDictionary *)j {
    [[NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted error:nil] writeToFile:self.path atomically:YES];
}
- (BOOL)mayReadWithoutAsking:(pid_t)pid bundleID:(NSString *)bundleID { return ![[self load][@"denied"] boolValue]; }
- (NSArray<MMMinMacsTab *> *)tabsOf:(pid_t)pid bundleID:(NSString *)bundleID error:(NSString **)error {
    NSMutableDictionary *j = [self load];
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *t in j[@"tabs"]) {
        if ([t[@"pid"] intValue] != pid) continue;
        MMMinMacsTab *x = [MMMinMacsTab new];
        x.url = t[@"url"]; x.title = t[@"title"] ?: t[@"url"]; x.host = [NSURL URLWithString:x.url].host.lowercaseString ?: @"";
        x.windowID = t[@"window"]; x.tabID = t[@"id"];
        x.privateWindow = [t[@"mode"] isEqual:@"incognito"];
        [out addObject:x];
    }
    [j[@"reads"] addObject:@(pid)];
    [self save:j];
    return out;
}
- (NSArray<MMMinMacsTab *> *)close:(NSArray<MMMinMacsTab *> *)tabs pid:(pid_t)pid bundleID:(NSString *)bundleID {
    NSMutableDictionary *j = [self load];
    NSMutableArray *closed = [NSMutableArray new];
    for (MMMinMacsTab *t in tabs) {
        for (NSMutableDictionary *e in [j[@"tabs"] copy]) {
            if ([e[@"pid"] intValue] != pid || ![e[@"window"] isEqual:t.windowID] || ![e[@"id"] isEqual:t.tabID]) continue;
            if (self.moveURL && [e[@"url"] isEqualToString:self.moveURL]) e[@"url"] = @"https://moved.example.org/";
            if (![e[@"url"] isEqualToString:t.url]) continue;
            [j[@"tabs"] removeObject:e];
            [j[@"closed"] addObject:t.url];
            [closed addObject:t];
        }
    }
    [self save:j];
    return closed;
}
- (NSString *)open:(NSArray<NSString *> *)urls bundleID:(NSString *)bundleID appPath:(NSString *)appPath {
    NSMutableDictionary *j = [self load];
    for (NSString *u in urls) [j[@"opened"] addObject:@{@"url": u, @"bundleID": bundleID ?: @"", @"at": @(NSDate.date.timeIntervalSince1970)}];
    [self save:j];
    return nil;
}
@end

/// The one app MinMacs sees: the fixture browser, or none.
static MMMinMacsInput *FixtureApps(MMFacts *facts) {
    MMMinMacsInput *in = [MMMinMacsInput new];
    in.memoryPressure = 1; in.thermal = NSProcessInfoThermalStateNominal;
    pid_t pid = (pid_t)Env(@"WU_BROWSER_PID").intValue;
    MMProc *p = pid > 1 ? [facts.sample proc:pid] : nil;
    if (!p || !Env(@"WU_BROWSER").length) { in.apps = @[]; return in; }
    MMMinMacsApp *a = [MMMinMacsApp new];
    a.pid = pid; a.startSec = p.startSec; a.bundleID = Env(@"WU_BROWSER"); a.name = @"Fixture Browser";
    a.bundlePath = [Env(@"MINMACS_HOME") stringByAppendingPathComponent:@"FixtureBrowser.app"];
    a.pids = @[@(pid)]; a.processCount = 1; a.memory = 1 << 20;
    in.apps = @[a];
    return in;
}

@interface WUSource : NSObject <MMFactSource>
@end
@implementation WUSource
- (MMFacts *)factsFor:(uint64_t)generation {
    MMSample *s = [MMSenses.shared sampleNow];
    MMPower *p = MMSenses.shared.power;
    [MMSessions.shared refresh];
    NSArray<MMWorktree *> *trees = MMRepoIndex.shared.worktrees;
    NSMutableDictionary *git = [NSMutableDictionary new];
    for (MMWorktree *w in trees) {
        MMGitFacts *g = w.path ? [MMRepoIndex.shared factsFor:w wait:!NSThread.isMainThread] : nil;
        if (g) git[w.path] = g;
    }
    return [MMFacts generation:generation sample:s power:p agents:[MMRegistry.shared agentsIn:s power:p] ?: @[]
                      sessions:MMSessions.shared.all ?: @[] worktrees:trees clutter:MMClutterCatalog.shared.items ?: @[] git:git];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:MMGraph.shared.latest.generation]; }
@end

/// One walk of the roots, waited for, so the verb sees the worktrees on disk now.
static void WalkRoots(void) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    id token = [NSNotificationCenter.defaultCenter addObserverForName:MMRepoIndexDidChangeNotification object:nil queue:nil
                                                           usingBlock:^(NSNotification *n) { dispatch_semaphore_signal(done); }];
    [MMRepoIndex.shared refresh:nil];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    [NSNotificationCenter.defaultCenter removeObserver:token];
}

/// One Wrap Up of the removal choice's staging, issue #67: its one part stages path under Delete, as a config part
/// does, and the Wrap Up ends done, with its deletes begun, or failed.
static NSString *StagedFor(NSString *path, BOOL done) {
    MMUndoRecord *parent = [MMUndo.shared begin:@"core" kind:@"wrapup" finding:@"tool:waiting" subject:@"Wrap Up waiting" why:@"test" by:@"manual" parent:nil
                                        payload:@{@"path": path.stringByDeletingLastPathComponent}];
    MMUndoRecord *part = [MMUndo.shared begin:@"tool" kind:@"trash" finding:@"tool:waiting:part" subject:path.lastPathComponent why:@"test" by:@"manual" parent:parent.rid payload:@{@"part": @0}];
    MMRemovalDecision *del = MMRemovalTestDeleteDecision(MMRemovalConfigFiles);
    MMRemovalNote(part, del, nil);
    MMRemovalAsk(part, @[path]);
    MMRemovalApply(path, del, part, nil);
    MMRemovalDone(part, nil);
    [MMUndo.shared finish:part ok:YES freed:0 error:nil];
    if (done) [MMUndo.shared note:parent payload:@{@"finishing": @YES}];
    [MMUndo.shared finish:parent ok:done freed:0 error:done ? nil : @"test"];
    NSString *to = MMRecordString(MMRecordList([MMUndo.shared record:part.rid].payload, @"staged").firstObject, @"to");
    return [NSString stringWithFormat:@"%@:%@", part.rid, to.lastPathComponent];
}
/// tool leave-waiting <dir>: one item a done Wrap Up could not delete and one whose old path is taken, in
/// MINMACS_HOME, for the act forms of `removal --waiting` run as the app runs them. Prints both ids, then the rid of
/// a Wrap Up whose state cannot be read, for --close.
static int LeaveWaiting(NSString *dir) {
    NSString *a = [dir stringByAppendingPathComponent:@"wt/cache"], *b = [dir stringByAppendingPathComponent:@"wt/.env"];
    [NSFileManager.defaultManager createDirectoryAtPath:a withIntermediateDirectories:YES attributes:nil error:nil];
    [@"A=1" writeToFile:[a stringByAppendingPathComponent:@"a.js"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"B=1" writeToFile:b atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *one = StagedFor(a, YES), *two = StagedFor(b, NO);
    [@"NEWER=1" writeToFile:b atomically:YES encoding:NSUTF8StringEncoding error:nil];
    // A third Wrap Up, an hour old with no owner, whose state is none MinMacs writes, and of which nothing waits.
    MMUndoRecord *odd = [MMUndo.shared begin:@"core" kind:@"wrapup" finding:@"tool:waiting:unread" subject:@"Wrap Up with a state that cannot be read" why:@"test" by:@"manual" parent:nil
                                     payload:@{@"path": [dir stringByAppendingPathComponent:@"wt"]}];
    NSMutableDictionary *body = [[MMLog.shared history:odd.rid].lastObject.body mutableCopy];
    body[@"state"] = @"finished"; body[@"at"] = @(NSDate.date.timeIntervalSince1970 - 3600);
    [MMLog.shared append:@"undo" rid:odd.rid expert:@"core" subject:odd.subject state:@"pending" body:body];
    printf("%s\n%s\n%s\n", one.UTF8String, two.UTF8String, odd.rid.UTF8String);
    return 0;
}

/// Runs block off main and turns the main run loop until it ends, as the app's socket queue does.
static void OffMain(dispatch_block_t block) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ block(); dispatch_semaphore_signal(done); });
    while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW))
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

static BOOL Inside(NSString *path, NSString *home) {
    return path.length && home.length && [path.stringByStandardizingPath hasPrefix:[home.stringByStandardizingPath stringByAppendingString:@"/"]];
}

static void PrintJSON(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:MMJSONSafe(j) options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

/// tool helpers <worktree> <json>: the json is a list of [process name, argv...], one helper each, in pid order. Prints the
/// finding each would get, as Wrap Up makes it: [{"id", "title"}].
static int Helpers(NSString *worktree, NSString *json) {
    NSArray *list = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![list isKindOfClass:NSArray.class]) { fprintf(stderr, "tool: helpers wants a JSON list\n"); return 2; }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSArray *h in list) [names addObject:MMMinMacsHelperName(h.firstObject, h.count > 1 ? [h subarrayWithRange:NSMakeRange(1, h.count - 1)] : @[])];
    NSArray<NSString *> *keys = MMMinMacsHelperKeys(worktree, names);
    NSMutableArray *out = [NSMutableArray new];
    for (NSUInteger i = 0; i < names.count; i++) {
        MMFinding *f = [MMFinding expert:@"minmacs" kind:@"helper" stableKey:keys[i] build:^(MMFindingBuilder *b) { b.title = names[i]; }];
        [out addObject:@{@"id": f.findingID, @"title": f.title}];
    }
    printf("%s\n", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:out options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
    return 0;
}

/// Exercises legacy staging in the real Wrap Up runner, with a move during the config part's undo note.
static void MoveStagingDuringConfigNote(NSString *tree) {
    Method decision = class_getInstanceMethod(MMRemovalDecision.class, @selector(deleteNow));
    method_setImplementation(decision, imp_implementationWithBlock(^BOOL(MMRemovalDecision *d) {
        return d.thing == MMRemovalClutter || d.thing == MMRemovalConfigFiles;
    }));

    SEL selector = @selector(note:payload:);
    Method method = class_getInstanceMethod(MMUndo.class, selector);
    void (*note)(MMUndo *, SEL, MMUndoRecord *, NSDictionary *) = (void *)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(MMUndo *undo, MMUndoRecord *r, NSDictionary *payload) {
        NSString *folder = MMRecordString(payload, @"stagedIn");
        if (folder && [MMRecordString(r.payload, @"configRoot") isEqualToString:tree]) {
            NSFileManager *fm = NSFileManager.defaultManager;
            if ([fm moveItemAtPath:folder toPath:[folder stringByAppendingString:@".moved"] error:nil])
                [fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil];
        }
        note(undo, selector, r, payload);
    }));
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();
        NSString *home = Env(@"MINMACS_HOME");
        for (NSString *k in @[@"MINMACS_ROOTS", @"MINMACS_CLUTTER_ROOT"])
            if (!Inside(Env(k), home)) { fprintf(stderr, "tool: %s must sit inside MINMACS_HOME\n", k.UTF8String); return 9; }
        if (argc < 3) { fprintf(stderr, "usage: tool verb <words...> | tool card <path>\n"); return 2; }
        if (!strcmp(argv[1], "helpers") && argc == 4) return Helpers(@(argv[2]), @(argv[3]));
        if (!strcmp(argv[1], "listening") && argc <= 4) {
            NSInteger port = [@(argv[2]) integerValue];
            NSInteger attempts = argc == 4 ? [@(argv[3]) integerValue] : 1;
            if (port < 1 || port > UINT16_MAX || attempts < 1) return 2;
            NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
            BOOL ready = NO;
            for (NSInteger i = 0; i < attempts && !ready; i++) {
                ready = MMMinMacsPortListeningForTest((uint16_t)port);
            }
            printf("%.3f\n", (NSProcessInfo.processInfo.systemUptime - start) * 1000);
            return ready ? 0 : 1;
        }
        MMRegisterExpert(MMLocoHost.shared);
        MMRegisterExpert(MMMinMacsExpert.shared);
        MMRegisterExpert(MMNooNooExpert.shared);
        MMRegisterExpert(MMWorkForestExpert.shared);
        MMMinMacsExpert.shared.inputFrom = ^MMMinMacsInput *(MMFacts *f) { return FixtureApps(f); };
        if (Env(@"WU_TABS").length) {
            WUBridge *bridge = [WUBridge new];
            bridge.path = Env(@"WU_TABS"); bridge.moveURL = Env(@"WU_MOVE_URL");
            MMMinMacsUseTabBridge(bridge);
        }
        if (Env(@"WU_BROWSER").length) MMMinMacsAddTestBrowser(Env(@"WU_BROWSER"));
        WUSource *src = [WUSource new];
        MMSetCLIFactSource(src);
        MMGraph.shared.source = src;
        WalkRoots();
        MMClutterCatalog *c = MMClutterCatalog.shared;
        NSMutableArray *projects = [NSMutableArray new];
        for (MMWorktree *w in MMRepoIndex.shared.worktrees) if (w.path) [projects addObject:w.path];
        c.projects = projects;
        OffMain(^{ (void)[c scan]; });

        if (!strcmp(argv[1], "card")) {
            NSString *path = @(argv[2]).stringByStandardizingPath;
            __block MMSnapshot *s = nil;
            // As the graph queue does in the app: the snapshot, then what each menu reads from it, off main.
            // Its worktree walks finish first, as for a verb: this process has no walk of its own yet, so a cached
            // read queues one in the background, and while it has node_modules open the caches part is correctly
            // kept as in use and the card offers no Wrap Up. In the app that walk ends and the next build offers it.
            OffMain(^{
                BOOL readNow = MMWFReadNow;
                MMWFReadNow = YES;
                s = MMCLISnapshot(NO);
                MMWFReadNow = readNow;
            });
            MMFinding *f = nil;
            for (MMFinding *x in [s findingsFor:@"workforest"]) {
                char buf[PATH_MAX];
                NSString *real = realpath(path.fileSystemRepresentation, buf) ? @(buf) : path;
                if ([x.path isEqualToString:path] || [x.path isEqualToString:real]) f = x;
            }
            if (!f) { fprintf(stderr, "tool: no worktree finding at %s\n", argv[2]); return 1; }
            // In the app the menu queues this check and shows the card again after it. Here it runs first.
            MMWFTree *t = MMWFTreeOf(f);
            OffMain(^{ (void)MMWrapUpConfigOnly(t.path, t.head, t.untracked, YES); [s prepareFor:MMExperts()]; });
            MMWFView *prepared = [s preparedFor:@"workforest"];
            BOOL deferred = [prepared isKindOfClass:MMWFView.class] && !prepared.wrapUps.count;
            __block MMCardSpec *card = [MMWorkForestExpert.shared cardFor:f snapshot:s];
            if (f.proposal && t.merged.length && !t.isMain && !t.missing) {
                __block BOOL ready = NO;
                for (MMActionSpec *a in card.actions) if ([a.title hasPrefix:@"Wrap Up"]) deferred = NO;
                card.onUpdate = ^(MMCardSpec *updated) { ready = NSThread.isMainThread; card = updated; };
                NSDate *until = [NSDate dateWithTimeIntervalSinceNow:10];
                while (!ready && until.timeIntervalSinceNow > 0)
                    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
                if (!ready) return 1;
                MMCardSpec *cached = [MMWorkForestExpert.shared cardFor:f snapshot:s];
                deferred = deferred && cached.actions.count == card.actions.count;
            }
            NSMutableArray *actions = [NSMutableArray new];
            for (MMActionSpec *a in card.actions) [actions addObject:@{@"title": a.title ?: @"", @"tail": a.tail ?: @"", @"disabled": a.disabledReason ?: @""}];
            PrintJSON(@{@"deferred": @(deferred), @"title": card.title ?: @"", @"status": [NSString stringWithFormat:@"%@ %@", card.statusWord, card.statusText], @"actions": actions});
            return 0;
        }
        if (!strcmp(argv[1], "plan") && argc > 3) {
            // On main, where the tabs part never waits: it uses the last read, or queues one in the background.
            NSString *path = @(argv[2]).stringByStandardizingPath;
            int n = atoi(argv[3]);
            NSMutableArray *rounds = [NSMutableArray new];
            for (int i = 0; i < n; i++) {
                __block MMSnapshot *s = nil;
                OffMain(^{ s = MMCLISnapshot(NO); });
                MMWrapUpPlan *plan = MMWrapUpPlanFor(path, s);
                NSMutableArray *parts = [NSMutableArray new];
                for (MMWrapUpPart *p in plan.parts) [parts addObject:[NSString stringWithFormat:@"%@ %@", MMWrapUpStepName(p.step), p.title]];
                [rounds addObject:parts];
                if (i + 1 < n) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
            }
            PrintJSON(rounds);
            return 0;
        }
        if (!strcmp(argv[1], "walks") && argc == 3) {
            // Issue #215: a plan on an older snapshot, made off main after a newer build, as the window's build makes
            // it on a busy Mac. It reads that snapshot alone. MMWrapUpCheck then reads the disk fresh.
            // MMTreeDisk keeps each walk by the resolved path, as WorkForest reads it: /private/var, not /var.
            char buf[PATH_MAX];
            NSString *path = realpath(argv[2], buf) ? @(buf) : @(argv[2]).stringByStandardizingPath;
            __block NSDictionary *j = nil;
            OffMain(^{
                MMTreeDisk *disk = MMTreeDisk.shared;
                // Finish the snapshots' own size reads before measuring the plan. A queued read could still be
                // running while the plan uses the older snapshot and would change the same generation counter.
                MMWFReadNow = YES;
                MMSnapshot *old = MMCLISnapshot(NO);
                MMSnapshot *now = MMCLISnapshot(NO);             // WorkForest now holds the newer build's facts
                MMWFReadNow = NO;
                // Issue #352: the walks themselves, as the generation moves only for a walk that found new facts.
                uint64_t before = [disk.stats[@"walks"] unsignedLongLongValue];
                MMWrapUpPlan *plan = MMWrapUpPlanFor(path, old);
                uint64_t planned = [disk.stats[@"walks"] unsignedLongLongValue];
                NSString *check = MMWrapUpCheck(plan);
                uint64_t checked = [disk.stats[@"walks"] unsignedLongLongValue];
                j = @{@"newer": old.facts != now.facts ? @YES : @NO, @"whyNot": plan.whyNot ?: @"", @"check": check ?: @"",
                      @"planWalks": @(planned - before), @"checkWalks": @(checked - planned)};
            });
            PrintJSON(j);
            return 0;
        }
        if (!strcmp(argv[1], "leave-waiting") && argc == 3) return LeaveWaiting(@(argv[2]));
        BOOL locohost = !strcmp(argv[1], "locohost");
        if (!locohost && strcmp(argv[1], "verb")) { fprintf(stderr, "tool: unknown command %s\n", argv[1]); return 2; }
        NSMutableArray *words = [NSMutableArray new];
        for (int i = 2; i < argc; i++) [words addObject:@(argv[i])];
        NSDictionary *req = @{@"cli": words, @"program": locohost ? @"locohost" : @"minmacs", @"cwd": NSFileManager.defaultManager.currentDirectoryPath};
        __block NSDictionary *reply;
        BOOL wrapUp = words.count >= 2 && [words[0] isEqual:@"work"] && [words[1] isEqual:@"wrap-up"];
        if (wrapUp && words.count > 2 && Inside(words[2], home) && Env(@"WU_STAGE_NOTE_RACE"))
            MoveStagingDuringConfigNote(words[2]);
        OffMain(^{
            // Finish the cold snapshot's worktree walks before Wrap Up rechecks the caches. A queued walk can
            // still have node_modules open during the recheck, which correctly keeps an open cache.
            BOOL readNow = MMWFReadNow;
            if (wrapUp) MMWFReadNow = YES;
            reply = MMCLIReply(req);
            MMWFReadNow = readNow;
        });
        fputs([reply[@"out"] description].UTF8String ?: "", stdout);
        fputs([reply[@"err"] description].UTF8String ?: "", stderr);
        fflush(stdout);
        return [reply[@"status"] intValue];
    }
}
