// Checks for the menu window's feed and Fix Everything's runner, issue #62. test/window.sh builds this with all of
// Sources/Core, the feed and runner files of Sources/Shell, and the plain model of Sources/UI/Window.
// The fixture helpers are test/performance/performance.m's own: its fake sample, worktrees, git facts, sessions,
// agents and experts. That file is included below with its main renamed, so the two sections share one world maker.
// Here the facts have the shape the real experts write, and the actions act: on files this tool made inside the
// fixture folder, through MMRemovalDecide and MMRemovalApply as the real removal paths do, so a removed file lands in
// $MINMACS_HOME/Trash: MMRemovalDecide never deletes at once. A stop or a quit only writes its
// key to a list. No process starts, and no server, worktree, cache or app outside the fixture folder is read.
// Usage: window <fixture dir> model | calm | run | stop | inside | refused | controller | smart | delete | welcome | unmeasured | planned | agentport | overlap | log-words | log-controller | log-undo | pulls | ask-engine | ask-controller | ask-rows | ask-claude | ask-claude-controller
#define main PerformanceMain
#import "../performance/performance.m"
#undef main
#import "Shell/MMWindowFeed.h"
#import "Shell/MMWindowJSON.h"
#import "Shell/MMFixRunner.h"

/// The render's made-up days, Sources/UI/Window/MMWindowFixture.m. Declared here and not imported: its header brings
/// AppKit, whose names clash with this file's fakes.
MMWindowModel *MMWindowFixture(NSString *name);

#pragma mark - Experts whose actions act on fixtures

static NSMutableArray<NSString *> *gRan;        // the finding id of each action that ran, in order
static NSMutableSet<NSString *> *gNowKept;      // finding ids the fresh check keeps: they changed since the snapshot
static NSMutableSet<NSString *> *gRefuses;      // finding ids whose action runs and fails, as an app that will not quit

@interface WAction : TAction
@end
@implementation WAction
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMFinding *f = self.finding;
    @synchronized (gRan) { [gRan addObject:f.findingID]; }
    NSString *verb = f.proposal.verb;
    if ([gRefuses containsObject:f.findingID]) { if (error) *error = @"it did not quit. It may be asking to save"; return NO; }
    // A stop, a quit or a tab close ends nothing here. Only a removal touches the disk, and only inside the fixtures.
    if (![verb isEqualToString:@"remove"]) return YES;
    if (![f.path hasPrefix:gDir]) { if (error) *error = @"not a fixture path"; return NO; }
    // Where it goes is MMRemovalDecide's one answer, a way back, on the fixture's own facts. A worktree here is merged and
    // clean, node_modules is build output its tool rebuilds, and DerivedData stands for a cache whose row does not
    // say rebuilt. git is not run: the worktree's folder goes to the Trash in git's place.
    MMRemovalDecision *d;
    if ([f.kind isEqualToString:@"worktree"]) {
        MMRemovalFacts *now = [MMRemovalFacts worktreeKnown:YES merged:YES upstreamGone:NO dirty:0 untracked:0 unpushed:0 stashes:0];
        d = MMRemovalDecide(MMRemovalWorktree, now, record.by);
        MMRemovalDecision *ignored = MMRemovalDecide(MMRemovalIgnoredFiles, now, record.by);
        MMRemovalNote(record, d, nil);
        MMRemovalNote(record, ignored, @"ignored");
        NSString *err = nil;
        if (!ignored.deleteNow && ![MMUndo.shared recover:@[@".env"] from:f.path record:record error:&err]) { if (error) *error = err; return NO; }
    } else {
        MMRemovalFacts *now = [MMRemovalFacts new];
        now.klass = MMClutterBuild; now.free = YES; now.rebuilt = [f.facts[@"kindTitle"] isEqual:@"node_modules"];
        d = MMRemovalDecide(MMRemovalClutter, now, record.by);
        MMRemovalNote(record, d, nil);
    }
    MMRemovalAsk(record, @[f.path]);
    NSError *e = nil;
    if (!MMRemovalApply(f.path, d, record, &e)) { if (error) *error = e.localizedDescription; return NO; }
    MMRemovalDone(record, nil);
    if ([f.kind isEqualToString:@"worktree"]) MMRemovalDone(record, @"ignored");
    return YES;
}
@end

/// Keeps what the facts say to keep and what changed since the snapshot. It has a mode rule, as the real ones do.
@interface WPolicy : TPolicy
@end
@implementation WPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    if ([gNowKept containsObject:f.findingID]) return @"it is in use now";
    return [super workKeeps:f facts:facts];
}
- (NSString *)modeKeeps:(MMFinding *)f mode:(MMMode)m review:(MMReview *)r { return nil; }
@end

@interface WLidPrefs : NSObject
@property BOOL lid;
@end
@implementation WLidPrefs @end
/// The keys of MMINState that the lid switch reads.
@interface WLidState : NSObject
@property WLidPrefs *prefs; @property NSString *pauseReason, *lidProblem; @property BOOL lidLive, otherApp, laptop;
@end
@implementation WLidState @end

@interface WExpert : TExpert
@property WLidState *state;
@end
@implementation WExpert
- (id<MMExpertPolicy>)policy { static WPolicy *p; static dispatch_once_t once; dispatch_once(&once, ^{ p = [WPolicy new]; }); return p; }
- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step {
    if (!f.proposal) return nil;
    WAction *a = [WAction new]; a.finding = f; return a;
}
- (NSArray<MMWrapUpPart *> *)wrapUpParts:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    NSMutableArray *out = [NSMutableArray new];
    for (MMWrapUpPart *p in [super wrapUpParts:subject snapshot:s]) {
        WAction *a = [WAction new]; a.finding = p.action.finding;
        [out addObject:[MMWrapUpPart step:p.step expert:p.expert title:p.title action:a policy:[self policy]]];
    }
    return out;
}
@end

static WExpert *gLid;

static void RegisterW(void) {
    for (NSString *e in @[@"locohost", @"minmacs", @"workforest", @"noonoo", @"insomnia"]) {
        WExpert *x = [WExpert new]; x.eid = e; MMRegisterExpert(x);
        if ([e isEqualToString:@"insomnia"]) gLid = x;
    }
}

/// Fresh facts are the snapshot's own: nothing in this world moves but gNowKept.
@interface WSource : NSObject <MMFactSource>
@property MMFacts *facts;
@end
@implementation WSource
- (MMFacts *)factsFor:(uint64_t)generation { return self.facts; }
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return self.facts; }
@end

#pragma mark - The world

static NSString *File(NSString *dir, NSString *name) {
    NSString *p = [Dir(dir) stringByAppendingPathComponent:name];
    [@"fixture\n" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return p;
}

static const uint64_t kDiskTotal = 994ull * 1000 * 1000 * 1000, kDiskFree = 182ull * 1000 * 1000 * 1000;

/// A finished workstream, a merged worktree, servers, an agent that asks, apps, clutter and a tool's own cleanup.
static void World(void) {
    Reset();
    gRan = [NSMutableArray new]; gNowKept = [NSMutableSet new]; gRefuses = [NSMutableSet new];
    NSString *w1 = Dir(@"trees/fix-auth-redirect"), *w2 = Dir(@"trees/old-spike"), *w3 = Dir(@"repo"), *w4 = Dir(@"trees/wip");
    NSString *lib = Dir(@"library"), *derived = Dir(@"library/DerivedData");
    File(@"trees/old-spike", @".env"); File(@"library/DerivedData", @"index");
    File(@"trees/fix-auth-redirect", @".env"); File(@"trees/fix-auth-redirect/node_modules", @"index.js");
    Tree(w1, NO, MMMergedSquash); Tree(w2, NO, MMMergedAncestor); Tree(w3, YES, MMMergedNone); Tree(w4, NO, MMMergedNone);
    Session(w1);
    Proc(71001, 300 * MB); Proc(71002, 512 * MB); Proc(71003, 100 * MB);
    Proc(71010, 388 * MB); Proc(71011, 200 * MB); Proc(71020, 1536 * MB); Proc(71021, 3 * GB); Proc(71030, 64 * MB);
    gChildren[@71010] = @[@71002];
    Agent(71010, MMAgentWaiting, 900 * MB); Agent(71011, MMAgentWorking, 200 * MB);
    TSession *titled = [TSession new];
    titled.agent = @"claude-code"; titled.sessionID = @"s-71010"; titled.cwd = Dir(@"elsewhere"); titled.title = @"Tune the\n ranking ";
    titled.started = [NSDate dateWithTimeIntervalSinceNow:-600]; titled.lastActive = NSDate.date;
    [gSessions addObject:titled];
    NSNumber *hourAgo = @(NSDate.date.timeIntervalSince1970 - 3600);
    gFindings[@"locohost"] = @[
        Finding(@"locohost", @"server", @"w1#dev", @":3000 Vite fix-auth-redirect", w1, 71001, 300 * MB, 0, P(@"stop", MMReversibleRestart),
                @{@"port": @3000, @"framework": @"Vite", @"project": @"fix-auth-redirect", @"state": @"idle", @"lastActive": hourAgo, @"uptimeSeconds": @7200,
                  @"launcher": @"pnpm dev · cmux"}),
        Finding(@"locohost", @"server", @"app#dev", @":3001 Next.js app", Dir(@"app"), 71002, 512 * MB, 0, P(@"stop", MMReversibleRestart),
                @{@"port": @3001, @"framework": @"Next.js", @"project": @"app", @"state": @"idle", @"where": @"Ghostty, tab 2", @"agent": @"Claude Code",
                  @"lastActive": hourAgo, @"uptimeSeconds": @86400}),
        Finding(@"locohost", @"server", @"db", @":5432 Postgres db", Dir(@"db"), 71003, 100 * MB, 0, P(@"stop", MMReversibleRestart),
                // Run from the disk's top, so Core names its project by its process, and its starter is gone.
                @{@"port": @5432, @"framework": @"Postgres", @"project": @"postgres", @"name": @"postgres", @"launcher": @"parent exited",
                  @"state": @"active", @"protected": @YES, @"keep": @"protected"})];
    gFindings[@"minmacs"] = @[
        // As the expert writes them: every agent of one harness has the harness's name. What tells them apart is the
        // session's title, which only the first has here, and the project folder.
        Finding(@"minmacs", @"agent", @"claude-code:s-71010", @"Claude Code", nil, 71010, 900 * MB, 0, nil,
                @{@"harnessID": @"claude-code", @"name": @"Claude Code", @"state": @"waits on you", @"project": Dir(@"app"), @"why": @"a permission prompt is open", @"pid": @71010}),
        Finding(@"minmacs", @"agent", @"claude-code:s-71011", @"Claude Code", nil, 71011, 200 * MB, 0, nil,
                @{@"harnessID": @"claude-code", @"name": @"Claude Code", @"state": @"working", @"project": Dir(@"app"), @"pid": @71011}),
        Finding(@"minmacs", @"app", @"com.example.chat", @"Chat", nil, 71020, 1536 * MB, 0, P(@"quit", MMReversibleRelaunch),
                @{@"bundleID": @"com.example.chat", @"name": @"Chat", @"group": @"quit"}),
        Finding(@"minmacs", @"app", @"com.example.editor", @"Editor", nil, 71021, 3 * GB, 0, nil,
                @{@"bundleID": @"com.example.editor", @"name": @"Editor", @"group": @"spared", @"reason": @"an agent works in it", @"agent": @"Claude Code"})];
    gParts[w1] = @[
        Finding(@"minmacs", @"helper", [w1 stringByAppendingString:@"#chrome-headless"], @"chrome-headless", w1, 71030, 64 * MB, 0,
                P(@"stop", MMReversibleRestart), @{@"name": @"chrome-headless", @"cwd": w1, @"worktree": w1}),
        Finding(@"minmacs", @"tabs", [w1 stringByAppendingString:@"#com.example.browser"], @"Browser", nil, 0, 0, 0,
                P(@"close-tabs", MMReversibleRelaunch), @{@"bundleID": @"com.example.browser", @"name": @"Browser", @"ports": @[@3000], @"worktree": w1,
                                                         @"urls": @[@"http://localhost:3000/", @"http://localhost:3000/a", @"http://127.0.0.1:3000/b"]})];
    // The repo was worked on 72 minutes ago, which Core's quietDays rounds to 0.0 days; the others 12 days ago, all at
    // one time, so the window orders them by size.
    NSTimeInterval now = floor(NSDate.date.timeIntervalSince1970);
    NSDictionary *(^tree)(NSString *, id, NSInteger, NSInteger) = ^(NSString *path, id merged, NSInteger dirty, NSInteger unpushed) {
        BOOL recent = [path isEqualToString:w3];
        return @{@"path": path, @"branch": path.lastPathComponent, @"merged": merged, @"dirty": @(dirty), @"untracked": @0, @"unpushed": @(unpushed),
                 @"lastWorkAt": @(now - (recent ? 72 * 60 + 20 : 12 * 86400 + 20)), @"quietDays": recent ? @0.0 : @12.0};
    };
    gFindings[@"workforest"] = @[
        Finding(@"workforest", @"worktree", w1, @"repo/fix-auth-redirect", w1, 0, 0, 2500 * MB, P(@"remove", MMReversibleRestart), tree(w1, @"squash", 0, 0)),
        Finding(@"workforest", @"worktree", w2, @"repo/old-spike", w2, 0, 0, 5 * GB, P(@"remove", MMReversibleRestart), tree(w2, @"ancestor", 0, 0)),
        Finding(@"workforest", @"worktree", w3, @"repo", w3, 0, 0, 10 * GB, nil, tree(w3, NSNull.null, 0, 0)),
        Finding(@"workforest", @"worktree", w4, @"repo/wip", w4, 0, 0, 1 * GB, P(@"remove", MMReversibleRestart), tree(w4, NSNull.null, 3, 2))];
    gFindings[@"noonoo"] = @[
        Finding(@"noonoo", @"clutter", @"node_modules:w1", @"node_modules", [w1 stringByAppendingPathComponent:@"node_modules"], 0, 0, 1229 * MB,
                P(@"remove", MMReversibleTrash), @{@"kindTitle": @"node_modules", @"name": @"node_modules", @"state": @"free", @"owner": @"fix-auth-redirect"}),
        Finding(@"noonoo", @"clutter", @"derived-data", @"DerivedData", derived, 0, 0, 14 * GB, P(@"remove", MMReversibleTrash),
                @{@"kindTitle": @"Xcode build output", @"name": @"DerivedData", @"state": @"free", @"lastUsed": hourAgo}),
        Finding(@"noonoo", @"clutter", @"pnpm-store", @"pnpm store", [lib stringByAppendingPathComponent:@"pnpm"], 0, 0, 6 * GB,
                P(@"clean", MMReversibleToolCommand), @{@"kindTitle": @"pnpm store", @"name": @"pnpm store", @"state": @"free"}),
        Finding(@"noonoo", @"clutter", @"sims", @"Simulators", [lib stringByAppendingPathComponent:@"Sims"], 0, 0, 3 * GB, nil,
                @{@"kindTitle": @"Simulators", @"name": @"Simulators", @"state": @"live"})];
    gFindings[@"insomnia"] = @[];
}

/// The hour a real snapshot carries: the Mac, the disk and one agent's tree.
static MMHistoryView *WorldHour(void) {
    MMHistory *h = [MMHistory new];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    [h noteMacCPU:10 memoryUsed:8 * GB diskFree:kDiskFree at:now];
    MMHistoryTreeSample *t = [MMHistoryTreeSample new];
    t.kind = MMHistoryAgent; t.key = (MMProcKey){ 71010, 7 }; t.cpuPercent = 20; t.footprint = 900 * MB; t.state = MMAgentWaiting;
    t.label = @"claude-code"; t.ident = @"s-71010";
    [h noteTrees:@[t] at:now];
    return [h viewAt:now];
}

static MMSnapshot *WorldSnapshot(void) {
    MMSnapshot *s = Snapshot(kDiskTotal, kDiskFree, 1);
    [s setValue:WorldHour() forKey:@"history"];
    WSource *src = [WSource new]; src.facts = s.facts;
    MMGraph.shared.source = src;
    return s;
}

static MMPerformance *Build(MMSnapshot *s) {
    __block MMPerformance *p;
    dispatch_sync(MMQueue(@"windowtest", @"build", QOS_CLASS_USER_INITIATED), ^{ p = [MMPerformance from:s history:s.history lookBack:nil]; });
    return p;
}

static NSArray<MMWindowRow *> *Rows(MMWindowModel *m) {
    NSMutableArray *a = [NSMutableArray new];
    for (MMWindowGroup *g in [m.memoryGroups arrayByAddingObjectsFromArray:m.diskGroups]) [a addObjectsFromArray:g.rows];
    return a;
}

/// Every string the window shows, so the checks can read them for words that must not be there.
static NSArray<NSString *> *Shown(MMWindowModel *m) {
    NSMutableArray *a = [NSMutableArray new];
    void (^add)(NSString *) = ^(NSString *s) { if (s.length) [a addObject:s]; };
    add(m.asks); add(m.memoryHour.title); add(m.memoryHour.explain); add(m.diskHour.title); add(m.diskHour.explain);
    for (MMWindowGroup *g in [m.memoryGroups arrayByAddingObjectsFromArray:m.diskGroups]) add(g.title);
    for (MMWindowRow *r in Rows(m)) { add(r.name); add(r.state); for (MMWindowFact *f in r.facts) { add(f.label); add(f.value); } }
    for (MMWindowFix *f in m.fixes) add(f.title);
    add(m.run.step); add(m.run.endTitle); add(m.run.endNote);
    for (MMWindowRule *r in m.settings.rules) { add(r.title); add(r.note); for (MMWindowChoice *c in r.choices) { add(c.title); add(c.explain); } }
    for (MMWindowSwitch *w in m.settings.switches) { add(w.title); add(w.note); }
    return a;
}

static NSString *Bad(NSArray<NSString *> *shown) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"locohost|workforest|noo-?noo|insomnia|is clean|all good|for good|everything is fine"
                                                                        options:NSRegularExpressionCaseInsensitive error:nil];
    NSMutableArray *bad = [NSMutableArray new];
    for (NSString *s in shown) if ([re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)]) [bad addObject:s];
    return [bad componentsJoinedByString:@" | "];
}

#pragma mark - The model

static void WindowModel(void) {
    World();
    MMSetMode(@"locohost", MMModeEager, @"test"); MMSetMode(@"minmacs", MMModeIdle, @"test");
    WLidState *lid = [WLidState new]; lid.prefs = [WLidPrefs new]; lid.prefs.lid = YES; lid.laptop = YES; lid.pauseReason = @"battery under 20%";
    gLid.state = lid;
    MMSnapshot *s = WorldSnapshot();
    MMPerformance *p = Build(s);
    MMWindowModel *m = MMWindowModelFrom(s, p, [MMWindowExtras readWithLogin:YES]);
    NSDictionary *j = m.json;

    // The groups and their order.
    NSString *(^titles)(NSArray<MMWindowGroup *> *) = ^(NSArray<MMWindowGroup *> *gs) {
        NSMutableArray *a = [NSMutableArray new];
        for (MMWindowGroup *g in gs) [a addObject:[NSString stringWithFormat:@"%@=%@:%lu", g.key, g.title, (unsigned long)g.rows.count]];
        return [a componentsJoinedByString:@" "];
    };
    T(@"window: memory groups, in order, with their rows", @"servers=Servers:3 agents=Agents:2 apps=Apps and helpers:4 rest=macOS and background:1", titles(m.memoryGroups));
    T(@"window: disk groups, in order, with their rows", @"worktrees=Worktrees:4 caches=Caches:4", titles(m.diskGroups));
    BOOL sides = YES, sorted = YES;
    for (MMWindowGroup *g in m.memoryGroups) if (g.side != MMWindowMemory) sides = NO;
    for (MMWindowGroup *g in m.diskGroups) if (g.side != MMWindowDisk) sides = NO;
    for (MMWindowGroup *g in [m.memoryGroups arrayByAddingObjectsFromArray:m.diskGroups])
        for (NSUInteger i = 1; i < g.rows.count; i++) if (g.rows[i - 1].bytes < g.rows[i].bytes) sorted = NO;
    T(@"window: each group sits on its side, rows biggest first, and the worktrees most active first, then biggest", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(sides), YN(sorted)]);
    T(@"window: apps, helpers and tabs share a group and keep their kinds", @"app,app,helper,tabs",
      [[[m.memoryGroups[2].rows valueForKey:@"json"] valueForKey:@"kind"] componentsJoinedByString:@","]);

    // The rows.
    // The rest of the memory has rows of its own, by category, rest.m: here the rows of the Performance model.
    NSArray<MMWindowRow *> *found = [Rows(m) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"kind != %d", MMWindowSystem]];
    NSSet *keys = [NSSet setWithArray:[found valueForKey:@"key"]];
    NSMutableSet *want = [NSMutableSet new];
    for (MMPerformanceGroup *g in [p.memoryGroups arrayByAddingObjectsFromArray:p.diskGroups]) [want addObjectsFromArray:[g.rows valueForKey:@"key"]];
    T(@"window: every row has its own key, the Performance row's", @"17 yes", [NSString stringWithFormat:@"%lu %@", (unsigned long)keys.count,
      YN([keys isEqualToSet:want] && keys.count == found.count)]);
    T(@"window: a server is named by its port and framework", @":3001 Next.js,:3000 Vite,:5432 Postgres", [[m.memoryGroups[0].rows valueForKey:@"name"] componentsJoinedByString:@","]);
    T(@"window: an agent by its session's title on one line, else by its project folder, never all by the harness, and a worktree by its branch",
      @"Tune the ranking | app | fix-auth-redirect",
      [NSString stringWithFormat:@"%@ | %@ | %@", m.memoryGroups[1].rows[0].name, m.memoryGroups[1].rows[1].name, [m row:[@"workforest:worktree:" stringByAppendingString:Dir(@"trees/fix-auth-redirect")]].name]);
    // A helper's row key carries its instance after a '|', so the check finds the helper by its kind, as the tabs check below does.
    MMWindowRow *leftHelper = nil;
    for (MMWindowRow *r in m.memoryGroups[2].rows) if (r.kind == MMWindowHelper) leftHelper = r;
    MMWindowFact *leftBy = nil;
    for (MMWindowFact *fact in leftHelper.facts) if ([fact.label isEqualToString:@"Left by"]) leftBy = fact;
    T(@"window: a helper's Left by is a press to the row of the worktree that left it", @"fix-auth-redirect yes",
      [NSString stringWithFormat:@"%@ %@", leftBy.value, YN([leftBy.link isEqualToString:[@"workforest:worktree:" stringByAppendingString:Dir(@"trees/fix-auth-redirect")]])]);
    // The words of an empty group. This test home has no folder to look in and no clutter root, so neither disk
    // group may say "found": nothing looked.
    NSString *(^notes)(MMWindowModel *) = ^(MMWindowModel *x) {
        NSArray *gs = [[x.memoryGroups arrayByAddingObjectsFromArray:x.diskGroups] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"key != %@", MMWindowRestGroup]];
        return [[gs valueForKey:@"emptyNote"] componentsJoinedByString:@" | "];
    };
    T(@"window: with no folder to look in, the empty disk groups claim no result", @"No servers found | No agents found | No apps found | No folders to look in | Not looked at", notes(m));
    // A folder to look in whose first walk has not ended: still looking. No walk starts here.
    NSArray *rootsWere = MMRepoIndex.shared.roots;
    MMRepoIndex.shared.roots = @[Dir(@"trees")];
    T(@"window: before the first walk of its folders ends, it says it is looking", @"Looking for worktrees",
      MMWindowModelFrom(s, p, [MMWindowExtras readWithLogin:YES]).diskGroups[0].emptyNote);
    MMRepoIndex.shared.roots = rootsWere;
    MMWindowExtras *looked = [MMWindowExtras new], *looking = [MMWindowExtras new];
    looking.worktreesLooked = looking.cachesLooked = MMWindowLookedNotYet;
    T(@"window: a look that ended says found, and one that still runs says looking", @"No worktrees found | No caches or leftovers found | Looking for worktrees | Looking for caches",
      [NSString stringWithFormat:@"%@ | %@", [notes(MMWindowModelFrom(s, p, looked)) substringFromIndex:@"No servers found | No agents found | No apps found | ".length],
       [notes(MMWindowModelFrom(s, p, looking)) substringFromIndex:@"No servers found | No agents found | No apps found | ".length]]);
    // What came back today reaches the model as two numbers, and none when no look-back was read.
    __block MMPerformance *back;
    dispatch_sync(MMQueue(@"windowtest", @"build", QOS_CLASS_USER_INITIATED), ^{
        back = [MMPerformance from:s history:s.history lookBack:[MMPerformanceLookBack fromSummary:@{@"today": @{@"memoryBack": @(250 * MB), @"diskBack": @(3 * GB)},
                                                                                                  @"total": @{@"memoryBack": @(9 * GB), @"diskBack": @(40 * GB)}}]];
    });
    MMWindowModel *mb2 = MMWindowModelFrom(s, back, nil);
    T(@"window: memory and disk back today come from the look-back, as two numbers", [NSString stringWithFormat:@"%llu %llu 0 0", 250 * MB, 3 * GB],
      [NSString stringWithFormat:@"%llu %llu %llu %llu", mb2.memoryBackToday, mb2.diskBackToday, m.memoryBackToday, m.diskBackToday]);
    T(@"window: --json carries them apart, with the disk's mark", @"diskBack,diskBackPartial,memoryBack", [[[mb2.json[@"backToday"] allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]);
    // Issue #83: a removal of today that nobody measured makes today's disk back no total, and the model carries that.
    dispatch_sync(MMQueue(@"windowtest", @"build", QOS_CLASS_USER_INITIATED), ^{
        back = [MMPerformance from:s history:s.history lookBack:[MMPerformanceLookBack fromSummary:@{@"today": @{@"memoryBack": @0, @"diskBack": @(3 * GB), @"diskBackPartial": @YES}}]];
    });
    MMWindowModel *mb3 = MMWindowModelFrom(s, back, nil);
    T(@"window: today's disk back is marked as no total when the look-back says so, and only then", @"no no yes yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@", YN([[mb2 valueForKey:@"diskBackTodayPartial"] boolValue]), YN([mb2.json[@"backToday"][@"diskBackPartial"] boolValue]),
       YN([[mb3 valueForKey:@"diskBackTodayPartial"] boolValue]), YN([mb3.json[@"backToday"][@"diskBackPartial"] boolValue])]);
    MMWindowRow *next = [m row:@"locohost:server:app#dev"], *db = [m row:@"locohost:server:db"], *asks = [m row:@"minmacs:agent:claude-code:s-71010"];
    MMWindowRow *chat = [m row:@"minmacs:app:com.example.chat"], *editor = [m row:@"minmacs:app:com.example.editor"];
    MMWindowRow *wip = [m row:[@"workforest:worktree:" stringByAppendingString:Dir(@"trees/wip")]], *spike = [m row:[@"workforest:worktree:" stringByAppendingString:Dir(@"trees/old-spike")]];
    MMWindowRow *sims = [m row:@"noonoo:clutter:sims"], *tabs = nil, *helper = nil;
    for (MMWindowRow *r in m.memoryGroups[2].rows) { if (r.kind == MMWindowTabs) tabs = r; if (r.kind == MMWindowHelper) helper = r; }
    T(@"window: icon hints are the framework, the harness and the bundle id", @"Next.js claude-code com.example.chat com.example.browser",
      [NSString stringWithFormat:@"%@ %@ %@ %@", next.iconHint, asks.iconHint, chat.iconHint, tabs.iconHint]);
    T(@"window: one quiet word where a fact gives one", @"idle kept asks will close kept changed merged in use left behind",
      [@[next.state ?: @"-", db.state ?: @"-", asks.state ?: @"-", chat.state ?: @"-", editor.state ?: @"-", wip.state ?: @"-", spike.state ?: @"-",
         sims.state ?: @"-", helper.state ?: @"-"] componentsJoinedByString:@" "]);
    // Quiet is a fact of the row: an idle server, a helper, a worktree with nothing uncommitted. An active server, an
    // agent that asks, a changed worktree and a cache in use are not, and neither is an app whose CPU is not known.
    T(@"window: a row is quiet only when a fact says nothing is going on in it", @"yes no no no yes no yes no",
      [@[YN(next.quiet), YN(db.quiet), YN(asks.quiet), YN(chat.quiet), YN(helper.quiet), YN(wip.quiet), YN(spike.quiet), YN(sims.quiet)] componentsJoinedByString:@" "]);
    // The story's first line: a kept app's reason, written for a person, is its sentence. An agent's raw why, a word
    // about its processes such as "a permission prompt is open" here or "child caffeinate", is in no fact at all.
    T(@"window: the story's first line uses plain words only", @"2 Asks you. (null) | 0 Stays. An agent works in it. | Agent; Project; Last active; Server; Processes",
      [NSString stringWithFormat:@"%ld %@ %@ | %ld %@ %@ | %@", (long)asks.fate.kind, asks.fate.lead, asks.fate.note, (long)editor.fate.kind, editor.fate.lead, editor.fate.note,
       [[asks.storyFacts valueForKey:@"label"] componentsJoinedByString:@"; "]]);
    // One disk, one size: the graph's line and the window's own rule give the same whole, in thousands as the Finder counts.
    T(@"window: the disk's size in the graph's line is the window's one size for it", @"yes",
      YN([m.diskHour.explain containsString:[NSString stringWithFormat:@"the %@ disk", MMWindowWholeText(m.ring.diskTotal, YES)]] &&
         [MMWindowWholeText(245107195904ull, YES) isEqualToString:@"245 GB"] && [MMWindowHourExplain(YES, 245107195904ull) isEqualToString:@"Lower means less room left on the 245 GB disk"]));
    // KB rounds up, so the last kilobyte under a megabyte reads as 1 MB, never 1024 KB or 1000 KB.
    T(@"window: sizes just under a MB read as 1 MB, never 1024 KB or 1000 KB", @"1 MB | 1 MB | 1 MB | 1 MB",
      [@[MMWindowSizeText(1023 * 1024 + 1, NO), MMWindowSizeText((1ull << 20) - 513, NO), MMWindowSizeText(999 * 1000 + 1, YES),
         MMWindowSizeText(1000 * 1000 - 501, YES)] componentsJoinedByString:@" | "]);
    T(@"window: 1023 KB and 999 KB stay in KB", @"1023 KB | 999 KB | 1 KB",
      [@[MMWindowSizeText(1023 * 1024, NO), MMWindowSizeText(999 * 1000, YES), MMWindowSizeText(12, YES)] componentsJoinedByString:@" | "]);
    T(@"window: a row with no such fact has no word", @"(nil)", [m row:[@"workforest:worktree:" stringByAppendingString:Dir(@"repo")]].state);
    T(@"window: a tabs row counts tabs and holds no bytes", @"3 0", [NSString stringWithFormat:@"%ld %llu", (long)tabs.tabs, tabs.bytes]);
    T(@"window: a tabs row with no bytes shows its count in its name and no size, and other rows show theirs", @"3 localhost tabs in Browser | no | :3001 Next.js | yes",
      [NSString stringWithFormat:@"%@ | %@ | %@ | %@", tabs.shownName, YN(tabs.showsSize), next.shownName, YN(next.showsSize)]);
    tabs.bytes = 64 * MB;
    T(@"window: tabs that do hold bytes show their size", @"yes", YN(tabs.showsSize));
    tabs.bytes = 0;
    T(@"window: the agent that asks needs you, and only it", @"1", @([[Rows(m) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"needsYou == YES"]] count]));
    T(@"window: needsYou sits on the asking agent", @"yes", YN(asks.needsYou));
    T(@"window: CPU is unknown where Core has no reading", @"-1 -1", [NSString stringWithFormat:@"%g %g", next.cpuPercent, spike.cpuPercent]);
    T(@"window: only an agent or a server whose tree Core follows has an hour", @"60 no no", [NSString stringWithFormat:@"%lu %@ %@",
      (unsigned long)asks.hour.count, YN(next.hour != nil), YN(spike.hour != nil || chat.hour != nil)]);
    T(@"window: the row's hour ends on its newest minute, in bytes", @(900 * MB), asks.hour.lastObject);
    NSString *(^story)(MMWindowRow *) = ^(MMWindowRow *r) {
        NSMutableArray *a = [NSMutableArray new];
        for (MMWindowFact *f in r.facts) [a addObject:[NSString stringWithFormat:@"%@=%@", f.label, f.value]];
        return [a componentsJoinedByString:@"; "];
    };
    // The agent that holds the server is named back last, by its row's name; a server no agent holds, db below, names none.
    T(@"window: a server's story", @"Port=:3001; Project=app; Runs in=Ghostty, tab 2; Started by=Claude Code; Idle=1 h; Running=1 d; Agent=Tune the ranking", story(next));
    T(@"window: an agent's story names its harness, and leaves the raw why out",
      [NSString stringWithFormat:@"Agent=Claude Code; Project=%@; Last active=just now; Server=:3001 Next.js; Processes=1 process under it · 512 MB; State=waits on you",
       [Dir(@"app") stringByAbbreviatingWithTildeInPath]], story(asks));
    // Said alone, as on a row's second line, each fact is a phrase.
    NSString *(^phrases)(MMWindowRow *) = ^(MMWindowRow *r) { return [[[r.storyFacts valueForKey:@"phrase"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != nil AND SELF != %@", NSNull.null]] componentsJoinedByString:@"; "]; };
    T(@"window: a server's facts as phrases", @"in app; runs in Ghostty, tab 2; started by Claude Code; idle for 1 h; up 1 d", phrases(next));
    T(@"window: a worktree's facts as phrases", @"3 files changed; 2 commits not pushed; untouched for 12 d", phrases(wip));
    MMWindowFact *(^labelled)(MMWindowRow *, NSString *) = ^MMWindowFact *(MMWindowRow *r, NSString *label) {
        for (MMWindowFact *f in r.facts) if ([f.label isEqualToString:label]) return f;
        return nil;
    };
    // Core's quietDays is rounded to tenths of a day: 72 minutes is 0.0 of one. The row reads the time of the last work.
    T(@"window: a worktree worked on 72 minutes ago says so, not just now", @"untouched for 1 h 12 min",
      labelled([m row:[@"workforest:worktree:" stringByAppendingString:Dir(@"repo")]], @"Untouched").phrase ?: @"none");
    MMWindowRow *vite = [m row:@"locohost:server:w1#dev"];
    T(@"window: a starter chain is said in words, and a gone starter as one", @"started by pnpm dev in cmux | its starter has quit",
      [NSString stringWithFormat:@"%@ | %@", labelled(vite, @"Started by").phrase, labelled(db, @"Started by").phrase]);
    T(@"window: a project Core names by its process is no folder", @"Port=:5432; Started by=a program that has quit", story(db));
    T(@"window: a kept app's story says why it stays", @"Used by=Claude Code; Stays=an agent works in it", story(editor));
    T(@"window: a worktree's story", [NSString stringWithFormat:@"Branch=wip; Files=3 changed; Not pushed=2 commits; Untouched=12 d; Folder=%@", Dir(@"trees/wip").stringByAbbreviatingWithTildeInPath], story(wip));

    // The asks line.
    T(@"window: the asks line", @"1 agent asks you", m.asks);

    // The ring and the hours. Memory and disk are two numbers.
    T(@"window: the ring's memory is the Performance model's", @"yes", YN(m.ring.memoryUsed == p.memory.used && m.ring.memoryTotal == p.memory.total));
    T(@"window: the ring's disk is free and total", @"182 994", [NSString stringWithFormat:@"%llu %llu", m.ring.diskFree / 1000000000, m.ring.diskTotal / 1000000000]);
    T(@"window: memory slices in ring order", @"servers,agents,apps,rest", [[m.ring.memory valueForKey:@"group"] componentsJoinedByString:@","]);
    T(@"window: disk slices in ring order", @"worktrees,caches,other", [[m.ring.disk valueForKey:@"group"] componentsJoinedByString:@","]);
    uint64_t ms = 0, ds = 0;
    for (MMWindowSlice *x in m.ring.memory) ms += x.bytes;
    for (MMWindowSlice *x in m.ring.disk) ds += x.bytes;
    T(@"window: the slices of each side add up to what is used", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(ms == m.ring.memoryUsed), YN(ds == m.ring.diskTotal - m.ring.diskFree)]);
    T(@"window: the helpers' part is in the apps slice", @(([p.memory.parts[MMPerformanceApps] unsignedLongLongValue] + [p.memory.parts[MMPerformanceHelpers] unsignedLongLongValue])), @(m.ring.memory[2].bytes));
    NSString *total = [NSString stringWithFormat:@"%.0f GB", round((double)NSProcessInfo.processInfo.physicalMemory / (double)GB)];
    T(@"window: the memory hour, with the Mac's real total", [NSString stringWithFormat:@"Memory in use | Higher means more of the %@ is in use | 60", total],
      [NSString stringWithFormat:@"%@ | %@ | %lu", m.memoryHour.title, m.memoryHour.explain, (unsigned long)m.memoryHour.values.count]);
    T(@"window: the disk hour, with the disk's real size", @"Disk free | Lower means less room left on the 994 GB disk | 60",
      [NSString stringWithFormat:@"%@ | %@ | %lu", m.diskHour.title, m.diskHour.explain, (unsigned long)m.diskHour.values.count]);
    T(@"window: a minute with no value is null, the newest is bytes", @"yes yes", [NSString stringWithFormat:@"%@ %@",
      YN(m.memoryHour.values[0] == NSNull.null), YN([m.memoryHour.values[59] isEqual:@(8 * GB)])]);
    NSString *w = Words(j);
    uint64_t sums[] = { m.ring.memoryUsed + (m.ring.diskTotal - m.ring.diskFree), m.ring.memoryTotal + m.ring.diskTotal,
                        m.ring.memoryUsed + m.ring.diskFree, m.memoryBack + m.diskBack };
    BOOL summed = NO;
    for (int i = 0; i < 4; i++) if ([w rangeOfString:[NSString stringWithFormat:@":%llu", sums[i]]].location != NSNotFound) { summed = YES; Info([NSString stringWithFormat:@"sum %d is in the JSON: %llu", i, sums[i]]); }
    for (MMWindowFix *f in m.fixes)
        if (f.memoryBack && f.diskBack && [w rangeOfString:[NSString stringWithFormat:@":%llu", f.memoryBack + f.diskBack]].location != NSNotFound) { summed = YES; Info([@"a fix's sum is in the JSON: " stringByAppendingString:f.title]); }
    T(@"window: memory and disk are never summed into one number", @"no", YN(summed));

    // The fixes.
    T(@"window: the fixes are the Performance model's, in its order", [[p.fixes valueForKey:@"key"] componentsJoinedByString:@","], [[m.fixes valueForKey:@"key"] componentsJoinedByString:@","]);
    T(@"window: each fix has a title in plain words",
      @"Clean pnpm store | Move 1 leftover to the Trash | Quit 1 app | Remove 1 merged worktree | Stop 1 idle server | Wrap Up fix-auth-redirect",
      [[[m.fixes valueForKey:@"title"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" | "]);
    uint64_t mb = 0, db2 = 0; NSInteger n = 0, needs = 0;
    for (MMPerformanceFix *f in p.fixes) { if (f.needsYou) { needs++; continue; } n++; mb += f.memoryBack; db2 += f.diskBack; }
    T(@"window: Fix Everything counts the fixes that need no press of their own, each side apart", [NSString stringWithFormat:@"%ld %llu %llu 1", (long)n, mb, db2],
      [NSString stringWithFormat:@"%ld %llu %llu %ld", (long)m.fixCount, m.memoryBack, m.diskBack, (long)needs]);
    NSMutableSet *marked = [NSMutableSet new], *touched = [NSMutableSet new];
    for (MMWindowRow *r in Rows(m)) if (r.inFix) [marked addObject:r.key];
    NSMutableSet *own = [NSMutableSet new];
    for (MMPerformanceFix *f in p.fixes) [f.needsYou ? own : touched addObjectsFromArray:f.rows];
    T(@"window: inFix marks the rows a press on Fix Everything acts on, and no other", @"yes 9", [NSString stringWithFormat:@"%@ %lu", YN([marked isEqualToSet:touched]), (unsigned long)marked.count]);
    BOOL ownMarked = NO;
    for (MMWindowRow *r in Rows(m)) if ([own containsObject:r.key] && r.inFix) ownMarked = YES;
    T(@"window: the row of a fix that waits for its own press, the pnpm store, carries no mark", @"1 no", [NSString stringWithFormat:@"%lu %@", (unsigned long)own.count, YN(ownMarked)]);

    // Settings.
    MMWindowSettings *st = m.settings;
    T(@"window: one rule per expert that has modes, and no removal card", @"servers,apps,worktrees,caches", [[st.rules valueForKey:@"ruleID"] componentsJoinedByString:@","]);
    BOOL three = YES;
    for (MMWindowRule *r in st.rules) {
        if (![[[r.choices valueForKey:@"title"] componentsJoinedByString:@","] isEqualToString:@"Off,Careful,Eager"]) three = NO;
        for (MMWindowChoice *c in r.choices) if (!c.explain.length) three = NO;
    }
    T(@"window: each rule has three choices, each with what it does", @"yes", YN(three));
    T(@"window: picked follows each expert's mode", @"2,0,1,1", [[st.rules valueForKey:@"picked"] componentsJoinedByString:@","]);
    // The render's Settings fixtures hold what the feed makes: the same cards, titles, choices and sentences, and the
    // same switches. A card or a word that differs fails here.
    NSString *(^words)(MMWindowSettings *) = ^NSString *(MMWindowSettings *x) {
        NSMutableArray *a = [NSMutableArray new];
        for (MMWindowRule *r in x.rules) {
            [a addObject:[NSString stringWithFormat:@"%@=%@", r.ruleID, r.title]];
            for (MMWindowChoice *c in r.choices) [a addObject:[NSString stringWithFormat:@"%@: %@", c.title, c.explain]];
        }
        for (MMWindowSwitch *w in x.switches) [a addObject:[NSString stringWithFormat:@"%@=%@", w.switchID, w.title]];
        return [a componentsJoinedByString:@" | "];
    };
    for (NSString *name in @[@"busy", @"removal", @"calm", @"empty", @"welcome"])
        T([NSString stringWithFormat:@"window: the render's %@ Settings says the feed's cards, word for word", name], words(st), words(MMWindowFixture(name).settings));
    T(@"window: the fixtures' notes are the feed's own sentences", @"1 ready. It waits for your press. | (nil) | This Mac has no lid.",
      [NSString stringWithFormat:@"%@ | %@ | %@", MMWindowFixture(@"busy").settings.rules[1].note, MMWindowFixture(@"calm").settings.rules[0].note ?: @"(nil)",
       (([[MMWindowFixture(@"calm").settings.switches filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"switchID == %@", @"lid"]] firstObject]).note)]);
    // That the rules still only watch is one badge on the cleanup card, from the time left of the rules that act.
    T(@"window: the watching badge says the time left short, once for the card", @"Starts in 23 h | Starts in 40 min | Starts in 2 d | (nil) | (nil)",
      [NSString stringWithFormat:@"%@ | %@ | %@ | %@ | %@", MMWindowFixture(@"calm").settings.startsIn, MMWindowStartsNote(40 * 60), MMWindowStartsNote(2 * 86400 + 60),
       MMWindowStartsNote(0) ?: @"(nil)", MMWindowFixture(@"busy").settings.startsIn ?: @"(nil)"]);
    NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:1000000];
    T(@"window: Keep awake now for a set time says how long is left, and nothing with no time", @"For 1 h 40 min more | For 2 h more | For 1 min more | (nil) | (nil)",
      [NSString stringWithFormat:@"%@ | %@ | %@ | %@ | %@", MMWindowAwakeNote(YES, [t0 dateByAddingTimeInterval:100 * 60], t0),
       MMWindowAwakeNote(YES, [t0 dateByAddingTimeInterval:7200], t0), MMWindowAwakeNote(YES, [t0 dateByAddingTimeInterval:5], t0),
       MMWindowAwakeNote(YES, nil, t0) ?: @"(nil)", MMWindowAwakeNote(NO, [t0 dateByAddingTimeInterval:600], t0) ?: @"(nil)"]);
    // D2: an old smart or delete in the pref brings no card back and changes no title. A leftover goes to the Trash.
    NSMutableArray *olds = [NSMutableArray new];
    for (NSString *v in @[@"smart", @"delete", @"trash"]) {
        MMSetPref(MMRemovalKey, v);
        MMWindowModel *m2 = MMWindowModelFrom(s, p, nil);
        [olds addObject:[NSString stringWithFormat:@"%@:%@:%@", v, [[m2.settings.rules valueForKey:@"ruleID"] componentsJoinedByString:@","],
                         [[[m2.fixes valueForKey:@"title"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS 'leftover'"]] firstObject]]];
    }
    MMSetPref(MMRemovalKey, nil);
    T(@"window: an old removal choice in the pref brings no card back, and the fix still says the Trash",
      @"smart:servers,apps,worktrees,caches:Move 1 leftover to the Trash delete:servers,apps,worktrees,caches:Move 1 leftover to the Trash trash:servers,apps,worktrees,caches:Move 1 leftover to the Trash",
      [olds componentsJoinedByString:@" "]);
    T(@"window: a rule that is off says what waits for the press", @"1 ready. It waits for your press.", st.rules[1].note);
    // The fixture home never launched, so the whole day is left.
    T(@"window: the feed's watching is one badge for the card, and no rule's note", @"Starts in 24 h (nil) (nil) (nil)",
      [NSString stringWithFormat:@"%@ %@ %@ %@", st.startsIn ?: @"(nil)", st.rules[0].note ?: @"(nil)", st.rules[2].note ?: @"(nil)", st.rules[3].note ?: @"(nil)"]);
    T(@"window: a rule maps back to its expert", @"locohost minmacs workforest noonoo (null)", [NSString stringWithFormat:@"%@ %@ %@ %@ %@",
      MMWindowRuleExpert(@"servers"), MMWindowRuleExpert(@"apps"), MMWindowRuleExpert(@"worktrees"), MMWindowRuleExpert(@"caches"), MMWindowRuleExpert(@"icons")]);
    T(@"window: Settings shows the three elevated switches off in a new home",
      @"awake=Keep awake now:0,agents=While agents work:1,server=Server Mode:0,lid=Keep working with the lid closed:1,login=Open at login:1,prs=Pull requests:1,askclaude=Ask uses Claude:1,measureTrash=Measure the home Trash:0,tempCleanup=System and agent temp cleanup:0,purgeOwnTrash=Empty my own Trash items too:0", ({
        NSMutableArray *a = [NSMutableArray new];
        for (MMWindowSwitch *x in st.switches) [a addObject:[NSString stringWithFormat:@"%@=%@:%d", x.switchID, x.title, x.on]];
        [a componentsJoinedByString:@","]; }));
    BOOL savedTrash = MMWindowSetElevatedSwitch(@"measureTrash", YES, @"window");
    BOOL savedTemp = MMWindowSetElevatedSwitch(@"tempCleanup", YES, @"window");
    MMWindowSettings *elevated = MMWindowSettingsFrom(p, nil);
    NSDictionary *bySwitch = [NSDictionary dictionaryWithObjects:elevated.switches forKeys:[elevated.switches valueForKey:@"switchID"]];
    MMWindowSwitch *measure = bySwitch[@"measureTrash"], *temp = bySwitch[@"tempCleanup"];
    T(@"window: the Settings handler persists both scopes and the configured read awaits verification", @"yes yes Waiting for Full Disk Access",
      [NSString stringWithFormat:@"%@ %@ %@", YN(savedTrash && measure.on), YN(savedTemp && temp.on), measure.note]);
    MMWindowSetElevatedSwitch(@"measureTrash", NO, @"window");
    MMWindowSetElevatedSwitch(@"tempCleanup", NO, @"window");
    T(@"window: the lid switch says the guard that pauses it", @"Paused, battery under 20%.", (([[st.switches filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"switchID == %@", @"lid"]] firstObject]).note));
    lid.pauseReason = nil; lid.lidLive = YES;
    T(@"window: and when it is live", @"Working with the lid shut now.", [MMWindowExtras readWithLogin:NO].lidNote);
    lid.laptop = NO;
    MMWindowExtras *desk = [MMWindowExtras readWithLogin:NO];
    T(@"window: on a Mac with no lid the switch is inert and says why", @"yes This Mac has no lid. yes",
      [NSString stringWithFormat:@"%@ %@ %@", YN(desk.lidInert), desk.lidNote, YN((([[MMWindowSettingsFrom(p, desk).switches filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"switchID == %@", @"lid"]] firstObject]).inert))]);
    lid.laptop = YES;
    T(@"window: and with a lid it is not", @"no", YN([MMWindowExtras readWithLogin:NO].lidInert));
    gLid.state = nil;
    T(@"window: before the first pass the lid switch reads the pref", @"no", YN([MMWindowExtras readWithLogin:NO].lidOn));

    // The JSON and the words.
    T(@"window: the JSON's keys", @"asks backToday categories disk diskHour fixEverything fixes generation memory memoryHour ring run self settings",
      [[j.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]);
    T(@"window: a row's JSON keys", @"attention bytes cpuPercent facts hour iconHint inFix key kind measured menu name needsYou own project quiet state stateInFull tabs workedAt",
      [[[next.json allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]);
    T(@"window: the JSON is valid and keeps the ring's sides apart", @"yes disk memory", [NSString stringWithFormat:@"%@ %@", YN([NSJSONSerialization isValidJSONObject:j]),
      [[[j[@"ring"] allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]]);
    T(@"window: no shown string names an old app or claims a result", @"", Bad(Shown(m)));
    MMSetMode(@"locohost", MMModeProactive, @"test"); MMSetMode(@"minmacs", MMModeProactive, @"test");
}

static void WindowCalm(void) {
    World();
    for (NSString *e in gFindings.allKeys) {
        NSMutableArray *a = [NSMutableArray new];
        for (MMFinding *f in gFindings[e]) if (!f.proposal) [a addObject:f];
        gFindings[e] = a;
    }
    [gGit enumerateKeysAndObjectsUsingBlock:^(NSString *k, TGit *g, BOOL *stop) { g.merged = MMMergedNone; }];
    for (TAgent *a in gAgents) a.state = MMAgentWorking;
    MMSnapshot *s = Snapshot(kDiskTotal, kDiskFree, 1);   // built by hand: no history
    MMPerformance *p = Build(s);
    MMWindowModel *m = MMWindowModelFrom(s, p, nil);
    T(@"calm: no asks line, no fix, and no row marked", @"(nil) 0 0", [NSString stringWithFormat:@"%@ %ld %lu", m.asks ?: @"(nil)", (long)m.fixCount,
      (unsigned long)[[Rows(m) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"inFix == YES"]] count]]);
    T(@"calm: before the first fill there is no hour to draw", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(m.memoryHour == nil), YN(m.diskHour == nil)]);
    T(@"calm: every group is still there", @"4 2", [NSString stringWithFormat:@"%lu %lu", (unsigned long)m.memoryGroups.count, (unsigned long)m.diskGroups.count]);
    T(@"calm: no shown string names an old app or claims a result", @"", Bad(Shown(m)));
    for (TAgent *a in gAgents) a.state = MMAgentWaiting;
    MMSnapshot *s2 = Snapshot(kDiskTotal, kDiskFree, 1);
    T(@"calm: two agents that ask", @"2 agents ask you", MMWindowModelFrom(s2, Build(s2), nil).asks);
}

#pragma mark - The runner

static NSString *Steps(NSArray<MMWindowRun *> *runs) {
    NSMutableArray *a = [NSMutableArray new];
    for (MMWindowRun *r in runs) if (r.step) [a addObject:r.step];
    return [[a sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" | "];
}

static void RunAll(void) {
    World();
    MMSnapshot *s = WorldSnapshot();
    MMPerformance *p = Build(s);
    MMWindowModel *m = MMWindowModelFrom(s, p, nil);
    NSString *derived = Dir(@"library/DerivedData"), *spike = Dir(@"trees/old-spike");
    // The chat app is in use by the time its turn comes.
    [gNowKept addObject:@"minmacs:app:com.example.chat"];

    MMFixRunner *onMain = [[MMFixRunner alloc] initWithPerformance:p];
    MMWindowRun *refused = [onMain run];
    T(@"run: on the main thread nothing runs", @"0 fixes done 0", [NSString stringWithFormat:@"%@ %lu", refused.endTitle, (unsigned long)gRan.count]);

    MMFixRunner *runner = [[MMFixRunner alloc] initWithPerformance:p];
    NSMutableArray<MMWindowRun *> *seen = [NSMutableArray new];
    __block BOOL offMain = YES;
    NSMutableSet<NSString *> *labels = [NSMutableSet new];
    runner.onProgress = ^(MMWindowRun *r) {
        if (NSThread.isMainThread) offMain = NO;
        @synchronized (seen) { [seen addObject:r]; [labels addObject:@(dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL))]; }
    };
    dispatch_semaphore_t ended = dispatch_semaphore_create(0);
    __block MMWindowRun *end = nil;
    NSUInteger trashBefore = [NSFileManager.defaultManager contentsOfDirectoryAtPath:MMTrashFolder() error:nil].count;
    void (^inner)(MMWindowRun *) = runner.onProgress;
    runner.onProgress = ^(MMWindowRun *r) { inner(r); if (!r.running) { end = r; dispatch_semaphore_signal(ended); } };
    [runner start];
    long timedOut = dispatch_semaphore_wait(ended, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
    T(@"run: the run ends, off main, on its own labeled queue", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(!timedOut), YN(offMain)]);
    if (timedOut) return;
    T(@"run: every step comes on the one queue with the runner's label", @"no.guerrilla.minmacs.core.fix-everything", [labels.allObjects componentsJoinedByString:@" "]);

    NSArray<MMFixResult *> *res = runner.results;
    NSMutableDictionary<NSString *, NSString *> *by = [NSMutableDictionary new];
    for (MMFixResult *x in res) by[x.name] = x.outcome;
    for (MMFixResult *x in res) if (![x.outcome isEqualToString:@"done"]) Info([NSString stringWithFormat:@"%@ %@: %@", x.outcome, x.name, x.why]);
    T(@"run: each step in plain words", @"Moving DerivedData to the Trash | Quitting Chat | Removing old-spike | Stopping :3001 Next.js | Wrapping up fix-auth-redirect", Steps(seen));
    T(@"run: what each step did", @":3001 Next.js=done Chat=kept DerivedData=done fix-auth-redirect=done old-spike=done", ({
        NSMutableArray *a = [NSMutableArray new];
        for (NSString *k in [by.allKeys sortedArrayUsingSelector:@selector(compare:)]) [a addObject:[NSString stringWithFormat:@"%@=%@", k, by[k]]];
        [a componentsJoinedByString:@" "]; }));
    T(@"run: the thing that changed since the snapshot was kept, and its action never ran", @"no", YN([gRan containsObject:@"minmacs:app:com.example.chat"]));
    T(@"run: the fix that needs your own press was skipped", @"no", YN([gRan containsObject:@"noonoo:clutter:pnpm-store"]));
    T(@"run: the end", @"no 4 5 4 of 5 fixes done", [NSString stringWithFormat:@"%@ %ld %ld %@", YN(end.running), (long)end.done, (long)end.total, end.endTitle]);
    // D2: node_modules, DerivedData and the two merged worktrees all went to the Trash. Nothing was deleted.
    T(@"run: the end note says what was skipped and where removed things went in this run",
      @"Skipped 1 agent that asks you, 1 fix that needs your own press and 1 kept since it changed or is in use. "
      @"Moved 4 to the Trash. Files git ignores were saved in a recovery folder.", end.endNote);
    // The note's two numbers, counted again here from each record of the run, a Wrap Up as its parts: a record with
    // something still in the Trash, and a record whose payload says its thing is gone and whose path is gone.
    NSInteger inTrashNow = 0, goneNow = 0;
    for (MMFixResult *x in res) {
        MMUndoRecord *top = x.rid ? [MMUndo.shared record:x.rid] : nil;
        NSMutableArray<MMUndoRecord *> *leaves = [NSMutableArray new];
        if ([top.payload[@"done"] isKindOfClass:NSArray.class]) for (NSString *rid in top.payload[@"done"]) [leaves addObject:[MMUndo.shared record:rid]];
        else if (top) [leaves addObject:top];
        for (MMUndoRecord *r in leaves) {
            if (r.state != MMUndoDone || !r.payload[@"removal"]) continue;
            NSArray *t = r.payload[@"trashed"];
            BOOL held = t.count > 0;
            for (NSDictionary *one in t) if (![NSFileManager.defaultManager fileExistsAtPath:one[@"to"]]) held = NO;
            if (held) inTrashNow++; else if (r.deletedNow && ![NSFileManager.defaultManager fileExistsAtPath:r.payload[@"asked"][0]]) goneNow++;
        }
    }
    T(@"run: the note's counts match what the records and the disk say", @"Deleted 0, moved 4 to the Trash.", [NSString stringWithFormat:@"Deleted %ld, moved %ld to the Trash.", (long)goneNow, (long)inTrashNow]);
    T(@"run: the planned totals are the window's own, each side apart", @"yes", YN(end.memoryPlanned == m.memoryBack && end.diskPlanned == m.diskBack));
    // The server outside the Wrap Up, plus the Wrap Up's server and helper. The kept app gave nothing back.
    T(@"run: memory back counts only what ran", @(512 * MB + 364 * MB), @(end.memoryBack));
    BOOL grew = YES, steady = YES;
    for (NSUInteger i = 1; i < seen.count; i++) {
        if (seen[i].done < seen[i - 1].done || seen[i].memoryBack < seen[i - 1].memoryBack) grew = NO;
        if (seen[i].total != 5 || seen[i].memoryPlanned != end.memoryPlanned) steady = NO;
    }
    T(@"run: progress only grows, and the plan holds still", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(grew), YN(steady)]);

    // Invariant 1: every step left an undo record by "manual", and what went to the Trash can come back.
    BOOL records = YES; NSString *trashRid = nil, *treeRid = nil;
    for (MMFixResult *x in res) {
        if (![x.outcome isEqualToString:@"done"]) continue;
        MMUndoRecord *r = x.rid ? [MMUndo.shared record:x.rid] : nil;
        if (!r || r.state != MMUndoDone || ![r.by isEqualToString:@"manual"]) records = NO;
        if ([x.name isEqualToString:@"DerivedData"]) trashRid = x.rid;
        if ([x.name isEqualToString:@"old-spike"]) treeRid = x.rid;
    }
    T(@"run: every step that ran has a finished undo record by manual", @"yes", YN(records));
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *trash = MMTrashFolder();
    T(@"run: both folders left their place, and all four removed things are in the test Trash", @"no no 4", [NSString stringWithFormat:@"%@ %@ %lu", YN([fm fileExistsAtPath:derived]),
      YN([fm fileExistsAtPath:spike]), (unsigned long)([fm contentsOfDirectoryAtPath:trash error:nil].count - trashBefore)]);
    MMUndoRecord *tree = treeRid ? [MMUndo.shared record:treeRid] : nil, *cache = trashRid ? [MMUndo.shared record:trashRid] : nil;
    T(@"run: the worktree's record does not say deleted, and its .env was not", @"trash 0 0", [NSString stringWithFormat:@"%@ %@ %@",
      tree.payload[@"removal"][@"choice"], tree.payload[@"removal"][@"deleted"], tree.payload[@"removal"][@"ignored"][@"deleted"]]);
    T(@"run: the cache's record says it went to the Trash and can restore", @"trash 0 yes", [NSString stringWithFormat:@"%@ %@ %@",
      cache.payload[@"removal"][@"choice"], cache.payload[@"removal"][@"deleted"], YN(cache.canRestore)]);
    NSString *saved = [tree.payload[@"recovery"] isKindOfClass:NSDictionary.class] ? tree.payload[@"recovery"][@"dir"] : nil;
    T(@"run: the worktree's ignored file is in its recovery folder", @"yes", YN(saved.length && [fm fileExistsAtPath:[saved stringByAppendingPathComponent:@".env"]]));
    __block NSString *problem = @"not run";
    dispatch_sync(MMQueue(@"windowtest", @"restore", QOS_CLASS_USER_INITIATED), ^{ problem = trashRid ? [MMUndo.shared restore:trashRid] : @"no record"; });
    T(@"run: undo brings the folder in the Trash back", @"(nil) yes", [NSString stringWithFormat:@"%@ %@", problem ?: @"(nil)", YN([fm fileExistsAtPath:[derived stringByAppendingPathComponent:@"index"]])]);
    T(@"run: no shown string names an old app or says for good", @"", Bad(@[end.endTitle ?: @"", end.endNote ?: @"", Steps(seen)]));
}

static void RunStopped(void) {
    World();
    MMSnapshot *s = WorldSnapshot();
    MMPerformance *p = Build(s);
    MMFixRunner *runner = [[MMFixRunner alloc] initWithPerformance:p];
    __weak MMFixRunner *weak = runner;
    __block MMWindowRun *end = nil;
    // The press on the button while the first step plays.
    dispatch_semaphore_t ended = dispatch_semaphore_create(0);
    runner.onProgress = ^(MMWindowRun *r) { if (r.running) [weak stop]; else { end = r; dispatch_semaphore_signal(ended); } };
    [runner start];
    if (dispatch_semaphore_wait(ended, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC))) { T(@"stop: the run ends", @"yes", @"no"); return; }
    T(@"stop: the step under way finishes, and the rest never start", @"1 1 of 5 fixes done 1", [NSString stringWithFormat:@"%ld %@ %lu", (long)end.done, end.endTitle,
      (unsigned long)[[runner.results filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"outcome == 'done'"]] count]]);
    T(@"stop: the end note counts what you stopped", @"yes", YN([end.endNote containsString:@"4 fixes you stopped"]));
    T(@"stop: the runner can be asked again once it ended", @"no", YN(runner.running));
}

// The stop inside a fix, the app that will not quit and the controller's checks.
#import "controller.m"
// Fix Everything with an old Smart or Delete in the pref: everything still keeps a way back.
#import "removal.m"
// The welcome of the first launch.
#import "welcome.m"
// A worktree whose size is not measured yet.
#import "unmeasured.m"
// The worktrees by project.
#import "projects.m"
// Fix Everything's planned disk with such a worktree.
#import "planned.m"
// An agent that serves a port of its own.
#import "agentport.m"
// Fix Everything's memory with a server under an app in two fixes.
#import "overlap.m"
// Near-identical rows as one, DESIGN rule 16.
#import "collapse.m"
#import "rest.m"
// An agent row's story, and Claude Code's scratch as the owner's Mac had it.
#import "agentstory.m"
// MinMacs itself as a row, judged against its own budgets.
#import "self.m"

#import "Shell/MMWindowLog.h"
#import "log.m"
#import "logundo.m"
#import "trashlist.m"
#import "pulls.m"
#import "week.m"
#import "ask.m"
#import "askclaude.m"
#import "rowmenu.m"
// An app row's insides: cmux's workspaces, panes and tabs, and D11's measures.
#import "insides.m"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "usage: window <dir> model|calm|run|stop|inside|refused|controller|smart|delete|welcome|unmeasured|projects|planned|agentport|overlap|collapse|collapse-helpers|collapse-run|agentstory|collapse-real|log-words|log-controller|log-undo|trash-list|log-fold|pulls|ask-engine|ask-controller|ask-rows\n"); return 2; }
        char real[PATH_MAX];
        [NSFileManager.defaultManager createDirectoryAtPath:@(argv[1]) withIntermediateDirectories:YES attributes:nil error:nil];
        gDir = realpath(argv[1], real) ? @(real) : @(argv[1]);
        // Every path this tool touches is under its fixture folder, which must be inside the test home.
        NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
        if (!home.length || !realpath(home.fileSystemRepresentation, real) || ![gDir hasPrefix:@(real)]) {
            fprintf(stderr, "window: the fixture folder must be inside MINMACS_HOME\n"); return 2;
        }
        RegisterW();
        // The fake pids may be real processes on this Mac: the rest of the memory reads no path of theirs.
        MMRestUsePathReader(^NSString *(pid_t pid) { return nil; });
        NSString *mode = @(argv[2]);
        if ([mode isEqualToString:@"model"]) WindowModel();
        else if ([mode isEqualToString:@"calm"]) WindowCalm();
        else if ([mode isEqualToString:@"run"]) RunAll();
        else if ([mode isEqualToString:@"stop"]) RunStopped();
        else if ([mode isEqualToString:@"inside"]) RunStoppedInside();
        else if ([mode isEqualToString:@"refused"]) RunRefused();
        else if ([mode isEqualToString:@"controller"]) Controller();
        else if ([mode isEqualToString:@"smart"]) RunChoice(@"smart");
        else if ([mode isEqualToString:@"delete"]) RunChoice(@"delete");
        else if ([mode isEqualToString:@"welcome"]) Welcome();
        else if ([mode isEqualToString:@"unmeasured"]) Unmeasured();
        else if ([mode isEqualToString:@"projects"]) Projects();
        else if ([mode isEqualToString:@"planned"]) Planned();
        else if ([mode isEqualToString:@"agentport"]) AgentPort();
        else if ([mode isEqualToString:@"overlap"]) WindowOverlap();
        else if ([mode isEqualToString:@"collapse"]) Collapse();
        else if ([mode isEqualToString:@"rest"]) Rest();
        else if ([mode isEqualToString:@"rest-closed"]) RestClosed();
        else if ([mode isEqualToString:@"collapse-helpers"]) CollapseHelpers();
        else if ([mode isEqualToString:@"collapse-run"]) CollapseRun();
        else if ([mode isEqualToString:@"agentstory"]) AgentStory();
        else if ([mode isEqualToString:@"self"]) SelfRow();
        else if ([mode isEqualToString:@"collapse-real"]) CollapseReal();
        else if ([mode isEqualToString:@"log-words"]) LogWords();
        else if ([mode isEqualToString:@"log-controller"]) LogController();
        else if ([mode isEqualToString:@"log-undo"]) LogUndo();
        else if ([mode isEqualToString:@"trash-list"]) TrashList();
        else if ([mode isEqualToString:@"log-fold"]) LogFold();
        else if ([mode isEqualToString:@"log-outside"]) LogOutside();
        else if ([mode isEqualToString:@"pulls"]) Pulls();
        else if ([mode isEqualToString:@"insides"]) Insides();
        else if ([mode isEqualToString:@"insides-controller"]) InsidesController();
        else if ([mode isEqualToString:@"week"]) WeekWords();
        else if ([mode isEqualToString:@"week-controller"]) WeekController();
        else if ([mode isEqualToString:@"ask-engine"]) AskEngine();
        else if ([mode isEqualToString:@"ask-controller"]) AskController();
        else if ([mode isEqualToString:@"ask-rows"]) AskRows();
        else if ([mode isEqualToString:@"ask-claude"]) AskClaude();
        else if ([mode isEqualToString:@"ask-claude-controller"]) AskClaudeController();
        else if ([mode isEqualToString:@"row-menu"]) RowMenu();
        else if ([mode isEqualToString:@"row-menu-controller"]) RowMenuController();
        else return 2;
        printf("END\n");
    }
    return 0;
}
