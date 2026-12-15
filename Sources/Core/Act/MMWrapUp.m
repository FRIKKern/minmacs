// Wrap Up: one undoable step for a finished workstream, PLAN.md section 6, issue #27. See MMAct.h.
// New code. Each expert hands over the parts it owns through -[MMExpert wrapUpParts:snapshot:]. Core orders them,
// checks every part on fresh facts, writes one record of kind "wrapup", and runs each part through MMRunActionPart
// with that record as its parent. -[MMUndo restore:] takes the parts back newest first.
#import "Core/MMStabilization.h"
#import "Core/Act/MMAct.h"
#import "Core/Act/MMRemoval.h"
#import "Core/MMExpert.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Know/MMRealPath.h"
#include <stdlib.h>
#include <os/lock.h>
#include <time.h>

/// Read now, for the check before an action: no snapshot, so nothing kept is trusted.
static NSString *Real(NSString *path) {
    if (!path.length) return path;
    return MMRealPathFresh(path) ?: path.stringByStandardizingPath;
}

/// Issue #54. Real for a subject made from a snapshot, read once per path while the snapshots hold the same worktrees
/// and for at most 30 seconds, issue #52.
/// WorkForest plans every merged worktree on each build, and each plan resolved every worktree and finding path,
/// 155,000 realpath calls a build with 300 worktrees. The answers were kept for one snapshot only, so with agents at
/// work every build resolved each again, a third of a Wrap Up plan. A plan on a snapshot only shows on a card: the
/// check before an action passes no snapshot, so it reads realpath every time.
/// Issue #121: past that, a path is resolved through MMRealPathKnown, which reads realpath again only when the path
/// or its answer changed, so a walk's new worktree list costs a stat per path, not a realpath.
static NSString *RealFor(NSString *path, MMSnapshot *s) {
    if (!s || !path.length) return Real(path);
    static NSMutableDictionary<NSString *, NSString *> *memo;
    static __weak NSArray *memoTrees;
    static uint64_t memoAt;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSArray *trees = s.facts.worktrees;
    NSString *hit;
    os_unfair_lock_lock(&lock);
    // Kept while the repo index hands out the same worktrees, which a walk replaces, and for at most 30 seconds.
    if (!memo || memoTrees != trees || now - memoAt > 30 * NSEC_PER_SEC || memo.count > 20000) {
        memo = [NSMutableDictionary new]; memoTrees = trees; memoAt = now;
    }
    hit = memo[path];
    os_unfair_lock_unlock(&lock);
    if (hit) return hit;
    NSString *r = MMRealPathKnown(path) ?: path.stringByStandardizingPath;
    os_unfair_lock_lock(&lock);
    memo[path] = r;
    os_unfair_lock_unlock(&lock);
    return r;
}

/// path is folder or inside it. No string is made, since a build asks this about 400,000 times with 300 worktrees.
static BOOL PathIn(NSString *path, NSString *folder) {
    if (!path.length || !folder.length || ![path hasPrefix:folder]) return NO;
    return path.length == folder.length || [path characterAtIndex:folder.length] == '/';
}

NSString *MMWrapUpStepName(MMWrapUpStep step) {
    switch (step) {
        case MMWrapUpServers: return @"servers";
        case MMWrapUpHelpers: return @"helpers";
        case MMWrapUpTabs: return @"tabs";
        case MMWrapUpCaches: return @"caches";
        case MMWrapUpConfig: return @"config";
        case MMWrapUpWorktree: return @"worktree";
    }
    return @"part";
}

static NSString *AgentWords(NSString *harness) {
    NSDictionary *names = @{@"claude-code": @"Claude Code", @"codex": @"Codex", @"cursor": @"Cursor", @"pi": @"pi"};
    return names[harness ?: @""] ?: harness ?: @"An agent";
}

#pragma mark - Untracked config files

static NSMutableDictionary<NSString *, NSNumber *> *ConfigAnswers(void) {
    static NSMutableDictionary *d; static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [NSMutableDictionary new]; });
    return d;
}

static NSNumber *ConfigCheck(NSString *path) {
    NSArray<NSString *> *files = MMWorktreeUntrackedFiles(path);
    if (!files) return nil;
    for (NSString *f in files) if (!MMWorktreeIsConfigFile(f)) return @NO;
    return @YES;
}

NSNumber *MMWrapUpConfigOnly(NSString *path, NSString *head, NSInteger untracked, BOOL wait) {
    if (!path.length) return nil;
    if (untracked == 0) return @YES;
    NSString *key = [NSString stringWithFormat:@"%@|%@|%ld", path, head ?: @"-", (long)untracked];
    NSNumber *have;
    @synchronized (ConfigAnswers()) { have = ConfigAnswers()[key]; }
    if (have && have.integerValue >= 0) return have;
    // A caller that waits checks now, even while a check queued by one that does not wait is still running.
    if (wait && !NSThread.isMainThread) {
        NSNumber *n = ConfigCheck(path);
        if (n) @synchronized (ConfigAnswers()) { ConfigAnswers()[key] = n; }
        return n;
    }
    if (have) return nil;                // asked, not answered yet
    @synchronized (ConfigAnswers()) {
        if (ConfigAnswers().count > 256) [ConfigAnswers() removeAllObjects];
        ConfigAnswers()[key] = @(-1);   // asked, not answered yet
    }
    dispatch_async(MMQueue(@"core", @"wrapup", QOS_CLASS_UTILITY), ^{
        NSNumber *n = ConfigCheck(path);
        @synchronized (ConfigAnswers()) { if (n) ConfigAnswers()[key] = n; else [ConfigAnswers() removeObjectForKey:key]; }
        if (n) [MMGraph.shared rebuild:@"wrap up config files"];
    });
    return nil;
}

#pragma mark - The subject

@interface MMWrapUpSubject ()
@property (readwrite, copy) NSString *path, *given, *whyNot;
@property (readwrite) MMWorktree *worktree;
@property (readwrite) MMGitFacts *git;
@property (readwrite) NSArray<MMSession *> *sessions;
@property (readwrite) NSArray<MMFinding *> *findings;
@property (readwrite) NSArray<NSValue *> *stopped;
@property (readwrite) BOOL configPart;
@property (readwrite) NSArray<NSNumber *> *serverPorts;
@property (weak) MMSnapshot *made;              // the snapshot it was made from, nil for a check on fresh facts
@end

@implementation MMWrapUpSubject

- (BOOL)holds:(NSString *)path {
    if (!path.length) return NO;
    if (PathIn(path, self.path) || PathIn(path, self.given) || PathIn(path, self.worktree.path)) return YES;
    return PathIn(RealFor(path, self.made), self.path);
}

+ (instancetype)subjectAt:(NSString *)path facts:(MMFacts *)facts snapshot:(MMSnapshot *)s {
    MMWrapUpSubject *x = [MMWrapUpSubject new];
    x.made = s;
    x.given = path.stringByStandardizingPath;
    x.path = RealFor(x.given, s);
    x.stopped = @[];
    x.serverPorts = @[];
    // Issue #121: on a snapshot, each checkout's realPath, which the walk resolved, so a plan resolves no checkout.
    // The check before an action has no snapshot and reads each from disk, so a link moved since the walk (#122)
    // never picks the wrong subject.
    for (MMWorktree *w in facts.worktrees) {
        if (!w.path.length) continue;
        if ([w.path isEqualToString:x.given] || [w.path isEqualToString:x.path] ||
            [(s ? w.realPath : Real(w.path)) isEqualToString:x.path]) { x.worktree = w; break; }
    }
    x.git = x.worktree ? [facts gitFor:x.worktree] : nil;
    NSMutableArray<MMSession *> *sessions = [NSMutableArray new];
    for (MMSession *e in facts.sessions) if ([x holds:e.cwd]) [sessions addObject:e];
    [sessions sortUsingComparator:^NSComparisonResult(MMSession *a, MMSession *b) {
        NSDate *p = a.lastActive ?: a.started, *q = b.lastActive ?: b.started;
        if (p && q) return [q compare:p];
        return p ? NSOrderedAscending : q ? NSOrderedDescending : NSOrderedSame;
    }];
    x.sessions = sessions;
    x.whyNot = [x reasonIn:facts];
    // Issue #54: the findings only for a finished workstream, the one a plan asks the experts about. A build plans
    // every merged worktree, and scanning every finding for each one took most of the build with 300 worktrees.
    NSMutableArray<MMFinding *> *held = [NSMutableArray new];
    if (!x.whyNot)
        for (MMFinding *f in s.findings) if ([x holds:f.owner.path] || [x holds:f.ownerPath] || [x holds:f.path]) [held addObject:f];
    x.findings = held;
    return x;
}

/// w's main checkout, resolved. On a snapshot, the realPath the walk read for the main checkout when the list holds
/// it, issue #121, else as any path is.
- (NSString *)realRepoOf:(MMWorktree *)w in:(MMFacts *)facts {
    if (self.made && w.repo.length)
        for (MMWorktree *m in facts.worktrees) if (m.isMain && [m.path isEqualToString:w.repo]) return m.realPath;
    return RealFor(w.repo, self.made);
}

/// Why this is not a finished workstream in these facts, or nil.
- (NSString *)reasonIn:(MMFacts *)facts {
    MMWorktree *w = self.worktree;
    if (!w) return [NSString stringWithFormat:@"no worktree at %@ in the last scan", self.given.stringByAbbreviatingWithTildeInPath];
    if (w.isMain || [[self realRepoOf:w in:facts] isEqualToString:self.path]) return @"a main checkout is never wrapped up";
    if (w.missing) return @"its folder is gone";
    if (!self.git) return @"cannot verify: its git facts are not known yet";
    if (self.git.merged == MMMergedNone) return @"its branch is not merged";
    for (MMAgent *a in facts.agents) {
        if ([self holds:a.cwd]) return [NSString stringWithFormat:@"%@ still runs in it", AgentWords(a.harnessID)];
        for (MMAgent *h in a.hosted) if ([self holds:h.cwd]) return [NSString stringWithFormat:@"%@ still runs in it", AgentWords(h.harnessID)];
    }
    if (!self.sessions.count) return @"no agent session ran in it";
    for (MMSession *e in self.sessions) {
        if (e.stillWorking) return [NSString stringWithFormat:@"%@ still works in it", AgentWords(e.agent)];
        if (e.pid > 0 && [facts.sample proc:e.pid]) return [NSString stringWithFormat:@"its %@ session still runs", AgentWords(e.agent)];
    }
    return nil;
}

/// A finding that names the worktree, so -[MMGraph freshFactsFor:] reads its git facts with wait YES.
- (MMFinding *)finding {
    NSString *p = self.worktree.path ?: self.path;
    return [MMFinding expert:@"core" kind:@"workstream" stableKey:p build:^(MMFindingBuilder *b) {
        b.path = p; b.title = p.lastPathComponent;
    }];
}
@end

#pragma mark - Parts and plans

@interface MMWrapUpPart ()
@property (readwrite) MMWrapUpStep step;
@property (readwrite, copy) NSString *expert, *title, *whyNot;
@property (readwrite) id<MMAction> action;
@property (readwrite) id<MMExpertPolicy> policy;
@end

@implementation MMWrapUpPart
+ (instancetype)step:(MMWrapUpStep)step expert:(NSString *)expert title:(NSString *)title
              action:(id<MMAction>)action policy:(id<MMExpertPolicy>)policy {
    if (!action.finding) return nil;
    MMWrapUpPart *p = [MMWrapUpPart new];
    p.step = step; p.expert = expert ?: action.finding.expert; p.title = title ?: action.finding.title;
    p.action = action; p.policy = policy;
    return p;
}
@end

@interface MMWrapUpPlan ()
@property (readwrite) MMWrapUpSubject *subject;
@property (readwrite) NSArray<MMWrapUpPart *> *parts;
@property (readwrite, copy) NSString *whyNot;
@end

@implementation MMWrapUpPlan

/// What the counted parts free, and whether one of them is not measured yet.
- (uint64_t)freed:(BOOL *)partial {
    BOOL tree = NO;
    for (MMWrapUpPart *p in self.parts) if (p.step == MMWrapUpWorktree) tree = YES;
    uint64_t n = 0;
    // What the worktree frees counts its caches too, so a cache inside it is counted once.
    for (MMWrapUpPart *p in self.parts) {
        MMFinding *f = p.action.finding;
        if (tree && p.step != MMWrapUpWorktree && [self.subject holds:f.path]) continue;
        // Not measured yet: its cost holds 0, which is no reading, so the sum is of the others and is no total.
        if (f.unmeasured) { if (partial) *partial = YES; continue; }
        n += f.cost.diskFreed;
    }
    return n;
}
- (uint64_t)freedBytes { return [self freed:NULL]; }
- (BOOL)freedPartial { BOOL partial = NO; (void)[self freed:&partial]; return partial; }

- (NSUInteger)servers {
    NSUInteger n = 0;
    for (MMWrapUpPart *p in self.parts) if (p.step == MMWrapUpServers) n++;
    return n;
}

- (NSDictionary *)json:(BOOL)dryRuns {
    NSMutableArray *parts = [NSMutableArray new];
    for (MMWrapUpPart *p in self.parts) {
        NSMutableDictionary *j = [@{@"step": MMWrapUpStepName(p.step), @"expert": p.expert ?: @"", @"title": p.title ?: @"",
                                    @"findingID": p.action.finding.findingID ?: @"", @"kind": p.action.kind ?: @""} mutableCopy];
        j[@"whyNot"] = p.whyNot ?: NSNull.null;
        if (dryRuns) j[@"dryRun"] = [p.action dryRun] ?: NSNull.null;
        [parts addObject:j];
    }
    BOOL partial = NO;
    uint64_t freed = [self freed:&partial];
    return @{@"path": self.subject.path ?: @"", @"ready": [NSNumber numberWithBool:self.whyNot == nil], @"whyNot": self.whyNot ?: NSNull.null,
             // A sum is a number with a flag, as every other sum in --json, issue #100: with a part not measured yet
             // it is of the measured parts only, and freedBytesPartial says it is no total. A single reading not
             // measured is null.
             @"freedBytes": @(freed), @"freedBytesPartial": @(partial),
             @"branch": self.subject.worktree.branch ?: NSNull.null, @"parts": parts};
}
@end

static NSString *KeyString(NSValue *v) { MMProcKey k; [v getValue:&k size:sizeof k]; return MMProcKeyString(k); }

/// The ports the server parts stop: every listen socket of their processes in the sample, ascending.
static NSArray<NSNumber *> *ServerPorts(NSArray<MMWrapUpPart *> *parts, MMSample *sample) {
    NSMutableSet<NSNumber *> *ports = [NSMutableSet new];
    for (MMWrapUpPart *p in parts) {
        if (p.step != MMWrapUpServers) continue;
        for (NSValue *v in p.action.finding.procs) {
            MMProcKey k; [v getValue:&k size:sizeof k];
            MMProc *proc = [sample proc:k.pid];
            if (!proc || proc.startSec != k.startSec) continue;
            for (NSValue *sv in [sample socketsOf:k.pid]) {
                MMSocket so; [sv getValue:&so size:sizeof so];
                if (so.state == MMSocketListen && so.localPort) [ports addObject:@(so.localPort)];
            }
        }
    }
    return [ports.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

static void SortBySteps(NSMutableArray<MMWrapUpPart *> *all) {
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MMWrapUpPart *a, MMWrapUpPart *b) {
        return a.step < b.step ? NSOrderedAscending : a.step > b.step ? NSOrderedDescending : NSOrderedSame;
    }];
}

_Thread_local BOOL MMWrapUpOnSnapshot = NO;

static MMWrapUpPlan *PlanFor(NSString *path, MMSnapshot *s);

/// The plan reads the snapshot alone. A keep that walked a worktree's disk here kept the window on its first look
/// for minutes on a Mac with many merged worktrees, issue #215.
MMWrapUpPlan *MMWrapUpPlanFor(NSString *path, MMSnapshot *s) {
    BOOL was = MMWrapUpOnSnapshot;
    MMWrapUpOnSnapshot = YES;
    MMWrapUpPlan *plan = PlanFor(path, s);
    MMWrapUpOnSnapshot = was;
    return plan;
}

static MMWrapUpPlan *PlanFor(NSString *path, MMSnapshot *s) {
    MMWrapUpPlan *plan = [MMWrapUpPlan new];
    plan.subject = [MMWrapUpSubject subjectAt:path facts:s.facts snapshot:s];
    plan.parts = @[];
    if (plan.subject.whyNot) { plan.whyNot = plan.subject.whyNot; return plan; }
    NSMutableArray<MMWrapUpPart *> *all = [NSMutableArray new];
    for (id<MMExpert> e in MMExperts()) {
        if (![e respondsToSelector:@selector(wrapUpParts:snapshot:)]) continue;
        for (MMWrapUpPart *p in [e wrapUpParts:plan.subject snapshot:s] ?: @[]) if ([p isKindOfClass:MMWrapUpPart.class]) [all addObject:p];
    }
    // In step order, and within a step in the order the experts gave them.
    SortBySteps(all);
    // The late parts see the ports the server parts stop and every part so far.
    plan.subject.serverPorts = ServerPorts(all, s.facts.sample);
    NSArray<MMWrapUpPart *> *earlier = [all copy];
    for (id<MMExpert> e in MMExperts()) {
        if (![e respondsToSelector:@selector(wrapUpPartsAfter:subject:snapshot:)]) continue;
        NSArray *late = [(id<MMWrapUpLateParts>)e wrapUpPartsAfter:earlier subject:plan.subject snapshot:s];
        for (MMWrapUpPart *p in late ?: @[]) if ([p isKindOfClass:MMWrapUpPart.class]) [all addObject:p];
    }
    if (all.count > earlier.count) SortBySteps(all);
    // A part whose processes an earlier part already ends would only fail its recheck, so it is left out.
    NSMutableSet<NSString *> *ended = [NSMutableSet new];
    NSMutableArray<NSValue *> *stopped = [NSMutableArray new];
    NSMutableArray<MMWrapUpPart *> *parts = [NSMutableArray new];
    for (MMWrapUpPart *p in all) {
        NSArray<NSValue *> *procs = p.action.finding.procs;
        if (p.step == MMWrapUpServers || p.step == MMWrapUpHelpers) {
            BOOL fresh = NO;
            for (NSValue *v in procs) if (![ended containsObject:KeyString(v)]) fresh = YES;
            if (procs.count && !fresh) continue;
            for (NSValue *v in procs) if (![ended containsObject:KeyString(v)]) { [ended addObject:KeyString(v)]; [stopped addObject:v]; }
        }
        if (p.step == MMWrapUpConfig) plan.subject.configPart = YES;
        [parts addObject:p];
    }
    plan.subject.stopped = stopped;
    plan.parts = parts;
    BOOL tree = NO;
    for (MMWrapUpPart *p in parts) if (p.step == MMWrapUpWorktree) tree = YES;
    if (!tree) { plan.whyNot = @"no expert removes its worktree"; return plan; }
    for (MMWrapUpPart *p in parts) {
        NSString *keep = MMMustKeep(p.action.finding, s.facts, nil, p.policy);
        if (!keep) continue;
        p.whyNot = keep;
        if (!plan.whyNot) plan.whyNot = [NSString stringWithFormat:@"%@: %@", p.title, keep];
    }
    return plan;
}

NSString *MMWrapUpCheck(MMWrapUpPlan *plan) {
    if (NSThread.isMainThread) return @"cannot verify on the main thread";
    if (!plan.subject) return @"there is no workstream";
    MMWrapUpSubject *was = plan.subject;
    if (was.whyNot) { plan.whyNot = was.whyNot; return was.whyNot; }
    BOOL tree = NO;
    for (MMWrapUpPart *p in plan.parts) if (p.step == MMWrapUpWorktree) tree = YES;
    if (!tree) { plan.whyNot = @"no expert removes its worktree"; return plan.whyNot; }
    MMFacts *facts = [MMGraph.shared freshFactsFor:[was finding]];
    if (!facts) { plan.whyNot = @"cannot verify: fresh facts could not be gathered"; return plan.whyNot; }
    MMWrapUpSubject *now = [MMWrapUpSubject subjectAt:was.given facts:facts snapshot:nil];
    if (now.whyNot) { plan.whyNot = now.whyNot; return plan.whyNot; }
    plan.whyNot = nil;
    for (MMWrapUpPart *p in plan.parts) {
        NSString *why = [p.action recheck];
        if (why.length) why = [@"cannot run now: " stringByAppendingString:why];
        else {
            MMFacts *fresh = [MMGraph.shared freshFactsFor:p.action.finding];
            NSString *keep = MMMustKeep(p.action.finding, fresh, nil, p.policy);
            if (keep) why = [@"kept: " stringByAppendingString:keep];
        }
        p.whyNot = why;
        if (why && !plan.whyNot) plan.whyNot = [NSString stringWithFormat:@"%@: %@", p.title, why];
    }
    return plan.whyNot;
}

MMUndoRecord *MMRunWrapUp(MMWrapUpPlan *plan, NSString *by, NSString **error) {
    if (!MMLegacyEffectsAllowed()) { if (error) *error = MMM0ReadOnlyReason; return nil; }
    if (NSThread.isMainThread) { if (error) *error = @"an action never runs on the main thread"; return nil; }
    NSString *problem = MMWrapUpCheck(plan);
    if (problem) { if (error) *error = problem; return nil; }
    MMWrapUpSubject *x = plan.subject;
    NSString *name = x.path.lastPathComponent;
    NSMutableArray *list = [NSMutableArray new];
    for (NSUInteger i = 0; i < plan.parts.count; i++) {
        MMWrapUpPart *p = plan.parts[i];
        [list addObject:@{@"part": @(i), @"step": MMWrapUpStepName(p.step), @"expert": p.expert ?: @"", @"title": p.title ?: @"",
                          @"findingID": p.action.finding.findingID ?: @""}];
    }
    MMUndo *u = MMUndo.shared;
    MMUndoRecord *parent = [u begin:@"core" kind:@"wrapup" finding:[@"core:workstream:" stringByAppendingString:x.path]
                            subject:[@"Wrap Up " stringByAppendingString:name] why:@"the agent finished and the branch is merged"
                                 by:by ?: @"manual" parent:nil payload:@{@"path": x.path, @"branch": x.worktree.branch ?: @"", @"parts": list,
                                                                          // Whose it is, so a later process can tell a crash from a Wrap Up that still runs.
                                                                          @"owner": MMRemovalOwner()}];
    if (!parent) { if (error) *error = @"it did not run"; return nil; }
    // A Wrap Up that MinMacs stopped in the middle of, before this one: what it had staged goes back first.
    (void)MMRemovalRecoverStaged();
    NSString *why = [@"part of Wrap Up " stringByAppendingString:name];
    NSMutableArray *done = [NSMutableArray new];
    NSMutableArray<MMUndoRecord *> *ran = [NSMutableArray new];
    int64_t freed = 0;
    for (NSUInteger i = 0; i < plan.parts.count; i++) {
        MMWrapUpPart *p = plan.parts[i];
        NSString *err = nil;
        if (p.step == MMWrapUpWorktree) {
            // The directory may also move between parts. Verify earlier staging before git removes the worktree.
            for (MMUndoRecord *part in ran) {
                MMUndoRecord *saved = [u record:part.rid];
                for (NSDictionary *entry in MMRecordList(saved.payload, @"staged")) {
                    NSString *to = MMRecordString(entry, @"to");
                    NSString *no = MMRemovalStagedItemWhyNot(saved, to);
                    if (no) { err = [NSString stringWithFormat:@"%@: %@", to, no]; break; }
                }
                if (err) break;
            }
        }
        MMUndoRecord *r = err ? nil : MMRunActionPart(p.action, p.policy, by ?: @"manual", why, parent.rid, (NSInteger)i, &err);
        if (r) { [done addObject:r.rid]; [ran addObject:r]; freed += MAX(r.freedBytes, 0); }
        if (r && r.state == MMUndoDone) continue;
        // Nothing a part wanted deleted is gone yet: it waits in MinMacs's staging folder, MMRemoval.h. A later part refused, so the
        // worktree stays, and what the removal parts moved out of it goes back to where it was.
        NSString *notBack = MMRemovalPutBack(ran);
        NSString *what = err ?: r.error ?: @"it failed";
        NSMutableArray *notRun = [NSMutableArray new];
        for (NSUInteger j = i + 1; j < plan.parts.count; j++) [notRun addObject:plan.parts[j].title ?: @""];
        NSMutableDictionary *failed = [@{@"part": @(i), @"step": MMWrapUpStepName(p.step), @"title": p.title ?: @"", @"error": what} mutableCopy];
        if (r.rid) failed[@"rid"] = r.rid;
        [u note:parent payload:@{@"done": done, @"failedPart": failed, @"notRun": notRun}];
        NSString *msg = [NSString stringWithFormat:@"stopped at part %lu of %lu, %@: %@%@%@", (unsigned long)i + 1, (unsigned long)plan.parts.count,
                         p.title, what, notRun.count ? [NSString stringWithFormat:@". %lu part%@ did not run", (unsigned long)notRun.count, notRun.count == 1 ? @"" : @"s"] : @"",
                         notBack ? [@". Not put back: " stringByAppendingString:notBack] : @""];
        [u finish:parent ok:NO freed:freed error:msg];
        if (error) *error = msg;
        return [u record:parent.rid] ?: parent;
    }
    // Every part went through, so what the parts wanted deleted is deleted now, and not before. The record says the
    // deletes began, so a crash from here on finishes them and never puts a file back into a worktree that is gone.
    [u note:parent payload:@{@"done": done, @"finishing": @YES}];
    freed += MMRemovalFinishStaged(ran);
    [u finish:parent ok:YES freed:freed error:nil];
    return [u record:parent.rid] ?: parent;
}
