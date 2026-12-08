// The git checks' tool. It links all of Sources/Core and prints JSON. Every root it gets lies in $MINMACS_HOME.
// Usage: gittool <command> [args]
//   _walk                                 the worker child, as `minmacs _walk`
//   facts <root>                          walk, then the facts of every worktree and the index's counters
//   fresh <path>                          factsFor:wait:YES off main, and what main gets
//   watch <root> <file> <other>           cold scan, FSEvents on, one change to file: what ran, and sizes
//   bench <root> <file> <repo>            cold scan, warm full scan, one file change, one default-branch commit, timed
//   restart-a <root>                      cold scan with FSEvents on, then stop, which saves each root's event id
//   restart-b <root> <path>               a new process: FSEvents from the saved ids, a walk, and what git ran for
//   midpass <root> <path>                 a change that lands in the middle of an update pass: how often git status ran
//   moves <root> <path> <branch>          FSEvents on, a branch switch and a lock in path: when the index shows each
//   linked <roots> <file>                 a walk, then a new file beside file handed over by its resolved folder
//   keeps <root>                          facts as facts gives them, with the index's branch and git's answer, issue #116
//   dirs <path>                           the git dir and common dir MMGitDirsOf reads for path, or null
#import <Foundation/Foundation.h>
#import "Core/Act/MMRemoval.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Know/MMGit.h"
#import "Core/Runtime/MMWorker.h"
#import <sys/resource.h>
#import <sys/stat.h>

@interface MMRepoIndex (MMGitFixture)
- (MMGitFacts *)updateOne:(MMWorktree *)w force:(BOOL)force ran:(BOOL *)ran changed:(BOOL *)changed;
@end

static void Print(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys | NSJSONWritingPrettyPrinted error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

static double Now(void) { return NSDate.date.timeIntervalSince1970; }

/// CPU seconds this process and its reaped children used so far: the git children count too.
static double CPU(void) {
    struct rusage a, b;
    getrusage(RUSAGE_SELF, &a); getrusage(RUSAGE_CHILDREN, &b);
    return a.ru_utime.tv_sec + a.ru_stime.tv_sec + b.ru_utime.tv_sec + b.ru_stime.tv_sec +
           (a.ru_utime.tv_usec + a.ru_stime.tv_usec + b.ru_utime.tv_usec + b.ru_stime.tv_usec) / 1e6;
}

static NSInteger Stat(NSString *k) { return MMRepoIndex.shared.stats[k].integerValue; }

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

static BOOL RetargetLink(NSString *path, NSString *target) {
    NSString *pending = [path stringByAppendingString:@".pending"];
    return symlink(target.fileSystemRepresentation, pending.fileSystemRepresentation) == 0 &&
           rename(pending.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
}

static int Worker(void) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *entry = [env[@"MM_GIT_TEST_RETARGET_ENTRY"] stringByStandardizingPath], *root = env[@"MM_GIT_TEST_RETARGET_ROOT"];
    NSString *target = env[@"MM_GIT_TEST_RETARGET_TO"];
    if (entry.length && root.length && target.length) {
        MMWorkerTestResolvedLinked = ^(NSString *path) {
            if (![path isEqualToString:entry]) return;
            if (!RetargetLink(root, target)) _exit(2);
        };
    }
    return MMWorkerChildMain();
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

/// Waits until the facts of w show dirty at least n, through wait NO reads only. Returns the seconds, or -1.
static double UntilDirty(MMWorktree *w, NSInteger n, double t0, double limit) {
    while (Now() - t0 < limit) {
        MMGitFacts *g = [MMRepoIndex.shared factsFor:w wait:NO];
        if (g.dirty >= n) return Now() - t0;
        usleep(5000);
    }
    return -1;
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

NSDictionary<NSString *, NSString *> *MMGitDirsOf(NSString *path);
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

static MMGitFacts *ReadFacts(MMWorktree *w, BOOL fresh) {
    __block MMGitFacts *facts;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (fresh) {
            facts = [MMRepoIndex.shared factsFor:w wait:YES];
        } else {
            BOOL ran, changed;
            facts = [MMRepoIndex.shared updateOne:w force:NO ran:&ran changed:&changed];
        }
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return facts;
}

static MMGitFacts *UpdateAt(MMWorktree *w) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    [ix invalidate:[NSSet setWithObject:w.path] subtrees:NO];
    Settle();
    return [ix factsFor:w wait:NO];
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
    MMGitFacts *after = ReadFacts(w, YES);
    // A pass may already hold this checkout when the fresh read evicts it.
    MMGitFacts *updated = ReadFacts(w, NO);
    NSString *formerHead = [dirs[@"gitDir"] stringByAppendingPathComponent:@"HEAD"];
    Print(@{ @"before": @((BOOL)(before.head != nil)), @"after": @((BOOL)(after != nil)), @"locked": @(locked.locked),
             @"reason": locked.lockReason ?: NSNull.null, @"indexed": @((BOOL)(TreeAt(path) != nil)), @"updated": @((BOOL)(updated != nil)),
             @"formerHeadPresent": @([NSFileManager.defaultManager fileExistsAtPath:formerHead]) });
    return 0;
}

static int ReplaceGitfile(NSString *root, NSString *path, NSString *linkedGitfile, NSString *mainGitdir) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root];
    Scan();
    MMWorktree *w = TreeAt(path);
    if (!w || w.isMain) return 2;
    NSString *dotgit = [path stringByAppendingPathComponent:@".git"];
    NSData *link = [NSData dataWithContentsOfFile:linkedGitfile];
    if (![link writeToFile:dotgit atomically:YES]) return 2;
    MMGitFacts *linkedFresh = ReadFacts(w, YES);
    MMWorktree *linked = TreeAt(path);
    MMGitFacts *linkedUpdated = UpdateAt(w);

    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm removeItemAtPath:dotgit error:nil] || ![fm moveItemAtPath:mainGitdir toPath:dotgit error:nil]) return 2;
    MMGitFacts *mainFresh = ReadFacts(linked, YES);
    MMWorktree *main = TreeAt(path);
    MMGitFacts *mainUpdated = UpdateAt(linked);
    Print(@{ @"linkedRepo": linked.repo ?: NSNull.null, @"linkedFresh": linkedFresh.json ?: NSNull.null,
             @"linkedUpdated": linkedUpdated.json ?: NSNull.null, @"mainIndexed": @(main.isMain),
             @"mainFresh": mainFresh.json ?: NSNull.null, @"mainUpdated": mainUpdated.json ?: NSNull.null });
    return 0;
}

static int DelayedWalk(NSString *root, NSString *lostPath, NSString *replacedPath, NSString *mainGitdir, NSString *newRoot) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root];
    Scan();
    MMWorktree *lost = TreeAt(lostPath), *replaced = TreeAt(replacedPath);
    if (!lost || !replaced || lost.isMain || replaced.isMain) return 2;
    MMWorktree *lostAlias = TreeAt(lost.realPath), *replacedAlias = TreeAt(replaced.realPath);
    if (!lostAlias || !replacedAlias || lostAlias == lost || replacedAlias == replaced ||
        lostAlias.isMain || replacedAlias.isMain ||
        ![ix factsFor:lostAlias wait:NO].head || ![ix factsFor:replacedAlias wait:NO].head) return 2;
    NSString *newLost = [newRoot stringByAppendingPathComponent:lost.path.lastPathComponent].stringByStandardizingPath;
    if (newRoot) {
        if (TreeAt(newLost)) return 2;
        ix.roots = @[root, newRoot];
    }
    NSMutableArray *formerHeads = [NSMutableArray new];
    for (MMWorktree *w in @[lost, replaced]) {
        NSString *gitDir = MMGitDirsOf(w.path)[@"gitDir"];
        if (!gitDir) return 2;
        [formerHeads addObject:[gitDir stringByAppendingPathComponent:@"HEAD"]];
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    __block NSArray *freshIndexed;
    __block NSString *freshHead;
    MMRepoIndexTestStep = ^(NSString *step, NSString *path) {
        if (![step isEqualToString:@"walk"]) return;
        // The worker already read both gitfiles. Reconcile the two changes before its reply is published.
        for (MMWorktree *w in @[lost, replaced]) {
            NSString *from = newRoot && w == lost ? w.path : [w.path stringByAppendingPathComponent:@".git"];
            if (![fm moveItemAtPath:from toPath:[from stringByAppendingString:@".saved"] error:nil]) return;
        }
        NSString *replacement = [replaced.path stringByAppendingPathComponent:@".git"];
        if (![fm copyItemAtPath:mainGitdir toPath:replacement error:nil]) return;
        MMGitFacts *lostFresh = ReadFacts(lost, YES);
        freshHead = ReadFacts(replacedAlias, YES).head;
        freshIndexed = @[@(!lostFresh && !TreeAt(lost.path)), @(!TreeAt(lostAlias.path)),
                         @(TreeAt(replaced.path).isMain), @(TreeAt(replacedAlias.path).isMain)];
    };
    Scan();    // the delayed reply publishes and its non-forced update pass runs
    MMRepoIndexTestStep = nil;
    NSString *target = NSProcessInfo.processInfo.environment[@"MM_GIT_TEST_RETARGET_TO"];
    BOOL retargeted = target.length && [target isEqualToString:[fm destinationOfSymbolicLinkAtPath:newRoot error:nil]];
    [ix saveCaches];
    MMFactCache *saved = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSMutableArray *lostIndexed = [NSMutableArray new], *mainIndexed = [NSMutableArray new];
    NSMutableArray *updatedHeads = [NSMutableArray new], *lostSavedHeads = [NSMutableArray new], *mainSavedHeads = [NSMutableArray new];
    for (MMWorktree *w in @[lost, lostAlias]) {
        [lostIndexed addObject:@(TreeAt(w.path) != nil)];
        [lostSavedHeads addObject:[saved peek:w.path][@"files"][@"head"] ?: NSNull.null];
    }
    for (MMWorktree *w in @[replaced, replacedAlias]) {
        MMWorktree *main = TreeAt(w.path);
        [mainIndexed addObject:@(main.isMain)];
        [updatedHeads addObject:[ix factsFor:main wait:NO].head ?: NSNull.null];
        [mainSavedHeads addObject:[saved peek:w.path][@"files"][@"head"] ?: NSNull.null];
    }
    BOOL formerHeadsPresent = YES;
    for (NSString *head in formerHeads) if (![fm fileExistsAtPath:head]) formerHeadsPresent = NO;
    BOOL keptResolved = NO;
    if (newRoot) {
        // Losing the scan root itself still leaves an independently readable checkout at the resolved name.
        MMWorktree *viaLink = TreeAt(replaced.path), *viaTarget = TreeAt(replacedAlias.path);
        NSString *aside = [root stringByAppendingString:@".saved"];
        if (![fm moveItemAtPath:root toPath:aside error:nil]) return 2;
        keptResolved = viaLink && viaTarget && !ReadFacts(viaLink, YES) && !TreeAt(viaLink.path) &&
                       TreeAt(viaTarget.path) && [ix factsFor:viaTarget wait:NO].head != nil;
        if (![fm moveItemAtPath:aside toPath:root error:nil]) return 2;
    }
    Print(@{ @"freshIndexed": freshIndexed ?: @[], @"freshHead": freshHead ?: NSNull.null,
             @"formerHeadsPresent": @(formerHeadsPresent), @"lostIndexed": lostIndexed, @"mainIndexed": mainIndexed,
             @"updatedHeads": updatedHeads, @"lostSavedHeads": lostSavedHeads, @"mainSavedHeads": mainSavedHeads,
             @"keptResolved": @(keptResolved), @"newIndexed": @((BOOL)(TreeAt(newLost) != nil)),
             @"newSavedHead": newLost ? [saved peek:newLost][@"files"][@"head"] ?: NSNull.null : NSNull.null,
             @"newRootScanned": @((BOOL)(TreeAt([newRoot stringByAppendingPathComponent:lost.repo.lastPathComponent]) != nil)),
             @"retargeted": @(retargeted) });
    return 0;
}

static int RetargetFresh(NSString *root, NSString *aliasPath, NSString *target, NSString *step) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root, aliasPath];
    Scan();
    MMWorktree *alias = TreeAt(aliasPath), *independent = TreeAt(target);
    NSString *aliasHead = [ix factsFor:alias wait:NO].head;
    NSString *targetHead = [ix factsFor:independent wait:NO].head;
    if (!alias || !independent || alias.isMain || independent.isMain ||
        !aliasHead || !targetHead || [aliasHead isEqualToString:targetHead]) return 2;
    [ix saveCaches];
    MMFactCache *original = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    if (![aliasHead isEqualToString:[original peek:alias.path][@"files"][@"head"]]) return 2;
    __block BOOL retargeted = NO;
    __block BOOL readDuringWalk = NO;
    __block BOOL oldAliasIndexed = NO;
    __block MMGitFacts *fresh;
    __block NSString *cachedAlias, *savedBeforeUpdate;
    MMRepoIndexTestStep = ^(NSString *at, NSString *path) {
        if ([at isEqualToString:@"walk"]) {
            if (readDuringWalk) {
                // Check the delayed reply before the rediscovery can publish its replacement.
                oldAliasIndexed = [TreeAt(aliasPath).realPath isEqualToString:alias.realPath];
                return;
            }
            readDuringWalk = YES;
            // The worker sampled the old alias. Retarget it during a fresh read before that reply publishes.
            fresh = ReadFacts(alias, YES);
            cachedAlias = [ix factsFor:alias wait:NO].head;
            [ix saveCaches];
            MMFactCache *invalidated = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
            savedBeforeUpdate = [invalidated peek:alias.path][@"files"][@"head"];
            return;
        }
        if (retargeted || ![at isEqualToString:step] || ![path isEqualToString:alias.path]) return;
        retargeted = RetargetLink(aliasPath, target);
    };
    NSInteger rediscoveryDone = Stat(@"walksDone") + 2;
    Scan();
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (Stat(@"walksDone") < rediscoveryDone && deadline.timeIntervalSinceNow > 0) usleep(2000);
    if (Stat(@"walksDone") < rediscoveryDone) {
        MMRepoIndexTestStep = nil;
        fprintf(stderr, "alias rediscovery did not finish\n");
        return 2;
    }
    Settle();
    MMRepoIndexTestStep = nil;
    NSString *lookedUp = [ix factsFor:[ix worktreeAt:aliasPath] wait:NO].head;
    NSString *aliasUpdated = ReadFacts(alias, NO).head;
    MMWorktree *after = TreeAt(target);
    NSString *nonForced = after ? ReadFacts(after, NO).head : nil;
    [ix saveCaches];
    MMFactCache *saved = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    Print(@{@"retargeted": @(retargeted), @"freshHead": fresh.head ?: NSNull.null,
            @"sameRepo": @([after.repo isEqualToString:independent.repo]),
            @"targetHead": nonForced ?: NSNull.null, @"savedHead": [saved peek:independent.path][@"files"][@"head"] ?: NSNull.null,
            @"cachedOldHead": @([cachedAlias isEqualToString:aliasHead]), @"savedOldHead": @([savedBeforeUpdate isEqualToString:aliasHead]),
            @"oldAliasIndexed": @(oldAliasIndexed),
            @"lookedUp": lookedUp ?: NSNull.null, @"aliasUpdated": aliasUpdated ?: NSNull.null,
            @"savedAlias": [saved peek:alias.path][@"files"][@"head"] ?: NSNull.null});
    return 0;
}

static int RetargetOnlyAlias(NSString *aliasPath, NSString *target, NSString *step) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[aliasPath];
    Scan();
    MMWorktree *alias = TreeAt(aliasPath);
    if (!alias || ![ix factsFor:alias wait:NO].head || TreeAt(target) || Stat(@"walks") != Stat(@"walksDone")) return 2;

    __block BOOL retargeted = NO;
    MMRepoIndexTestStep = ^(NSString *at, NSString *path) {
        if (!retargeted && [at isEqualToString:step] && [path isEqualToString:alias.path])
            retargeted = RetargetLink(aliasPath, target);
    };
    MMGitFacts *fresh = ReadFacts(alias, YES);
    MMRepoIndexTestStep = nil;

    NSString *head = nil;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    do {
        head = [ix factsFor:[ix worktreeAt:aliasPath] wait:NO].head;
        if (head) break;
        usleep(10000);
    } while (deadline.timeIntervalSinceNow > 0);
    [ix saveCaches];
    MMFactCache *saved = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    Print(@{@"retargeted": @(retargeted), @"freshHead": fresh.head ?: NSNull.null, @"head": head ?: NSNull.null,
            @"independentIndexed": @((BOOL)(TreeAt(target) != nil)),
            @"savedHead": [saved peek:alias.path][@"files"][@"head"] ?: NSNull.null});
    return 0;
}

static int LostCommonDir(NSString *root, NSString *path, NSString *target) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root];
    Scan();
    MMWorktree *w = TreeAt(path);
    NSString *gitDir = MMGitDirsOf(path)[@"gitDir"];
    NSString *head = [ix factsFor:w wait:NO].head;
    if (!w || w.isMain || !gitDir || !head) return 2;
    NSString *commondir = [gitDir stringByAppendingPathComponent:@"commondir"];
    if (![target writeToFile:commondir atomically:YES encoding:NSUTF8StringEncoding error:nil]) return 2;
    BOOL evicted = !ReadFacts(w, YES) && !TreeAt(path);
    Scan();
    [ix saveCaches];
    MMFactCache *saved = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL gitfilePresent = [fm fileExistsAtPath:[path stringByAppendingPathComponent:@".git"]];
    BOOL adminHeadPresent = [fm fileExistsAtPath:[gitDir stringByAppendingPathComponent:@"HEAD"]];
    Print(@{ @"evicted": @(evicted), @"gitfilePresent": @(gitfilePresent), @"adminHeadPresent": @(adminHeadPresent),
             @"indexed": @((BOOL)(TreeAt(path) != nil)), @"savedHead": [saved peek:w.path][@"files"][@"head"] ?: NSNull.null });
    return 0;
}

static int Fresh(NSString *path) {
    MMWorktree *w = [MMRepoIndex.shared worktreeAt:path];
    MMGitFacts *g = ReadFacts(w, YES);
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
    __block NSDictionary *sizeBefore = nil;
    dispatch_semaphore_t sized = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{   // wait YES never runs on main
        sizeBefore = [ix sizeFor:w wait:YES];
        [ix sizeFor:o wait:YES];
        dispatch_semaphore_signal(sized);
    });
    dispatch_semaphore_wait(sized, DISPATCH_TIME_FOREVER);
    [ix startWatching];
    usleep(1500000);   // the streams start
    NSInteger dirty = [ix factsFor:w wait:NO].dirty;
    NSDictionary<NSString *, NSNumber *> *before = ix.stats;
    double t0 = Now();
    Append(file, @"one more line\n");
    double took = UntilDirty(w, dirty + 1, t0, 10);
    usleep(300000);
    NSDictionary<NSString *, NSNumber *> *after = ix.stats;
    NSInteger walks = after[@"sizeWalks"].integerValue;
    NSDictionary *staleSize = [ix sizeFor:w wait:NO];   // the old size now, a walk queued
    [ix sizeFor:o wait:NO];                              // still fresh: no walk
    usleep(300000);
    NSInteger walksAfter = ix.stats[@"sizeWalks"].integerValue;
    // git add writes the worktree's index in its git dir: its fingerprint moves, and no walk starts.
    NSDictionary<NSString *, NSNumber *> *beforeAdd = ix.stats;
    dispatch_semaphore_t added = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMGit(w.path, @[@"add", file.lastPathComponent], 10, NULL);
        dispatch_semaphore_signal(added);
    });
    dispatch_semaphore_wait(added, DISPATCH_TIME_FOREVER);
    usleep(1500000);
    Settle();
    NSDictionary<NSString *, NSNumber *> *afterAdd = ix.stats;
    [ix stopWatching];
    Drain();
    Print(@{@"seconds": @(took), @"dirtyBefore": @(dirty), @"dirtyAfter": @([ix factsFor:w wait:NO].dirty),
            @"statusRuns": @(after[@"statusRuns"].integerValue - before[@"statusRuns"].integerValue),
            @"historyRuns": @(after[@"historyRuns"].integerValue - before[@"historyRuns"].integerValue),
            @"otherDirty": @([ix factsFor:o wait:NO].dirty),
            @"sizeFiles": sizeBefore[@"files"] ?: @(-1), @"staleSizeFiles": staleSize[@"files"] ?: @(-1),
            @"sizeWalksQueued": @(walksAfter - walks),
            @"addStatusRuns": @(afterAdd[@"statusRuns"].integerValue - beforeAdd[@"statusRuns"].integerValue),
            @"addWalks": @(afterAdd[@"walks"].integerValue - beforeAdd[@"walks"].integerValue)});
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

    // Warm: one file changes. FSEvents marks its worktree, and one pass runs git for it alone.
    [ix startWatching];
    usleep(1500000);
    MMWorktree *w = [ix worktreeAt:file];
    NSInteger dirty = [ix factsFor:w wait:NO].dirty;
    s0 = ix.stats;
    c0 = CPU();
    double t0 = Now();
    Append(file, @"bench change\n");
    out[@"changeSeconds"] = @(UntilDirty(w, dirty + 1, t0, 10));
    usleep(200000);
    out[@"changeCPU"] = @(CPU() - c0);
    out[@"changePassMs"] = ix.stats[@"lastUpdateMs"];
    out[@"changeRan"] = @(ix.stats[@"statusRuns"].integerValue - s0[@"statusRuns"].integerValue);
    out[@"changeGitRuns"] = @(ix.stats[@"gitRuns"].integerValue - s0[@"gitRuns"].integerValue);
    [ix stopWatching];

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
    [ix startWatching];
    Scan();
    // Issue #60: every event the earlier steps made must reach this stream before it stops and saves its id.
    // One that comes later is replayed in restart-b as a batch apart and drops the worktree's status a second
    // time. Each delivery reads fingerprints, so 2 seconds with no read, four stream latencies, means none is left.
    double t0 = Now(), quiet = Now();
    NSInteger reads = Stat(@"fingerprintReads");
    while (Now() - quiet < 2 && Now() - t0 < 10) {
        usleep(100000);
        NSInteger r = Stat(@"fingerprintReads");
        if (r != reads) { reads = r; quiet = Now(); }
    }
    Settle();
    [ix stopWatching];
    Drain();
    Print(@{@"worktrees": @(ix.worktrees.count), @"stats": ix.stats});
    return 0;
}

static int RestartB(NSString *root, NSString *path) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    [ix startWatching];   // replays from each root's saved event id
    Scan();
    usleep(1500000);      // the replay lands within the stream's latency
    Settle();
    MMWorktree *w = TreeAt(path);
    NSDictionary *g = [ix factsFor:w wait:NO].json;
    [ix stopWatching];
    Drain();
    Print(@{@"stats": ix.stats, @"facts": g ?: NSNull.null, @"worktrees": @(ix.worktrees.count)});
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
    NSInteger beforeRead = LandAt(@"read", w, ^{ Scan(); });
    // A first change makes the pass run git status. A second one lands after git ran, so the answer may be older
    // than it: one git status for each.
    NSInteger afterGit = LandAt(@"write", w, ^{ [ix invalidate:[NSSet setWithObject:w.path] subtrees:NO]; });
    Drain();
    Print(@{@"beforeRead": @(beforeRead), @"afterGit": @(afterGit)});
    return 0;
}

/// Off main, as every git run must be.
static void GitOff(NSString *dir, NSArray *args) {
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ MMGit(dir, args, 10, NULL); dispatch_semaphore_signal(s); });
    dispatch_semaphore_wait(s, DISPATCH_TIME_FOREVER);
}

/// A branch switch and a lock in one worktree, with FSEvents on: how long until the index's worktree shows each,
/// and how many walks ran meanwhile. A known repo's git dir starts no walk, so the update pass must carry both.
static int Moves(NSString *root, NSString *path, NSString *branch) {
    MMRepoIndex *ix = MMRepoIndex.shared;
    ix.roots = @[root.stringByStandardizingPath];
    Scan();
    [ix startWatching];
    usleep(1500000);
    NSInteger walks = Stat(@"walks");
    double t0 = Now(), branchAt = -1, lockAt = -1;
    GitOff(path, @[@"checkout", @"-q", @"-b", branch]);
    while (Now() - t0 < 10) {
        if ([TreeAt(path).branch isEqualToString:branch]) { branchAt = Now() - t0; break; }
        usleep(5000);
    }
    double t1 = Now();
    GitOff(path, @[@"worktree", @"lock", @"--reason", @"fixture", path]);
    while (Now() - t1 < 10) {
        if (TreeAt(path).locked) { lockAt = Now() - t1; break; }
        usleep(5000);
    }
    [ix stopWatching];
    Drain();
    Print(@{@"branchSeconds": @(branchAt), @"lockSeconds": @(lockAt), @"walks": @(Stat(@"walks") - walks),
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

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: gittool <command> [args]\n"); return 2; }
        NSString *cmd = @(argv[1]);
        NSMutableArray<NSString *> *a = [NSMutableArray new];
        for (int i = 2; i < argc; i++) [a addObject:@(argv[i])];
        if ([cmd isEqualToString:@"_walk"]) return Worker();
        if ([cmd isEqualToString:@"facts"] && a.count == 1) return Facts(a[0]);
        if ([cmd isEqualToString:@"fresh"] && a.count == 1) return Fresh(a[0]);
        if ([cmd isEqualToString:@"watch"] && a.count == 3) return Watch(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"bench"] && a.count == 3) return Bench(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"restart-a"] && a.count == 1) return RestartA(a[0]);
        if ([cmd isEqualToString:@"restart-b"] && a.count == 2) return RestartB(a[0], a[1]);
        if ([cmd isEqualToString:@"midpass"] && a.count == 2) return MidPass(a[0], a[1]);
        if ([cmd isEqualToString:@"moves"] && a.count == 3) return Moves(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"linked"] && a.count == 2) return Linked(a[0], a[1]);
        if ([cmd isEqualToString:@"keeps"] && a.count == 1) return Keeps(a[0]);
        if ([cmd isEqualToString:@"dirs"] && a.count == 1) return Dirs(a[0]);
        if ([cmd isEqualToString:@"patch-failure"] && a.count == 1) return PatchFailure(a[0]);
        if ([cmd isEqualToString:@"lost-gitfile"] && a.count == 2) return LostGitfile(a[0], a[1]);
        if ([cmd isEqualToString:@"replace-gitfile"] && a.count == 4) return ReplaceGitfile(a[0], a[1], a[2], a[3]);
        if ([cmd isEqualToString:@"delayed-walk"] && a.count == 5)
            return DelayedWalk(a[0], a[1], a[2], a[3], [a[4] length] ? a[4] : nil);
        if ([cmd isEqualToString:@"retarget-fresh"] && a.count == 4) return RetargetFresh(a[0], a[1], a[2], a[3]);
        if ([cmd isEqualToString:@"retarget-only-alias"] && a.count == 3) return RetargetOnlyAlias(a[0], a[1], a[2]);
        if ([cmd isEqualToString:@"lost-common-dir"] && a.count == 3) return LostCommonDir(a[0], a[1], a[2]);
        fprintf(stderr, "unknown command\n");
        return 2;
    }
}
