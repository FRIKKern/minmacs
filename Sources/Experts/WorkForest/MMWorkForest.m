// WorkForest on the shared core. See MMWorkForest.h.
// Ported from WorkForest 0.1: WFMustKeep, WFPlan and WFCandidates in Forest.m, the review facts and prompts in Review.m,
// WFRemove and WFRestore, and the app's watchEvents, decide and notify in main.m. The modes, the judge, the undo record
// and the git facts are Core's now, so this file only says what WorkForest knows.
#import <AppKit/AppKit.h>
#import "Experts/WorkForest/MMWorkForest.h"
#import "Core/Know/MMTreeDisk.h"
#import "Core/Act/MMWorktreeAct.h"
#import "UI/MMFormat.h"
#import "UI/MMInvestigateUI.h"
#import "UI/MMConfirm.h"
#import "UI/Window/MMWindowModel.h"
#import "Core/Act/MMNotice.h"
#import "Core/Store/MMLog.h"
#include <stdlib.h>
#include <sys/stat.h>
#include <os/lock.h>

static NSString *const kExpert = @"workforest";
static const NSTimeInterval kEventGap = 30 * 60;   // reviews woken by events are at least this far apart

_Thread_local BOOL MMWFReadNow = NO;
/// YES while the graph queue makes the Wrap Up tails for the menu, so the keeps read Core's last check of the
/// untracked files, as main does, and never assume the config part will sort them out.
static _Thread_local BOOL gWrapUpForMenu = NO;

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSArray *List(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }

static dispatch_queue_t ActQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = MMQueue(kExpert, @"act", QOS_CLASS_UTILITY); });
    return q;
}

/// The path as the kernel and git name it: /private/var, not /var. A path that does not exist stays as given.
static NSString *Real(NSString *path) {
    if (!path.length) return path;
    char buf[PATH_MAX];
    return realpath(path.fileSystemRepresentation, buf) ? @(buf) : path.stringByStandardizingPath;
}

/// Real(w.path) and Real(w.repo), kept for each worktree object, issue #52: the digest and the trees of every build
/// resolved each checkout's path twice with realpath. The repo index makes a new object whenever it walks a worktree
/// again, at a change under it and every 10 minutes, and a path that did not resolve is never kept.
static NSString *RealOf(MMWorktree *w, BOOL repo) {
    static NSMapTable *kept; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    NSString *path = repo ? (w.repo ?: w.path) : w.path;
    if (!w || !path.length) return Real(path);
    os_unfair_lock_lock(&lock);
    if (!kept) kept = [NSMapTable weakToStrongObjectsMapTable];
    NSArray *have = [kept objectForKey:w];
    os_unfair_lock_unlock(&lock);
    NSUInteger at = repo ? 1 : 0;
    if (have && have[at] != NSNull.null && [have[at + 2] isEqualToString:path]) return have[at];
    char buf[PATH_MAX];
    NSString *real = realpath(path.fileSystemRepresentation, buf) ? @(buf) : nil;
    if (!real) return path.stringByStandardizingPath;
    os_unfair_lock_lock(&lock);
    NSMutableArray *now = have ? [have mutableCopy] : [@[NSNull.null, NSNull.null, @"", @""] mutableCopy];
    now[at] = real; now[at + 2] = path;
    [kept setObject:now forKey:w];
    os_unfair_lock_unlock(&lock);
    return real;
}

static BOOL Within(NSString *path, NSString *folder) {
    if (!path.length || !folder.length || ![path hasPrefix:folder]) return NO;   // no string made: a digest asks this often
    return path.length == folder.length || [path characterAtIndex:folder.length] == '/';
}

/// Real(cwd) of a session's folder, kept for a minute, issue #52. The session index makes new session objects at every
/// read, and the digest resolved each of 40 sessions' folders with realpath at every pass. A folder whose links change
/// is read as it is now within a minute.
static NSString *SessionReal(NSString *cwd) {
    if (!cwd.length) return cwd;
    static NSMutableDictionary<NSString *, NSArray *> *kept; static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    double now = NSDate.date.timeIntervalSince1970;
    os_unfair_lock_lock(&lock);
    NSArray *have = kept[cwd];
    os_unfair_lock_unlock(&lock);
    if (have && now - [have[1] doubleValue] < 60) return have[0];
    NSString *real = Real(cwd);
    os_unfair_lock_lock(&lock);
    if (!kept || kept.count > 2000) kept = [NSMutableDictionary new];
    kept[cwd] = @[real ?: cwd, @(now)];
    os_unfair_lock_unlock(&lock);
    return real;
}

MMRules *MMWFRules(void) {
    static MMRules *r; static dispatch_once_t once;
    dispatch_once(&once, ^{ r = [MMRules rulesFor:kExpert defaults:@{
        @"protect": @[],
        // Long-lived branches. A worktree on one of these is a checkout someone keeps on purpose.
        @"protect.branches": @[@"main", @"master", @"develop", @"development", @"dev", @"staging", @"production", @"prod", @"release", @"trunk"],
    }]; });
    return r;
}

#pragma mark - Trees from facts

static NSString *MakerWord(MMWorktreeMaker m) {
    switch (m) {
        case MMMakerClaudeCode: return @"claude-code";
        case MMMakerCursor: return @"cursor";
        case MMMakerConductor: return @"conductor";
        default: return @"person";
    }
}

static NSString *MergedWord(MMMergeKind k) {
    switch (k) {
        case MMMergedAncestor: return @"ancestor";
        case MMMergedTree: return @"tree";
        case MMMergedPatch: return @"patch";
        case MMMergedSquash: return @"squash";
        case MMMergedPR: return @"pr";
        case MMMergedMergeTree: return @"merge-tree";
        default: return nil;
    }
}

/// Process names with a working directory inside each tree, by tree path, deepest tree first. Reads the shared sample.
static NSDictionary<NSString *, NSArray<NSString *> *> *ProcessesIn(NSArray<NSString *> *paths, MMSample *s) {
    if (!paths.count || !s) return @{};
    NSArray *sorted = [paths sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return a.length > b.length ? NSOrderedAscending : a.length < b.length ? NSOrderedDescending : [a compare:b];
    }];
    NSMutableDictionary *out = [NSMutableDictionary new];
    // Within, with each tree's "path/" made once rather than once per process and tree.
    NSMutableArray<NSString *> *slashed = [NSMutableArray arrayWithCapacity:sorted.count];
    for (NSString *t in sorted) [slashed addObject:[t stringByAppendingString:@"/"]];
    // Issue #52. Which tree holds each folder, kept while the trees are the same: the digest asks at every pass, and
    // the 800 processes of a Mac at work sit in a few hundred folders, so a folder is matched against every tree
    // once, not once a process and pass.
    static NSObject *lock; static NSArray<NSString *> *memoFor; static NSMutableDictionary<NSString *, id> *memo;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        if (![memoFor isEqualToArray:sorted] || memo.count > 4096) { memoFor = sorted; memo = [NSMutableDictionary new]; }
        uid_t me = getuid(); pid_t self = getpid();
        [s.procs enumerateKeysAndObjectsUsingBlock:^(NSNumber *n, MMProc *p, BOOL *stop) {
            if (p.pid <= 1 || p.pid == self || p.uid != me || p.ppid == self) return;
            if ([p.name isEqualToString:@"git"]) return;   // short git commands, ours and the person's
            NSString *cwd = [s cwdOf:p.pid];
            if (cwd.length < 2) return;
            id hit = memo[cwd];
            if (!hit) {
                hit = NSNull.null;
                for (NSUInteger i = 0; i < sorted.count; i++) {
                    NSString *t = sorted[i];
                    if (t.length && ([cwd isEqualToString:t] || [cwd hasPrefix:slashed[i]])) { hit = t; break; }
                }
                memo[cwd] = hit;
            }
            if (hit == NSNull.null) return;
            NSString *t = hit;
            NSMutableArray *l = out[t] ?: (out[t] = [NSMutableArray new]);
            if (![l containsObject:p.name ?: @"?"]) [l addObject:p.name ?: @"?"];
        }];
    }
    return out;
}

/// The newest session that ran inside each tree, deepest tree first.
static NSDictionary<NSString *, MMSession *> *SessionsIn(NSArray<NSString *> *paths, NSArray<MMSession *> *sessions) {
    NSArray *sorted = [paths sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return a.length > b.length ? NSOrderedAscending : a.length < b.length ? NSOrderedDescending : [a compare:b];
    }];
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (MMSession *x in sessions) {
        NSString *cwd = SessionReal(x.cwd);
        for (NSString *t in sorted) {
            if (!Within(cwd, t)) continue;
            MMSession *old = out[t];
            if (!old || [x.lastActive compare:old.lastActive] == NSOrderedDescending) out[t] = x;
            break;
        }
    }
    return out;
}

static NSDictionary *SessionJSON(MMSession *s) {
    if (!s) return nil;
    NSMutableDictionary *j = [@{@"agent": MMWFAgentName(s.agent), @"harness": s.agent ?: @"", @"live": @(s.stillWorking)} mutableCopy];
    if (s.title.length) j[@"title"] = MMClip(s.title, 120);
    if (s.sessionID.length) j[@"id"] = s.sessionID;
    if (s.lastActive) j[@"lastActiveAt"] = @(s.lastActive.timeIntervalSince1970);
    if (s.started) j[@"startedAt"] = @(s.started.timeIntervalSince1970);
    return j;
}

static MMWFTree *TreeFrom(MMWorktree *w, MMFacts *facts, NSArray *procs, MMSession *session, MMTreeDiskRead read, NSArray *protectedBranches) {
    MMWFTree *t = [MMWFTree new];
    t.path = RealOf(w, NO); t.repo = RealOf(w, YES); t.branch = w.branch;
    t.findingID = [NSString stringWithFormat:@"%@:worktree:%@", kExpert, t.path];
    t.isMain = w.isMain || [t.path isEqualToString:t.repo];
    t.locked = w.locked;
    t.runnerFolder = MMWorktreeInRunnerFolder(t.path);
    t.missing = w.missing || ![NSFileManager.defaultManager fileExistsAtPath:t.path];
    t.maker = MakerWord(w.maker); t.makerSession = w.makerSession;
    MMGitFacts *g = [facts gitFor:w];
    if (g) {
        t.gitKnown = YES;
        t.head = g.head; t.defaultBranch = g.defaultBranch;
        // Issue #116: an upstream that cannot be read is "unknown", never "none", which says never pushed. Issue #118:
        // nor its name, when its remote branch cannot be read.
        t.upstream = g.upstreamGone ? @"gone" : g.upstreamUnknown ? @"unknown" : g.upstream.length ? g.upstream : @"none";
        t.merged = t.isMain ? nil : MergedWord(g.merged);
        t.dirty = g.dirty; t.untracked = g.untracked; t.stashes = g.stashes; t.unpushed = g.unpushed;
        t.notInDefault = g.notInDefault; t.onRemote = g.onRemote; t.lastCommit = g.lastCommit;
        t.subject = g.subject; t.behindDefault = g.behindDefault;
    }
    MMTreeDiskFacts *d = t.missing ? nil : [MMTreeDisk.shared factsFor:t.path read:read];
    if (d) {
        t.sized = YES;
        t.diskBytes = d.allocated; t.freedBytes = d.freed; t.cacheBytes = d.cacheBytes; t.files = d.files;
        t.touched = d.touched; t.created = d.created;
    }
    t.processes = procs ?: @[];
    t.session = SessionJSON(session);
    t.isProtected = !t.isMain && t.branch.length && [protectedBranches containsObject:t.branch];
    return t;
}

/// Issue #52. The processes and sessions inputDigestFrom: read for each tree, kept for the findingsFrom: of the same
/// facts that follows it when the digest moved, so a build reads them once.
static NSObject *gDigestLock;
static __weak MMFacts *gDigestFacts;
static NSArray<NSString *> *gDigestPaths;
static NSDictionary *gDigestProcs, *gDigestSessions;
static void KeepDigestReads(MMFacts *facts, NSArray<NSString *> *paths, NSDictionary *procs, NSDictionary *sessions) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gDigestLock = [NSObject new]; });
    @synchronized (gDigestLock) { gDigestFacts = facts; gDigestPaths = paths; gDigestProcs = procs; gDigestSessions = sessions; }
}
static void TakeDigestReads(MMFacts *facts, NSArray<NSString *> *paths, NSDictionary **procs, NSDictionary **sessions) {
    if (!gDigestLock) return;
    @synchronized (gDigestLock) {
        if (facts && gDigestFacts == facts && [gDigestPaths isEqualToArray:paths]) { *procs = gDigestProcs; *sessions = gDigestSessions; }
        gDigestFacts = nil; gDigestPaths = nil; gDigestProcs = gDigestSessions = nil;
    }
}

/// Every tree in these facts. read says how fresh the disk facts must be.
static NSArray<MMWFTree *> *TreesFrom(MMFacts *facts, MMTreeDiskRead read, NSString *only) {
    NSMutableArray *ws = [NSMutableArray new], *paths = [NSMutableArray new];
    for (MMWorktree *w in facts.worktrees) {
        if (!w.path.length) continue;
        NSString *p = RealOf(w, NO);
        if (only && ![p isEqualToString:only]) continue;
        if ([paths containsObject:p]) continue;
        [ws addObject:w]; [paths addObject:p];
    }
    if (!ws.count) return @[];
    NSDictionary *procs = nil, *sessions = nil;
    if (!only) TakeDigestReads(facts, paths, &procs, &sessions);
    if (!procs) procs = ProcessesIn(paths, facts.sample);
    if (!sessions) sessions = SessionsIn(paths, facts.sessions);
    NSArray *branches = [MMWFRules() entries:@"protect.branches"] ?: @[];
    NSMutableArray *out = [NSMutableArray new];
    for (NSUInteger i = 0; i < ws.count; i++)
        [out addObject:TreeFrom(ws[i], facts, procs[paths[i]], sessions[paths[i]], read, branches)];
    return out;
}

MMWFTree *MMWFTreeOf(MMFinding *f) { return [MMWFTree fromJSON:f.facts]; }

static NSString *Bucket(NSTimeInterval age) {
    return age < 3600 ? @"h" : age < 86400 ? @"d" : age < 7 * 86400 ? @"w" : age < 30 * 86400 ? @"m" : @"q";
}

/// What must change for the model to look again: HEAD, the git state, what runs inside, the session, and how quiet it is.
static NSString *Fingerprint(MMWFTree *t) {
    NSDate *s = [t.session[@"lastActiveAt"] isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[t.session[@"lastActiveAt"] doubleValue]] : nil;
    return [NSString stringWithFormat:@"%@|%@|%@|d%ld|u%ld|p%ld|r%d|x%d|s%@|q%@|k%d|l%d", t.head ?: @"-", t.merged ?: @"-", t.upstream ?: @"-",
            (long)t.dirty, (long)t.untracked, (long)t.unpushed, t.onRemote, t.processes.count > 0, s ? Bucket(-s.timeIntervalSinceNow) : @"-",
            t.lastWork ? Bucket(t.quiet) : @"-", t.isProtected, t.locked];
}

/// keeps NO leaves the work keeps out of the finding, for a Wrap Up part whose own policy reads them on fresh facts.
static MMFinding *FindingWith(MMWFTree *t, BOOL keeps) {
    return [MMFinding expert:kExpert kind:@"worktree" stableKey:t.path build:^(MMFindingBuilder *b) {
        b.instanceKey = t.head.length ? t.head : t.path;
        b.title = t.isMain ? t.repoName : [NSString stringWithFormat:@"%@/%@", t.repoName, t.name];
        b.path = t.path;
        b.cost = (MMCost){ .cpuPercent = -1, .diskFreed = t.freedBytes, .diskAllocated = t.diskBytes };
        b.evidence = @[[MMEvidence label:@"Git" value:MMWFStateWords(t) raw:t.merged],
                       [MMEvidence label:@"Last work" value:t.lastWork ? [MMDuration(t.quiet) stringByAppendingString:@" ago"] : @"" raw:t.lastWork]];
        // Decision 7: commits on no remote need a git bundle, which only Eager may take on its own.
        if (!t.isMain && !t.missing)
            b.proposal = [MMProposal verb:@"remove" title:@"Remove Worktree"
                            reversibility:t.gitKnown && !t.onRemote ? MMReversibleBundle : MMReversibleRestart];
        NSString *keep = t.isMain || !keeps ? nil : MMWFWorkKeeps(t);
        if (keep) b.keepReasons = @[keep];
        b.facts = t.json;
        b.fingerprint = Fingerprint(t);
    }];
}

static MMFinding *FindingFor(MMWFTree *t) { return FindingWith(t, YES); }

#pragma mark - Policies

/// The tree a finding names, read again from these facts, with its disk walked now. nil when it is gone.
static MMWFTree *FreshTree(MMFinding *f, MMFacts *facts) {
    MMWFTree *t = TreesFrom(facts, NSThread.isMainThread ? MMTreeDiskCached : MMTreeDiskNow, Real(f.path)).firstObject;
    if (t || !f.path.length) return t;
    // The index has not listed it yet, as for a worktree restored a moment ago: Know reads its .git files.
    MMWorktree *w = [MMRepoIndex.shared worktreeAt:f.path];
    if (!w || ![Real(w.path) isEqualToString:Real(f.path)]) return nil;
    return TreeFrom(w, facts, ProcessesIn(@[Real(w.path)], facts.sample)[Real(w.path)], SessionsIn(@[Real(w.path)], facts.sessions)[Real(w.path)],
                    NSThread.isMainThread ? MMTreeDiskCached : MMTreeDiskNow, [MMWFRules() entries:@"protect.branches"] ?: @[]);
}

/// The facts the last build read. A plan on the snapshot's own facts reads each finding's tree, with no new walk.
static __weak MMFacts *gBuiltFacts;

static MMWFTree *TreeFor(MMFinding *f, MMFacts *facts) {
    // Main never reads disk or processes. The menu plans on the facts each finding was built from,
    // and MMRunAction checks fresh off main before anything is removed. A Wrap Up plan reads the snapshot alone on any
    // queue: the window's build walked every merged worktree here once a newer build had moved gBuiltFacts, issue #215.
    if (NSThread.isMainThread || MMWrapUpOnSnapshot || (facts && facts == gBuiltFacts)) return MMWFTreeOf(f);
    return FreshTree(f, facts);
}

@interface MMWFKeeps : NSObject <MMExpertPolicy>
@property BOOL manual;
@end

@implementation MMWFKeeps

/// Why a worktree stays whatever the mode. Ported from WFWorkKeeps in WorkForest 0.1's Forest.m.
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    MMWFTree *t = TreeFor(f, facts);
    if (!t) return @"cannot verify: the worktree is gone or moved since it was listed";
    MMWFTree *was = MMWFTreeOf(f);
    if (was.head.length && t.head.length && ![was.head isEqualToString:t.head]) return @"cannot verify: its HEAD moved since it was listed";
    return MMWFWorkKeeps(t);
}

- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r {
    if (self.manual) return nil;
    MMWFTree *t = MMWFTreeOf(f);
    if (t.lastWork && r.at && [t.lastWork compare:r.at] == NSOrderedDescending) return @"worked on after the last review";
    return nil;
}

- (NSString *)modeKeeps:(MMFinding *)f mode:(MMMode)m review:(MMReview *)r {
    MMVerdict *v = r.verdicts[f.findingID];
    if (v.kind == MMVerdictKeep && v.keepEvidence.length) return [@"evidence: " stringByAppendingString:v.keepEvidence];
    if (m != MMModeProactive) return nil;
    MMWFTree *t = MMWFTreeOf(f);
    if (!t.done && [t.upstream isEqualToString:@"unknown"]) return @"not merged and its remote branch could not be read";
    if (!t.done && [t.upstream isEqualToString:@"none"]) return @"not merged and it tracks no remote branch";
    if (!t.done) return @"not merged and the remote branch still exists";
    if (t.quiet < MMWFProactiveQuiet())
        return [NSString stringWithFormat:@"quiet %@, and Proactive waits %@", MMDuration(t.quiet), MMDuration(MMWFProactiveQuiet())];
    return nil;
}
@end

id<MMExpertPolicy> MMWFModePolicy(void) {
    static MMWFKeeps *p; static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [MMWFKeeps new]; });
    return p;
}

id<MMExpertPolicy> MMWFManualPolicy(void) {
    static MMWFKeeps *p; static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [MMWFKeeps new]; p.manual = YES; });
    return p;
}

#pragma mark - Removing

@interface MMWFRemove : NSObject <MMAction>
@property (strong) MMFinding *finding;
/// YES only for the menu's Remove after MMAskPerson named the worktree and the person chose Delete for Good.
@property BOOL forGoodConfirmed;
@end

@implementation MMWFRemove

- (NSString *)kind { return @"remove"; }

- (NSString *)recheck {
    MMWFTree *t = MMWFTreeOf(self.finding);
    if (t.isMain) return @"a main checkout is never removed";
    if (![NSFileManager.defaultManager fileExistsAtPath:[t.path stringByAppendingPathComponent:@".git"]]) return @"it is already gone";
    // Never touched, whatever else holds: a CI runner's work folder, or a folder a live process names, such as the
    // dispatcher that owns a slot worktree. Nor one with a change git status cannot see, which git would delete.
    return MMWorktreeUntouchable(t.path) ?: MMWorktreeHidesChanges(t.path) ?: MMWorktreeNestedRepo(t.path);
}

/// The proof for a delete for good, read now, or nil with the setting off. A caller who may not, a keep or a protect
/// rule, or anything MMWorktreeProveMerged cannot prove, is its whyNot, and keeps a way back as before.
static MMWorktreeProof *ProofNow(MMWFTree *t, MMFinding *f, NSString *callerWhyNot) {
    if (!MMWorktreeDeleteMergedOn()) return nil;
    NSString *no = callerWhyNot;
    if (!no && [MMKeep keptUntil:f.stableKey expert:kExpert]) no = @"you keep it";
    if (!no && ([MMKeep isProtected:f.stableKey expert:kExpert] || [MMKeep isProtected:t.path expert:kExpert])) no = @"it is protected";
    return MMWorktreeProveMerged(t.repo, t.path, t.head, no, MMTreeDisk.shared.cacheNames);
}

/// The worktree's git facts read now, with `git status` run again, for MMRemovalDecide. Unknown when git cannot tell.
static MMRemovalFacts *RemovalFactsNow(NSString *path) {
    MMWorktree *w = path.length && !NSThread.isMainThread ? [MMRepoIndex.shared worktreeAt:path] : nil;
    MMGitFacts *g = w && [Real(w.path) isEqualToString:Real(path)] ? [MMRepoIndex.shared factsFor:w wait:YES] : nil;
    if (!g) return [MMRemovalFacts new];
    MMRemovalFacts *f = [MMRemovalFacts worktreeKnown:YES merged:!w.isMain && g.merged != MMMergedNone upstreamGone:g.upstreamGone
                                                 dirty:g.dirty untracked:g.untracked unpushed:g.unpushed stashes:g.stashes];
    f.upstreamUnknown = g.upstreamUnknown;   // issue #118
    f.upstreamNone = !g.upstream.length && !g.upstreamGone && !g.upstreamUnknown;
    return f;
}

- (NSString *)dryRun {
    MMWFTree *t = MMWFTreeOf(self.finding);
    // Everything keeps a way back, MMRemoval.h: its ignored files are always saved first.
    NSMutableArray *steps = [NSMutableArray new];
    if (!t.onRemote) [steps addObject:@"take a git bundle of the commits on no remote"];
    [steps addObject:@"save its ignored files except caches"];
    [steps addObject:@"run git worktree remove with no --force"];
    [steps addObject:t.merged.length && t.branch.length ? [NSString stringWithFormat:@"delete the merged branch %@ with git branch -d", t.branch]
                                                         : t.branch.length ? [NSString stringWithFormat:@"keep the branch %@", t.branch]
                                                                           : @"its HEAD is detached, so no branch is touched"];
    NSString *end = [NSString stringWithFormat:@"Restore recreates it at %@.", t.head.length >= 8 ? [t.head substringToIndex:8] : @"its commit"];
    // A dry run asks no remote: it only says when the setting may delete it for good once that is proven.
    NSString *maybe = MMWorktreeDeleteMergedOn() && [t.merged isEqualToString:@"ancestor"] && t.onRemote
        ? @" Removed from the menu with Delete for Good confirmed, and still proven merged into main on the remote with nothing else in it, it is deleted permanently instead, with no recovery copy." : @"";
    return [NSString stringWithFormat:@"would remove %@: %@. %@%@", t.path.stringByAbbreviatingWithTildeInPath, [steps componentsJoinedByString:@", "], end, maybe];
}

- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMWFTree *t = MMWFTreeOf(self.finding);
    MMUndo *u = MMUndo.shared;
    NSDictionary *where = @{@"repo": t.repo ?: @"", @"worktree": t.path ?: @"", @"head": t.head ?: @"", @"branch": t.branch ?: @""};
    [u note:record payload:@{@"removed": @{@"path": t.path ?: @"", @"repo": t.repo ?: @"", @"branch": t.branch ?: @"", @"head": t.head ?: @"",
                                           @"merged": t.merged ?: @"", @"diskBytes": t.sized ? @(t.diskBytes) : NSNull.null, @"freedBytes": t.sized ? @(t.freedBytes) : NSNull.null}}];
    // MMRemoval.h, on git facts read now. git removes the folder, and git is the way back for what it holds, so the
    // worktree's own answer changes no step here: it is the record's word for where the worktree went. The ignored
    // files are always saved first, to the recovery folder.
    MMRemovalFacts *now = RemovalFactsNow(t.path);
    MMRemovalDecision *whole = MMRemovalDecide(MMRemovalWorktree, now, record.by), *ignored = MMRemovalDecide(MMRemovalIgnoredFiles, now, record.by);
    // Delete merged worktrees permanently, on by default: proven now that HEAD is on the remote's default branch and
    // that nothing else is in it but caches, then looked at once more. Anything short of that keeps a way back below.
    // Invariant 6: only a person's press in the menu, after a confirm that names it, deletes for good. Every other
    // caller, the CLI, a link, a mode, an agent or an unattended Mac, keeps a way back.
    MMWorktreeProof *proof = ProofNow(t, self.finding, MMWorktreeForGoodCallerWhyNot(self.forGoodConfirmed, record.by));
    NSString *notForGood = proof ? (proof.whyNot ?: MMWorktreeProofHolds(proof, MMTreeDisk.shared.cacheNames)) : nil;
    BOOL forGood = proof && !notForGood;
    NSString *err = nil;
    BOOL deleted = NO;
    if (forGood) {
        MMRemovalNotePermanent(record, proof);
        // Undo still recreates the folder from that commit, which the remote's default branch holds, and fetches it
        // from there when the repo lost it.
        [u note:record payload:@{@"worktree": @{@"repo": t.repo ?: @"", @"worktree": t.path ?: @"", @"head": proof.head,
                                                @"branch": proof.branch ?: @"", @"fetch": @"origin"}}];
        // The record is written. Core sets the worktree aside, checks again and reconciles the move if Git refuses.
        NSString *diagnostic = nil;
        if (!MMWorktreeDeleteProven(proof, MMTreeDisk.shared.cacheNames, record, &deleted, &diagnostic)) {
            NSLog(@"MinMacs: worktree removal at %@: %@", t.path, diagnostic);
            if (error) *error = @"it was not removed";
            return NO;
        }
    } else {
        MMRemovalNote(record, whole, nil);
        MMRemovalNote(record, ignored, @"ignored");
        if (proof) {
            // Why it was not deleted for good, beside where it went.
            NSMutableDictionary *r = [MMRecordDict(record.payload, @"removal") mutableCopy] ?: [NSMutableDictionary new];
            r[@"notForGood"] = notForGood;
            [u note:record payload:@{@"removal": r}];
        }
        // Decision 7 and PLAN.md Act: a git bundle whenever commits exist on no remote.
        // No bundle, no removal. -bundle: counts the commits itself, right now, so it is asked whatever the listing said.
        NSString *bundleError = nil;
        NSString *bundle = [u bundle:t.path record:record error:&bundleError];
        if (!bundle && ![bundleError hasPrefix:@"every commit is on a remote"]) {
            if (error) *error = [@"no git bundle, so it stays: " stringByAppendingString:bundleError ?: @"the bundle failed"];
            return NO;
        }
        if (!bundle) [u note:record payload:@{@"worktree": where}];
        NSString *unsure = nil;
        NSArray *files = MMWorktreeIgnoredFilesWhy(t.path, MMTreeDisk.shared.cacheNames, &unsure);
        if (!files) {
            if (error) *error = [NSString stringWithFormat:@"its ignored files could not all be checked, so it stays: %@", unsure ?: @"git failed"];
            return NO;
        }
        if (files.count) {
            if (![u recover:files from:t.path record:record error:&err]) {
                if (error) *error = [@"its ignored files could not be saved: " stringByAppendingString:err ?: @""];
                return NO;
            }
            NSArray<NSString *> *skipped = MMRecordStrings(MMRecordDict(record.payload, @"recovery"), @"skipped");
            if (skipped.count) {
                if (error) *error = [NSString stringWithFormat:@"an ignored file could not be saved, so the worktree stays: %@", skipped.firstObject];
                return NO;
            }
        }
        if (!MMWorktreeRemove(t.repo, t.path, t.branch, t.merged.length > 0, &deleted, &err)) {
            if (error) *error = err;
            return NO;
        }
    }
    [u note:record payload:@{@"branchDeleted": @(deleted)}];
    // Only now is it gone, so only now does the record say where it and its ignored files went.
    MMRemovalDone(record, nil);
    MMRemovalDone(record, @"ignored");
    return YES;
}
@end

id<MMAction> MMWFRemoveAction(MMFinding *f) {
    MMWFRemove *a = [MMWFRemove new];
    a.finding = f;
    return a;
}

id<MMAction> MMWFRemoveActionConfirmedForGood(MMFinding *f) {
    MMWFRemove *a = [MMWFRemove new];
    a.finding = f; a.forGoodConfirmed = YES;
    return a;
}

#pragma mark - Wrap Up

/// The keys of the processes with a working directory inside path, as ProcessesIn picks them.
static NSArray<MMProc *> *ProcsInside(NSString *path, MMSample *s) {
    NSMutableArray *out = [NSMutableArray new];
    uid_t me = getuid(); pid_t self = getpid();
    for (NSNumber *n in s.procs) {
        MMProc *p = s.procs[n];
        if (p.pid <= 1 || p.pid == self || p.uid != me || p.ppid == self || [p.name isEqualToString:@"git"]) continue;
        if (Within([s cwdOf:p.pid], path)) [out addObject:p];
    }
    return out;
}

/// Wrap Up's keeps for the worktree, issue #27. The same work keeps as Remove, on the tree read again, with three
/// changes that the finished workstream allows. The processes the server and helper parts end do not count. The day
/// of quiet after the last file change and the last session is waived, since the session ended and the branch is
/// merged. Untracked files are the config part's, whose recheck refuses any that is not a config file.
/// Uncommitted changes, commits only here, a lock, a protected branch and any other process still keep it.
@interface MMWFWrapKeeps : NSObject <MMExpertPolicy>
@property (strong) MMWrapUpSubject *subject;
@end
@implementation MMWFWrapKeeps
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    MMWFTree *t = TreeFor(f, facts);
    if (!t) return @"cannot verify: the worktree is gone or moved since it was listed";
    MMWFTree *was = MMWFTreeOf(f);
    if (was.head.length && t.head.length && ![was.head isEqualToString:t.head]) return @"cannot verify: its HEAD moved since it was listed";
    if (!t.merged.length) return t.gitKnown ? @"its branch is not merged" : @"cannot verify: its git facts are not known yet";
    NSMutableSet *ended = [NSMutableSet new];
    for (NSValue *v in self.subject.stopped) { MMProcKey k; [v getValue:&k size:sizeof k]; [ended addObject:MMProcKeyString(k)]; }
    NSMutableArray *names = [NSMutableArray new];
    for (MMProc *p in ProcsInside(t.path, facts.sample))
        if (![ended containsObject:MMProcKeyString(p.key)] && ![names containsObject:p.name ?: @"?"]) [names addObject:p.name ?: @"?"];
    t.processes = names;
    if (![t.session[@"live"] boolValue]) t.session = nil;
    t.touched = nil; t.created = nil;
    // When it runs, the config part's recheck lists the files with git. A menu, on main or made on the graph queue,
    // reads Core's last check of them, which queues a check and a rebuild when there is none yet.
    if (self.subject.configPart && t.untracked != 0) {
        NSNumber *only = NSThread.isMainThread || gWrapUpForMenu ? MMWrapUpConfigOnly(t.path, t.head, t.untracked, NO) : @YES;
        if (!only) return @"cannot verify yet: its untracked files are being read";
        if (only.boolValue) t.untracked = 0;
    }
    return MMWFWorkKeeps(t);
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

/// Moves the worktree's untracked config files to the Trash, so git worktree remove runs with no --force.
/// Restore moves them back once the worktree is there again. git does not hold them, and MinMacs never deletes them.
@interface MMWFConfigMove : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSArray<NSString *> *files;
@end
@implementation MMWFConfigMove
- (NSString *)kind { return @"trash"; }
- (NSString *)path { return MMWFTreeOf(self.finding).path; }
/// The untracked files, or nil with *why when one is not a config file or git could not list them.
- (NSArray<NSString *> *)list:(NSString **)why {
    NSArray *files = MMWorktreeUntrackedFiles(self.path);
    if (!files) { *why = @"git could not list its untracked files"; return nil; }
    NSMutableArray *work = [NSMutableArray new];
    for (NSString *rel in files) if (!MMWorktreeIsConfigFile(rel)) [work addObject:rel];
    if (work.count) {
        *why = [NSString stringWithFormat:@"%@ not committed: %@", MMPlural(work.count, @"untracked file"), MMCut([work componentsJoinedByString:@", "], 60)];
        return nil;
    }
    return files;
}
- (NSString *)recheck {
    if (NSThread.isMainThread) return @"cannot verify on the main thread";
    if (![NSFileManager.defaultManager fileExistsAtPath:[self.path stringByAppendingPathComponent:@".git"]]) return @"the worktree is already gone";
    NSString *why = nil;
    self.files = [self list:&why];
    return why;
}
- (NSString *)dryRun {
    NSArray *files = self.files;
    if (!files && !NSThread.isMainThread) { NSString *why = nil; files = [self list:&why]; if (why) return [@"would keep the worktree: " stringByAppendingString:why]; }
    return files.count ? [NSString stringWithFormat:@"would move %@ to the Trash: %@. Restore moves them back.", MMPlural(files.count, @"untracked config file"),
                          MMCut([files componentsJoinedByString:@", "], 80)]
                       : @"would move the untracked config files to the Trash. Restore moves them back.";
}
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    NSString *why = nil;
    NSArray *files = [self list:&why];
    if (!files) { if (error) *error = why; return NO; }
    [MMUndo.shared note:record payload:@{@"config": files, @"configRoot": self.path ?: @""}];
    MMRemovalDecision *d = MMRemovalDecide(MMRemovalConfigFiles, nil, record.by);
    MMRemovalNote(record, d, nil);
    NSMutableArray *paths = [NSMutableArray new];
    for (NSString *rel in files) [paths addObject:[self.path stringByAppendingPathComponent:rel]];
    // The files git listed a moment ago, each to the Trash. When a later part of the Wrap Up refuses, Core moves them back.
    MMRemovalAsk(record, paths);
    for (NSString *rel in files) {
        NSError *e = nil;
        if (!MMRemovalApply([self.path stringByAppendingPathComponent:rel], d, record, &e)) {
            if (error) *error = [NSString stringWithFormat:@"%@ could not %@: %@", rel, @"go to the Trash", e.localizedDescription ?: @"unknown"];
            return NO;
        }
    }
    MMRemovalDone(record, nil);
    return YES;
}
@end

#pragma mark - Review

MMReview *MMWFLastReview(void) { return [MMReview lastFor:kExpert]; }

NSArray<MMFinding *> *MMWFReviewable(NSArray<MMFinding *> *findings) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in findings) {
        MMWFTree *t = MMWFTreeOf(f);
        if (t && !t.isMain && !t.missing) [out addObject:f];
    }
    return out;
}

NSArray<MMFinding *> *MMWFCandidates(NSArray<MMFinding *> *findings, MMFacts *facts, MMReview *r) {
    NSMutableArray *c = [NSMutableArray new];
    if (!r || r.error.length) return c;
    for (MMFinding *f in MMWFReviewable(findings)) {
        MMVerdict *v = r.verdicts[f.findingID];
        if (v.kind != MMVerdictGo || v.confidence < MMMinConfidence || v.keepEvidence.length) continue;
        if (MMMustKeep(f, facts, r, MMWFModePolicy())) continue;
        [c addObject:f];
    }
    return c;
}

static NSString *const kSystem =
    @"You review the git worktrees on a developer's Mac and decide which ones are still wanted. The developer runs many coding agents "
    @"at once, each in its own worktree, so worktrees pile up after the agent finishes and the branch is merged or abandoned.\n\n"
    @"For every worktree return: id copied exactly, verdict (active, stale or unsure), confidence from 0 to 1, "
    @"about: at most 12 words saying what the worktree is, such as \"checkout flow fix for acme-web, merged 9 days ago\", "
    @"reason: one sentence naming the facts that decided it, and keep_evidence: the one concrete fact that shows the work is still wanted, "
    @"such as uncommitted files changed 2 hours ago, a session active 3 hours ago, or a server running in it. Leave it empty when there is none. "
    @"That it exists, an unmerged branch nobody touched for weeks, or a recent fetch is not evidence.\n\n"
    @"Facts: merged says how the branch reached default_branch: ancestor (its commits are in it), tree (same files), "
    @"patch (rebased or cherry-picked), squash (one squash commit has its whole change), pr (a merged pull request), "
    @"merge-tree (it merges with no change). upstream gone means the remote branch was deleted, usually after a merge. "
    @"unpushed_commits are on no remote and not in the default branch. on_remote says whether HEAD is on some remote. "
    @"newest_file_days_ago is the newest file outside .git and caches; quiet_days is the time since the last commit, file change or agent activity. "
    @"processes and servers run inside the worktree right now. agent_session is the latest agent session that ran in it; "
    @"when it is missing, none was found, and you must not invent one.\n\n"
    @"Evidence, strongest first:\n"
    @"- uncommitted or untracked files, a process or server inside, or an agent session active in the last day: active.\n"
    @"- merged (any kind) or upstream gone, and quiet for days: stale.\n"
    @"- not merged, unpushed commits, quiet for weeks: unsure, unless the session says the work was dropped.\n"
    @"- several worktrees for the same repo and task: the quiet ones are likely stale.\n"
    @"Say stale only when you would bet the developer will not miss it. Removing a worktree keeps its branch unless it is merged, "
    @"and MinMacs can recreate it, but untracked work in it would be lost. Return exactly one entry for every id.\n\n"
    @"summary: two or three plain sentences: which worktrees are merged or abandoned, which repos hold the most of them, "
    @"and which you would remove. MinMacs writes the totals itself, so do not count worktrees, repos or disk.";

static NSString *const kJudge =
    @"You are the judge in WorkForest's Eager mode. Each git worktree below is quiet, has no uncommitted work, nothing running in it "
    @"and no recent agent session, and a first review was not sure enough to remove it. The burden of proof is on the worktree: "
    @"keep it only when a concrete fact shows that someone still wants it. Removal keeps the branch unless it is merged, "
    @"and MinMacs can recreate the worktree at the same commit.\n\n"
    @"Evidence that counts: work that is not merged and was committed in the last two weeks, an agent session that ran in it in the last few days, "
    @"a branch name that says the work is ongoing or parked on purpose (wip, keep, parked, draft), "
    @"or a worktree that is the only place a branch is checked out while its pull request is still open.\n"
    @"Not evidence: that it exists, that its branch has commits nobody touched for weeks, that it might be useful someday, "
    @"or caches such as node_modules.\n\n"
    @"first is the first review, for reference. Weigh the facts, not its verdict. For every worktree return: id copied exactly, "
    @"decision (active to keep it, stale to remove it), confidence from 0 to 1, evidence (the deciding fact for active, empty for stale), "
    @"and reason (one plain sentence naming the facts). Return exactly one entry for every id.";

static id DaysAgo(NSDate *d) { return d ? @(round(-d.timeIntervalSinceNow / 8640) / 10) : nil; }

/// What the review sends about one worktree, redacted by Core. docs/PRIVACY.md lists each field.
/// No file contents, no .env, no first prompt, no transcript path and no environment.
static NSDictionary *ReviewFacts(MMFinding *f, NSArray<NSString *> *servers) {
    MMWFTree *t = MMWFTreeOf(f);
    NSMutableDictionary *x = [NSMutableDictionary new];
    x[@"repo"] = t.repoName; x[@"folder"] = t.name; x[@"branch"] = t.branch;
    x[@"locked"] = @(t.locked); x[@"detached"] = @(t.detached); x[@"protected"] = @(t.isProtected);
    x[@"made_by"] = [t.maker isEqualToString:@"person"] ? nil : t.maker;
    if (t.gitKnown) {
        x[@"default_branch"] = t.defaultBranch;
        x[@"dirty_files"] = @(t.dirty); x[@"untracked_files"] = @(t.untracked); x[@"stashes"] = @(t.stashes);
        x[@"unpushed_commits"] = @(t.unpushed); x[@"commits_not_in_default"] = @(t.notInDefault);
        x[@"merged"] = t.merged; x[@"upstream"] = t.upstream; x[@"on_remote"] = @(t.onRemote);
        x[@"last_commit_days_ago"] = DaysAgo(t.lastCommit);
    } else x[@"git_facts"] = @"not read yet";
    x[@"created_days_ago"] = DaysAgo(t.created); x[@"newest_file_days_ago"] = DaysAgo(t.touched); x[@"quiet_days"] = DaysAgo(t.lastWork);
    if (t.sized) { x[@"disk_mb"] = @(t.diskBytes >> 20); x[@"freed_mb"] = @(t.freedBytes >> 20); x[@"cache_mb"] = @(t.cacheBytes >> 20); x[@"files"] = @(t.files); }
    x[@"processes"] = t.processes ?: @[];
    x[@"servers"] = servers ?: @[];
    NSDictionary *s = t.session;
    if (s) {
        NSMutableDictionary *a = [NSMutableDictionary new];
        a[@"agent"] = s[@"agent"]; a[@"title"] = MMClip(Str(s[@"title"]), 200); a[@"working_now"] = s[@"live"];
        if (s[@"lastActiveAt"]) a[@"last_active_minutes_ago"] = @((long)round((NSDate.date.timeIntervalSince1970 - [s[@"lastActiveAt"] doubleValue]) / 60));
        if (s[@"startedAt"]) a[@"started_minutes_ago"] = @((long)round((NSDate.date.timeIntervalSince1970 - [s[@"startedAt"] doubleValue]) / 60));
        x[@"agent_session"] = a;
    }
    return x;
}

/// LocoHost's servers inside each worktree, as ":3000 Vite", read from the snapshot. No spawn, no locohost list.
static NSDictionary<NSString *, NSArray<NSDictionary *> *> *ServersIn(MMSnapshot *s, NSArray<MMFinding *> *trees) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    NSArray *hosts = [s findingsFor:@"locohost"];
    if (!hosts.count) return out;
    NSArray *sorted = [trees sortedArrayUsingComparator:^NSComparisonResult(MMFinding *a, MMFinding *b) {
        return a.path.length > b.path.length ? NSOrderedAscending : a.path.length < b.path.length ? NSOrderedDescending : NSOrderedSame;
    }];
    for (MMFinding *h in hosts) {
        NSString *cwd = Real(h.path ?: Str(h.facts[@"cwd"]));
        for (MMFinding *t in sorted) {
            if (!Within(cwd, t.path)) continue;
            NSArray *ports = List(h.facts[@"ports"]);
            NSString *framework = Str(h.facts[@"framework"]);
            NSString *value = [NSString stringWithFormat:@":%@ %@", ports.firstObject ?: @"?", framework.length ? framework : @"server"];
            NSString *state = @{@"active": @"in use", @"recent": @"used recently", @"idle": @"idle"}[Str(h.facts[@"state"]) ?: @""];
            if (state) value = [value stringByAppendingFormat:@", %@", state];
            NSMutableArray *l = out[t.findingID] ?: (out[t.findingID] = [NSMutableArray new]);
            [l addObject:@{@"label": @"Server", @"value": value, @"expert": @"locohost", @"findingID": h.findingID ?: @""}];
            break;
        }
    }
    return out;
}

MMReviewRequest *MMWFReviewRequest(NSArray<MMFinding *> *findings, MMSnapshot *s, NSString *trigger, MMMode mode, NSString *model) {
    NSArray *linked = MMWFReviewable(findings);
    if (!linked.count) return nil;
    NSDictionary *servers = ServersIn(s, linked);
    MMReviewRequest *q = [MMReviewRequest new];
    q.expert = kExpert; q.trigger = trigger ?: @"manual";
    q.model = model.length ? model : MMPrefString(MMReviewModelKey, @"auto");
    q.findings = linked; q.facts = s.facts;
    q.system = kSystem; q.judgeSystem = kJudge;
    q.words = [MMVerdictWords keep:@"active" go:@"stale" unsure:@"unsure"];
    q.factsFor = ^NSDictionary *(MMFinding *f) { return ReviewFacts(f, [servers[f.findingID] valueForKey:@"value"]); };
    // Issue #34: the session and the repo facts of a workstream go once in its block.
    q.sharedKeys = @[@"agent_session", @"default_branch", @"repo"];
    q.judge = mode == MMModeEager;
    q.mode = mode;
    // Tests use small batches; only a test home (MINMACS_HOME set) reads the switch.
    const char *home = getenv("MINMACS_HOME");
    const char *batch = home && *home ? getenv("WORKFOREST_BATCH") : NULL;
    if (batch && atoi(batch) > 0) q.batchSize = (NSUInteger)atoi(batch);
    return q;
}

#pragma mark - Rules

/// P47. A rule that decides a worktree with no model call.
@interface MMWFRule : NSObject <MMRule>
@property (copy) NSString *ruleID;
@property (copy) MMVerdict *(^decide)(MMWFTree *t);
@end
@implementation MMWFRule
- (MMVerdict *)decide:(MMFinding *)f facts:(MMFacts *)facts { MMWFTree *t = MMWFTreeOf(f); return t && self.decide ? self.decide(t) : nil; }
@end

static MMVerdict *Active(NSString *reason) {
    MMVerdict *v = [MMVerdict new];
    v.kind = MMVerdictKeep; v.word = @"active"; v.confidence = 1; v.reason = reason; v.keepEvidence = @"";
    return v;
}

#pragma mark - Removal records and WorkForest 0.1

NSString *MMWFLegacyHome(void) {
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    if (env[@"WORKFOREST_HOME"].length) return env[@"WORKFOREST_HOME"];
    if (env[@"MINMACS_HOME"].length) return nil;   // a test never reads the person's WorkForest folder
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/WorkForest"];
}

/// WorkForest 0.1 wrote "you" or the mode's label as who removed it. 2.0 says manual or the mode's name.
static NSString *LegacyBy(NSString *by) {
    NSString *b = by.lowercaseString;
    return [@[@"idle", @"proactive", @"eager"] containsObject:b ?: @""] ? b : @"manual";
}

NSInteger MMWFImportLegacy(void) {
    NSString *home = MMWFLegacyHome();
    if (!home.length) return 0;
    NSData *d = [NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:@"removed.json"]];
    NSArray *records = d ? List([NSJSONSerialization JSONObjectWithData:d options:0 error:nil]) : nil;
    if (!records.count) return 0;
    MMStateFile *state = [MMStateFile fileNamed:@"legacy-removed" expert:kExpert];
    __block NSInteger added = 0;
    [state update:^id(id disk) {
        NSMutableDictionary *map = [Dict(disk) mutableCopy] ?: [NSMutableDictionary new];
        for (NSDictionary *r in records.reverseObjectEnumerator) {
            NSString *lid = Str(Dict(r)[@"id"]), *path = Str(r[@"path"]), *repo = Str(r[@"repo"]);
            if (!lid.length || !path.length || !repo.length || map[lid]) continue;
            NSString *branch = Str(r[@"branch"]);
            NSMutableDictionary *payload = [NSMutableDictionary new];
            payload[@"legacyID"] = lid;
            payload[@"worktree"] = @{@"repo": repo, @"worktree": path, @"head": Str(r[@"head"]) ?: @"", @"branch": branch ?: @""};
            payload[@"removed"] = @{@"path": path, @"repo": repo, @"branch": branch ?: @"", @"head": Str(r[@"head"]) ?: @"",
                                    @"merged": Str(r[@"merged"]) ?: @"", @"diskBytes": r[@"diskBytes"] ?: @0, @"at": r[@"at"] ?: @0};
            payload[@"branchDeleted"] = r[@"branchDeleted"] ?: @NO;
            NSArray *saved = List(r[@"saved"]) ?: @[];
            // The saved files stay where WorkForest 0.1 put them. Restore copies them back and leaves them there.
            if (saved.count) payload[@"recovery"] = @{@"dir": [[[home stringByAppendingPathComponent:@"removed"] stringByAppendingPathComponent:lid]
                                                                 stringByAppendingPathComponent:@"files"],
                                                       @"root": path, @"saved": saved, @"skipped": List(r[@"skipped"]) ?: @[]};
            MMUndoRecord *rec = [MMUndo.shared begin:kExpert kind:@"remove" finding:[NSString stringWithFormat:@"%@:worktree:%@", kExpert, path]
                                             subject:path.stringByAbbreviatingWithTildeInPath why:Str(r[@"why"]) ?: @"removed by WorkForest 0.1"
                                                  by:LegacyBy(Str(r[@"by"])) parent:nil payload:payload];
            [MMUndo.shared finish:rec ok:YES freed:0 error:nil];
            map[lid] = rec.rid;
            added++;
        }
        return added ? map : nil;
    }];
    return added;
}

/// The records MMWFRemoved reads. prepareFor: asks on every build, so a bounded read is kept until the undo table moves, MMLogTableStamp,
/// as MinMacs and LocoHost keep theirs, issue #52. A read with no bound, the CLI's, always goes to the log.
static NSArray<MMUndoRecord *> *RemoveRecords(NSUInteger n) {
    if (!n) return [MMUndo.shared recent:kExpert limit:0];
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSString *keptStamp; static NSArray<MMUndoRecord *> *kept; static NSUInteger keptN;
    NSString *stamp = MMLogTableStamp(@"undo");   // only the undo table: other writes keep it, issue #52
    os_unfair_lock_lock(&lock);
    NSArray *hit = keptN == n && [keptStamp isEqualToString:stamp] ? kept : nil;
    os_unfair_lock_unlock(&lock);
    if (hit) return hit;
    NSArray *records = [MMUndo.shared recent:kExpert limit:n];
    os_unfair_lock_lock(&lock);
    keptStamp = stamp; kept = records; keptN = n;
    os_unfair_lock_unlock(&lock);
    return records;
}

NSArray<NSDictionary *> *MMWFRemoved(NSUInteger limit) {
    NSMutableArray *out = [NSMutableArray new];
    // The menu asks for six on main, so the log is read with a bound, as LocoHost reads it.
    for (MMUndoRecord *r in RemoveRecords(limit ? MAX(limit * 4, (NSUInteger)20) : 0)) {
        if (![r.kind isEqualToString:@"remove"] || r.state == MMUndoPending) continue;
        NSDictionary *p = r.payload, *rm = Dict(p[@"removed"]);
        NSString *path = Str(rm[@"path"]) ?: Str(Dict(p[@"worktree"])[@"worktree"]) ?: Str(Dict(p[@"bundle"])[@"worktree"]);
        NSDictionary *rec = Dict(p[@"recovery"]);
        static NSString *const states[] = {@"pending", @"done", @"failed", @"restored"};
        double at = [rm[@"at"] doubleValue] > 0 ? [rm[@"at"] doubleValue] : r.at.timeIntervalSince1970;
        NSMutableDictionary *j = [@{@"rid": r.rid ?: @"", @"id": r.rid ?: @"", @"path": path ?: @"", @"branch": Str(rm[@"branch"]) ?: NSNull.null,
                                    @"at": @(at), @"by": r.by ?: @"manual", @"why": r.why ?: @"", @"saved": List(rec[@"saved"]) ?: @[],
                                    @"skipped": List(rec[@"skipped"]) ?: @[], @"state": states[r.state], @"branchDeleted": p[@"branchDeleted"] ?: @NO,
                                    @"bundle": p[@"bundle"] ? @YES : @NO, @"error": r.error ?: NSNull.null,
                                    @"taken": @(path.length && [NSFileManager.defaultManager fileExistsAtPath:path])} mutableCopy];
        if (Str(p[@"legacyID"])) j[@"legacyID"] = p[@"legacyID"];
        // Removed by an older MinMacs under the Delete choice: the record stays, and nothing brings the worktree back, MMRemoval.h.
        j[@"canRestore"] = r.state == MMUndoRestored || r.canRestore ? @YES : @NO;
        j[@"deleted"] = r.deletedNow ? @YES : @NO;
        // Deleted for good once proven merged: Undo recreates the folder from the commit on the remote's default branch.
        j[@"forGood"] = [MMRecordString(MMRecordDict(p, @"removal"), @"choice") isEqualToString:@"permanent"] && r.deletedNow ? @YES : @NO;
        // A worktree that went in a Wrap Up comes back with the rest of it: Restore takes back the whole record.
        if (r.parentRid.length) { j[@"rid"] = r.parentRid; j[@"wrapUp"] = @YES; }
        [out addObject:j];
        if (limit && out.count >= limit) break;
    }
    return out;
}

NSString *MMWFRecordFor(NSString *key, NSString *cwd) {
    if (!key.length) return nil;
    NSString *path = key.isAbsolutePath ? key : [cwd ?: NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:key];
    path = path.stringByStandardizingPath;
    // A path that is gone resolves through its nearest existing parent, as /var resolves to /private/var.
    NSString *real = Real(path);
    if ([real isEqualToString:path.stringByStandardizingPath] && ![NSFileManager.defaultManager fileExistsAtPath:path])
        real = [Real(path.stringByDeletingLastPathComponent) stringByAppendingPathComponent:path.lastPathComponent];
    for (NSDictionary *r in MMWFRemoved(0)) {
        if ([r[@"rid"] isEqualToString:key] || [r[@"legacyID"] isEqual:key]) return r[@"rid"];
    }
    for (NSDictionary *r in MMWFRemoved(0)) {
        if (![r[@"state"] isEqualToString:@"done"]) continue;
        if ([r[@"path"] isEqualToString:real] || [r[@"path"] isEqualToString:path]) return r[@"rid"];
    }
    return nil;
}

#pragma mark - The expert

static NSDictionary *VerdictJSON(MMVerdict *v) {
    static NSString *const kinds[] = {@"unsure", @"keep", @"go"};
    return @{@"word": v.word ?: @"unsure", @"kind": kinds[v.kind], @"confidence": @(v.confidence), @"about": v.about ?: @"",
             @"reason": v.reason ?: @"", @"judged": @(v.judged), @"decidedBy": v.decidedBy ?: @"", @"keepEvidence": v.keepEvidence ?: @""};
}

static NSString *ModelWords(MMReview *r) {
    NSString *m = nil;
    for (MMUsage *u in r.calls) if (u.model.length && !m) m = u.model;   // the first pass, not a look it dispatched
    if (!m.length) return nil;
    if ([m hasPrefix:@"gpt-"]) return [@"GPT" stringByAppendingString:[m substringFromIndex:3].capitalizedString];
    return MMCapitalized(m);
}

@implementation MMWorkForestExpert {
    MMWFView *_view;                          // main only, for the snapshot in _viewGen
    uint64_t _viewGen;
    MMReview *_review;                        // graph queue: the newest review seen in the log
    NSDate *_reviewRead;
    BOOL _hooked, _reviewing, _learned, _removing;
    NSMutableDictionary<NSString *, NSNumber *> *_known;   // main: findingID to the quiet marks it has passed
    NSString *_pending;                       // main: what should wake the next review
    NSDate *_lastEvent, *_actedOn;
}

+ (instancetype)shared {
    static MMWorkForestExpert *e; static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MMWorkForestExpert new]; });
    return e;
}

- (NSString *)expertID { return kExpert; }
- (NSString *)name { return @"WorkForest"; }
- (NSString *)symbol { return @"tree"; }
- (NSString *)legacyName { return @"workforest"; }
- (MMVerdictWords *)words { return [MMVerdictWords keep:@"active" go:@"stale" unsure:@"unsure"]; }

- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts {
    NSArray<MMWFTree *> *trees = TreesFrom(facts, MMWFReadNow ? MMTreeDiskFresh : MMTreeDiskCached, nil);
    NSMutableArray *out = [NSMutableArray new];
    for (MMWFTree *t in trees) [out addObject:FindingFor(t)];
    gBuiltFacts = facts;
    if (!MMWFReadNow) {
        [self syncReview];
        if (trees.count) [MMTreeDisk.shared forget:[NSSet setWithArray:[trees valueForKey:@"path"]]];
        if (!_hooked) { _hooked = YES; dispatch_async(dispatch_get_main_queue(), ^{ [self hook]; }); }
    }
    return out;
}

/// Issue #52. What findingsFrom: reads, so the graph hands back the last findings when none of it moved: each
/// worktree and its git facts, which the repo index replaces when they change, so their identity is the index's
/// generation; each checkout folder's own stat, which says whether it is there and whether its disk walk is stale;
/// the disk walks' generation; the protected branches; and what ProcessesIn and SessionsIn give each tree, which
/// findingsFrom: of the same facts then reads from here rather than again. Ages, such as the
/// quiet time and the day of recent work, move only at the heartbeat build, at most 30 seconds later.
static uint64_t WFMix(uint64_t x) {
    x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33;
    return x;
}
static uint64_t WFObj(id o, uint64_t salt) { return WFMix((uint64_t)(uintptr_t)(__bridge void *)o ^ WFMix(salt)); }
static uint64_t WFStr(NSString *s, uint64_t salt) { return WFMix((s ? s.hash ^ ((uint64_t)s.length << 40) : 0x5bd1e995ull) ^ WFMix(salt)); }

- (uint64_t)inputDigestFrom:(MMFacts *)facts {
    if (MMWFReadNow) return WFMix(facts.generation ^ 0x5a5a);   // the CLI walks now, and never reuses
    uint64_t h = WFMix(facts.worktrees.count + 1) ^ WFMix(MMTreeDisk.shared.generation + 2);
    // The trees as TreesFrom lists them, each folder once.
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (MMWorktree *w in facts.worktrees) {
        h += WFObj(w, 3) + WFObj([facts gitFor:w], 4);
        if (!w.path.length) continue;
        NSString *p = RealOf(w, NO);
        if (![paths containsObject:p]) [paths addObject:p];
    }
    for (NSString *p in paths) {
        struct stat st;
        BOOL there = stat(p.fileSystemRepresentation, &st) == 0;
        h += WFStr(p, 5) ^ (there ? WFMix((uint64_t)st.st_mtimespec.tv_sec * NSEC_PER_SEC + (uint64_t)st.st_mtimespec.tv_nsec + 6) : 7);
    }
    for (NSString *b in [MMWFRules() entries:@"protect.branches"]) h += WFStr([b description], 8);
    // What each tree reads from the sample and the sessions: the names of the processes inside, and the newest
    // session that ran there, with what its JSON holds. Sessions elsewhere, whose transcripts an agent at work
    // writes every second, change nothing.
    NSDictionary<NSString *, NSArray<NSString *> *> *procs = paths.count ? ProcessesIn(paths, facts.sample) : @{};
    NSDictionary<NSString *, MMSession *> *sessions = paths.count ? SessionsIn(paths, facts.sessions) : @{};
    for (NSString *p in paths) {
        uint64_t t = WFStr(p, 9);
        for (NSString *name in procs[p]) h += WFStr(name, t);
        MMSession *x = sessions[p];
        if (x) h += t ^ WFStr(x.agent, 10) ^ WFStr(x.sessionID, 11) ^ WFStr(x.title, 12) ^ WFMix((uint64_t)x.stillWorking + 13) ^
                    WFMix((uint64_t)MMAgoStep(x.lastActive) + 14) ^ WFMix((uint64_t)(x.started.timeIntervalSince1970 * 1000) + 15);
    }
    KeepDigestReads(facts, paths, procs, sessions);
    // A build that reuses these findings reads them as built from these facts, so a plan on the snapshot reads
    // each finding's tree and walks nothing, as after findingsFrom:.
    gBuiltFacts = facts;
    return h;
}

/// The broker saves each review to the log. The graph carries the newest one, so menus read it without a query.
/// Runs on the graph queue, at most once a minute.
- (void)syncReview {
    if (_reviewRead && -_reviewRead.timeIntervalSinceNow < 60) return;
    _reviewRead = NSDate.date;
    MMReview *r = MMWFLastReview();
    if (r.at && (!_review || ![r.at isEqualToDate:_review.at])) {
        _review = r;
        [MMGraph.shared saveReview:r forExpert:kExpert];
    }
}

- (id<MMExpertPolicy>)policy { return MMWFModePolicy(); }

/// Its pane in Settings: Delete merged worktrees permanently, MMWorktreeDeleteMergedKey, on by default. The pref is
/// read again before every removal, so a change applies to the next one.
- (NSArray<MMPrefSpec *> *)prefSpecs {
    MMPrefSpec *p = [MMPrefSpec toggle:@"deleteMerged" title:@"Merged worktrees" switchTitle:@"Delete merged worktrees permanently"
                                    on:MMWorktreeDeleteMergedOn()];
    p.note = @"The menu's Remove of a worktree merged into main asks to delete it for good. Proven merged right before it goes, with "
             @"nothing in it but node_modules or Python caches, it is deleted at once and frees its disk. Anything else keeps a way back.";
    return @[p];
}

- (void)setPref:(NSString *)key value:(NSNumber *)value {
    if (![key isEqualToString:@"deleteMerged"] || ![value isKindOfClass:NSNumber.class]) return;
    BOOL on = value.boolValue;
    dispatch_async(ActQueue(), ^{ MMSetSetting(MMWorktreeDeleteMergedKey, @(on), @"settings"); });
}

- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step { return f.proposal ? MMWFRemoveAction(f) : nil; }

/// Remove from a row's menu in the window: the menu's own removal under the manual policy, which saves ignored files,
/// never runs git with --force and keeps a way back. A worktree with nothing proposed has nothing to remove.
- (id<MMAction>)pressAction:(NSString *)what finding:(MMFinding *)f step:(MMStopStep)step policy:(id<MMExpertPolicy> *)policy {
    if (![what isEqualToString:@"remove"] || ![f.expert isEqualToString:kExpert] || !f.proposal || step != MMStopTerm) return nil;
    if (policy) *policy = MMWFManualPolicy();
    return MMWFRemoveAction(f);
}

/// Wrap Up, issue #27: the untracked config files to the Trash when there are any, then the worktree itself,
/// with its ignored files such as .env saved and its merged branch deleted with git branch -d.
- (NSArray<MMWrapUpPart *> *)wrapUpParts:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    MMFinding *f = [s finding:[NSString stringWithFormat:@"%@:worktree:%@", kExpert, subject.path]];
    if (!f) for (MMFinding *g in [s findingsFor:kExpert]) if ([Real(g.path) isEqualToString:subject.path]) f = g;
    MMWFTree *t = MMWFTreeOf(f);
    if (!f.proposal || !t || t.isMain) return @[];
    MMFinding *w = FindingWith(t, NO);
    MMWFWrapKeeps *policy = [MMWFWrapKeeps new];
    policy.subject = subject;
    NSMutableArray *parts = [NSMutableArray new];
    if (t.untracked != 0) {
        MMWFConfigMove *c = [MMWFConfigMove new];
        c.finding = w;
        MMWrapUpPart *p = [MMWrapUpPart step:MMWrapUpConfig expert:kExpert title:@"Move untracked config files to the Trash"
                                      action:c policy:policy];
        if (p) [parts addObject:p];
    }
    MMWrapUpPart *p = [MMWrapUpPart step:MMWrapUpWorktree expert:kExpert title:[@"Remove the worktree " stringByAppendingString:t.name]
                                  action:MMWFRemoveAction(w) policy:policy];
    if (p) [parts addObject:p];
    return parts;
}

- (NSDictionary *)reviewFactsFor:(MMFinding *)f { return ReviewFacts(f, nil); }

- (NSArray<id<MMRule>> *)rules {
    MMWFRule *work = [MMWFRule new];
    work.ruleID = @"workforest.holds-work";
    work.decide = ^MMVerdict *(MMWFTree *t) {
        if (!t.gitKnown) return nil;
        if (t.dirty > 0 || t.untracked > 0) return Active(@"It holds changes that are not committed.");
        if (t.unpushed > 0 && !t.merged.length) return Active(@"It holds commits that are on no remote.");
        if (t.processes.count) return Active([NSString stringWithFormat:@"%@ runs inside it.", t.processes.firstObject]);
        if ([t.session[@"live"] boolValue]) return Active(@"An agent session is working in it.");
        return nil;
    };
    MMWFRule *held = [MMWFRule new];
    held.ruleID = @"workforest.locked-or-protected";
    held.decide = ^MMVerdict *(MMWFTree *t) {
        if (t.locked) return Active(@"It is locked with git worktree lock.");
        if (t.isProtected) return Active(@"Its branch is a protected one.");
        return nil;
    };
    return @[work, held];
}

- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s {
    return MMWFReviewRequest([s findingsFor:kExpert], s, trigger, MMModeFor(kExpert), nil);
}

- (NSArray<MMWFTree *> *)treesIn:(MMSnapshot *)s {
    NSMutableArray *trees = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) { MMWFTree *t = MMWFTreeOf(f); if (t) [trees addObject:t]; }
    return trees;
}

/// The menu's view, made on the graph queue once per snapshot: MMPlan, the keeps, the rules and Recently Removed
/// from the undo log, so main reads none of them. The review is the one the snapshot carries.
- (id)prepareFor:(MMSnapshot *)s { return [self makeView:s review:[s reviewFor:kExpert]]; }

/// On main, what the graph queue prepared. A snapshot made by hand, as in a test, has none, and then main builds a
/// view without the parts that read disk: no Wrap Up plan and no server links, since both run off main only.
/// Any other queue, such as the CLI's, builds the whole view and reads the log for the review.
- (MMWFView *)viewFor:(MMSnapshot *)s {
    if (NSThread.isMainThread) {
        MMWFView *p = [s preparedFor:kExpert];
        if ([p isKindOfClass:MMWFView.class]) { p.reviewing = _reviewing; return p; }
        if (_view && _viewGen == s.generation && s.generation) return _view;
        MMWFView *v = [self makeView:s review:[s reviewFor:kExpert]];
        _view = v; _viewGen = s.generation;
        return v;
    }
    return [self makeView:s review:[s reviewFor:kExpert] ?: MMWFLastReview()];
}

/// The Wrap Up tails of the merged worktrees, by findingID. Each plan reads every expert's parts and their keeps,
/// and the server links resolve each server's folder with realpath, so neither runs on main.
static NSDictionary *WrapUpsIn(MMSnapshot *s, NSArray<MMFinding *> *findings) {
    if (NSThread.isMainThread) return @{};
    NSMutableDictionary *wraps = [NSMutableDictionary new];
    gWrapUpForMenu = YES;
    for (MMFinding *f in findings) {
        MMWFTree *t = MMWFTreeOf(f);
        if (!f.proposal || !t.merged.length || t.isMain || t.missing) continue;
        MMWrapUpPlan *plan = MMWrapUpPlanFor(t.path, s);
        if (plan.whyNot) continue;
        NSUInteger n = plan.servers;   // a part not measured yet is no 0: "or more", or "not measured yet", issue #100
        NSString *back = MMWindowBackText(MMBytes(plan.freedBytes), !plan.freedBytes, plan.freedPartial);
        wraps[f.findingID] = @{@"tail": n ? [NSString stringWithFormat:@"%@, %@", MMPlural(n, @"server"), back] : back, @"parts": @(plan.parts.count)};
    }
    gWrapUpForMenu = NO;
    return wraps;
}

- (MMWFView *)makeView:(MMSnapshot *)s review:(MMReview *)r {
    MMWFView *v = [MMWFView new];
    NSArray<MMFinding *> *findings = [s findingsFor:kExpert];
    v.trees = [self treesIn:s];
    MMMode mode = MMModeFor(kExpert);
    v.mode = MMModeName(mode);
    v.reviewAt = r.at; v.reviewError = r.error; v.summaryWords = r.summaryWords; v.model = ModelWords(r);
    v.reviewing = _reviewing;
    NSMutableDictionary *verdicts = [NSMutableDictionary new];
    for (NSString *k in r.verdicts) verdicts[k] = VerdictJSON(r.verdicts[k]);
    v.verdicts = verdicts;
    NSMutableDictionary *plan = [NSMutableDictionary new];
    for (MMPlanEntry *e in MMPlan(MMWFReviewable(findings), s.facts, r, mode, MMWFModePolicy()))
        plan[e.finding.findingID] = @{@"remove": @(e.act), @"why": e.why ?: @""};
    v.plan = plan;
    v.candidates = [MMWFCandidates(findings, s.facts, r) valueForKey:@"findingID"];
    NSMutableDictionary *kept = [NSMutableDictionary new];
    for (MMFinding *f in findings) { NSDate *d = [MMKeep keptUntil:f.stableKey expert:kExpert]; if (d) kept[f.findingID] = d; }
    v.keptUntil = kept;
    NSMutableDictionary *runs = [NSMutableDictionary new];
    for (MMFinding *f in findings) { MMInvestigation *x = [MMInvestigations.shared latestFor:f.findingID]; if (x) runs[f.findingID] = x.json; }
    v.investigations = runs;   // memory only, so the menu never reads the log on main
    NSMutableSet *protectedPaths = [NSMutableSet new];
    for (MMFinding *f in findings) if ([MMKeep isProtected:f.stableKey expert:kExpert] || [MMKeep isProtected:f.path expert:kExpert]) [protectedPaths addObject:f.findingID];
    v.protectedPaths = protectedPaths;
    // Both read disk, so they are made on the graph queue in prepareFor:, and on main they stay empty.
    v.links = NSThread.isMainThread ? @{} : ServersIn(s, findings);
    // Wrap Up shows on a merged worktree's card only when every part passes MustKeep on the snapshot's facts.
    // Running it checks every part on fresh facts first, and each part again right before it runs.
    v.wrapUps = WrapUpsIn(s, findings);
    v.reviewMinutes = MMPrefInt(@"workforest.reviewMinutes", 120);
    v.deleteMerged = MMWorktreeDeleteMergedOn();
    v.removed = MMWFRemoved(6);
    v.watchingLeft = MMWatchingLeft(kExpert);
    __weak MMWorkForestExpert *weak = self;
    // The snapshot holds this view through prepareFor:, so the block holds the snapshot weakly. A strong capture
    // made a cycle that kept every snapshot alive, issue #56. A menu that outlives its snapshot acts on the current one.
    __weak MMSnapshot *weakS = s;
    v.act = ^(NSString *what, NSString *key, BOOL option) { [weak act:what key:key option:option snapshot:weakS ?: MMGraph.shared.current]; };
    return v;
}

- (MMMenuSpec *)menuFor:(MMSnapshot *)s { return MMWFMenu([self viewFor:s]); }

- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s {
    MMWFTree *t = MMWFTreeOf(f);
    return t ? MMWFCard(t, [self viewFor:s]) : nil;
}

- (NSString *)badgeFor:(MMSnapshot *)s { return MMWFBadge([self viewFor:s]); }
- (NSString *)accessibilityStateFor:(MMSnapshot *)s { return MMWFAccessibilityState([self viewFor:s]); }

- (BOOL)fieldEmptyIn:(MMSnapshot *)s { return MMWFReviewable([s findingsFor:kExpert]).count == 0; }

- (NSArray<MMVerbSpec *> *)verbs { return MMWFVerbs(); }

- (BOOL)openURL:(NSURL *)url {
    NSString *c = url.host.lowercaseString ?: @"";
    if ([c isEqualToString:@"review"]) { [self act:@"review" key:nil option:NO snapshot:MMGraph.shared.current]; return YES; }
    if ([c isEqualToString:@"clean-up"]) { [self cleanUpFromLink:MMGraph.shared.current]; return YES; }
    if ([c isEqualToString:@"rescan"]) { [MMRepoIndex.shared refresh:nil]; return YES; }
    return NO;
}

#pragma mark Actions from the menu

/// D3: what failed goes to the log as a notice, with at most one notification. No alert waits for a person.
static void Notice(NSString *title, NSString *text) { MMNotice(kExpert, title, text); }

/// A confirm only for a press a person plainly made, MMPersonPresses at the press. With nobody there the answer is
/// yes: every removal here keeps a way back, as `trees remove` with nobody at the terminal answers.
static BOOL Confirm(BOOL present, NSString *title, NSString *text, NSString *button) {
    return !present || MMAskPerson(title, text, button, nil);
}

/// The stale worktrees Clean Up would remove now, and the confirm's text that names them.
static NSArray<MMFinding *> *CleanUpCandidates(MMSnapshot *s, NSString **text) {
    NSArray *c = MMWFCandidates([s findingsFor:kExpert], s.facts, [s reviewFor:kExpert]);
    NSMutableString *list = [NSMutableString new];
    for (MMFinding *x in c) [list appendFormat:@"%@\n", x.title];
    [list appendString:@"\nEach is checked again first. Branches stay unless merged, ignored files such as .env are saved, "
                       @"and Recently Removed can restore each one."];
    if (text) *text = list;
    return c;
}

/// workforest://clean-up, on main. A link can come from any web page, so with a person at the Mac it shows the same
/// confirm a press of Clean Up gets and never acts unasked. On a Mac that runs unattended, D3, nobody could answer,
/// so it runs as `trees clean-up` does with nobody at the terminal: each worktree checked fresh, each keeping a way
/// back, each with its record by "url".
- (void)cleanUpFromLink:(MMSnapshot *)s {
    NSString *text = nil;
    NSArray *c = CleanUpCandidates(s, &text);
    if (!c.count) return;
    if (!MMUnattended() && !MMAskPerson([NSString stringWithFormat:@"Remove %@?", MMPlural(c.count, @"Stale Worktree")], text, @"Remove Them", nil)) return;
    [self remove:c why:@"Clean Up from a link" by:@"url"];
}

/// Removes on the act queue, each one checked fresh by MMRunAction, then reports any failures.
- (void)remove:(NSArray<MMFinding *> *)fs why:(NSString *)why { [self remove:fs why:why by:@"manual"]; }

- (void)remove:(NSArray<MMFinding *> *)fs why:(NSString *)why by:(NSString *)by { [self remove:fs why:why by:by forGood:NO]; }

/// forGood: the person confirmed Delete for Good for exactly these, in MMAskPerson, which named each one.
- (void)remove:(NSArray<MMFinding *> *)fs why:(NSString *)why by:(NSString *)by forGood:(BOOL)forGood {
    if (_removing || !fs.count) return;
    _removing = YES;
    dispatch_async(ActQueue(), ^{
        NSMutableArray *failed = [NSMutableArray new];
        for (MMFinding *f in fs) {
            NSString *err = nil;
            MMUndoRecord *r = MMRunAction(forGood ? MMWFRemoveActionConfirmedForGood(f) : MMWFRemoveAction(f), MMWFManualPolicy(), nil, by, why, &err);
            if (!r || r.state != MMUndoDone) {
                NSDictionary *removal = MMRecordDict(r.payload, @"removal");
                NSString *reason = [MMRecordString(removal, @"choice") isEqualToString:@"permanent"] ? nil : (err ?: r.error);
                [failed addObject:[NSString stringWithFormat:@"%@: %@", f.title, reason ?: @"it was not removed"]];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ self->_removing = NO; self->_view = nil; });
        if (failed.count) Notice([NSString stringWithFormat:@"%@ Kept", MMCapitalized(MMPlural(failed.count, @"worktree"))], [failed componentsJoinedByString:@"\n"]);
        [MMRepoIndex.shared refresh:nil];
        [MMGraph.shared rebuild:@"workforest remove"];
    });
}

/// Main thread, from the menu: whether a person is plainly there is read now, at the press.
- (void)act:(NSString *)what key:(NSString *)key option:(BOOL)option snapshot:(MMSnapshot *)s {
    [self act:what key:key option:option snapshot:s present:MMPersonPresses()];
}

/// Main thread. Anything that changes a worktree runs on the act queue, through MMRunAction or MMUndo.
/// present: a person made this press and is there to answer a confirm. NO for a link and while unattended.
- (void)act:(NSString *)what key:(NSString *)key option:(BOOL)option snapshot:(MMSnapshot *)s present:(BOOL)present {
    if ([what isEqualToString:@"investigate"] && key) {
        // Issue #35. The cost and the model show first, and only a confirmed run starts. A run costs tokens and has
        // no way back, so with nobody there to confirm it nothing runs, and the notice says how to run it.
        [MMInvestigations.shared ask:key snapshot:s confirm:^NSString *(NSString *title, NSString *text, NSString *placeholder) {
            if (present) return MMInvestigateConfirm(title, text, placeholder);
            Notice(@"Investigate Did Not Run", [NSString stringWithFormat:@"Nobody was there to confirm what it costs. minmacs investigate %@ --yes runs it.", key]);
            return nil;
        } failed:^(NSString *error) { Notice(@"Investigate Failed", MMSentence(error ?: @"the model did not answer")); }];
        return;
    }
    MMFinding *f = key ? [s finding:key] : nil;
    MMWFTree *t = f ? MMWFTreeOf(f) : nil;
    if ([what isEqualToString:@"review"]) {
        _reviewing = YES; _view = nil;
        [MMReviewBroker.shared wake:@"manual" expert:kExpert];
    } else if ([what isEqualToString:@"clean-up"]) {
        NSString *list = nil;
        NSArray *c = CleanUpCandidates(s, &list);
        if (!c.count) return;
        if (Confirm(present, [NSString stringWithFormat:@"Remove %@?", MMPlural(c.count, @"Stale Worktree")], list, @"Remove Them")) [self remove:c why:@"Clean Up"];
    } else if ([what isEqualToString:@"restore"] && key) {
        dispatch_async(ActQueue(), ^{
            NSString *problem = [MMUndo.shared restore:key];
            if (problem) Notice(@"Could Not Restore", MMSentence(problem));
            [MMRepoIndex.shared refresh:nil];
            [MMGraph.shared rebuild:@"workforest restore"];
        });
    } else if ([what isEqualToString:@"prune"]) {
        NSMutableSet *repos = [NSMutableSet new];
        for (MMWFTree *x in [self treesIn:s]) if (x.missing && x.repo) [repos addObject:x.repo];
        dispatch_async(ActQueue(), ^{
            for (NSString *r in repos) MMWorktreePrune(r, nil);
            [MMRepoIndex.shared refresh:nil];
        });
    } else if (!t) {
        return;
    } else if ([what isEqualToString:@"remove"]) {
        // Delete merged worktrees permanently: only with a person here, who confirms it for this worktree by name.
        // Remove proves it again first, and anything not proven keeps a way back.
        if (present && MMWorktreeDeleteMergedOn() && MMWFLooksMergedForGood(t)) {
            NSInteger pick = MMAskPersonDestructive([NSString stringWithFormat:@"Delete the Worktree %@ for Good?", t.name],
                            [NSString stringWithFormat:@"%@ is merged into %@. Right before it goes MinMacs proves again that every commit of it is on "
                             @"the remote and that nothing is in it but node_modules or Python caches. Then it is deleted with no copy, and its disk "
                             @"comes back at once. Undo makes it again from that commit, without its caches. If anything is not proven, it is "
                             @"removed with a way back instead.", t.path.stringByAbbreviatingWithTildeInPath,
                             t.defaultBranch.length > 7 ? [t.defaultBranch substringFromIndex:7] : @"main"], @"Delete for Good", @"Remove with a Way Back");
            if (pick == 1) [self remove:@[f] why:@"deleted for good from the menu" by:@"manual" forGood:YES];
            else if (pick == 2) [self remove:@[f] why:@"removed from the menu"];
            return;
        }
        if (Confirm(present, [NSString stringWithFormat:@"Remove the Worktree %@?", t.name],
                    @"It is checked again first. The branch stays unless it is merged, ignored files such as .env are saved, "
                    @"and Recently Removed can restore it.", @"Remove")) [self remove:@[f] why:@"removed from the menu"];
    } else if ([what isEqualToString:@"wrap-up"]) {
        // The plan reads every expert's parts and their keeps, so it is made on the act queue. Main only asks.
        NSString *path = t.path, *name = t.name;
        dispatch_async(ActQueue(), ^{
            MMWrapUpPlan *plan = MMWrapUpPlanFor(path, s);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (plan.whyNot) { Notice(@"Cannot Wrap Up", MMSentence(plan.whyNot)); return; }
                NSMutableString *list = [NSMutableString new];
                for (MMWrapUpPart *p in plan.parts) [list appendFormat:@"%@\n", p.title];
                [list appendString:@"\nEach part is checked again first, and again right before it runs. A part that fails stops the rest. "
                                   @"Recently Removed restores it all in one step."];
                if (self->_removing || !Confirm(present, [NSString stringWithFormat:@"Wrap Up %@?", name], list, @"Wrap Up")) return;
                self->_removing = YES;
                dispatch_async(ActQueue(), ^{
                    NSString *err = nil;
                    MMUndoRecord *r = MMRunWrapUp(plan, @"manual", &err);
                    if (!r || r.state != MMUndoDone) Notice(@"Wrap Up Stopped", MMSentence(err ?: r.error ?: @"it did not run"));
                    dispatch_async(dispatch_get_main_queue(), ^{ self->_removing = NO; self->_view = nil; });
                    [MMRepoIndex.shared refresh:nil];
                    [MMGraph.shared rebuild:@"workforest wrap up"];
                });
            });
        });
    } else if ([what isEqualToString:@"reveal"]) {
        [NSWorkspace.sharedWorkspace selectFile:nil inFileViewerRootedAtPath:t.path];
    } else if ([what isEqualToString:@"terminal"]) {
        NSURL *term = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Terminal"];
        if (term) [NSWorkspace.sharedWorkspace openURLs:@[[NSURL fileURLWithPath:t.path]] withApplicationAtURL:term
                                         configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    } else if ([what isEqualToString:@"copy-path"]) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:t.path forType:NSPasteboardTypeString];
    } else if ([what isEqualToString:@"keep"]) {
        // The keeps and rules files are read and written on the act queue, so main never waits on disk.
        // The rebuild after it carries the change to the menu.
        NSString *stable = f.stableKey, *name = f.title;
        dispatch_async(ActQueue(), ^{
            BOOL kept = [MMKeep keptUntil:stable expert:kExpert] != nil;
            [MMKeep keep:stable expert:kExpert until:kept ? nil : [NSDate dateWithTimeIntervalSinceNow:7 * 86400] by:@"manual" name:name];
            [MMGraph.shared rebuild:@"workforest keep"];
        });
        _view = nil;
    } else if ([what isEqualToString:@"protect"]) {
        NSString *path = t.path;
        dispatch_async(ActQueue(), ^{
            BOOL on = ![MMKeep isProtected:path expert:kExpert];
            [MMWFRules() set:on value:path inList:@"protect" key:nil];
            [MMGraph.shared rebuild:@"workforest protect"];
        });
        _view = nil;
    }
}

#pragma mark The app: what wakes a review, and the mode after it

/// Installs the app's watchers once, on main, after the graph built WorkForest's first findings.
- (void)hook {
    _known = [NSMutableDictionary new];
    [MMGraph.shared observe:^(MMSnapshot *s) { [self watch:s]; }];
    [NSNotificationCenter.defaultCenter addObserverForName:MMTreeDiskDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        [MMGraph.shared rebuild:@"workforest disk"];
    }];
    dispatch_async(ActQueue(), ^{ if (MMWFImportLegacy()) dispatch_async(dispatch_get_main_queue(), ^{ self->_view = nil; }); });
}

/// Ported from watchEvents and decide in WorkForest 0.1's main.m. Main thread, once per snapshot.
/// A worktree not seen before and a worktree whose quiet time passes a week, a month or three months wake a review,
/// at most every 30 minutes, and the schedule wakes one every two hours.
/// The mode and the review interval come from what the graph queue prepared for the snapshot, so main reads no pref.
/// A snapshot with nothing prepared, which only a test makes, wakes nothing and acts on nothing.
- (void)watch:(MMSnapshot *)s {
    MMWFView *prepared = [s preparedFor:kExpert];
    if (![prepared isKindOfClass:MMWFView.class]) return;
    NSArray<MMFinding *> *findings = MMWFReviewable([s findingsFor:kExpert]);
    MMReview *r = [s reviewFor:kExpert];
    if (_reviewing && r.at && -r.at.timeIntervalSinceNow < 60) { _reviewing = NO; _view = nil; }
    BOOL first = !_learned;
    _learned = YES;
    static const double marks[] = {7 * 86400, 30 * 86400, 90 * 86400};
    for (MMFinding *f in findings) {
        MMWFTree *t = MMWFTreeOf(f);
        NSInteger passed = 0; while (passed < 3 && t.quiet >= marks[passed]) passed++;
        if (!_known[f.findingID]) {
            _known[f.findingID] = @(passed);
            if (!first) _pending = [@"new worktree " stringByAppendingString:f.title];
            continue;
        }
        if (passed > _known[f.findingID].integerValue) {
            _known[f.findingID] = @(passed);
            _pending = [NSString stringWithFormat:@"%@ quiet %@", f.title, MMDuration(marks[passed - 1])];
        }
    }
    if (s.facts.power.diskFree > 0 && s.facts.power.diskFree < 15ull * 1000 * 1000 * 1000)
        _pending = [NSString stringWithFormat:@"low disk: %@ free", MMBytes(s.facts.power.diskFree)];
    NSInteger every = prepared.reviewMinutes;
    if (every > 0 && findings.count && !_reviewing && !_removing) {
        if (!r || -r.at.timeIntervalSinceNow >= every * 60) [MMReviewBroker.shared wake:@"schedule" expert:kExpert];
        else if (_pending && (!_lastEvent || -_lastEvent.timeIntervalSinceNow >= kEventGap)) {
            _lastEvent = NSDate.date;
            [MMReviewBroker.shared wake:_pending expert:kExpert];
            _pending = nil;
        }
    }
    // A new review: the mode acts on fresh facts, through MMRunAction, and one notification says what it did.
    if (r.at && (!_actedOn || [r.at compare:_actedOn] == NSOrderedDescending)) {
        _actedOn = r.at;
        NSInteger m = MMModeFrom(prepared.mode);
        MMMode mode = m < 0 ? MMModeIdle : (MMMode)m;
        if (mode == MMModeIdle || r.error.length || _removing) return;
        // The plan the graph queue made for this snapshot, under the mode it read, so main never runs MMPlan.
        // MMRunAction checks the mode again before each removal.
        NSMutableArray *todo = [NSMutableArray new];
        for (MMFinding *f in findings) {
            NSDictionary *e = prepared.plan[f.findingID];
            if ([e[@"remove"] boolValue]) [todo addObject:@[f, e[@"why"] ?: @""]];
        }
        if (!todo.count) return;
        _removing = YES;
        dispatch_async(ActQueue(), ^{ [self autoRemove:todo review:r mode:mode]; });
    }
}

/// Act queue. Each removal reads its worktree again first. One notification says what went.
- (void)autoRemove:(NSArray<NSArray *> *)todo review:(MMReview *)r mode:(MMMode)mode {
    uint64_t freed = 0; BOOL unsized = NO; NSString *lastRid = nil;   // unsized: a tree removed before its first walk ended
    NSMutableArray *lines = [NSMutableArray new]; NSMutableArray<NSDictionary *> *skipped = [NSMutableArray new];
    for (NSArray *t in todo) {
        MMFinding *f = t[0];
        NSString *err = nil;
        MMUndoRecord *rec = MMRunAction(MMWFRemoveAction(f), MMWFModePolicy(), r, MMModeName(mode), t[1], &err);
        if (!rec || rec.state != MMUndoDone) {
            NSString *why = rec ? (rec.error ?: err) : err;
            BOOL kept = !rec && [why hasPrefix:@"kept: "];
            [skipped addObject:MMLogRunSkip(MMWFTreeOf(f).branch ?: f.title, kept ? [why substringFromIndex:6] : why, kept ? @"kept" : rec ? @"failed" : @"blocked")];
            continue;
        }
        MMWFTree *tree = MMWFTreeOf(f);
        if (rec.freedBytes > 0) freed += (uint64_t)rec.freedBytes; else if (tree.sized) freed += tree.freedBytes; else unsized = YES;
        lastRid = rec.rid;
        [lines addObject:[NSString stringWithFormat:@"%@ %@", tree.repoName, tree.branch ?: tree.name]];
    }
    dispatch_async(dispatch_get_main_queue(), ^{ self->_removing = NO; self->_view = nil; });
    // The pass's row in the log: what it planned, what it did and what it skipped, with why.
    MMLogRun(kExpert, MMModeName(mode), (NSInteger)todo.count, (NSInteger)lines.count, skipped, 0, freed);
    if (!lines.count) return;
    NSString *title = [NSString stringWithFormat:@"Removed %@", MMCapitalized(MMPlural(lines.count, @"worktree")).capitalizedString];
    if (!unsized) title = [title stringByAppendingFormat:@", Freed %@", MMBytes(freed)];   // Freed only when every tree was measured
    NSString *body = [NSString stringWithFormat:@"%@ removed %@. Undo recreates %@ at its commit with its saved files.",
                      MMWFModeLabel(MMModeName(mode)), [lines componentsJoinedByString:@", "], lines.count == 1 ? @"it" : @"the last one"];
    MMNotify(kExpert, title, body, lastRid);
    [MMRepoIndex.shared refresh:nil];
    [MMGraph.shared rebuild:@"workforest mode"];
}

@end
