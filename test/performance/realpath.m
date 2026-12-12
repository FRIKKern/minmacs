// Checks for issue #121: realpath calls per scan, Core/Know/MMRealPath.h. test/performance.sh builds this with all of
// Sources/Core. Every path is a folder it made inside the fixture dir, under $MINMACS_HOME; no process starts, no git
// runs and no action runs.
// Usage: realpath <fixture dir> cache            the kept answers: a repeat reads nothing, a change reads fresh
//        realpath <fixture dir> scan <n>         n checkouts under a root that is a link, scanned and planned again
//        realpath <fixture dir> lean <n>         the same with a session and a finding in every 50th checkout only,
//                                                as in the bench's fixture, where most plans stop at "no session"
// A scan makes the worktree list as the walk makes it, +[MMWorktree path:repo:branch:locked:], then a snapshot with
// a session and a cache finding in each checkout, then a Wrap Up plan for every merged one, as the Performance model
// and the bench's wrapUpPlans do. MMRealPathCalls counts the realpath calls.
// Prints one line per check, CHECK<tab>name<tab>want<tab>got, or info<tab>text.
#import "Core/MMCore.h"
#import "Core/Know/MMRealPath.h"

static void T(NSString *name, id want, id got) {
    printf("CHECK\t%s\t%s\t%s\n", name.UTF8String, [want description].UTF8String ?: "", [got description].UTF8String ?: "(nil)");
    fflush(stdout);
}
static void Info(NSString *s) { printf("info\t%s\n", s.UTF8String); fflush(stdout); }
static NSString *Num(uint64_t n) { return [NSString stringWithFormat:@"%llu", (unsigned long long)n]; }
static NSString *AtMost(uint64_t n, uint64_t max) { return n <= max ? @"yes" : [NSString stringWithFormat:@"no, %llu > %llu", (unsigned long long)n, (unsigned long long)max]; }
static NSString *Real(NSString *p) { char b[PATH_MAX]; return realpath(p.fileSystemRepresentation, b) ? @(b) : @"(none)"; }

static NSFileManager *FM(void) { return NSFileManager.defaultManager; }
static void MkDir(NSString *p) { [FM() createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil]; }
static BOOL Move(NSString *a, NSString *b) { return rename(a.fileSystemRepresentation, b.fileSystemRepresentation) == 0; }
static BOOL Link(NSString *link, NSString *to) {
    unlink(link.fileSystemRepresentation);
    return symlink(to.fileSystemRepresentation, link.fileSystemRepresentation) == 0;
}

#pragma mark - Fake facts

@interface TGit : NSObject
@property NSString *branch, *head, *defaultBranch, *upstream; @property MMMergeKind merged;
@property NSInteger dirty, untracked, stashes, notInDefault, unpushed, ahead, behind; @property BOOL onRemote, upstreamGone;
@property NSDate *lastCommit;
@end
@implementation TGit
- (NSDictionary *)json { return @{@"merged": self.merged ? @"ancestor" : @"none"}; }
@end

@interface TSession : NSObject
@property NSString *agent, *sessionID, *title, *cwd, *branch, *transcript, *liveStatus; @property NSDate *started, *lastActive;
@property pid_t pid; @property BOOL stillWorking;
@property NSArray *toolUseTimes; @property NSDictionary *edits; @property NSDate *activityFrom;
@end
@implementation TSession @end

@interface TAction : NSObject <MMAction>
@property MMFinding *finding;
@end
@implementation TAction
- (NSString *)kind { return @"trash"; }
- (NSString *)recheck { return nil; }
- (NSString *)dryRun { return @"fixture"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error { if (error) *error = @"a fixture never acts"; return NO; }
@end

@interface TPolicy : NSObject <MMExpertPolicy>
@end
@implementation TPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts { return nil; }
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

static NSArray<MMFinding *> *gFindings;

/// One cache finding per checkout, named by its path as kept, under the link: the plans' holds: resolve it.
@interface TExpert : NSObject <MMExpert>
@end
@implementation TExpert
- (NSString *)expertID { return @"noonoo"; }
- (NSString *)name { return @"noonoo"; }
- (NSString *)symbol { return @"circle"; }
- (MMVerdictWords *)words { return nil; }
- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts { return gFindings ?: @[]; }
- (id<MMExpertPolicy>)policy { static TPolicy *p; static dispatch_once_t once; dispatch_once(&once, ^{ p = [TPolicy new]; }); return p; }
- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step { TAction *a = [TAction new]; a.finding = f; return a; }
- (NSDictionary *)reviewFactsFor:(MMFinding *)f { return @{}; }
- (NSArray<id<MMRule>> *)rules { return @[]; }
- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s { return nil; }
- (MMMenuSpec *)menuFor:(MMSnapshot *)s { return nil; }
- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s { return nil; }
- (NSString *)badgeFor:(MMSnapshot *)s { return nil; }
- (NSString *)accessibilityStateFor:(MMSnapshot *)s { return nil; }
- (BOOL)fieldEmptyIn:(MMSnapshot *)s { return NO; }
- (NSArray<MMVerbSpec *> *)verbs { return @[]; }
- (NSArray<MMWrapUpPart *> *)wrapUpParts:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in gFindings) {
        if (![subject holds:f.path]) continue;
        TAction *a = [TAction new]; a.finding = f;
        MMWrapUpPart *p = [MMWrapUpPart step:MMWrapUpCaches expert:@"noonoo" title:f.title action:a policy:[self policy]];
        if (p) [out addObject:p];
    }
    return out;
}
@end

#pragma mark - The cache alone

static void Cache(NSString *dir) {
    NSString *a = [dir stringByAppendingPathComponent:@"a"], *b = [dir stringByAppendingPathComponent:@"b"];
    NSString *c = [dir stringByAppendingPathComponent:@"c"], *link = [dir stringByAppendingPathComponent:@"link"];
    MkDir([a stringByAppendingPathComponent:@"feat"]); MkDir([c stringByAppendingPathComponent:@"feat"]);
    Link(link, a);
    NSString *kept = [link stringByAppendingPathComponent:@"feat"];

    uint64_t n0 = MMRealPathCalls();
    NSString *r1 = MMRealPathKnown(kept);
    uint64_t n1 = MMRealPathCalls();
    NSString *r2 = MMRealPathKnown(kept);
    NSString *r3 = MMRealPathKnown(kept);
    uint64_t n2 = MMRealPathCalls();
    T(@"realpath: the first ask resolves through the link", Real([a stringByAppendingPathComponent:@"feat"]), r1);
    T(@"realpath: the first ask reads realpath once", @"1", Num(n1 - n0));
    T(@"realpath: asked again, the same answer", @"yes", [r1 isEqualToString:r2] && [r1 isEqualToString:r3] ? @"yes" : @"no");
    T(@"realpath: asked again, no realpath read", @"0", Num(n2 - n1));

    // The folder the link names is renamed, and the link follows it: the path names the same inode, the answer is gone.
    T(@"realpath: fixture: a renamed to b, link to b", @"yes", Move(a, b) && Link(link, b) ? @"yes" : @"no");
    uint64_t n3 = MMRealPathCalls();
    NSString *r4 = MMRealPathKnown(kept);
    T(@"realpath: a renamed folder resolves fresh", Real([b stringByAppendingPathComponent:@"feat"]), r4);
    T(@"realpath: a renamed folder reads realpath once", @"1", Num(MMRealPathCalls() - n3));

    // The link now names another folder.
    T(@"realpath: fixture: link to c", @"yes", Link(link, c) ? @"yes" : @"no");
    uint64_t n4 = MMRealPathCalls();
    NSString *r5 = MMRealPathKnown(kept);
    T(@"realpath: a relinked folder resolves fresh", Real([c stringByAppendingPathComponent:@"feat"]), r5);
    T(@"realpath: a relinked folder reads realpath once", @"1", Num(MMRealPathCalls() - n4));

    // The checkout folder is renamed and another one takes its name: same text, another inode.
    NSString *cf = [c stringByAppendingPathComponent:@"feat"];
    (void)MMRealPathKnown(cf);
    T(@"realpath: fixture: c/feat renamed, a new c/feat", @"yes", Move(cf, [c stringByAppendingPathComponent:@"feat-old"]) ? @"yes" : @"no");
    MkDir(cf);
    uint64_t n5 = MMRealPathCalls();
    NSString *r6 = MMRealPathKnown(cf), *r7 = MMRealPathKnown(kept);
    T(@"realpath: a folder in a renamed folder's place resolves fresh", @"2", Num(MMRealPathCalls() - n5));
    T(@"realpath: and its answer is the new folder", Real(cf), r6);
    T(@"realpath: through the link too", Real(cf), r7);
    T(@"realpath: the renamed folder resolves under its new name", Real([c stringByAppendingPathComponent:@"feat-old"]),
      MMRealPathKnown([c stringByAppendingPathComponent:@"feat-old"]));

    // Gone: no answer, and no realpath read for it.
    [FM() removeItemAtPath:cf error:nil];
    uint64_t n6 = MMRealPathCalls();
    T(@"realpath: a gone folder has no answer", @"(nil)", MMRealPathKnown(kept) ?: @"(nil)");
    T(@"realpath: a gone folder reads no realpath", @"0", Num(MMRealPathCalls() - n6));
    T(@"realpath: MMRealPathFresh always reads", @"1", ({ uint64_t m = MMRealPathCalls(); (void)MMRealPathFresh(b); Num(MMRealPathCalls() - m); }));

    // A folder moved away and a link to its new place left at its old name: the old name and a link to it still stat
    // to the same inode, but realpath now names the new folder. Asked by its resolved name too, its own answer.
    NSString *dold = [dir stringByAppendingPathComponent:@"d-old"], *dnew = [dir stringByAppendingPathComponent:@"d-new"];
    NSString *link2 = [dir stringByAppendingPathComponent:@"link2"];
    MkDir([dold stringByAppendingPathComponent:@"feat"]);
    Link(link2, dold);
    NSString *viaLink = [link2 stringByAppendingPathComponent:@"feat"], *own = Real(dold);
    (void)MMRealPathKnown(viaLink); (void)MMRealPathKnown(own);
    T(@"realpath: fixture: d-old moved to d-new, a link d-old to d-new", @"yes", Move(dold, dnew) && Link(dold, dnew) ? @"yes" : @"no");
    T(@"realpath: through a link to a moved folder's old name, the new folder", Real(viaLink), MMRealPathKnown(viaLink));
    T(@"realpath: and its old resolved name, the new folder", Real(own), MMRealPathKnown(own));
    T(@"realpath: fixture: both now resolve under d-new", @"yes",
      [Real(viaLink) hasSuffix:@"/d-new/feat"] && [Real(own) hasSuffix:@"/d-new"] ? @"yes" : @"no");
}

#pragma mark - Scans

static NSString *gRepo;
static int gEvery = 1;      // a session and a finding in every gEvery-th checkout
static double gPlansMs;     // of the last scan, the plans alone

/// One scan: the list as a walk makes it, a snapshot, and a plan of every merged checkout. Returns the plans by path.
static NSDictionary<NSString *, MMWrapUpPlan *> *Scan(NSArray<NSString *> *paths, uint64_t *calls, double *ms) {
    uint64_t n0 = MMRealPathCalls();
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSMutableArray *trees = [NSMutableArray new], *sessions = [NSMutableArray new], *findings = [NSMutableArray new];
    NSMutableDictionary *git = [NSMutableDictionary new];
    for (NSString *p in paths) {
        MMWorktree *w = [MMWorktree path:p repo:gRepo branch:p.lastPathComponent locked:NO];
        [trees addObject:w];
        TGit *g = [TGit new]; g.merged = w.isMain ? MMMergedNone : MMMergedAncestor; g.head = @"abc123"; g.branch = w.branch; g.defaultBranch = @"main";
        git[p] = g;
        if (w.isMain || (int)(trees.count - 1) % gEvery != 1 % gEvery) continue;
        TSession *e = [TSession new]; e.agent = @"claude-code"; e.sessionID = p.lastPathComponent; e.title = @"fixture";
        e.cwd = w.realPath;   // as the kernel names a process's folder
        e.started = [NSDate dateWithTimeIntervalSinceNow:-7200]; e.lastActive = [NSDate dateWithTimeIntervalSinceNow:-3600];
        [sessions addObject:e];
        NSString *nm = [p stringByAppendingPathComponent:@"node_modules"];
        [findings addObject:[MMFinding expert:@"noonoo" kind:@"clutter" stableKey:nm build:^(MMFindingBuilder *b) {
            b.title = @"node_modules"; b.path = nm; b.facts = @{};
            b.cost = (MMCost){ .cpuPercent = -1, .diskFreed = 1 << 20 };
        }]];
    }
    gFindings = findings;
    MMFacts *facts = [MMFacts generation:1 sample:nil power:nil agents:@[] sessions:(NSArray *)sessions
                               worktrees:trees clutter:@[] git:git];
    MMSnapshot *s = [MMSnapshot snapshotFrom:facts experts:MMExperts() reviews:nil holds:nil];
    NSMutableDictionary *plans = [NSMutableDictionary new];
    uint64_t p0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (MMWorktree *w in trees) if (!w.isMain) plans[w.path] = MMWrapUpPlanFor(w.path, s);
    gPlansMs = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - p0) / 1e6;
    if (ms) *ms = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
    if (calls) *calls = MMRealPathCalls() - n0;
    return plans;
}

static NSUInteger Planned(NSDictionary<NSString *, MMWrapUpPlan *> *plans) {
    NSUInteger n = 0;
    for (MMWrapUpPlan *p in plans.allValues) if (!p.subject.whyNot && p.parts.count == 1) n++;
    return n;
}

static void Scans(NSString *dir, int n, BOOL lean) {
    NSString *root = [dir stringByAppendingPathComponent:@"root"], *link = [dir stringByAppendingPathComponent:@"roots"];
    MkDir(root); Link(link, root);
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (int i = 0; i < n; i++) {
        NSString *name = i ? [NSString stringWithFormat:@"wt-%d", i] : @"repo";
        MkDir([[root stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"node_modules"]);
        [paths addObject:[link stringByAppendingPathComponent:name]];
    }
    gRepo = paths[0];
    uint64_t c1, c2, c3; double t1, t2, t3, q2, q3;
    NSDictionary *p1 = Scan(paths, &c1, &t1);
    NSDictionary *p2 = Scan(paths, &c2, &t2); q2 = gPlansMs;
    NSDictionary *p3 = Scan(paths, &c3, &t3); q3 = gPlansMs;
    Info([NSString stringWithFormat:@"%d checkouts%@: first scan %llu realpath calls in %.1f ms, then %llu in %.1f ms (plans %.1f) and %llu in %.1f ms (plans %.1f)",
          n, lean ? @", lean" : @"", (unsigned long long)c1, t1, (unsigned long long)c2, t2, q2, (unsigned long long)c3, t3, q3]);
    T(@"realpath: a repeated scan reads no realpath", @"yes", AtMost(c2, 0));
    T(@"realpath: nor a third", @"yes", AtMost(c3, 0));
    if (lean) return;
    T(@"realpath: every merged checkout plans, with its cache", Num(n - 1), Num(Planned(p1)));
    T(@"realpath: the same in a repeated scan", Num(n - 1), Num(Planned(p2) == Planned(p3) ? Planned(p2) : 0));
    // The first scan resolves each checkout through the root's link, its finding's path and its session's folder,
    // which other checkouts' plans ask holds: about: 3 per checkout.
    T(@"realpath: the first scan reads realpath at most 3 times per checkout", @"yes", AtMost(c1, 3 * (uint64_t)n));
    MMWrapUpPlan *one = p2[paths[1]];
    T(@"realpath: a plan's subject is the checkout's resolved folder", Real(paths[1]), one.subject.path);

    // A checkout folder renamed between scans: the next walk lists it at its new path.
    NSString *moved = [paths[2] stringByAppendingString:@"-moved"];
    T(@"realpath: fixture: a checkout renamed", @"yes",
      Move([root stringByAppendingPathComponent:paths[2].lastPathComponent], [root stringByAppendingPathComponent:moved.lastPathComponent]) ? @"yes" : @"no");
    NSString *gone = paths[2];
    paths[2] = moved;
    uint64_t c4; double t4;
    NSDictionary *p4 = Scan(paths, &c4, &t4);
    MMWrapUpPlan *mp = p4[moved];
    T(@"realpath: the renamed checkout is its new folder", Real(moved), mp.subject.path);
    T(@"realpath: the renamed checkout plans", @"yes", mp.subject.worktree && !mp.subject.whyNot ? @"yes" : @"no");
    T(@"realpath: the renamed checkout's cache is in its plan", @"1", Num(mp.parts.count));
    T(@"realpath: the old path is no checkout now", @"(nil)", MMRealPathKnown(gone) ?: @"(nil)");
    // Its folder, its cache finding and its session's folder are new paths: three reads, and none for the rest.
    T(@"realpath: a scan after one rename reads only the renamed paths", @"yes", AtMost(c4, 3));

    // The root's folder renamed and its link pointed at the new name: every path names the same folders by inode,
    // and every answer kept is gone.
    NSString *root2 = [dir stringByAppendingPathComponent:@"root2"];
    T(@"realpath: fixture: the root renamed and relinked", @"yes", Move(root, root2) && Link(link, root2) ? @"yes" : @"no");
    uint64_t c5; double t5;
    NSDictionary *p5 = Scan(paths, &c5, &t5);
    T(@"realpath: after a relink each checkout is under the new root", Real(paths[1]), ((MMWrapUpPlan *)p5[paths[1]]).subject.path);
    T(@"realpath: and it plans with its cache", Num(n - 1), Num(Planned(p5)));
    T(@"realpath: after a relink every checkout resolves fresh", @"yes", c5 >= (uint64_t)n ? @"yes" : @"no");
    Info([NSString stringWithFormat:@"after the rename: %llu realpath calls in %.1f ms; after the relink: %llu in %.1f ms",
          (unsigned long long)c4, t4, (unsigned long long)c5, t5]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
        if (argc < 3 || !home.length) { fprintf(stderr, "usage: MINMACS_HOME=... realpath <fixture dir> cache | scan <n>\n"); return 2; }
        NSString *dir = @(argv[1]).stringByStandardizingPath;
        char b[PATH_MAX];
        NSString *rh = realpath(home.fileSystemRepresentation, b) ? @(b) : home;
        NSString *rd = realpath(dir.fileSystemRepresentation, b) ? @(b) : dir;
        if (![rd hasPrefix:[rh stringByAppendingString:@"/"]]) { fprintf(stderr, "realpath: the fixture dir must sit inside MINMACS_HOME\n"); return 9; }
        MMRegisterExpert([TExpert new]);
        if (!strcmp(argv[2], "cache")) Cache(dir);
        else if (!strcmp(argv[2], "scan") && argc == 4) Scans(dir, atoi(argv[3]), NO);
        else if (!strcmp(argv[2], "lean") && argc == 4) { gEvery = 50; Scans(dir, atoi(argv[3]), YES); }
        else { fprintf(stderr, "realpath: unknown mode %s\n", argv[2]); return 2; }
        printf("END\n");
    }
    return 0;
}
