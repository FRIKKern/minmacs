// The verb registry, the legacy names, the hand-over to the app and the cold snapshot. See MMCLI.h.
#import "Core/MMStabilization.h"
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#include <stdio.h>
#include <string.h>
#include <os/lock.h>

NSString *const MMPhase = @"phase 1";

#pragma mark - Legacy names

NSDictionary<NSString *, NSString *> *MMLegacyNames(void) {
    return @{@"locohost": @"locohost", @"workforest": @"workforest", @"noo-noo": @"noonoo", @"noonoo": @"noonoo",
             @"insomnia": @"insomnia"};
}

/// The expert a program name stands for, or nil for minmacs itself.
static NSString *ExpertOfProgram(NSString *program) {
    if (!program.length || [program isEqualToString:@"minmacs"]) return nil;
    for (id<MMExpert> e in MMExperts())
        if ([e respondsToSelector:@selector(legacyName)] && [e.legacyName.lowercaseString isEqualToString:program]) return e.expertID;
    return MMLegacyNames()[program];
}

NSString *MMProgramName(const char *argv0) {
    NSString *base = argv0 ? @(argv0).lastPathComponent.lowercaseString : @"";
    return ExpertOfProgram(base) ? base : @"minmacs";
}

/// One alias: the old command and the words it becomes. $1 is the old command's first argument.
static NSArray<NSString *> *Expand(NSArray<NSString *> *pattern, NSArray<NSString *> *words) {
    NSMutableArray *out = [NSMutableArray new];
    NSArray *rest = words.count > 1 ? [words subarrayWithRange:NSMakeRange(1, words.count - 1)] : @[];
    NSString *first = nil;
    for (NSString *w in rest) if (![w hasPrefix:@"--"]) { first = w; break; }
    BOOL usedFirst = NO;
    for (NSString *p in pattern) {
        if ([p isEqualToString:@"$1"]) { if (first) { [out addObject:first]; usedFirst = YES; } continue; }
        [out addObject:p];
    }
    BOOL skipped = NO;
    for (NSString *w in rest) {
        if (usedFirst && !skipped && [w isEqualToString:first]) { skipped = YES; continue; }
        [out addObject:w];
    }
    return out;
}

NSArray<NSString *> *MMLegacyWords(NSString *program, NSArray<NSString *> *words) {
    // LocoHost 1.x, from locohost/Sources/main.m Usage. Its other commands are LocoHost's own verbs.
    static NSDictionary *locohost, *minmacs, *workforest;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        locohost = @{
            @"list":       @[@"hosts"],
            @"explain":    @[@"hosts", @"$1"],
            @"who":        @[@"hosts", @"$1"],
            @"where":      @[@"where", @"--port", @"$1"],
            @"review":     @[@"review", @"locohost", @"--now"],
            @"summary":    @[@"review", @"locohost"],
            @"auto":       @[@"tidy", @"locohost"],
            // 1.x stopped every server the review confirmed idle, whatever the mode. In 2.0 that is what Eager does.
            @"idle":       @[@"tidy", @"locohost", @"--dry-run", @"--mode", @"eager"],
            @"close-idle": @[@"tidy", @"locohost", @"--mode", @"eager"],
            @"stopped":    @[@"restore", @"--list", @"--expert", @"locohost"],
            @"mode":       @[@"mode", @"locohost", @"$1"],
        };
        // WorkForest 0.1, from workforest/Sources/main.m Usage. Each command is a part of WorkForest's trees verb.
        workforest = @{
            @"list":     @[@"trees", @"list"],
            @"explain":  @[@"trees", @"explain", @"$1"],
            @"review":   @[@"trees", @"review"],
            @"summary":  @[@"trees", @"plan"],
            @"auto":     @[@"trees", @"auto"],
            @"clean-up": @[@"trees", @"clean-up"],
            @"remove":   @[@"trees", @"remove", @"$1"],
            @"restore":  @[@"trees", @"restore", @"$1"],
            @"removed":  @[@"trees", @"removed"],
            @"keep":     @[@"trees", @"keep", @"$1"],
            @"prune":    @[@"trees", @"prune", @"$1"],
            @"fetch":    @[@"trees", @"fetch"],
            @"rules":    @[@"trees", @"rules"],
            @"mode":     @[@"mode", @"workforest", @"$1"],
        };
        // MinMacs 1.2, from git show legacy:Sources/main.m Usage. trim, classify and rules are the MinMacs expert's.
        minmacs = @{
            @"plan":   @[@"tidy", @"minmacs", @"--dry-run"],
            @"run":    @[@"tidy", @"minmacs"],
            @"agents": @[@"work"],
        };
    });
    NSDictionary *table = [program isEqualToString:@"locohost"] ? locohost : [program isEqualToString:@"minmacs"] ? minmacs
                        : [program isEqualToString:@"workforest"] ? workforest : nil;
    NSString *cmd = words.firstObject ?: @"";
    NSArray *pattern = table[cmd];
    return pattern ? Expand(pattern, words.count ? words : @[@""]) : nil;
}

#pragma mark - The registry

static NSArray<MMVerbSpec *> *ExpertVerbs(id<MMExpert> e) {
    NSArray *v = [e verbs];
    return [v isKindOfClass:NSArray.class] ? v : @[];
}

static NSMutableArray<MMVerbSpec *> *gAdded;

void MMAddVerb(MMVerbSpec *verb) {
    if (!verb.verb.length) return;
    @synchronized (MMVerbSpec.class) {
        if (!gAdded) gAdded = [NSMutableArray new];
        for (MMVerbSpec *v in gAdded) if ([v.verb isEqualToString:verb.verb]) return;
        [gAdded addObject:verb];
    }
}

NSArray<MMVerbSpec *> *MMAddedVerbs(void) { @synchronized (MMVerbSpec.class) { return [gAdded copy] ?: @[]; } }

NSArray<MMVerbSpec *> *MMAllVerbs(void) {
    NSMutableArray *all = [MMCoreVerbs() mutableCopy];
    [all addObjectsFromArray:MMAddedVerbs()];
    for (id<MMExpert> e in MMExperts()) [all addObjectsFromArray:ExpertVerbs(e)];
    return all;
}

MMVerbSpec *MMFindVerb(NSString *program, NSString *verb) {
    if (!verb.length) return nil;
    NSString *own = ExpertOfProgram(program);
    if (own) for (MMVerbSpec *v in ExpertVerbs(MMExpertNamed(own))) if ([v.verb isEqualToString:verb]) return v;
    for (MMVerbSpec *v in MMCoreVerbs()) if ([v.verb isEqualToString:verb]) return v;
    for (MMVerbSpec *v in MMAddedVerbs()) if ([v.verb isEqualToString:verb]) return v;
    for (id<MMExpert> e in MMExperts()) for (MMVerbSpec *v in ExpertVerbs(e)) if ([v.verb isEqualToString:verb]) return v;
    return nil;
}

/// Verbs that run in this process even when the app is running.
static BOOL RunsHere(NSString *verb) {
    return [@[@"version", @"help", @"self", @"_walk", @"_serve"] containsObject:verb] || [verb hasPrefix:@"_"];
}

BOOL MMWantsCLI(int argc, const char *argv[]) {
    if (argc < 2) return NO;
    if (!strcmp(argv[1], "--version") || !strcmp(argv[1], "--help") || !strcmp(argv[1], "-h")) return YES;
    return argv[1][0] != '-';
}

#pragma mark - The snapshot

static id<MMFactSource> gCLISource;
void MMSetCLIFactSource(id<MMFactSource> source) { gCLISource = source; }

/// One sample of Senses and Know, for a CLI run with no app, with the repo index and its git facts.
/// No FSEvents ran since the last launch, so the index cannot know what changed. The first read walks the roots,
/// drops every worktree's status layer and brings the facts up to date on the index's git queue: git status runs
/// for each worktree, and history only where a fingerprint moved. Later reads in the same run use what that read.
/// A fresh read for one finding brings that worktree's facts up to date again.
@interface MMColdFacts : NSObject <MMFactSource>
@end
@implementation MMColdFacts

/// What the verb being run cold reads, from its spec. MMVerbReadsAll until Run sets it.
static MMVerbReads gColdReads = MMVerbReadsAll;

/// Waits for the index's update pass that starts after this call, at most a minute.
static void WaitForGit(void) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [MMRepoIndex.shared updateFacts:^(NSUInteger ran) { dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
}

/// One walk of the roots, waited for, then every worktree's facts read again with git, at most once each per run.
/// The verb's MMVerbReads says how far to go: a verb that reads no worktree skips both, and one that takes the
/// cached facts walks and runs no git.
static void ColdIndex(void) {
    static BOOL walked, read;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    MMVerbReads want = gColdReads;
    if (want == MMVerbReadsNoWorktrees) return;
    os_unfair_lock_lock(&lock);
    MMRepoIndex *index = MMRepoIndex.shared;
    if (!walked && index.roots.count) {
        NSInteger before = [index.stats[@"walksDone"] integerValue];
        [index refreshForColdCLI];
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:30];
        while ([index.stats[@"walksDone"] integerValue] <= before && until.timeIntervalSinceNow > 0) usleep(10000);
    }
    walked = YES;
    if (want == MMVerbReadsAll && !read && index.worktrees.count) {
        [index invalidate:nil subtrees:NO];
        WaitForGit();
        read = YES;
    }
    os_unfair_lock_unlock(&lock);
}

/// The facts a cold run hands over: the index's memory of every worktree, which any update pass writes last. fresh, for
/// the fresh check, is the worktree read again and freshGit what that read said, which is handed over in its place.
static MMFacts *ColdFacts(uint64_t generation, MMSample *s, MMWorktree *fresh, MMGitFacts *freshGit) {
    MMPower *p = [MMSenses.shared power];
    NSArray *agents = s ? [MMRegistry.shared agentsIn:s power:p] : @[];
    [MMSessions.shared refresh];
    ColdIndex();
    NSArray<MMWorktree *> *trees = MMRepoIndex.shared.worktrees;
    NSMutableDictionary<NSString *, MMGitFacts *> *git = [NSMutableDictionary new];
    for (MMWorktree *w in trees) {
        MMGitFacts *g = w.path ? [MMRepoIndex.shared factsFor:w wait:NO] : nil;
        if (g) git[w.path] = g;
    }
    // The items of the last scan, the app's or a cold `clutter scan`, as the app's source hands them over. Issue #85.
    MMFacts *f = [MMFacts generation:generation sample:s power:p agents:agents ?: @[] sessions:[MMSessions.shared all] ?: @[]
                           worktrees:trees clutter:MMClutterCatalog.shared.items ?: @[] git:git];
    if (s) f = [f withRemoteHosts:[MMRemoteHosts.shared hostsIn:s]];
    // Round 2, B4: a pass still running from before, as one WaitForGit gave up on, may write this worktree's facts
    // after the fresh read; the read's own answer is what counts. None: no facts, which keeps. Issue #125: for every
    // name of the folder.
    f = [f withDiskAccount:MMDiskAccount.current];           // the app's last walk, against a reading taken now
    return fresh.path.length ? [f withFreshGit:freshGit of:fresh] : f;
}

/// Issue #85. The app gives the clutter catalog its checkouts in StartClutter. A cold run has no MMCoreStart, so the
/// catalog gets them here, from the same index: the walk of the roots, at most once per run, as the verb's reads allow.
/// A catalog that already has checkouts, as a test tool's has, is left alone.
static void ColdClutterProjects(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MMClutterCatalog *c = MMClutterCatalog.shared;
        if (c.projectsProvider || c.projects.count) return;
        c.projectsProvider = ^NSArray<NSString *> *{
            ColdIndex();
            NSMutableArray *out = [NSMutableArray new];
            for (MMWorktree *w in MMRepoIndex.shared.worktrees) if (w.path.length && !w.missing) [out addObject:w.path];
            return out;
        };
    });
}

- (MMFacts *)factsFor:(uint64_t)generation { return ColdFacts(generation, [MMSenses.shared sampleNow], nil, nil); }

/// Principle 5, as the app's source does it: a new sample, and the finding's worktree read again from git with wait
/// YES, on core.git.fresh, as MMCore's freshFactsFor: reads it: no memo's answer and none kept for a second, issue
/// #120. Its answer goes into the facts handed over, as MMCore's does, not the index's memory of it.
- (MMFacts *)freshFactsFor:(MMFinding *)finding {
    MMWorktree *w = finding.path.length ? [MMRepoIndex.shared worktreeAt:finding.path] : nil;
    MMGitFacts *g = nil;
    if (w.path.length) {
        gColdReads = MMVerbReadsAll;   // a fresh check reads every worktree as the app knows them
        ColdIndex();
        w = [MMRepoIndex.shared worktreeAt:finding.path] ?: w;   // the walked one
        w = MMWorktreeFresh(w);   // issue #128: its lock as it is now, not as the walk saw it
        g = [MMRepoIndex.shared factsFor:w wait:YES];
    }
    return ColdFacts(0, [MMSenses.shared sampleNow], w.path.length ? w : nil, g);
}
@end

/// The source a cold run reads: the one a test set, else the graph's, else one MMColdFacts the graph gets too.
static id<MMFactSource> ColdSource(void) {
    if (gCLISource) return gCLISource;
    @synchronized (MMGraph.shared) {
        if (!MMGraph.shared.source) MMGraph.shared.source = [MMColdFacts new];
        return MMGraph.shared.source;
    }
}

static uint64_t NextGeneration(void) {
    static uint64_t gen; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lock);
    uint64_t g = ++gen;
    os_unfair_lock_unlock(&lock);
    return g;
}

static MMSnapshot *ColdSnapshot(id<MMFactSource> src) {
    MMFacts *facts = [src factsFor:NextGeneration()];
    NSMutableDictionary *reviews = [NSMutableDictionary new];
    for (id<MMExpert> e in MMExperts()) {
        MMReview *r = [MMReview lastFor:e.expertID];
        if (r) reviews[e.expertID] = r;
    }
    return [MMSnapshot snapshotFrom:facts experts:MMExperts() reviews:reviews holds:nil];
}

NSExceptionName const MMCLIBusyException = @"MMCLIBusy";
static const NSTimeInterval kFirstBuildWait = 4;   // how long a verb in the app waits for the graph's first build

/// The graph's latest snapshot. While Core runs and none is published yet, the verb waits for the first build, at
/// most kFirstBuildWait, and then raises MMCLIBusyException, which MMCLIReply answers as busy. It never builds a
/// second snapshot beside the graph's: the field's hang of 2026-11-29 was such a cold build on the socket's line,
/// waiting on the session read that a privacy prompt held, while every CLI call queued behind it. nil when Core does
/// not run, as in a check that hands verbs over without it: that one builds cold.
static MMSnapshot *AppSnapshot(void) {
    MMSnapshot *s = MMGraph.shared.latest;
    if (s || !MMCoreRunning()) return s;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:kFirstBuildWait];
    while (!(s = MMGraph.shared.latest) && until.timeIntervalSinceNow > 0) [NSThread sleepForTimeInterval:0.05];
    if (s) return s;
    NSString *why = @"MinMacs is still making its first picture of this Mac";
    NSArray<MMStall *> *stuck = MMStallsStuck(1);
    if (stuck.count) why = [why stringByAppendingFormat:@": %@ waits on macOS%@", stuck.firstObject.what.lowercaseString,
                            stuck.firstObject.path.length ? [@" at " stringByAppendingString:stuck.firstObject.path.stringByAbbreviatingWithTildeInPath] : @""];
    @throw [NSException exceptionWithName:MMCLIBusyException reason:why userInfo:nil];
}

MMSnapshot *MMCLISnapshot(BOOL inApp) {
    if (inApp) {
        MMSnapshot *s = AppSnapshot();
        if (s) return s;
    }
    return ColdSnapshot(ColdSource());
}

MMChromeCloneInventory *MMCLIChromeCloneInventory(NSArray<MMClutterItem *> *items) {
    // This read compares disk paths with the verb's snapshot. It can run while the catalog scan queue is busy.
    return [MMClutterCatalog.shared readChromeCloneInventoryAgainst:items];
}

MMSnapshot *MMCLISettledSnapshot(BOOL inApp) {
    if (inApp) {
        MMSnapshot *s = AppSnapshot();
        if (s) return s;
    }
    id<MMFactSource> src = ColdSource();
    // Every expert sees the first sample, so it can count what changed by the second, such as LocoHost's connections.
    [MMSnapshot snapshotFrom:[src factsFor:NextGeneration()] experts:MMExperts() reviews:nil holds:nil];
    [NSThread sleepForTimeInterval:1.0];
    return ColdSnapshot(src);
}

void MMOnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block(); else dispatch_sync(dispatch_get_main_queue(), block);
}

#pragma mark - Running a verb

/// The words with the legacy alias applied when the verb is not a registered one.
/// A legacy program asks its own expert first, then its 1.x aliases, so `locohost where 3000` keeps its old
/// meaning although 2.0 has a where verb too. minmacs tries its 2.0 verbs before the 1.x aliases.
static NSArray<NSString *> *Resolve(NSString *program, NSArray<NSString *> *words, MMVerbSpec **spec) {
    NSString *own = ExpertOfProgram(program);
    MMVerbSpec *v = nil;
    if (own) for (MMVerbSpec *x in ExpertVerbs(MMExpertNamed(own))) if ([x.verb isEqualToString:words.firstObject]) v = x;
    NSArray *alias = v ? nil : MMLegacyWords(program, words);
    if (alias && (own || !MMFindVerb(program, words.firstObject))) words = alias;
    *spec = v ?: MMFindVerb(program, words.firstObject);
    return words;
}

static MMArgs *VerbArgs(MMVerbSpec *spec, NSArray<NSString *> *words) {
    return [MMArgs verb:spec.verb words:[words subarrayWithRange:NSMakeRange(1, words.count - 1)] usage:spec.usage];
}

static BOOL FormMutates(MMVerbSpec *spec, NSArray<NSString *> *words);

// Resolve has already expanded workforest review to trees review. LocoHost
// registers review itself, so it never goes through the legacy --now alias.
static BOOL M0Review(MMArgs *a) {
    if (MMModelExecutionAllowed() && MMLegacyEffectsAllowed()) return NO;
    return [a.verb isEqual:@"review"] ||
        (([a.verb isEqual:@"trees"] || [a.verb isEqual:@"worktrees"]) && [[a word:0] isEqual:@"review"]);
}

static BOOL ReviewQuery(MMArgs *a) {
    if (a.dryRun) return ![a option:@"--dry-run"];
    if (![a onlyFlags:@[@"--last", @"--list", @"--status", @"--help", @"--json"]]) return NO;
    if ([a has:@"--last"] || [a has:@"--list"] || [a has:@"--status"] ||
        [a has:@"--help"] || [a.words containsObject:@"-h"]) return YES;
    // Core's review <expert> displays that expert's last review.
    return [a.program isEqual:@"minmacs"] && [a.verb isEqual:@"review"] && a.words.count == 1;
}

// Some setters historically run cold, outside the app-only mutatingForms contract.
static BOOL BlockedInM0(MMVerbSpec *spec, NSArray *words, MMArgs *a) {
    if (M0Review(a)) return !ReviewQuery(a);
    if (MMLegacyEffectsAllowed()) return NO;
    if ([spec.verb isEqual:@"_investigate-tools"]) return YES;
    // Check every argument before the preview exemption. Experts can consume
    // option values that MMArgs would count as positional words.
    if ([spec.verb isEqual:@"mode"]) {
        // Only the top-level query takes an expert. Resolve supplies WorkForest's own ID.
        BOOL canNameExpert = [a.program isEqual:@"minmacs"];
        NSUInteger start = [a.program isEqual:@"workforest"] && [a.all.firstObject isEqual:@"workforest"] ? 1 : 0;
        for (NSUInteger i = start; i < a.all.count; i++) {
            NSString *word = a.all[i];
            if ([@[@"--json", @"--help", @"-h"] containsObject:word]) continue;
            NSString *name = word.lowercaseString;
            if (!canNameExpert || !MMExpertNamed(MMLegacyNames()[name] ?: name)) return YES;
            canNameExpert = NO;
        }
        return NO;
    }
    // Only the bare flag is a preview every verb understands. A valued flag must
    // not exempt a mutating form, including those declared as !--dry-run.
    if (a.dryRun && ![a option:@"--dry-run"]) return NO;
    if (a.dryRun && [spec.mutatingForms containsObject:@"!--dry-run"]) return YES;
    NSString *verb = spec.verb, *first = [a word:0];
    if ([verb isEqual:@"keep"] && !first) return NO;
    if ([verb isEqual:@"apps"]) return first && ![@[@"list", @"plan", @"classify", @"rules"] containsObject:first];
    if ([verb isEqual:@"unattended"]) return first != nil;
    // LocoHost also sees flags after -- and splits valued options at '='.
    if ([verb isEqual:@"where"]) {
        for (NSString *word in a.all) if ([word isEqual:@"--go"] || [word hasSuffix:@"=--go"]) return YES;
        return [a has:@"--go"];
    }
    if ([verb isEqual:@"open"]) return YES;
    if ([verb isEqual:@"restore"] && !spec.mutatingForms.count && !spec.mutates) return first != nil;
    if ([verb isEqual:@"investigate"]) return [a has:@"--yes"];
    if (([verb isEqual:@"trees"] || [verb isEqual:@"worktrees"]) && [first isEqual:@"prs"]) return [a word:1] != nil;
    return FormMutates(spec, words);
}

// Only argument checks run before the M0 refusal. Neither a socket request nor
// a verb body (which can start a scan or write a preference) is a validator.
static int CheckArguments(MMVerbSpec *spec, NSArray<NSString *> *words, MMArgs *args) {
    if (args.missingValue) { [args error:@"%@ takes a value", args.missingValue]; return [args usageError]; }
    if (spec.validate && !spec.validate(args)) return [args usageError];
    if (BlockedInM0(spec, words, args)) { [args error:@"%@", MMM0ReadOnlyReason]; return MMExitNeedsApp; }
    return MMExitOK;
}

static int Run(MMVerbSpec *spec, NSArray<NSString *> *words, NSString *program, NSString *cwd, BOOL inApp, BOOL noPerson,
               NSMutableString *out, NSMutableString *err) {
    MMArgs *args = VerbArgs(spec, words);
    args.program = program; args.inApp = inApp; args.noPerson = noPerson; args.outBuffer = out; args.errBuffer = err;
    if (cwd.length) args.cwd = cwd;
    // Check the exact arguments being dispatched, including those sent by a socket client.
    int error = CheckArguments(spec, words, args);
    if (error) return error;
    // Even cold dispatch sets up the catalog and flushes Git caches. A review
    // query or preview needs neither, and must never enter an expert's runner.
    if (M0Review(args)) {
        NSString *expert = [args.verb isEqual:@"review"] ? (ExpertOfProgram(program) ?: [args word:0]) : @"workforest";
        return MMReadOnlyReview(args, expert);
    }
    // A verb that changes things runs in the app. With --dry-run it only reads, so it runs anywhere.
    // A verb whose mutatingForms change things checks those forms itself, after its usage checks.
    if (spec.mutates && !args.dryRun && !inApp) return [args needsApp];
    // A cold run reads only what the verb needs: no walk for a verb that reads no worktree, and no git for one
    // that takes the cached facts.
    if (!inApp) { gColdReads = spec.reads; ColdClutterProjects(); }
    if (!spec.run) return MMExitFailed;
    int status;
    @autoreleasepool { status = spec.run(args); }
    // A cold run ends with the process: what its git passes learned is written now, not 0.2 s later, so the next
    // cold run takes those facts and runs no git status for them.
    if (!inApp && gColdReads != MMVerbReadsNoWorktrees) [MMRepoIndex.shared saveCaches];
    return status;
}

BOOL MMCLIRequestRunsConcurrently(NSDictionary *request) {
    if (![request[@"verb"] isEqual:@"cli"] || ![request[@"cli"] isKindOfClass:NSArray.class]) return NO;
    NSArray *words = request[@"cli"];
    for (id word in words) if (![word isKindOfClass:NSString.class]) return NO;
    if (!words.count) return NO;
    NSString *program = MMRecordString(request, @"program") ?: @"minmacs";
    MMVerbSpec *spec = nil;
    words = Resolve(program, words, &spec);
    if (!spec.runsConcurrently) return NO;
    MMArgs *args = VerbArgs(spec, words);
    return !args.dryRun && !args.missingValue && spec.runsConcurrently(args);
}

NSDictionary *MMCLIReply(NSDictionary *request) {
    NSArray *words = request[@"cli"];
    if (![words isKindOfClass:NSArray.class] || !words.count) return nil;
    for (id w in words) if (![w isKindOfClass:NSString.class]) return @{@"status": @(MMExitUsage), @"out": @"", @"err": @"bad request\n"};
    NSString *program = [request[@"program"] isKindOfClass:NSString.class] ? request[@"program"] : @"minmacs";
    NSString *cwd = [request[@"cwd"] isKindOfClass:NSString.class] ? request[@"cwd"] : nil;
    // D3: whether a person sits at the CLI's terminal, as the CLI saw it. A URL sends no such word, so a link never
    // gets the yes that nobody at a terminal gets: a verb that wants --yes refuses one from a link without it.
    BOOL noPerson = [request[@"noPerson"] isKindOfClass:NSNumber.class] && [request[@"noPerson"] boolValue];
    MMVerbSpec *spec = nil;
    words = Resolve(program, words, &spec);
    NSMutableString *out = [NSMutableString new], *err = [NSMutableString new];
    int status;
    // A hidden verb, such as the worker of P4, runs only in the process that was started for it, never in the app.
    if (spec && [spec.verb hasPrefix:@"_"]) spec = nil;
    // unknownVerb tells a newer CLI apart from a verb that failed its usage: the app is older than the CLI.
    if (!spec) {
        [err appendFormat:@"%@: unknown verb '%@'. Try '%@ help'.\n", program, words.firstObject, program];
        return @{@"status": @(MMExitUsage), @"out": out, @"err": err, @"inApp": @YES, @"unknownVerb": @YES};
    }
    @try { status = Run(spec, words, program, cwd, YES, noPerson, out, err); }
    @catch (NSException *e) {
        if (![e.name isEqualToString:MMCLIBusyException]) @throw;
        [err appendFormat:@"%@: %@. Try again in a moment.\n", program, e.reason];
        return @{@"status": @(MMExitFailed), @"out": out, @"err": err, @"inApp": @YES, @"busy": @YES};
    }
    return @{@"status": @(status), @"out": out, @"err": err, @"inApp": @YES};
}

#pragma mark - An app older than this CLI

/// YES when the app's reply says it has no such verb, while this CLI has it: the app is an older build. An app of
/// now says so with unknownVerb. One from before that key says it only in its error line, with exit 2 and no output.
static BOOL AppLacksVerb(NSDictionary *r) {
    if ([r[@"unknownVerb"] boolValue]) return YES;
    NSString *o = r[@"out"], *e = r[@"err"];
    return [r[@"status"] intValue] == MMExitUsage && !([o isKindOfClass:NSString.class] && o.length)
        && [e isKindOfClass:NSString.class] && [e rangeOfString:@": unknown verb '"].location != NSNotFound;
}

/// YES when the words run a form that changes things: a verb that mutates, whatever its flags, or one of the forms
/// mutatingForms names. Each verb checks those forms itself when it runs; this is the same reading, made before.
static BOOL FormMutates(MMVerbSpec *spec, NSArray<NSString *> *words) {
    if (spec.mutates) return YES;
    if (!spec.mutatingForms.count) return NO;
    NSArray *rest = words.count > 1 ? [words subarrayWithRange:NSMakeRange(1, words.count - 1)] : @[];
    MMArgs *a = [MMArgs verb:spec.verb words:rest usage:spec.usage];
    for (NSString *form in spec.mutatingForms) {
        if ([form hasPrefix:@"!"]) { if (![a has:[form substringFromIndex:1]]) return YES; }
        else if ([form hasPrefix:@"-"]) { if ([a has:form]) return YES; }
        else if ([[a word:0] isEqualToString:form]) return YES;
    }
    return NO;
}

/// "2.0.1, build 412", or the version alone when no build stamp is known. nil with neither.
static NSString *BuildName(id version, id build) {
    NSString *v = [version isKindOfClass:NSString.class] && [version length] ? version : nil;
    NSString *b = [build isKindOfClass:NSString.class] && [build length] ? build : nil;
    if (v && b) return [NSString stringWithFormat:@"%@, build %@", v, b];
    return v ?: (b ? [@"build " stringByAppendingString:b] : nil);
}

int MMRunCLI(int argc, const char *argv[]) {
    NSString *program = MMProgramName(argv[0]);
    NSMutableArray<NSString *> *words = [NSMutableArray new];
    for (int i = 1; i < argc; i++) [words addObject:@(argv[i])];
    if (!words.count) [words addObject:@""];
    if ([words[0] isEqualToString:@"--version"]) words[0] = @"version";
    if ([words[0] isEqualToString:@"--help"] || [words[0] isEqualToString:@"-h"]) words[0] = @"help";

    MMVerbSpec *spec = nil;
    NSArray *resolved = Resolve(program, words, &spec);
    if (!spec) {
        fprintf(stderr, "%s: unknown verb '%s'. Try '%s help'.\n", program.UTF8String, [words[0] UTF8String], program.UTF8String);
        return MMExitUsage;
    }
    NSString *cwd = NSFileManager.defaultManager.currentDirectoryPath;
    // Ask the running app first unless the command runs here or the caller sets MINMACS_COLD=1.
    BOOL cold = [NSProcessInfo.processInfo.environment[@"MINMACS_COLD"] isEqualToString:@"1"];
    // Issue #326: the words are checked here, before any ping, so a bad one never reaches the app. An app older than
    // this CLI ignores a flag it does not know, and would run the verb as if it were not there. A value flag given
    // last, such as "gains --days", is refused for every verb, as Run refuses it; a verb with validate checks the rest.
    {
        MMArgs *args = VerbArgs(spec, resolved);
        args.program = program;
        int error = CheckArguments(spec, resolved, args);
        if (error) return error;
        // An older app could act on these words or ignore a preview flag.
        if (M0Review(args) || (!MMLegacyEffectsAllowed() && (args.dryRun || [spec.verb isEqual:@"ask"]))) cold = YES;
        // Older apps accept permissions open and ignore --dry-run, so the preview must stay local.
        if ([spec.verb isEqualToString:@"permissions"] && args.dryRun && [[args word:0] isEqualToString:@"open"]) cold = YES;
    }
    NSDictionary *ping = cold || RunsHere(spec.verb) ? nil : [MMCoreSocket ask:@{@"verb": @"ping"} timeout:0.2];
    if ([ping[@"ok"] boolValue]) {
        NSDictionary *r = [MMCoreSocket ask:@{@"verb": @"cli", @"cli": words, @"program": program, @"cwd": cwd ?: @"",
                                              @"noPerson": @(MMNoPersonAtTerminal())} timeout:600];
        // An app older than this CLI, as on a canary rollout, lacks the verb. A form that only reads runs here cold.
        // One that changes things never does: changes go through the app, so it says to update the app.
        if ([r[@"status"] isKindOfClass:NSNumber.class] && AppLacksVerb(r)) {
            if (!FormMutates(spec, resolved)) {
                fprintf(stderr, "%s: the running app is an older build; read without it\n", program.UTF8String);
                return Run(spec, resolved, program, cwd, NO, MMNoPersonAtTerminal(), nil, nil);
            }
            NSString *app = BuildName(ping[@"version"], ping[@"build"]) ?: @"an older build";
            NSString *mine = BuildName(@MM_VERSION, NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"]);
            fprintf(stderr, "%s: the running MinMacs is %s, and does not know %s; update it. This %s is %s.\n", program.UTF8String,
                    app.UTF8String, spec.verb.UTF8String, program.UTF8String, mine.UTF8String);
            return MMExitNeedsApp;
        }
        if ([r[@"status"] isKindOfClass:NSNumber.class]) {
            NSString *o = r[@"out"], *e = r[@"err"];
            if ([o isKindOfClass:NSString.class]) fputs(o.UTF8String, stdout);
            if ([e isKindOfClass:NSString.class]) fputs(e.UTF8String, stderr);
            return [r[@"status"] intValue];
        }
        // The app answered the ping and then not the verb. Running cold could repeat a change, so stop here.
        fprintf(stderr, "%s: MinMacs did not answer. Try again, or set MINMACS_COLD=1 to run without it.\n", program.UTF8String);
        return MMExitFailed;
    }
    return Run(spec, resolved, program, cwd, NO, MMNoPersonAtTerminal(), nil, nil);
}
