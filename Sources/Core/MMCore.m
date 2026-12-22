// Core as one running whole: the expert registry, the fact source of the graph, the core socket's verbs,
// and MMCoreStart and MMCoreStop, which start and end them in order.
//
// The fact source reads only what Core already knows: the latest Senses sample and power facts, the agents the
// registry finds in that sample, the session index and the repo index. A rebuild never samples on its own,
// except right after an exit, when the last sample still lists the process that ended.
#import "Core/MMStabilization.h"
#import "Core/MMCore.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/MMPace.h"
#import <os/log.h>
#import <stdatomic.h>
#import <unistd.h>

static os_log_t CoreLog(void) {
    static os_log_t log; static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("no.guerrilla.minmacs", "core"); });
    return log;
}

#pragma mark - The expert registry

static NSMutableArray<id<MMExpert>> *gExperts;
static NSMutableDictionary<NSString *, MMCoreRequestHandler> *gHandlers;
static NSMutableDictionary<NSString *, BOOL (^)(NSDictionary *)> *gConcurrentRequests;

static void SetUpTables(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gExperts = [NSMutableArray new];
        gHandlers = [NSMutableDictionary new];
        gConcurrentRequests = [NSMutableDictionary new];
    });
}

void MMRegisterExpert(id<MMExpert> expert) {
    NSString *eid = expert.expertID;
    if (!eid.length) return;
    SetUpTables();
    @synchronized (gExperts) {
        for (id<MMExpert> e in gExperts) if ([e.expertID isEqualToString:eid]) return;   // once per expert
        [gExperts addObject:expert];
    }
    [MMGraph.shared addExpert:expert];
    MMReviewBroker *b = MMReviewBroker.shared;
    [b registerRules:[expert rules] ?: @[] expert:eid];
    __weak id<MMExpert> weak = expert;
    [b setRequestMaker:^MMReviewRequest *(NSString *trigger, MMSnapshot *s) {
        id<MMExpert> e = weak;
        return e && s ? [e reviewRequest:trigger snapshot:s] : nil;
    } expert:eid];
}

NSArray<id<MMExpert>> *MMExperts(void) {
    SetUpTables();
    @synchronized (gExperts) { return [gExperts copy]; }
}

id<MMExpert> MMExpertNamed(NSString *expertID) {
    for (id<MMExpert> e in MMExperts()) if ([e.expertID isEqualToString:expertID]) return e;
    return nil;
}

NSString *MMExpertPlainName(NSString *expertID) {
    static NSDictionary<NSString *, NSString *> *plain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        plain = @{@"minmacs": @"Apps", @"locohost": @"Servers", @"workforest": @"Worktrees",
                  @"noonoo": @"Disk", @"insomnia": @"Keep Awake"};
    });
    return (expertID ? plain[expertID] : nil) ?: expertID;
}

#pragma mark - The fact source

@interface MMCoreFactSource : NSObject <MMFactSource>
/// Main only. An exit rebuild waits briefly for more exits from this run of Core.
@property (nonatomic) BOOL exitRebuildQueued;
- (void)noteExit:(NSValue *)key;
@end

@implementation MMCoreFactSource {
    /// Pending exits, handed from main to the graph queue together under @synchronized (self).
    NSMutableArray<NSValue *> *_exited;
    BOOL _needsFullSample;
}

/// Everything but the sample and power, which the caller picks. Git facts come from the index's memory with
/// wait NO, so a rebuild never reads git's files or runs git. A worktree a change marked is brought up to date
/// on the git queue, which asks for another rebuild when its facts moved.
/// D3: work that sat in a call to macOS for this long gets one notice that names where, so a privacy prompt nobody
/// answers shows in the window. The build checks, so this costs no timer.
static const NSTimeInterval kStallNotice = 30;

static NSTimeInterval StallNoticeAfter(void) {
#ifdef MM_TESTS
    const char *t = getenv("MINMACS_TEST_STALL_NOTICE");   // a check's few seconds, in place of 30
    if (t && atof(t) > 0) return atof(t);
#endif
    return kStallNotice;
}

static void NoticeStalls(void) {
    for (MMStall *st in MMStallsNewlyStuck(StallNoticeAfter())) {
        NSString *where = st.path.length ? [NSString stringWithFormat:@", at %@", st.path.stringByAbbreviatingWithTildeInPath] : @"";
        MMNotice(@"core", @"Waiting on macOS", [NSString stringWithFormat:@"%@ has waited %.0f seconds for macOS%@. macOS may be "
                 "holding it for a privacy prompt nobody has answered. MinMacs goes on without it, and Full Disk Access in "
                 "the permissions panel lets it through.", st.what, -st.since.timeIntervalSinceNow, where]);
        os_log(CoreLog(), "%{public}@ is stuck%{public}@", st.what, where);
    }
}

static MMFacts *FactsFrom(uint64_t generation, MMSample *sample, MMPower *power, BOOL fresh) {
    if (!sample) return nil;
    NoticeStalls();
    // The session index reads its folders only when FSEvents saw a change, issue #52. Fresh facts read them now.
    if (fresh) [MMSessions.shared refreshAll]; else [MMSessions.shared refresh];
    NSArray<MMAgent *> *agents = [MMRegistry.shared agentsIn:sample power:power] ?: @[];
    NSArray<MMWorktree *> *trees = MMRepoIndex.shared.worktrees;
    NSMutableDictionary<NSString *, MMGitFacts *> *git = [NSMutableDictionary new];
    for (MMWorktree *w in trees) {
        MMGitFacts *g = w.path ? [MMRepoIndex.shared factsFor:w wait:NO] : nil;
        if (g) git[w.path] = g;
    }
    // The clutter items of the last scans. Scans run on their own queue, never in a rebuild.
    // The remote hosts this Mac serves through: a set lookup per process, and launchd's override file on a change.
    MMFacts *f = [[MMFacts generation:generation sample:sample power:power agents:agents sessions:MMSessions.shared.all
                               worktrees:trees clutter:MMClutterCatalog.shared.items git:git] withRemoteHosts:[MMRemoteHosts.shared hostsIn:sample]];
    return [[f withChromeCloneInventory:MMClutterCatalog.shared.chromeCloneInventory] withDiskAccount:MMDiskAccount.current];
}

- (void)noteExit:(NSValue *)key {
    @synchronized (self) {
        if (!key) {
            _needsFullSample = YES;
            _exited = nil;
        } else if (!_needsFullSample) {
            if (!_exited) _exited = [NSMutableArray new];
            [_exited addObject:key];
        }
    }
}

- (MMFacts *)factsFor:(uint64_t)generation {
    MMSenses *senses = MMSenses.shared;
    MMSample *s = senses.latest;
    NSArray<NSValue *> *gone;
    BOOL needsFullSample;
    @synchronized (self) {
        gone = _exited;
        _exited = nil;
        needsFullSample = _needsFullSample;
        _needsFullSample = NO;
    }
    // Issue #52: dropping known exits costs a copy. An exit with no key, or no sample yet, needs a pass.
    // The graph queue may wait on the Senses queue; Senses never waits on the graph.
    if (!s || needsFullSample) s = [senses sampleNow];
    else if (gone.count) s = [senses sampleWithout:gone];
    return FactsFrom(generation, s, senses.power, NO);
}

/// Principle 5: a new sample, the sessions read again, and the git facts of the finding's worktree with wait YES.
- (MMFacts *)freshFactsFor:(MMFinding *)finding {
    if (NSThread.isMainThread) return nil;
    MMSenses *senses = MMSenses.shared;
    MMSample *s = [senses sampleNow];
    MMFacts *f = FactsFrom(MMGraph.shared.latest.generation, s, senses.power, YES);
    if (!f) return nil;
    MMWorktree *w = finding.path.length ? [MMRepoIndex.shared worktreeAt:finding.path] : nil;
    if (!w.path.length) return f;
    w = MMWorktreeFresh(w);   // issue #128: its lock as it is now, not as the last walk saw it
    // Issue #125: the answer goes in for every name of the folder, and none when the read gave none, as the CLI's.
    return [f withFreshGit:[MMRepoIndex.shared factsFor:w wait:YES] of:w];
}

@end

#pragma mark - The core socket's verbs

void MMCoreServe(NSString *verb, MMCoreRequestHandler handler) {
    MMCoreServeConcurrent(verb, handler, nil);
}

void MMCoreServeConcurrent(NSString *verb, MMCoreRequestHandler handler, BOOL (^concurrentRequest)(NSDictionary *)) {
    if (!verb.length) return;
    SetUpTables();
    @synchronized (gHandlers) {
        gHandlers[verb] = [handler copy];
        gConcurrentRequests[verb] = [concurrentRequest copy];
    }
}

NSDictionary *MMCoreHandleRequest(NSDictionary *request) {
    NSString *verb = [request[@"verb"] isKindOfClass:NSString.class] ? request[@"verb"] : nil;
    if (!verb.length) return @{@"error": @"the request names no verb"};
    MMCoreRequestHandler h;
    SetUpTables();
    @synchronized (gHandlers) { h = gHandlers[verb]; }
    if (!h) return @{@"error": [NSString stringWithFormat:@"no verb %@ in the running app", verb]};
    return h(request) ?: @{@"error": @"no reply"};
}

#ifndef MM_VERSION
#define MM_VERSION "0.0.0"
#endif

static BOOL CoreRequestRunsConcurrently(NSDictionary *request) {
    NSString *verb = MMRecordString(request, @"verb");
    if (!verb) return NO;
    BOOL (^concurrent)(NSDictionary *);
    @synchronized (gHandlers) { concurrent = gConcurrentRequests[verb]; }
    return concurrent && concurrent(request);
}

/// The verbs Core answers itself: ping, so the CLI knows an app runs, and status, a short summary of the graph.
static void ServeCoreVerbs(void) {
    MMCoreServe(@"ping", ^NSDictionary *(NSDictionary *r) {
        // The build stamp too, where the bundle has one, so a newer CLI can name the app it talks to.
        NSString *build = [NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"] description];
        return build.length ? @{@"ok": @YES, @"pid": @(getpid()), @"version": @MM_VERSION, @"build": build}
                            : @{@"ok": @YES, @"pid": @(getpid()), @"version": @MM_VERSION};
    });
    MMCoreServe(@"status", ^NSDictionary *(NSDictionary *r) {
        MMSnapshot *s = MMGraph.shared.latest;
        NSMutableArray *experts = [NSMutableArray new];
        for (id<MMExpert> e in MMExperts()) [experts addObject:e.expertID];
        // What sits in a call to macOS for more than 5 seconds now, such as a read a privacy prompt holds.
        NSMutableArray *stuck = [NSMutableArray new];
        for (MMStall *st in MMStallsStuck(5))
            [stuck addObject:@{@"what": st.what, @"path": st.path ?: @"", @"seconds": @(round(-st.since.timeIntervalSinceNow))}];
        return @{@"ok": @YES, @"generation": @(s.generation), @"findings": @(s.findings.count),
                 @"workstreams": @(s.workstreams.count), @"workingAgents": @(s.workingAgents),
                 @"worktrees": @(MMRepoIndex.shared.worktrees.count), @"experts": experts, @"stuck": stuck};
    });
}

#pragma mark - Start and stop

static BOOL gStarted;
static _Atomic bool gRunning;   // gStarted, for any queue
static id gSensesToken, gGraphToken, gReposToken, gGitToken, gClutterToken, gDiskToken, gSessionsToken;
static dispatch_source_t gReposTimer, gReviewTimer;
static MMCoreSocket *gSocket;
static NSMutableSet<NSString *> *gWatchedExits;   // main only: the pid:start keys handed to watchExits
static const NSTimeInterval kExitGather = 0.3;     // how long an exit's rebuild waits for more exits
static const NSTimeInterval kExitPassNear = 0.5;   // a pass due sooner than this after that rebuilds for them

static const NSTimeInterval kReposEvery = 600;    // a full walk every 10 minutes, besides FSEvents
static const NSTimeInterval kReviewEvery = 3600;  // a scheduled review wake per expert every hour
static const NSTimeInterval kReviewFirst = 60;    // and the first one a minute after launch

/// Main only. Watches the exit of every agent and every process a finding names, each key once.
static void WatchExitsIn(MMSnapshot *snap) {
    NSMutableDictionary<NSString *, NSValue *> *now = [NSMutableDictionary new];
    for (MMAgent *a in snap.facts.agents) {
        MMProcKey k = a.key;
        now[MMProcKeyString(k)] = [NSValue valueWithBytes:&k objCType:@encode(MMProcKey)];
    }
    for (MMFinding *f in snap.findings)
        for (NSValue *v in f.procs) {
            MMProcKey k; [v getValue:&k size:sizeof k];
            now[MMProcKeyString(k)] = v;
        }
    NSMutableArray<NSValue *> *add = [NSMutableArray new];
    for (NSString *k in now) if (![gWatchedExits containsObject:k]) [add addObject:now[k]];
    // A key gone from the snapshot is forgotten, so the set never grows with processes that are gone.
    [gWatchedExits intersectSet:[NSSet setWithArray:now.allKeys]];
    [gWatchedExits addObjectsFromArray:now.allKeys];
    if (add.count) [MMSenses.shared watchExits:add];
}

/// Issue #52. An agent at work appends to its transcript every second or so, and each append asked for a build of
/// every expert, forced: about one a second on top of the 5-second pass, which was most of the graph's CPU while
/// agents worked. Only a session's title, start and last write come from its transcript, and the next pass's build
/// reads the folders FSEvents named. So a change to transcripts alone asks for a build at most every 30 seconds,
/// for a pass that backs off. A status file, Codex's databases, pi's sessions and a dropped event build at once.
static void SessionsChanged(NSNotification *n) {
    static _Atomic uint64_t last;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), was = atomic_load(&last);
    if ([n.userInfo[MMSessionsTranscriptsOnlyKey] boolValue] && was && now - was < 30 * NSEC_PER_SEC) return;
    atomic_store(&last, now);
    [MMGraph.shared rebuild:@"sessions"];
}

/// The repo index: a walk now, one FSEvents stream per root, and a full walk every 10 minutes.
/// A change marks the worktrees it touched, and the index runs git for those alone, then asks for a rebuild.
/// A rebuild reads git facts from memory, so a 5-second pass never reads git's files or runs git.
static void StartRepos(void) {
    MMRepoIndex *index = MMRepoIndex.shared;
    [index refresh:nil];
    [index startWatching];   // on the repos queue, since each stream reads its saved event id
    [MMTreeDisk.shared startWatching];   // issue #352: a disk walk the stream vouches for is not walked again
    gReposTimer = MMTimer(MMQueue(@"core", @"repos", QOS_CLASS_UTILITY), kReposEvery, 30, ^{ [index refresh:nil]; });
    gReposToken = [NSNotificationCenter.defaultCenter addObserverForName:MMRepoIndexDidChangeNotification object:index queue:nil
                                                              usingBlock:^(NSNotification *n) { [MMGraph.shared rebuild:@"worktrees"]; }];
    gGitToken = [NSNotificationCenter.defaultCenter addObserverForName:MMRepoIndexFactsDidChangeNotification object:index queue:nil
                                                            usingBlock:^(NSNotification *n) { [MMGraph.shared rebuild:@"git"]; }];
}

/// The clutter catalog follows the rows' schedule and checks for changed Chrome clone paths on its own queue.
/// Sizes come from the worker.
static void StartClutter(void) {
    MMClutterCatalog *c = MMClutterCatalog.shared;
    c.sizeWithWorker = YES;
    c.projectsProvider = ^NSArray<NSString *> *{
        NSMutableArray *out = [NSMutableArray new];
        for (MMWorktree *w in MMRepoIndex.shared.worktrees) if (w.path.length && !w.missing) [out addObject:w.path];
        return out;
    };
    gClutterToken = [NSNotificationCenter.defaultCenter addObserverForName:MMClutterDidChangeNotification object:c queue:nil
                                                                usingBlock:^(NSNotification *n) { [MMGraph.shared rebuild:@"clutter"]; }];
    [c start];
    gDiskToken = [NSNotificationCenter.defaultCenter addObserverForName:MMDiskAccountDidChangeNotification object:nil queue:nil
                                                             usingBlock:^(NSNotification *n) { [MMGraph.shared rebuild:@"disk"]; }];
    MMDiskAccountStart();
}

static void StartReviews(void) {
    __block NSTimeInterval first = kReviewFirst;
    dispatch_queue_t q = MMQueue(@"core", @"review.schedule", QOS_CLASS_UTILITY);
    gReviewTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(gReviewTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(first * NSEC_PER_SEC)),
                              (uint64_t)(kReviewEvery * NSEC_PER_SEC), 60ull * NSEC_PER_SEC);
    dispatch_source_set_event_handler(gReviewTimer, ^{
        // The broker coalesces wakes and keeps to its budget, so a wake with nothing new costs nothing.
        for (id<MMExpert> e in MMExperts()) if (MMReviewAutomatic(e.expertID)) [MMReviewBroker.shared wake:@"schedule" expert:e.expertID];
    });
    dispatch_resume(gReviewTimer);
}

void MMRepairedOwnFolders(NSArray<NSString *> *fixed) {
    if (!fixed.count) return;
    BOOL one = fixed.count == 1;
    NSString *names = one ? fixed[0] : [[[fixed subarrayWithRange:NSMakeRange(0, fixed.count - 1)] componentsJoinedByString:@", "]
                                         stringByAppendingFormat:@" and %@", fixed.lastObject];
    os_log(CoreLog(), "set its own folders back to 0700: %{public}@", names);
    MMNotice(@"core", one ? @"MinMacs Opened Its Own Folder Again" : @"MinMacs Opened Its Own Folders Again",
             [NSString stringWithFormat:@"Its %@ %@ had lost the owner's permission to open %@, so nothing could be written there. MinMacs set %@ to 0700 again.",
                                        one ? @"folder" : @"folders", names, one ? @"it" : @"them", one ? @"it" : @"them"]);
}

/// The row files in the person's own registry folder that MinMacs skipped, named in one notice, identical whys folded.
/// Bundled rows pass tools/validate_row.py at build, so only the person's folder is named.
static void NoticeSkippedRows(void) {
    NSString *mine = MMRegistry.defaultRowDirectories.lastObject;
    NSMutableArray<NSArray<NSString *> *> *skipped = [NSMutableArray new];
    for (NSArray<NSString *> *x in MMRegistry.shared.skipped)
        if ([x[0].stringByDeletingLastPathComponent isEqualToString:mine]) [skipped addObject:@[x[0].lastPathComponent, x[1]]];
    if (!skipped.count) return;
    BOOL one = skipped.count == 1;
    os_log(CoreLog(), "skipped %lu agent row(s) in %{public}@", (unsigned long)skipped.count, mine);
    MMNotice(@"core", one ? @"MinMacs Skipped an Agent Row" : @"MinMacs Skipped Agent Rows",
             [NSString stringWithFormat:@"MinMacs could not use %@ in %@, so it does not know %@:\n%@",
                                        one ? @"a row" : @"some rows", mine, one ? @"that agent" : @"those agents", MMNoticeLines(skipped)]);
}

void MMCoreSettleStaging(void) {
    if (!MMLegacyEffectsAllowed()) return;
    // A record comes from disk. Whatever one makes this raise, MinMacs still starts: recovery and the sweep
    // each skip and name such a record themselves, and this is the last wall behind them.
    @try {
        NSInteger worktrees = MMWorktreeRecoverStagedDeletes();
        if (worktrees) os_log(CoreLog(), "settled %ld interrupted worktree removal(s)", (long)worktrees);
        NSInteger n = MMRemovalRecoverStaged();
        if (n) os_log(CoreLog(), "settled %ld Wrap Up(s) the last run left unfinished", (long)n);
        NSArray<NSString *> *orphans = nil;
        NSInteger back = MMRemovalSweepStaged(&orphans);
        if (back) os_log(CoreLog(), "settled what %ld Wrap Up part(s) had left staged", (long)back);
        for (NSString *o in orphans) os_log(CoreLog(), "a staging folder no record names is left as it is: %{public}@", o);
    } @catch (NSException *e) {
        os_log(CoreLog(), "settling what the last run left staged stopped: %{public}@", e.reason ?: e.name ?: @"");
    }
}

void MMCoreStart(void) {
#ifdef MM_APP_PULSE_OBJECT
    // The shipping HUD and its CLI never own a legacy sampler, graph, action or socket. The HUD's writers are the
    // disk pace and the disk account, which MMShell starts by itself.
    return;
#endif
    if (!NSThread.isMainThread) { dispatch_sync(dispatch_get_main_queue(), ^{ MMCoreStart(); }); return; }
    if (gStarted) return;
    gStarted = YES;
    atomic_store(&gRunning, true);
    SetUpTables();
    gWatchedExits = [NSMutableSet new];

    // 1. Store: the log, opened off main, the support folder, what the last run left, and the one migration from
    // the old apps. Opening the log may wait 15 seconds for a lock, so main never does it.
    MMLogOpenOffMain();
    NSString *dir = MMSupportDir();
    dispatch_async(MMQueue(@"core", @"store", QOS_CLASS_UTILITY), ^{
        if (!MMLegacyEffectsAllowed()) return;
        // First, before anything below reads or writes there: a folder of MinMacs's own that lost its owner's bits is
        // set back to 0700, and one notice says so. A core/ with no x bit once made every move to the Trash fail.
        MMRepairedOwnFolders(MMRepairOwnFolders());
        NoticeSkippedRows();   // a row file in the person's registry folder that MinMacs cannot read is named, not lost
        for (NSString *name in MMRemoveStaleFiles()) os_log(CoreLog(), "removed the old %{public}@", name);
        // Issue #153: a setting changed outside MinMacs since the log last saw it, as by `defaults write`, gets its row
        // by "outside" first, so the clear below and every later row start from what the pref really held.
        MMLogWhenOpen(^(MMLog *log) {
            for (NSString *key in MMLogSettingsChangedOutside(log)) os_log(CoreLog(), "setting %{public}@ changed outside MinMacs", key);
        });
        // D2: there is no removal choice any more. An old Smart or Delete in the pref is cleared, so no build reads it.
        if (MMRemovalForgetOldChoice()) os_log(CoreLog(), "cleared the old removal choice: everything keeps a way back");
        // D9: a quiet hold the last run kept, whose process still runs, is kept awake again by this run.
        MMQuietResume();
        // A Wrap Up the last run stopped in the middle of: what it had staged goes back to where it was, MMRemoval.h.
        // Then what an ended Wrap Up left staged is deleted once more or goes back, MMRemovalSweepStaged, and a staging
        // folder no record names is named once.
        MMLogWhenOpen(^(MMLog *log) {
            MMCoreSettleStaging();
        });
        // The breadcrumbs the last run left, read off main: the first read lists and reads the running folder.
        // On main it was a 130 ms stall in bench hangs on a busy disk, issue #54.
        NSString *crashed = MMBreadcrumbLeftOver();
        if (crashed) os_log(CoreLog(), "the last run ended inside %{public}@", crashed);
    });
    // A test home never reads the person's old apps.
    if (MMLegacyEffectsAllowed()) {
        if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) MMImportLegacy(nil);
        MMStartWatching();
    }
    os_log(CoreLog(), "Core starts in %{public}@", dir);

    // 2. Senses: the 5-second pass, and a rebuild on every signal it pushes.
    MMCoreFactSource *source = [MMCoreFactSource new];
    MMSenses *senses = MMSenses.shared;
    gSensesToken = [senses observe:MMSignalSample | MMSignalExit | MMSignalApp | MMSignalPower | MMSignalLid |
                                   MMSignalMemory | MMSignalThermal | MMSignalSleep | MMSignalDisk
                             block:^(MMSignal changed, id detail) {
        if (changed & MMSignalExit) {
            NSValue *key = [detail isKindOfClass:NSValue.class] ? detail : nil;
            if (key) {
                MMProcKey k; [key getValue:&k size:sizeof k];
                [gWatchedExits removeObject:MMProcKeyString(k)];
            }
            [source noteExit:key];
            // Issue #52. Exits come in bursts, such as a server and its workers, so one rebuild waits a moment for
            // the rest. When the next pass is due by then, its rebuild drops them. Either way within a second.
            if (changed == MMSignalExit) {
                if (source.exitRebuildQueued) return;
                source.exitRebuildQueued = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kExitGather * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    source.exitRebuildQueued = NO;
                    if (MMGraph.shared.source != source) return;
                    NSTimeInterval next = MMSenses.shared.untilNextPass;
                    if (next > 0.05 && next < kExitPassNear) return;   // the pass about to run rebuilds without it
                    [MMGraph.shared rebuild:@"exit"];
                });
                return;
            }
        }
        [MMGraph.shared rebuild:(changed & MMSignalSample) ? @"sample" : @"signal"];
    }];
    [senses start];

    // 3. Know: agent events behind their flag, the session folders' FSEvents watch, the repo index with its own,
    // and the clutter scans.
    [MMAgentEvents.shared start];
    [MMHistory.shared start];   // subagent starts from the events above; each graph build fills the rest
    MMHistoryWeekStart();       // each hour that ended goes to the log's points, off main, for the 7 days
    [MMSessions.shared startWatching];
    gSessionsToken = [NSNotificationCenter.defaultCenter addObserverForName:MMSessionsDidChangeNotification object:MMSessions.shared
                                                                    queue:nil usingBlock:^(NSNotification *n) { SessionsChanged(n); }];
    StartRepos();
    StartClutter();

    // 4. The graph with its fact source. Each new snapshot names the processes whose exits to watch.
    MMGraph *graph = MMGraph.shared;
    graph.source = source;
    gGraphToken = [graph observe:^(MMSnapshot *snap) { WatchExitsIn(snap); }];
    [graph start];

    // 5. The review broker: a scheduled wake per expert.
    if (MMModelExecutionAllowed()) StartReviews();
    MMPaceStart();              // M0 still measures the disk's pace.

    // 6. The core socket, so a CLI call reaches this app.
    ServeCoreVerbs();
    NSString *why = nil;
    gSocket = [MMCoreSocket serve:^NSDictionary *(NSDictionary *request) { return MMCoreHandleRequest(request); }
               concurrentRequest:^BOOL(NSDictionary *request) { return CoreRequestRunsConcurrently(request); } error:&why];
    if (!gSocket) os_log(CoreLog(), "core.sock does not serve: %{public}@", why);
    else if (MMLegacyEffectsAllowed()) dispatch_async(MMQueue(@"core", @"undo.recover", QOS_CLASS_UTILITY), ^{ [MMUndo.shared resumeRestartAttempts]; });
}

BOOL MMCoreRunning(void) { return atomic_load(&gRunning); }

void MMCoreStop(void) {
    if (!NSThread.isMainThread) { dispatch_sync(dispatch_get_main_queue(), ^{ MMCoreStop(); }); return; }
    if (!gStarted) return;
    // Close this socket generation to new handlers before clearing Core's running state.
    [gSocket stop]; gSocket = nil;
    gStarted = NO;
    atomic_store(&gRunning, false);
    // Stop the graph before its sources: a build that a sample or a notification started a moment ago publishes nothing after this.
    [MMGraph.shared stop];
    MMGraph.shared.source = nil;
    if (gReviewTimer) { dispatch_source_cancel(gReviewTimer); gReviewTimer = nil; }
    if (gReposTimer) { dispatch_source_cancel(gReposTimer); gReposTimer = nil; }
    [MMRepoIndex.shared stopWatching];
    [MMTreeDisk.shared stopWatching];
    if (gReposToken) { [NSNotificationCenter.defaultCenter removeObserver:gReposToken]; gReposToken = nil; }
    if (gGitToken) { [NSNotificationCenter.defaultCenter removeObserver:gGitToken]; gGitToken = nil; }
    [MMClutterCatalog.shared stop];
    if (gClutterToken) { [NSNotificationCenter.defaultCenter removeObserver:gClutterToken]; gClutterToken = nil; }
    MMDiskAccountStop();
    if (gDiskToken) { [NSNotificationCenter.defaultCenter removeObserver:gDiskToken]; gDiskToken = nil; }
    [MMGraph.shared stopObserving:gGraphToken]; gGraphToken = nil;
    [MMSenses.shared stopObserving:gSensesToken]; gSensesToken = nil;
    [MMSenses.shared stop];
    [MMHistory.shared stop];
    MMHistoryWeekStop();
    MMPaceStop();
    [MMAgentEvents.shared stop];
    [MMSessions.shared stopWatching];
    if (gSessionsToken) { [NSNotificationCenter.defaultCenter removeObserver:gSessionsToken]; gSessionsToken = nil; }
    [gWatchedExits removeAllObjects];
    os_log(CoreLog(), "Core stopped");
}
