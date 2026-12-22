// The git checks' tool. It links all of Sources/Core and prints JSON. Every root it gets lies in $MINMACS_HOME.
// Usage: gittool <command> [args]
//   _walk                                 the worker child, as `minmacs _walk`
//   facts <root>                          walk, then the facts of every worktree and the index's counters
//   fresh <path>                          factsFor:wait:YES off main, and what main gets
//   watch <root> <file> <other>           cold scan, FSEvents on, one change to file: what ran, and sizes
//   bench <root> <file> <repo>            cold scan, warm full scan, one file change, one default-branch commit, timed
//   restart-a <root>                      cold scan, then stop and save the stream's event id and caches
//   restart-b <root> <path>               a new process: FSEvents from the saved ids, a walk, and what git ran for
//   restart-twice <root> <path>           a new process: the same change in two batches before the first walk
//   midpass <root> <path>                 a change that lands in the middle of an update pass: how often git status ran
//   moves <root> <path> <branch>          FSEvents on, a branch switch and a lock in path: when the index shows each
//   linked <roots> <file>                 a walk, then a new file beside file handed over by its resolved folder
//   retarget <link> <to> [name]           a walk under a root that is a link, the link pointed at to, what follows it
//   keeps <root>                          facts as facts gives them, with the index's branch and git's answer, issue #116
//   dirs <path>                           the git dir and common dir MMGitDirsOf reads for path, or null
//   replaced <root> <path> <step> <how> <other>  a fresh read of path while its git dir is replaced at step, #318
//   pinned <root> <path>                  a walk's unpinned counts and a fresh read's pinned ones for path, #318
//   relisted <roots> <path> <how> <other> a walk, path's checkout changed by how, a fresh read, a walk, one more, #318
//   walked <root> <path>                  a walk, a fresh read of path, a second walk and one more fresh read, #318
//   aliased <roots> <path> <fresh>        a walk of one folder under several names, a fresh read through one, #318
//   keyed <roots> <path> <other>          a status drop through path while a fresh read through other is at write
//   saved <root> <path>                   a walk with the git queue held: what the last launch's cache shows, #318
//   removed <root> <path> <how>           a fresh read of path, its checkout changed by how, then its removal, #318
//   logged <root> <path>                  fresh reads of path known, unknown three times, known again: the log's rows, #318
//   lazy <path> <blob> <base> <head>      in a partial clone, git's environment and options, a read of a missing blob
//                                         through MMGit and a diff that needs it through MMGitPatchIds
#import <Foundation/Foundation.h>
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Graph/MMGraph.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMWorker.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMLog.h"
#import "Core/Senses/MMFolders.h"
#import <sys/resource.h>
#import <sys/stat.h>
#import "../test-time.h"

static void Print(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys | NSJSONWritingPrettyPrinted error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

static double Now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

/// CPU seconds this process and its reaped children used so far: the git children count too.
static double CPU(void) {
    struct rusage a, b;
    getrusage(RUSAGE_SELF, &a); getrusage(RUSAGE_CHILDREN, &b);
    return a.ru_utime.tv_sec + a.ru_stime.tv_sec + b.ru_utime.tv_sec + b.ru_stime.tv_sec +
           (a.ru_utime.tv_usec + a.ru_stime.tv_usec + b.ru_utime.tv_usec + b.ru_stime.tv_usec) / 1e6;
}

static NSInteger Stat(NSString *k) { return MMRepoIndex.shared.stats[k].integerValue; }

// Separate FSEvents batches can drop the same checkout's status more than once. Keep the paths of actual
// git status runs, so a second run for the changed checkout cannot hide a run in any other checkout.
static NSMutableSet<NSString *> *statusPaths;
static NSMutableSet<NSString *> *replayDirs, *replayRescans;
static NSMutableArray<NSString *> *probe;
static double probe0;
static void Probe(NSString *step, NSString *path) {
    @synchronized (probe) {
        NSArray *c = path.pathComponents;
        NSString *tail = [[c subarrayWithRange:NSMakeRange(c.count > 3 ? c.count - 3 : 0, MIN(c.count, (NSUInteger)3))] componentsJoinedByString:@"/"];
        [probe addObject:[NSString stringWithFormat:@"%.0fms %@ %@", (Now() - probe0) * 1000, step, tail]];
    }
}

NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);
NSDictionary *MMGitStatusOf(NSString *dir, NSDictionary *pin, NSMutableDictionary *counts);

/// A watch can receive delayed setup events or a rescan alongside a Git operation. Match walk requests to
/// the batch that triggered them, including requests that are still delayed or coalesced in the index.
@interface WalkTrace : NSObject
- (instancetype)initWithWorktree:(NSString *)path;
- (void)observe:(NSString *)step path:(NSString *)path;
- (void)beginOperation;
- (NSDictionary *)result;
@end

@implementation WalkTrace {
    NSArray<NSString *> *_gitDirs;
    NSMutableSet<NSString *> *_discoveryGitDirs;
    NSThread *_watchThread;
    NSInteger _walksBeforeWatch, _walksBeforeOperation, _explained, _unexplained;
    BOOL _batchCanWalk;
}

- (instancetype)initWithWorktree:(NSString *)path {
    if (!(self = [super init])) return nil;
    _gitDirs = [[MMGitDirsOf(path).allValues valueForKey:@"stringByResolvingSymlinksInPath"] copy];
    _walksBeforeWatch = Stat(@"walks");
    return self;
}

// The caller holds this trace's lock while changing phases or recording watch callbacks.
- (void)observe:(NSString *)step path:(NSString *)path {
    if ([step isEqualToString:@"batch-begin"]) {
        _watchThread = NSThread.currentThread;
        _batchCanWalk = NO;
    } else if ([step isEqualToString:@"batch-end"]) {
        _watchThread = nil;
    } else if ([step isEqualToString:@"walk-request"] && _watchThread == NSThread.currentThread) {
        if (_batchCanWalk) { _explained++; _batchCanWalk = NO; }
        else _unexplained++;
    } else if ([step isEqualToString:@"event"] || [step isEqualToString:@"rescan"]) {
        BOOL needsWalk = [MMRepoIndex.shared changeNeedsWalkForTesting:path];
        if (needsWalk && _discoveryGitDirs) {
            NSString *dir = path.stringByResolvingSymlinksInPath;
            for (NSString *gitDir in _gitDirs) {
                if ([dir isEqualToString:gitDir] || [dir hasPrefix:[gitDir stringByAppendingString:@"/"]]) {
                    [_discoveryGitDirs addObject:path];
                    break;
                }
            }
        }
        _batchCanWalk |= needsWalk || [step isEqualToString:@"rescan"];
    }
}

- (void)beginOperation {
    @synchronized (self) {
        _walksBeforeOperation = Stat(@"walks");
        _discoveryGitDirs = [NSMutableSet new];
    }
}

- (NSDictionary *)result {
    @synchronized (self) {
        NSInteger walks = Stat(@"walks");
        // A request from setup or a preceding operation may start later. It can explain a walk only if its
        // own batch passed the filter. A request without such a batch fails even before its walk starts.
        return @{@"walks": @(walks - _walksBeforeOperation), @"walksSinceStart": @(walks - _walksBeforeWatch),
                 @"explainedRequests": @(_explained), @"unexplainedRequests": @(_unexplained),
                 @"discoveryGitDirs": [_discoveryGitDirs.allObjects sortedArrayUsingSelector:@selector(compare:)],
                 @"knownGitDirs": @(_gitDirs.count > 0)};
    }
}
@end

static WalkTrace *walkTrace;

static NSArray<NSString *> *StatusPaths(void) {
    @synchronized (statusPaths) { return [statusPaths.allObjects sortedArrayUsingSelector:@selector(compare:)]; }
}

static void ResetStatusPaths(void) {
    @synchronized (statusPaths) { [statusPaths removeAllObjects]; }
}

static void StartWatching(void) {
    // The main-thread entry point schedules the start and returns before any stream is running.
    dispatch_semaphore_t started = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [MMRepoIndex.shared startWatching];
        dispatch_semaphore_signal(started);
    });
    dispatch_semaphore_wait(started, DISPATCH_TIME_FOREVER);
}

/// Waits for the update passes that are marked now, and for those they queue, to finish.
static void Settle(void) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    [MMRepoIndex.shared updateFacts:^(NSUInteger ran) { dispatch_semaphore_signal(s); }];
    dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_SEC));
}

/// A full walk, then its update pass. Returns the seconds it took.
static double Scan(void) {
    double t0 = Now();
    NSInteger done = Stat(@"walksDone");
    [MMRepoIndex.shared refresh:nil];
    while (Stat(@"walksDone") <= done && Now() - t0 < 120) usleep(2000);
    Settle();
    return Now() - t0;
}

static MMWorktree *TreeAt(NSString *path) {
    NSString *p = path.stringByStandardizingPath;
    for (MMWorktree *w in MMRepoIndex.shared.worktrees) if ([w.path isEqualToString:p]) return w;
    return nil;
}

static NSDictionary *AllFacts(void) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (MMWorktree *w in MMRepoIndex.shared.worktrees) {
        MMGitFacts *g = [MMRepoIndex.shared factsFor:w wait:NO];
        out[w.path] = g ? g.json : NSNull.null;
    }
    return out;
}

static void Append(NSString *file, NSString *line) {
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:file];
    [h seekToEndOfFile];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

/// Poll cached facts without forcing a fresh git status, which would hide a missed watch event.
static double WaitForFacts(MMWorktree *w, double t0, double limit, BOOL (^ready)(MMGitFacts *)) {
    double deadline = t0 + MMTestTime(limit);
    while (w && Now() < deadline) {
        MMGitFacts *g = [MMRepoIndex.shared factsFor:w wait:NO];
        if (g && ready(g)) return Now() - t0;
        usleep(5000);
    }
    return -1;
}

static double UntilDirty(MMWorktree *w, NSInteger n, double t0, double limit) {
    return WaitForFacts(w, t0, limit, ^BOOL(MMGitFacts *g) { return g.dirty >= n; });
}

/// Wait for the live stream to report two fixture edits before measuring subsequent changes. On a busy Mac,
/// setup events can still be in flight after stream startup and can otherwise be counted in the measurement.
static BOOL WatchReady(MMWorktree *w) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    StartWatching();
    [ix flushEventsForTesting];
    Settle();
    MMGitFacts *before = [ix factsFor:w wait:NO];
    if (!before || before.untracked < 0) return NO;
    NSInteger untracked = before.untracked;
    NSString *marker = [w.path stringByAppendingPathComponent:[@"watch-ready-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![@"fixture\n" writeToFile:marker atomically:NO encoding:NSUTF8StringEncoding error:nil]) return NO;
    BOOL sawMarker = WaitForFacts(w, Now(), 10, ^BOOL(MMGitFacts *g) { return g.untracked == untracked + 1; }) >= 0;
    if (![NSFileManager.defaultManager removeItemAtPath:marker error:nil] || !sawMarker) return NO;
    BOOL sawRemoval = WaitForFacts(w, Now(), 10, ^BOOL(MMGitFacts *g) { return g.untracked == untracked; }) >= 0;
    [ix flushEventsForTesting];
    Settle();
    return sawRemoval;
}

static void Drain(void) {
    // The caches write their files 0.2 seconds after a change. The next launch reads those files.
    usleep(1000000);
}

static int Facts(NSString *root) {
    MMRepoIndex.shared.roots = @[root.stringByStandardizingPath];
    Scan();
    Drain();
    Print(@{@"facts": AllFacts(), @"stats": MMRepoIndex.shared.stats});
    return 0;
}

/// Issue #116: what each worktree's facts make of git's way back. The facts go to MMRemovalGitWhyNot as WorkForest's
/// RemovalFactsNow hands them over, and gitBack is "git gives back" or the reason git alone could not.
static int Keeps(NSString *root) {
    MMRepoIndex.shared.roots = @[root.stringByStandardizingPath];
    Scan();
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (MMWorktree *w in MMRepoIndex.shared.worktrees) {
        MMGitFacts *g = [MMRepoIndex.shared factsFor:w wait:NO];
        MMRemovalFacts *f = !g ? [MMRemovalFacts new]
            : [MMRemovalFacts worktreeKnown:YES merged:!w.isMain && g.merged != MMMergedNone upstreamGone:g.upstreamGone
                                      dirty:g.dirty untracked:g.untracked unpushed:g.unpushed stashes:g.stashes];
        f.upstreamUnknown = g.upstreamUnknown; f.upstreamNone = g && !g.upstream.length && !g.upstreamGone && !g.upstreamUnknown;
        NSString *no = MMRemovalGitWhyNot(f);
        NSMutableDictionary *j = [(g ? g.json : @{}) mutableCopy];
        j[@"gitBack"] = no ?: @"git gives back";
        j[@"indexBranch"] = w.branch ?: NSNull.null;
        out[w.path] = j;
    }
    Drain();
    Print(@{@"facts": out, @"stats": MMRepoIndex.shared.stats});
    return 0;
}

NSString *MMGitPatchIds(NSString *dir, NSArray<NSString *> *args, NSData *input, NSTimeInterval timeout, int *status);

static int Dirs(NSString *path) {
    Print(@{@"dirs": MMGitDirsOf(path.stringByStandardizingPath) ?: NSNull.null});
    return 0;
}

static int PatchFailure(NSString *path) {
    __block int status = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMGitPatchIds(path, @[@"rev-parse", @"--verify", @"refs/heads/fixture-absent"], nil, 5, &status);
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    Print(@{ @"status": @(status) });
    return 0;
}

/// Off main, in path, a partial clone that lacks blob: MMGitEnvironment's GIT_NO_LAZY_FETCH, MMGitScanOptions for
/// MMGitPath, and the status of MMGit reading blob and of MMGitPatchIds diffing base and head, which needs blob.
static int Lazy(NSString *path, NSString *blob, NSString *base, NSString *head) {
    __block NSDictionary *j = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int cat = -1, ids = -1;
        NSString *catOut = MMGit(path, @[@"cat-file", @"-p", blob], 30, &cat);
        NSString *idsOut = MMGitPatchIds(path, @[@"diff", @"--no-color", @"--no-ext-diff", @"--no-renames", base, head, @"--"],
                                         nil, 30, &ids);
        j = @{ @"env": MMGitEnvironment()[@"GIT_NO_LAZY_FETCH"] ?: NSNull.null, @"options": MMGitScanOptions(MMGitPath()) ?: @[],
               @"cat": @(cat), @"catOut": catOut ?: NSNull.null, @"ids": @(ids), @"idsOut": idsOut ?: NSNull.null };
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    Print(j);
    return 0;
}

static int LostGitfile(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root];
    Scan();
    MMWorktree *w = TreeAt(path);
    NSDictionary *dirs = MMGitDirsOf(path);
    if (!w || !dirs) return 2;
    MMGitFacts *before = [ix factsFor:w wait:NO];
    NSString *lock = [dirs[@"gitDir"] stringByAppendingPathComponent:@"locked"];
    if (mkfifo(lock.fileSystemRepresentation, 0600) != 0) return 2;
    MMWorktree *locked = MMWorktreeFresh(w);
    unlink(lock.fileSystemRepresentation);
    NSString *dotgit = [path stringByAppendingPathComponent:@".git"];
    if (![NSFileManager.defaultManager moveItemAtPath:dotgit toPath:[dotgit stringByAppendingString:@".saved"] error:nil]) return 2;
    __block MMGitFacts *after;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        after = [ix factsFor:w wait:YES];
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    Print(@{ @"before": @((BOOL)(before.head != nil)), @"after": @((BOOL)(after != nil)), @"locked": @(locked.locked),
             @"reason": locked.lockReason ?: NSNull.null });
    return 0;
}

/// Issue #318: a fresh read of path while its git dir is replaced at step, read, status or write. how "gitfile" renames
/// other's .git file over path's, as a tool that re-creates a worktree would; "admin" puts a copy of path's own admin
/// dir where it was, the same text with another inode; "swapback" moves path's .git aside for a copy of other's at
/// step and renames it back at write, so a check before and after git sees the same file. unpinned is what git status
/// with no pin says while other's .git is in place. The walk the fresh read asks for waits on the repos queue until
/// the facts kept for path are read, so nothing but the fresh read can have changed them.
static int Replaced(NSString *root, NSString *path, NSString *step, NSString *how, NSString *other) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path);
    NSDictionary *dirs = MMGitDirsOf(w.path);
    MMGitFacts *before = [ix factsFor:w wait:NO];
    if (!w || !dirs || !before) return 2;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dotgit = [w.path stringByAppendingPathComponent:@".git"], *next = [dotgit stringByAppendingString:@".next"];
    NSString *aside = [w.path stringByAppendingString:@".git-aside"];   // beside the folder, so git status never sees it
    BOOL back = [how isEqualToString:@"swapback"];
    __block BOOL landed = NO, swapped = NO, restored = NO;
    __block NSDictionary *unpinned = nil;
    MMRepoIndexTestStep = ^(NSString *at, NSString *p) {
        if (!MMGitOnFreshRead() || ![p isEqualToString:w.path]) return;
        if (back && swapped && !restored && [at isEqualToString:@"write"]) {
            restored = rename(aside.fileSystemRepresentation, dotgit.fileSystemRepresentation) == 0;
            return;
        }
        if (landed || ![at isEqualToString:step]) return;
        landed = YES;
        if (back) {
            swapped = rename(dotgit.fileSystemRepresentation, aside.fileSystemRepresentation) == 0 &&
                      [fm copyItemAtPath:[other stringByAppendingPathComponent:@".git"] toPath:next error:nil] &&
                      rename(next.fileSystemRepresentation, dotgit.fileSystemRepresentation) == 0;
            if (swapped) unpinned = MMGitStatusOf(w.path, nil, nil);
        } else if ([how isEqualToString:@"gitfile"]) {
            swapped = [fm copyItemAtPath:[other stringByAppendingPathComponent:@".git"] toPath:next error:nil] &&
                      rename(next.fileSystemRepresentation, dotgit.fileSystemRepresentation) == 0;
        } else {
            NSString *admin = dirs[@"gitDir"], *copy = [admin stringByAppendingString:@".copy"];
            swapped = [fm copyItemAtPath:admin toPath:copy error:nil] &&
                      [fm moveItemAtPath:admin toPath:[admin stringByAppendingString:@".old"] error:nil] &&
                      rename(copy.fileSystemRepresentation, admin.fileSystemRepresentation) == 0;
        }
    };
    dispatch_semaphore_t gate = dispatch_semaphore_create(0), s = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"repos", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSInteger walks = Stat(@"walksDone");
    __block MMGitFacts *g = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ g = [ix factsFor:w wait:YES]; dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    MMRepoIndexTestStep = nil;
    MMGitFacts *kept = [ix factsFor:w wait:NO];
    NSInteger unverified = Stat(@"freshUnverified");
    dispatch_semaphore_signal(gate);
    double t0 = Now();
    while (unverified && Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);
    Settle();
    Drain();
    Print(@{@"landed": @((BOOL)(landed && swapped)), @"restored": @((BOOL)restored), @"fresh": g ? g.json : NSNull.null,
            @"unverified": @(unverified), @"walked": @((BOOL)(Stat(@"walksDone") > walks)),
            @"keptSame": @((BOOL)[kept.json isEqual:before.json]), @"unpinned": unpinned ?: NSNull.null});
    return 0;
}

/// Issue #318, F10: the counts a walk's update pass gets from git with no pin, and the counts a fresh read gets from
/// git pinned with GIT_DIR and GIT_WORK_TREE. An includeIf "gitdir:" must match both the same.
static int Pinned(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path);
    MMGitFacts *walk = [ix factsFor:w wait:NO];
    if (!w || !walk) return 2;
    __block MMGitFacts *g = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ g = [ix factsFor:w wait:YES]; dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    Drain();
    Print(@{@"walk": [NSString stringWithFormat:@"%ld|%ld", (long)walk.dirty, (long)walk.untracked],
            @"fresh": g ? [NSString stringWithFormat:@"%ld|%ld", (long)g.dirty, (long)g.untracked] : NSNull.null,
            @"unverified": @(Stat(@"freshUnverified"))});
    return 0;
}

static int Fresh(NSString *path) {
    MMWorktree *w = [MMRepoIndex.shared worktreeAt:path];
    __block MMGitFacts *g = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ g = [MMRepoIndex.shared factsFor:w wait:YES]; dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    MMGitFacts *onMain = [MMRepoIndex.shared factsFor:w wait:YES];
    int st = 0;
    NSString *gitOnMain = MMGit(path, @[@"rev-parse", @"HEAD"], 5, &st);
    Drain();
    Print(@{@"fresh": g ? g.json : NSNull.null, @"waitOnMain": onMain ? @"facts" : @"nil",
            @"gitOnMain": gitOnMain ?: @"nil", @"gitOnMainStatus": @(st), @"stats": MMRepoIndex.shared.stats});
    return 0;
}

static int Watch(NSString *root, NSString *file, NSString *other) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = [ix worktreeAt:file], *o = [ix worktreeAt:other];
    walkTrace = [[WalkTrace alloc] initWithWorktree:w.path];
    BOOL ready = WatchReady(w);
    __block NSDictionary *sizeBefore = nil;
    dispatch_semaphore_t sized = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{   // wait YES never runs on main
        sizeBefore = [ix sizeFor:w wait:YES];
        [ix sizeFor:o wait:YES];
        dispatch_semaphore_signal(sized);
    });
    dispatch_semaphore_wait(sized, DISPATCH_TIME_FOREVER);
    ResetStatusPaths();
    NSInteger dirty = [ix factsFor:w wait:NO].dirty;
    NSDictionary<NSString *, NSNumber *> *before = ix.stats;
    double t0 = Now();
    Append(file, @"one more line\n");
    double took = UntilDirty(w, dirty + 1, t0, 10);
    [ix flushEventsForTesting];
    Settle();
    NSInteger dirtyAfter = [ix factsFor:w wait:NO].dirty;
    NSArray *changedPaths = StatusPaths();
    NSDictionary<NSString *, NSNumber *> *after = ix.stats;
    NSInteger walks = after[@"sizeWalks"].integerValue;
    NSDictionary *staleSize = [ix sizeFor:w wait:NO];   // the old size now, a walk queued
    [ix sizeFor:o wait:NO];                              // still fresh: no walk
    NSInteger walksAfter = Stat(@"sizeWalks");
    // git add writes the worktree's index in its git dir: its fingerprint moves, and no walk starts.
    NSDictionary<NSString *, NSNumber *> *beforeAdd = ix.stats;
    ResetStatusPaths();
    [walkTrace beginOperation];
    dispatch_semaphore_t added = dispatch_semaphore_create(0);
    __block int addStatus;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMGit(w.path, @[@"add", file.lastPathComponent], 10, &addStatus);
        dispatch_semaphore_signal(added);
    });
    dispatch_semaphore_wait(added, DISPATCH_TIME_FOREVER);
    double addDeadline = Now() + MMTestTime(10);
    while (addStatus == 0 && Stat(@"statusRuns") == beforeAdd[@"statusRuns"].integerValue && Now() < addDeadline)
        usleep(5000);
    [ix flushEventsForTesting];
    [ix stopWatching];
    Settle();
    Drain();
    Print(@{@"watchReady": @(ready), @"seconds": @(took), @"dirtyBefore": @(dirty), @"dirtyAfter": @(dirtyAfter),
            @"statusPaths": changedPaths, @"changedPath": w.path ?: NSNull.null,
            @"statusRuns": @(after[@"statusRuns"].integerValue - before[@"statusRuns"].integerValue),
            @"historyRuns": @(after[@"historyRuns"].integerValue - before[@"historyRuns"].integerValue),
            @"otherDirty": @([ix factsFor:o wait:NO].dirty),
            @"sizeFiles": sizeBefore[@"files"] ?: @(-1), @"staleSizeFiles": staleSize[@"files"] ?: @(-1),
            @"sizeWalksQueued": @(walksAfter - walks),
            @"addStatus": @(addStatus), @"addStatusPaths": StatusPaths(), @"addWalks": [walkTrace result]});
    return 0;
}

static int Bench(NSString *root, NSString *file, NSString *repo) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    NSMutableDictionary *out = [NSMutableDictionary new];
    double c0 = CPU();
    out[@"coldSeconds"] = @(Scan());
    out[@"coldCPU"] = @(CPU() - c0);
    out[@"worktrees"] = @(ix.worktrees.count);
    out[@"coldStats"] = ix.stats;
    NSInteger known = 0;
    for (MMWorktree *w in ix.worktrees) if ([ix factsFor:w wait:NO]) known++;
    out[@"withFacts"] = @(known);

    // Warm: a full walk that reads every fingerprint again and runs git for none.
    NSDictionary<NSString *, NSNumber *> *s0 = ix.stats;
    c0 = CPU();
    out[@"warmFullSeconds"] = @(Scan());
    out[@"warmFullCPU"] = @(CPU() - c0);
    out[@"warmFullGitRuns"] = @(ix.stats[@"gitRuns"].integerValue - s0[@"gitRuns"].integerValue);
    out[@"warmFullChecked"] = @(ix.stats[@"fingerprintReads"].integerValue - s0[@"fingerprintReads"].integerValue);

    // Warm: one file changes. FSEvents marks its worktree, and git runs for it alone.
    MMWorktree *w = [ix worktreeAt:file];
    out[@"watchReady"] = @(WatchReady(w));
    ResetStatusPaths();
    NSInteger dirty = [ix factsFor:w wait:NO].dirty;
    s0 = ix.stats;
    c0 = CPU();
    double t0 = Now();
    Append(file, @"bench change\n");
    double changed = UntilDirty(w, dirty + 1, t0, 10);
    out[@"changeSeconds"] = @(changed);
    double deadline = t0 + MMTestTime(10);
    while (changed >= 0 && Stat(@"updates") == s0[@"updates"].integerValue && Now() < deadline) usleep(5000);
    [ix stopWatching];
    out[@"changePassMs"] = ix.stats[@"lastUpdateMs"];
    Settle();
    out[@"changeCPU"] = @(CPU() - c0);
    out[@"changeStatusPaths"] = StatusPaths();
    out[@"changedPath"] = w.path ?: NSNull.null;
    out[@"changeHistories"] = @(Stat(@"historyRuns") - s0[@"historyRuns"].integerValue);
    out[@"changeGitRuns"] = @(ix.stats[@"gitRuns"].integerValue - s0[@"gitRuns"].integerValue);

    // The default branch of one repo gains a commit: its worktrees' histories run again, with one new patch id.
    s0 = ix.stats;
    int st = 0;
    __block NSString *made = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [@"default moved\n" writeToFile:[repo stringByAppendingPathComponent:@"moved.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        int s1 = 0;
        MMGit(repo, @[@"add", @"moved.txt"], 10, &s1);
        made = MMGit(repo, @[@"-c", @"user.name=fixture", @"-c", @"user.email=fixture@example.invalid", @"commit", @"-q", @"-m", @"moved"], 10, &s1);
        dispatch_semaphore_signal(sem);
    });
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    (void)st; (void)made;
    c0 = CPU();
    t0 = Now();
    [ix invalidate:[NSSet setWithObject:[repo stringByAppendingPathComponent:@".git"]] subtrees:NO];
    Settle();
    out[@"defaultMovedSeconds"] = @(Now() - t0);
    out[@"defaultMovedCPU"] = @(CPU() - c0);
    out[@"defaultMovedHistories"] = @(ix.stats[@"historyRuns"].integerValue - s0[@"historyRuns"].integerValue);
    out[@"defaultMovedPatchIds"] = @(ix.stats[@"patchIdsComputed"].integerValue - s0[@"patchIdsComputed"].integerValue);
    out[@"defaultMovedSquashChecks"] = @(ix.stats[@"squashChecks"].integerValue - s0[@"squashChecks"].integerValue);
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    out[@"peakRSSMB"] = @(ru.ru_maxrss / 1048576.0);
    NSMutableDictionary *kinds = [NSMutableDictionary new];
    for (MMWorktree *x in ix.worktrees) {
        NSString *k = [ix factsFor:x wait:NO].json[@"merged"] ?: @"unknown";
        kinds[k] = @([kinds[k] integerValue] + 1);
    }
    out[@"merged"] = kinds;
    Drain();
    Print(out);
    return 0;
}

static int RestartA(NSString *root) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    StartWatching();
    Scan();
    [ix flushEventsForTesting];
    [ix stopWatching];
    Settle();
    [ix saveCaches];
    return 0;
}

/// FSEvents can include setup writes that only reached the journal after the first watch saved its cursor.
/// A rerun in another checkout needs its own file event or an explicit subtree rescan covering that checkout.
static NSArray<NSString *> *UnexplainedReplayStatuses(MMWorktree *changed) {
    NSMutableArray<NSString *> *unexpected = [NSMutableArray new];
    for (NSString *path in StatusPaths()) {
        if ([path isEqualToString:changed.path]) continue;
        NSString *real = path.stringByResolvingSymlinksInPath;
        NSString *prefix = [real stringByAppendingString:@"/"];
        NSString *gitDir = [real stringByAppendingString:@"/.git"];
        NSString *gitPrefix = [gitDir stringByAppendingString:@"/"];
        BOOL covered = NO;
        for (NSString *dir in replayDirs) {
            if ([dir isEqualToString:real] || ([dir hasPrefix:prefix] && ![dir isEqualToString:gitDir] && ![dir hasPrefix:gitPrefix])) {
                covered = YES;
                break;
            }
        }
        for (NSString *dir in replayRescans)
            if ([real isEqualToString:dir] || [real hasPrefix:[dir stringByAppendingString:@"/"]]) { covered = YES; break; }
        if (!covered) [unexpected addObject:path];
    }
    return unexpected;
}

static int RestartB(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    replayDirs = [NSMutableSet new];
    replayRescans = [NSMutableSet new];
    probe = [NSMutableArray new]; probe0 = Now();
    [MMFolderWatch setPassedOnForTesting:^(NSString *d, FSEventStreamEventId eid, FSEventStreamEventFlags f) {
        Probe([NSString stringWithFormat:@"fsevent id=%llu flags=0x%x", eid, (unsigned)f], d);
    }];
    StartWatching();   // replays from each root's saved event id
    Scan();
    [ix flushEventsForTesting];
    MMWorktree *w = TreeAt(path);
    UntilDirty(w, 1, Now(), 10);
    [ix stopWatching];
    Settle();
    NSDictionary *g = [ix factsFor:w wait:NO].json;
    Drain();
    Print(@{@"stats": ix.stats, @"facts": g ?: NSNull.null, @"worktrees": @(ix.worktrees.count),
            @"statusPaths": StatusPaths(), @"unexpectedStatusPaths": UnexplainedReplayStatuses(w),
            @"probe": probe, @"changedPath": w.path ?: NSNull.null});
    return 0;
}

/// A restart whose replay brings one change in two batches, both before the update pass has answered the first. FSEvents
/// decides how it splits a replay, so this hands them over itself and holds the git queue until both have landed.
static int RestartTwice(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"git", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSSet *changed = [NSSet setWithObject:path.stringByStandardizingPath];
    for (int i = 0; i < 2; i++) [ix invalidate:changed subtrees:NO];
    NSInteger walks = Stat(@"walksDone");
    [ix refresh:nil];
    double t0 = Now();
    while (Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);
    NSInteger held = Stat(@"statusRuns");
    dispatch_semaphore_signal(gate);
    Settle();
    NSDictionary *g = [ix factsFor:TreeAt(path) wait:NO].json;
    Drain();
    Print(@{@"stats": ix.stats, @"facts": g ?: NSNull.null, @"runsHeld": @(held)});
    return 0;
}

/// Issue #84: a change to w that lands while an update pass is at that worktree, as the stream's callback would
/// bring it. Returns how many times git status ran, or -1 when the pass never came to the step.
static NSInteger LandAt(NSString *step, MMWorktree *w, void (^startPass)(void)) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    NSSet *changed = [NSSet setWithObject:w.path];
    NSInteger before = Stat(@"statusRuns");
    __block BOOL landed = NO;
    MMRepoIndexTestStep = ^(NSString *at, NSString *path) {
        if (landed || ![at isEqualToString:step] || ![path isEqualToString:w.path]) return;
        landed = YES;
        [ix invalidate:changed subtrees:NO];
    };
    startPass();
    Settle();
    Settle();   // the pass the landed change queued started after the first wait, so a second wait covers it
    MMRepoIndexTestStep = nil;
    return landed ? Stat(@"statusRuns") - before : -1;
}

static int MidPass(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path);
    // A walk's pass reads the worktree's fingerprints and runs no git. The change lands before the pass reads the
    // cached status, so the pass itself answers it: one git status.
    NSInteger histories = Stat(@"historyRuns");
    NSInteger beforeRead = LandAt(@"read", w, ^{ Scan(); });
    // A first change makes the pass run git status. A second one lands after git ran, so the answer may be older
    // than it: one git status for each. Neither moved a ref, so neither reads history.
    NSInteger afterGit = LandAt(@"write", w, ^{ [ix invalidate:[NSSet setWithObject:w.path] subtrees:NO]; });
    Drain();
    Print(@{@"beforeRead": @(beforeRead), @"afterGit": @(afterGit), @"histories": @(Stat(@"historyRuns") - histories)});
    return 0;
}

/// Off main, as every git run must be.
static void GitOff(NSString *dir, NSArray *args) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ MMGit(dir, args, 10, NULL); dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
}

/// A branch switch and a lock in one worktree, with FSEvents on: how long until the index's worktree shows each,
/// and whether each real operation starts a discovery walk without an event that calls for one.
static int Moves(NSString *root, NSString *path, NSString *branch) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    walkTrace = [[WalkTrace alloc] initWithWorktree:path];
    StartWatching();
    [ix flushEventsForTesting];
    [walkTrace beginOperation];
    double t0 = Now(), branchAt = -1, lockAt = -1;
    GitOff(path, @[@"checkout", @"-q", @"-b", branch]);
    while (Now() - t0 < MMTestTime(10)) {
        MMWorktree *w = TreeAt(path);
        if ([w.branch isEqualToString:branch] && [[ix factsFor:w wait:NO].branch isEqualToString:branch]) {
            branchAt = Now() - t0;
            break;
        }
        usleep(5000);
    }
    [ix flushEventsForTesting];
    NSDictionary *branchWalks = [walkTrace result];
    [walkTrace beginOperation];
    double t1 = Now();
    GitOff(path, @[@"worktree", @"lock", @"--reason", @"fixture", path]);
    while (Now() - t1 < MMTestTime(10)) {
        if (TreeAt(path).locked) { lockAt = Now() - t1; break; }
        usleep(5000);
    }
    [ix flushEventsForTesting];
    [ix stopWatching];
    Drain();
    Print(@{@"branchSeconds": @(branchAt), @"lockSeconds": @(lockAt),
            @"branchWalks": branchWalks, @"lockWalks": [walkTrace result],
            @"branch": TreeAt(path).branch ?: NSNull.null, @"factsBranch": [ix factsFor:TreeAt(path) wait:NO].branch ?: NSNull.null});
    return 0;
}

/// Issue #101: a walk of roots, colon separated, then a new file in the folder of file, which the stream names by its
/// resolved path, handed to invalidate: as the stream's callback would. The checkouts the index holds, and those whose
/// untracked count grew by the one file.
static int Linked(NSString *roots, NSString *file) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    NSMutableArray *rs = [NSMutableArray new];
    for (NSString *r in [roots componentsSeparatedByString:@":"]) [rs addObject:r.stringByStandardizingPath];
    ix.roots = rs;
    Scan();
    MMWorktree *w = [ix worktreeAt:file];
    NSMutableDictionary *before = [NSMutableDictionary new], *after = [NSMutableDictionary new];
    for (MMWorktree *x in ix.worktrees) before[x.path] = @([ix factsFor:x wait:NO].untracked);
    char real[PATH_MAX];
    NSString *dir = realpath(file.stringByDeletingLastPathComponent.fileSystemRepresentation, real) ? @(real) : nil;
    [@"new\n" writeToFile:[dir stringByAppendingFormat:@"/new-%d.txt", getpid()] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [ix invalidate:[NSSet setWithObject:dir] subtrees:NO];
    Settle();
    NSMutableArray *paths = [NSMutableArray new], *grew = [NSMutableArray new];
    for (MMWorktree *x in ix.worktrees) {
        [paths addObject:x.path];
        after[x.path] = @([ix factsFor:x wait:NO].untracked);
        if ([after[x.path] integerValue] == [before[x.path] integerValue] + 1) [grew addObject:x.path];
    }
    Drain();
    Print(@{@"worktrees": [paths sortedArrayUsingSelector:@selector(compare:)], @"at": w.path ?: NSNull.null,
            @"grew": [grew sortedArrayUsingSelector:@selector(compare:)]});
    return 0;
}

/// Issue #122: a walk of root, a link to a folder with a checkout name (r unless given), then the link pointed at to,
/// which holds another checkout of that name. A full drop, as a stream's rescan gives, reads the checkout again by the
/// path the walk kept: its resolved path follows the link, and its repo and kind come from the new folder's git dirs.
/// A new file in the new folder, handed over by its resolved folder as the stream names it, then reaches the
/// checkout's status, all before the next walk.
static int Retarget(NSString *root, NSString *to, NSString *name) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    root = root.stringByStandardizingPath;
    ix.roots = @[root];
    Scan();
    NSString *kept = [root stringByAppendingPathComponent:name];
    MMWorktree *was = TreeAt(kept);
    NSString *before = was.realPath;
    NSInteger walks = Stat(@"walksDone");
    BOOL moved = unlink(root.fileSystemRepresentation) == 0 && symlink(to.fileSystemRepresentation, root.fileSystemRepresentation) == 0;
    [ix invalidate:nil subtrees:NO];
    Settle();
    MMWorktree *w = TreeAt(kept);
    NSInteger had = w ? [ix factsFor:w wait:NO].untracked : -1;
    char real[PATH_MAX];
    NSString *dir = realpath([to stringByAppendingPathComponent:name].fileSystemRepresentation, real) ? @(real) : @"";
    // A process or finding in the new folder, named resolved, is held by the checkout the walk kept.
    NSString *after = w.realPath, *at = [ix worktreeAt:[dir stringByAppendingPathComponent:@"a.txt"]].path;
    [@"new\n" writeToFile:[dir stringByAppendingFormat:@"/new-%d.txt", getpid()] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [ix invalidate:[NSSet setWithObject:dir] subtrees:NO];
    Settle();
    MMWorktree *now = TreeAt(kept);
    MMGitFacts *g = now ? [ix factsFor:now wait:NO] : nil;
    NSInteger has = g ? g.untracked : -1;
    Drain();
    // What kind of checkout each is, and whether its history calls it merged, which a main checkout never is.
    Print(@{@"moved": @(moved), @"before": before ?: NSNull.null, @"after": after ?: NSNull.null, @"at": at ?: NSNull.null,
            @"grew": @(has - had), @"walks": @(Stat(@"walksDone") - walks),
            @"wasMain": @(was.isMain), @"wasRepo": was.repo ?: NSNull.null, @"isMain": @(now.isMain), @"repo": now.repo ?: NSNull.null,
            @"merged": !g ? @"unknown" : g.merged == MMMergedNone ? @"none" : @"merged"});
    return 0;
}

/// factsFor:wait:YES off main, as the removal check and the CLI call it.
static MMGitFacts *FreshOff(MMWorktree *w) {
    __block MMGitFacts *g = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ g = [MMRepoIndex.shared factsFor:w wait:YES]; dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    return g;
}

/// Issue #318, step 3: a walk of roots, colon separated, then path's checkout changed by how before a fresh read of it.
/// "readd" removes path's worktree and adds one of the repo at other at the same path, F3. "prune" removes the folder,
/// prunes and adds it again from its own repo on its own branch, so the admin dir is new at the same text, F6. "link"
/// points the root that is a link path lies under at the folder other, which holds another repo's checkout of the
/// same name, F8. Each is a checkout git itself reads whole, back-pointer and all, so only the walk's identity tells.
/// The fresh read must answer unknown, keep the walk's facts for every name and ask for a walk, which waits on the
/// repos queue until they are read. Once that walk lists the new identity, a fresh read answers the new checkout.
static int Relisted(NSString *roots, NSString *path, NSString *how, NSString *other) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    NSMutableArray<NSString *> *rs = [NSMutableArray new];
    for (NSString *r in [roots componentsSeparatedByString:@":"]) [rs addObject:r.stringByStandardizingPath];
    ix.roots = rs;
    Scan();
    path = path.stringByStandardizingPath;
    MMWorktree *w = TreeAt(path);
    MMGitFacts *before = [ix factsFor:w wait:NO];
    if (!w || !before) return 2;
    NSMutableDictionary *othersBefore = [NSMutableDictionary new], *othersAfter = [NSMutableDictionary new];
    for (MMWorktree *x in ix.worktrees)
        if (![x.path isEqualToString:path]) othersBefore[x.path] = [ix factsFor:x wait:NO].json ?: NSNull.null;
    BOOL landed = NO;
    if ([how isEqualToString:@"readd"]) {
        GitOff(w.repo, @[@"worktree", @"remove", @"--force", path]);
        GitOff(other, @[@"worktree", @"add", @"-q", @"-b", @"relisted", path, @"main"]);
        landed = [MMGitDirsOf(path)[@"common"] hasPrefix:other.stringByStandardizingPath];
    } else if ([how isEqualToString:@"prune"]) {
        NSString *admin = MMGitDirsOf(path)[@"gitDir"];
        struct stat was, now;
        BOOL had = admin && stat(admin.fileSystemRepresentation, &was) == 0;
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        GitOff(w.repo, @[@"worktree", @"prune"]);
        GitOff(w.repo, @[@"worktree", @"add", @"-q", path, before.branch ?: @"HEAD"]);
        landed = had && [MMGitDirsOf(path)[@"gitDir"] isEqualToString:admin] && stat(admin.fileSystemRepresentation, &now) == 0 &&
                 now.st_ino != was.st_ino;
    } else if ([how isEqualToString:@"link"]) {
        for (NSString *r in rs) {
            struct stat st;
            if (![path hasPrefix:[r stringByAppendingString:@"/"]] || lstat(r.fileSystemRepresentation, &st) != 0 || !S_ISLNK(st.st_mode)) continue;
            landed = unlink(r.fileSystemRepresentation) == 0 && symlink(other.fileSystemRepresentation, r.fileSystemRepresentation) == 0;
            break;
        }
    }
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"repos", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSInteger walks = Stat(@"walksDone");
    MMGitFacts *g = FreshOff(w);
    MMGitFacts *kept = [ix factsFor:w wait:NO];
    for (MMWorktree *x in ix.worktrees)
        if (![x.path isEqualToString:path]) othersAfter[x.path] = [ix factsFor:x wait:NO].json ?: NSNull.null;
    NSInteger unverified = Stat(@"freshUnverified"), changed = Stat(@"freshChangedSinceWalk");
    dispatch_semaphore_signal(gate);
    double t0 = Now();
    while (Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);
    Settle();
    BOOL walked = Stat(@"walksDone") > walks;
    MMGitFacts *again = FreshOff(TreeAt(path) ?: w);
    Drain();
    Print(@{@"landed": @((BOOL)landed), @"fresh": g ? g.json : NSNull.null, @"unverified": @(unverified),
            @"changedSinceWalk": @(changed), @"keptSame": @((BOOL)[kept.json isEqual:before.json]),
            @"othersSame": @((BOOL)(othersBefore.count && [othersAfter isEqual:othersBefore])), @"walked": @((BOOL)walked),
            @"again": again ? again.json : NSNull.null, @"beforeHead": before.head ?: NSNull.null,
            @"unverifiedAfter": @(Stat(@"freshUnverified")), @"changedAfter": @(Stat(@"freshChangedSinceWalk"))});
    return 0;
}

/// Issue #318, section 4: each fresh read that answers unknown writes a row to the log, MMLogUnverifiedTable, and one
/// that answers writes none. A walk of root lists path and a fresh read answers it. Then git worktree prune and add at
/// the same path, a new admin dir with the same text, while the walk the first unknown asks for waits on the repos
/// queue: three fresh reads in a row answer unknown, changed since the walk, and write one row between them, counted
/// once SQLite commits it, so a caller that asks again and again cannot fill the log. Once that walk lists the new
/// admin dir, a fresh read answers and writes none. saveCaches waits for the queued rows, as a cold CLI run does before it ends.
static int Logged(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path.stringByStandardizingPath);
    MMGitFacts *known = w ? FreshOff(w) : nil;
    if (!known) return 2;
    NSInteger loggedKnown = Stat(@"unverifiedLogged");
    NSString *admin = MMGitDirsOf(w.path)[@"gitDir"];
    struct stat was, now;
    BOOL had = admin && stat(admin.fileSystemRepresentation, &was) == 0;
    [NSFileManager.defaultManager removeItemAtPath:w.path error:nil];
    GitOff(w.repo, @[@"worktree", @"prune"]);
    GitOff(w.repo, @[@"worktree", @"add", @"-q", w.path, known.branch ?: @"HEAD"]);
    BOOL landed = had && [MMGitDirsOf(w.path)[@"gitDir"] isEqualToString:admin] && stat(admin.fileSystemRepresentation, &now) == 0 &&
                  now.st_ino != was.st_ino;
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"repos", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSInteger walks = Stat(@"walksDone");
    NSMutableArray *unknown = [NSMutableArray new];
    for (int i = 0; i < 3; i++) [unknown addObject:FreshOff(w) ? @"facts" : @"nil"];
    NSInteger unverified = Stat(@"freshUnverified"), changed = Stat(@"freshChangedSinceWalk");
    double t0 = Now();   // unverifiedLogged counts a row once SQLite commits it, on the row's own queue
    while (Stat(@"unverifiedLogged") <= loggedKnown && Now() - t0 < 30) usleep(2000);
    NSInteger logged = Stat(@"unverifiedLogged");
    dispatch_semaphore_signal(gate);
    t0 = Now();
    while (Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);
    Settle();
    MMGitFacts *again = FreshOff(TreeAt(w.path) ?: w);
    [ix saveCaches];
    NSMutableArray *rows = [NSMutableArray new];
    for (MMLogEntry *e in [MMLog.shared latest:MMLogUnverifiedTable expert:nil subject:w.path since:nil limit:100])
        [rows addObject:[NSString stringWithFormat:@"%@|%@|%@|%@|%@", e.expert, e.state, e.body[@"why"],
                         [e.body[@"path"] isEqual:w.path] ? @"name" : e.body[@"path"],
                         [[e.body.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]]];
    Drain();
    Print(@{@"landed": @((BOOL)landed), @"known": known.branch ?: NSNull.null, @"loggedKnown": @(loggedKnown),
            @"unknown": [unknown componentsJoinedByString:@","], @"unverified": @(unverified), @"changedSinceWalk": @(changed),
            @"logged": @(logged), @"again": again.branch ?: NSNull.null, @"loggedAfter": @(Stat(@"unverifiedLogged")),
            @"rows": rows});
    return 0;
}

/// Issue #318: a walk of root lists path, then a fresh read of it, a second walk and one more fresh read. The walk reads
/// path's .git as the fresh read does, so the identity it lists is the one the fresh read finds: neither fresh read may
/// come back changed since the walk, which would ask for a walk that lists the same identity again.
static int Walked(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path);
    MMGitFacts *walk = [ix factsFor:w wait:NO];
    if (!w || !walk) return 2;
    MMGitFacts *g = FreshOff(w);
    NSInteger unverified = Stat(@"freshUnverified"), changed = Stat(@"freshChangedSinceWalk");
    Scan();
    MMGitFacts *again = FreshOff(TreeAt(path) ?: w);
    Drain();
    Print(@{@"listedRepo": w.repo ?: NSNull.null, @"walk": walk.json, @"fresh": g ? g.json : NSNull.null,
            @"unverified": @(unverified), @"changedSinceWalk": @(changed), @"again": again ? again.json : NSNull.null,
            @"unverifiedAfter": @(Stat(@"freshUnverified")), @"changedAfter": @(Stat(@"freshChangedSinceWalk"))});
    return 0;
}

/// Issue #318, step 4, F7: a walk of roots, colon separated, that reach one folder under several names, such as a root
/// that is a link and the firmlink form /System/Volumes/Data of another. Every name of path's folder must map to one
/// key and read one facts object. A file lands in the folder with no update pass to see it, then a fresh read through
/// the name fresh runs git status once, and every name reads its answer, from the index and through withFreshGit:of:.
/// The facts withFreshGit:of: gives must hold the very same names, each once: none added, dropped, doubled or swapped
/// for the name the read went through.
static int Aliased(NSString *roots, NSString *path, NSString *fresh) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    NSMutableArray<NSString *> *rs = [NSMutableArray new];
    for (NSString *r in [roots componentsSeparatedByString:@":"]) [rs addObject:r.stringByStandardizingPath];
    ix.roots = rs;
    Scan();
    MMWorktree *w = TreeAt(path), *f = TreeAt(fresh);
    if (!w.key.length || !f) return 2;
    NSMutableArray<MMWorktree *> *names = [NSMutableArray new];
    NSMutableDictionary<NSString *, MMGitFacts *> *git = [NSMutableDictionary new];
    NSMutableSet *objects = [NSMutableSet new];
    for (MMWorktree *x in ix.worktrees) {
        MMGitFacts *g = [ix factsFor:x wait:NO];
        if (g) git[x.path] = g;
        if (![x.key isEqualToString:w.key]) continue;
        [names addObject:x];
        [objects addObject:[NSValue valueWithNonretainedObject:g]];
    }
    NSInteger untracked = [ix factsFor:w wait:NO].untracked;
    MMFacts *facts = [MMFacts generation:1 sample:nil power:nil agents:@[] sessions:@[] worktrees:ix.worktrees clutter:@[] git:git];
    [@"new\n" writeToFile:[path stringByAppendingFormat:@"/aliased-%d.txt", getpid()] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSInteger runs = Stat(@"statusRuns");
    MMGitFacts *g = FreshOff(f);
    runs = Stat(@"statusRuns") - runs;
    MMFacts *handed = [facts withFreshGit:g of:f];
    NSInteger seen = 0;
    for (MMWorktree *x in names) if ([ix factsFor:x wait:NO] == g) seen++;
    // Every entry of handed by its path, in order, and the paths of those that read the fresh answer.
    NSMutableArray<NSString *> *before = [NSMutableArray new], *after = [NSMutableArray new], *reached = [NSMutableArray new];
    for (MMWorktree *x in facts.worktrees) [before addObject:x.path];
    for (MMWorktree *x in handed.worktrees) {
        [after addObject:x.path];
        if ([handed gitFor:x] == g) [reached addObject:x.path];
    }
    [ix saveCaches];
    NSArray *listed = [[names valueForKey:@"path"] sortedArrayUsingSelector:@selector(compare:)];
    Print(@{@"names": listed, @"namesUnique": @((BOOL)([NSSet setWithArray:listed].count == listed.count)), @"objects": @(objects.count),
            @"fresh": g ? @(g.untracked - untracked) : NSNull.null, @"statusRuns": @(runs), @"seen": @(seen),
            @"reached": [reached sortedArrayUsingSelector:@selector(compare:)], @"samePaths": @((BOOL)[after isEqualToArray:before]),
            @"handedUnique": @((BOOL)([NSSet setWithArray:after].count == after.count)), @"unverified": @(Stat(@"freshUnverified"))});
    return 0;
}

@interface MMRepoIndex (Keyed)
- (void)dropStatus:(MMWorktree *)w;
@end

/// Two names of one folder, path and other, share its status under one folder key. A fresh read through other is at
/// write, after its git status ran, when a new file lands and its status is dropped through path alone, as a stream
/// that names only path's form would. A fresh read through path then runs git status and keeps the new count. The read
/// through other must keep nothing over it: every name shows the new file, after the next walk and pass too.
static int Keyed(NSString *roots, NSString *path, NSString *other) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    NSMutableArray<NSString *> *rs = [NSMutableArray new];
    for (NSString *r in [roots componentsSeparatedByString:@":"]) [rs addObject:r.stringByStandardizingPath];
    ix.roots = rs;
    Scan();
    MMWorktree *w = TreeAt(path), *f = TreeAt(other);
    if (!w.key.length || ![w.key isEqualToString:f.key] || [w.path isEqualToString:f.path]) return 2;
    NSInteger before = [ix factsFor:w wait:NO].untracked;
    __block BOOL landed = NO;
    __block MMGitFacts *first = nil;
    MMRepoIndexTestStep = ^(NSString *at, NSString *p) {
        if (landed || !MMGitOnFreshRead() || ![at isEqualToString:@"write"] || ![p isEqualToString:f.path]) return;
        landed = YES;
        [@"new\n" writeToFile:[w.path stringByAppendingFormat:@"/keyed-%d.txt", getpid()] atomically:NO
                    encoding:NSUTF8StringEncoding error:nil];
        [ix dropStatus:w];
        first = [ix factsFor:w wait:YES];   // on the fresh read's queue, so it runs here, before other's read goes on
    };
    // The walk the unknown read asks for waits on the repos queue until the step hook is cleared, so none of its
    // passes reads the hook while it changes.
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"repos", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSInteger walks = Stat(@"walksDone");
    MMGitFacts *second = FreshOff(f);
    MMRepoIndexTestStep = nil;
    dispatch_semaphore_signal(gate);
    double t0 = Now();
    while (!second && Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);   // the walk an unknown read asks for
    Settle();
    MMGitFacts *gw = [ix factsFor:w wait:NO], *gf = [ix factsFor:f wait:NO];
    Drain();
    Print(@{@"landed": @((BOOL)landed), @"first": first ? @(first.untracked - before) : NSNull.null,
            @"second": second ? @(second.untracked - before) : NSNull.null,
            @"path": gw ? @(gw.untracked - before) : NSNull.null, @"other": gf ? @(gf.untracked - before) : NSNull.null});
    return 0;
}

/// Issue #318, step 4, F9: a launch after an earlier one cached path's facts. The walk ends while the git queue is held,
/// so what path shows comes from the cache alone. Then the update pass runs, and path shows what it reads.
static int Saved(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    dispatch_async(MMQueue(@"core", @"git", QOS_CLASS_UTILITY), ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
    NSInteger walks = Stat(@"walksDone");
    [ix refresh:nil];
    double t0 = Now();
    while (Stat(@"walksDone") <= walks && Now() - t0 < 120) usleep(2000);
    MMWorktree *w = TreeAt(path);
    MMGitFacts *shown = w ? [ix factsFor:w wait:NO] : nil;
    NSInteger runs = Stat(@"statusRuns");
    dispatch_semaphore_signal(gate);
    Settle();
    MMGitFacts *after = w ? [ix factsFor:w wait:NO] : nil;
    Drain();
    Print(@{@"listed": @((BOOL)(w != nil)), @"shown": shown ? shown.json : NSNull.null, @"runsHeld": @(runs),
            @"after": after ? after.json : NSNull.null, @"statusRuns": @(Stat(@"statusRuns"))});
    return 0;
}

/// Issue #318, step 5, F11: a walk of root, a fresh read of path, path's checkout changed by how, then the removal with
/// the identity that read answered for, as WorkForest's Remove runs it: a pending record, a git bundle, and
/// MMWorktreeRemove off main. "none" changes nothing, and the removal goes through. "gitfile" writes path's .git again
/// beside it and renames it over, the same text naming the same admin dir, so only its inode tells. "prune" removes the
/// folder, prunes and adds it again on its own branch, a new admin dir at the same text, as in F6. Each leaves a clean
/// checkout git reads whole, at the same HEAD and branch, so every check before step 5 lets it go. The removal must
/// refuse and keep it, and the staging must put it back where it was.
static int Removed(NSString *root, NSString *path, NSString *how) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    MMWorktree *w = TreeAt(path);
    if (!w || !w.repo.length) return 2;
    MMGitFacts *g = FreshOff(w);
    NSString *identity = g.identity;
    // The path the finding names: the resolved one, issue #101, not the standardized one that drops /private.
    NSString *wt = w.realPath.length ? w.realPath : w.path;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dotgit = [w.path stringByAppendingPathComponent:@".git"], *next = [dotgit stringByAppendingString:@".next"];
    NSString *admin = MMGitDirsOf(w.path)[@"gitDir"];
    struct stat was, now;
    BOOL landed = [how isEqualToString:@"none"];
    if ([how isEqualToString:@"gitfile"]) {
        landed = lstat(dotgit.fileSystemRepresentation, &was) == 0 && [fm copyItemAtPath:dotgit toPath:next error:nil] &&
                 rename(next.fileSystemRepresentation, dotgit.fileSystemRepresentation) == 0 &&
                 lstat(dotgit.fileSystemRepresentation, &now) == 0 && now.st_ino != was.st_ino &&
                 [MMGitDirsOf(w.path)[@"gitDir"] isEqualToString:admin];
    } else if ([how isEqualToString:@"prune"]) {
        BOOL had = admin && stat(admin.fileSystemRepresentation, &was) == 0;
        [fm removeItemAtPath:w.path error:nil];
        GitOff(w.repo, @[@"worktree", @"prune"]);
        GitOff(w.repo, @[@"worktree", @"add", @"-q", w.path, g.branch ?: @"HEAD"]);
        landed = had && [MMGitDirsOf(w.path)[@"gitDir"] isEqualToString:admin] && stat(admin.fileSystemRepresentation, &now) == 0 &&
                 now.st_ino != was.st_ino;
    }
    __block BOOL ok = NO;
    __block NSString *error = nil, *headAfter = nil;
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMUndoRecord *record = [MMUndo.shared begin:@"workforest" kind:@"remove" finding:@"identity-f11" subject:wt
                                                why:@"F11" by:@"cli" parent:nil payload:nil];
        NSString *why = record ? nil : @"no record";
        // No bundle, no removal, as Remove runs it.
        BOOL bundled = record && ([MMUndo.shared bundle:wt record:record error:&why] != nil ||
                                  [why hasPrefix:@"every commit is on a remote"]);
        if (bundled) { why = nil; ok = MMWorktreeRemove(w.repo, wt, identity, @[], record, &why); }
        if (record) [MMUndo.shared finish:record ok:ok freed:0 error:ok ? nil : why ?: @"it failed"];
        error = why;
        if (!ok) headAfter = MMGit(wt, @[@"rev-parse", @"HEAD"], 10, NULL);
        dispatch_semaphore_signal(s);
    });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
    Drain();
    Print(@{@"landed": @((BOOL)landed), @"identity": @((BOOL)(identity.length > 0)), @"removed": @((BOOL)ok),
            @"error": error ?: NSNull.null, @"gone": @((BOOL)![fm fileExistsAtPath:wt]),
            @"keptHead": @((BOOL)(g.head.length && [[headAfter stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqualToString:g.head])),
            @"listed": @((BOOL)(MMGitDirsOf(wt) != nil))});
    return 0;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: gittool <command> [args]\n"); return 2; }
        NSString *cmd = @(argv[1]);
        NSMutableArray<NSString *> *a = [NSMutableArray new];
        for (int i = 2; i < argc; i++) [a addObject:@(argv[i])];
        if ([cmd isEqualToString:@"_walk"]) return MMWorkerChildMain();
        if ([@[@"watch", @"bench", @"restart-b", @"moves"] containsObject:cmd]) {
            statusPaths = [NSMutableSet new];
            MMRepoIndexTestStep = ^(NSString *step, NSString *path) {
                Probe(step, path);
                @synchronized (walkTrace) { [walkTrace observe:step path:path]; }
                @synchronized (statusPaths) {
                    if ([step isEqualToString:@"status"]) [statusPaths addObject:path];
                    else if (replayDirs && ([step isEqualToString:@"event"] || [step isEqualToString:@"rescan"])) {
                        NSString *dir = path.stringByResolvingSymlinksInPath;
                        [replayDirs addObject:dir];
                        if ([step isEqualToString:@"rescan"]) [replayRescans addObject:dir];
                    }
                }
            };
        }
        if ([cmd isEqualToString:@"facts"] && a.count == 1) return Facts(a[0]);
        if ([cmd isEqualToString:@"fresh"] && a.count == 1) return Fresh(a[0]);
        if ([cmd isEqualToString:@"watch"] && a.count == 3) return Watch(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"bench"] && a.count == 3) return Bench(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"restart-a"] && a.count == 1) return RestartA(a[0]);
        if ([cmd isEqualToString:@"restart-b"] && a.count == 2) return RestartB(a[0], a[1]);
        if ([cmd isEqualToString:@"restart-twice"] && a.count == 2) return RestartTwice(a[0], a[1]);
        if ([cmd isEqualToString:@"midpass"] && a.count == 2) return MidPass(a[0], a[1]);
        if ([cmd isEqualToString:@"moves"] && a.count == 3) return Moves(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"linked"] && a.count == 2) return Linked(a[0], a[1]);
        if ([cmd isEqualToString:@"retarget"] && (a.count == 2 || a.count == 3)) return Retarget(a[0], a[1], a.count == 3 ? a[2] : @"r");
        if ([cmd isEqualToString:@"keeps"] && a.count == 1) return Keeps(a[0]);
        if ([cmd isEqualToString:@"dirs"] && a.count == 1) return Dirs(a[0]);
        if ([cmd isEqualToString:@"replaced"] && a.count == 5) return Replaced(a[0], a[1], a[2], a[3], a[4]);
        if ([cmd isEqualToString:@"pinned"] && a.count == 2) return Pinned(a[0], a[1]);
        if ([cmd isEqualToString:@"relisted"] && a.count == 4) return Relisted(a[0], a[1], a[2], a[3]);
        if ([cmd isEqualToString:@"walked"] && a.count == 2) return Walked(a[0], a[1]);
        if ([cmd isEqualToString:@"aliased"] && a.count == 3) return Aliased(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"keyed"] && a.count == 3) return Keyed(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"saved"] && a.count == 2) return Saved(a[0], a[1]);
        if ([cmd isEqualToString:@"removed"] && a.count == 3) return Removed(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"logged"] && a.count == 2) return Logged(a[0], a[1]);
        if ([cmd isEqualToString:@"patch-failure"] && a.count == 1) return PatchFailure(a[0]);
        if ([cmd isEqualToString:@"lost-gitfile"] && a.count == 2) return LostGitfile(a[0], a[1]);
        if ([cmd isEqualToString:@"lazy"] && a.count == 4) return Lazy(a[0], a[1], a[2], a[3]);
        fprintf(stderr, "unknown command\n");
        return 2;
    }
}
