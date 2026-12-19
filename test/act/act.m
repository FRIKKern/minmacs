// The Act checks, issue #18. test/act.sh builds this with all of Sources/Core, then runs it.
// Findings, reviews and the graph are the real ones. The graph's fact source is the test's own, which reads
// each fixture again, as the app's source reads Senses and Know.
// Usage: acttest <fixture binary> <fixture dir>
// Every process, file and repo it acts on is a fixture it or act.sh made inside $MINMACS_HOME.
// It prints one line per check, CHECK<tab>name<tab>want<tab>got, and act.sh hands each to check.
#import <fcntl.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <libproc.h>
#import <netinet/in.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import "Core/Act/MMTestSpawned.h"
#import "Core/MMCore.h"

extern char **environ;
NSString *MMStopWhyNot(MMProcKey key);

static void T(NSString *name, id want, id got) {
    printf("CHECK\t%s\t%s\t%s\n", name.UTF8String, [want description].UTF8String ?: "", [got description].UTF8String ?: "(nil)");
    fflush(stdout);
}
static NSString *YN(BOOL b) { return b ? @"yes" : @"no"; }
static NSString *Or(NSString *s) { return s ?: @"nil"; }
static NSString *Pre(NSString *s, NSUInteger n) { return s.length > n ? [s substringToIndex:n] : Or(s); }

/// Runs block on a background queue and waits. dispatch_sync from main would run it on main.
static void OffMain(void (^block)(void)) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_queue_create("no.guerrilla.minmacs.acttest.run", DISPATCH_QUEUE_SERIAL), ^{ block(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

static NSString *gFixture, *gDir, *gExpert = @"acttest";
static NSMutableArray<NSValue *> *gStarted;    // keys of the processes this test started; it stops these and nothing else

#pragma mark - Fixture processes

static MMProcKey KeyOf(pid_t pid) {
    struct kinfo_proc kp; size_t len = sizeof kp;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    MMProcKey k = { pid, 0 };
    if (sysctl(mib, 4, &kp, &len, NULL, 0) == 0 && len) k.startSec = (uint64_t)kp.kp_proc.p_starttime.tv_sec;
    return k;
}
static NSValue *V(MMProcKey k) { return [NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]; }
static MMProcKey Spawn(NSString *mode, int seconds) {
    pid_t pid = 0;
    char secs[16]; snprintf(secs, sizeof secs, "%d", seconds);
    char *argv[] = { (char *)gFixture.fileSystemRepresentation, (char *)mode.UTF8String, secs, NULL };
    if (posix_spawn(&pid, gFixture.fileSystemRepresentation, NULL, NULL, argv, environ) != 0) return (MMProcKey){0, 0};
    usleep(100000);
    MMProcKey k = KeyOf(pid);
    [gStarted addObject:V(k)];
    if (!MMTestRegisterSpawned(pid)) abort();
    return k;
}
static void Reap(void) { int st; while (waitpid(-1, &st, WNOHANG) > 0) {} }
static BOOL Running(MMProcKey k) { Reap(); return MMProcAlive(k); }
static void WaitGone(MMProcKey k, double secs) {
    for (int i = 0; i < secs * 20 && Running(k); i++) usleep(50000);
}

#pragma mark - Files and git

static NSString *Path(NSString *name) { return [gDir stringByAppendingPathComponent:name]; }
static void Write(NSString *path, NSString *text) { [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
static BOOL Exists(NSString *path) { return [NSFileManager.defaultManager fileExistsAtPath:path]; }
static double MTime(NSString *path) {
    return [[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate timeIntervalSince1970];
}
static int Git(NSString *dir, NSArray *args, NSString **out) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/git"];
    t.arguments = [@[@"-C", dir] arrayByAddingObjectsFromArray:args];
    NSPipe *p = [NSPipe pipe];
    t.standardOutput = p; t.standardError = p;
    if (![t launchAndReturnError:nil]) return -1;
    NSData *d = [p.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    if (out) *out = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return t.terminationStatus;
}

#pragma mark - Findings, reviews and the test policy

typedef void (^Change)(MMFindingBuilder *b);

/// A copy of f with change applied, through the one way to make a finding.
static MMFinding *Remake(MMFinding *f, Change change) {
    return [MMFinding expert:f.expert kind:f.kind stableKey:f.stableKey build:^(MMFindingBuilder *b) {
        b.instanceKey = f.instanceKey; b.title = f.title; b.path = f.path; b.fingerprint = f.fingerprint;
        b.ownerPath = f.ownerPath; b.owner = f.owner; b.cost = f.cost; b.evidence = f.evidence;
        b.keepReasons = f.keepReasons; b.proposal = f.proposal; b.procs = f.procs; b.facts = f.facts;
        if (change) change(b);
    }];
}
static MMFinding *Finding(NSString *kind, NSString *key) {
    return [MMFinding expert:gExpert kind:kind stableKey:key build:^(MMFindingBuilder *b) {
        b.title = key; b.fingerprint = @"fp1"; b.keepReasons = @[]; b.facts = @{};
        b.proposal = [MMProposal verb:@"remove" title:@"Remove" reversibility:MMReversibleTrash];
    }];
}
static MMFinding *ProcFinding(MMProcKey k) {
    return Remake(Finding(@"proc", [NSString stringWithFormat:@"fixture-%d", k.pid]), ^(MMFindingBuilder *b) {
        b.procs = @[V(k)];
        b.proposal = [MMProposal verb:@"stop" title:@"Stop" reversibility:MMReversibleRestart];
    });
}
static MMFinding *FileFinding(NSString *path) {
    return Remake(Finding(@"file", path.lastPathComponent), ^(MMFindingBuilder *b) {
        b.path = path;
        b.facts = @{@"mtime": @(MTime(path))};
    });
}
static MMFinding *TreeFinding(NSString *path) {
    return Remake(Finding(@"worktree", path.lastPathComponent), ^(MMFindingBuilder *b) {
        b.path = path;
        b.proposal = [MMProposal verb:@"remove" title:@"Remove" reversibility:MMReversibleBundle];
    });
}
static MMVerdict *Verdict(MMFinding *f, MMVerdictKind kind, double confidence) {
    MMVerdict *v = [MMVerdict new];
    v.kind = kind; v.confidence = confidence; v.findingID = f.findingID; v.fingerprint = f.fingerprint; v.reason = @"quiet for days";
    return v;
}
static MMReview *Review(NSArray<MMVerdict *> *verdicts) {
    MMReview *r = [MMReview new];
    r.expert = gExpert; r.at = NSDate.date;
    NSMutableDictionary *d = [NSMutableDictionary new];
    for (MMVerdict *v in verdicts) d[v.findingID] = v;
    r.verdicts = d;
    return r;
}

/// Facts with what the test's source read fresh from the fixture, by name.
@interface ACTFacts : MMFacts
@property NSDictionary *values;
@end
@implementation ACTFacts
@end
static NSDictionary *ValuesOf(MMFacts *f) { return [f isKindOfClass:ACTFacts.class] ? ((ACTFacts *)f).values : nil; }

/// The test's fact source for the real MMGraph. freshFactsFor: reads the fixture again through gGather.
static MMFacts *(^gGather)(MMFinding *f);
@interface ACTSource : NSObject <MMFactSource>
@end
@implementation ACTSource
- (MMFacts *)factsFor:(uint64_t)generation { return nil; }
- (MMFacts *)freshFactsFor:(MMFinding *)finding { MMFacts *(^g)(MMFinding *) = gGather; return g ? g(finding) : nil; }
@end

/// Reads each fixture again, as the app's fact source does for -[MMGraph freshFactsFor:].
static MMFacts *Gather(MMFinding *f) {
    if ([f.facts[@"unverifiable"] boolValue]) return nil;
    NSMutableDictionary *v = [NSMutableDictionary new];
    if ([f.kind isEqualToString:@"proc"]) {
        MMProcKey k; [f.procs.firstObject getValue:&k size:sizeof k];
        v[@"alive"] = @(Running(k));
        v[@"busy"] = @(Exists(Path([NSString stringWithFormat:@"busy-%d", k.pid])));
    } else if ([f.kind isEqualToString:@"file"]) {
        v[@"exists"] = @(Exists(f.path));
        v[@"mtime"] = @(MTime(f.path));
    } else if ([f.kind isEqualToString:@"worktree"]) {
        NSString *out = nil;
        int st = Git(f.path, @[@"status", @"--porcelain"], &out);
        v[@"dirty"] = @(st != 0 ? -1 : (NSInteger)(out.length ? [out componentsSeparatedByString:@"\n"].count : 0));
    }
    ACTFacts *facts = [ACTFacts generation:0 sample:nil power:nil agents:nil sessions:nil worktrees:nil clutter:nil git:nil];
    facts.values = v;
    return facts;
}

@interface MMTestPolicy : NSObject <MMExpertPolicy>
@end
@implementation MMTestPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    NSDictionary *v = ValuesOf(facts);
    if ([f.kind isEqualToString:@"proc"]) {
        if (![v[@"alive"] boolValue]) return @"cannot verify: the process is gone";
        if ([v[@"busy"] boolValue]) return @"an agent works here";
    } else if ([f.kind isEqualToString:@"file"]) {
        if (![v[@"exists"] boolValue]) return @"cannot verify: the file is gone";
        if ([v[@"mtime"] doubleValue] > [f.facts[@"mtime"] doubleValue]) return @"changed since it was found";
    } else if ([f.kind isEqualToString:@"worktree"]) {
        NSInteger d = [v[@"dirty"] integerValue];
        if (d < 0) return @"cannot verify: git status failed";
        if (d > 0) return [NSString stringWithFormat:@"%ld change%@ not committed", (long)d, d == 1 ? @"" : @"s"];
    }
    return nil;
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r {
    NSNumber *work = f.facts[@"lastWork"];
    return work && work.doubleValue > r.at.timeIntervalSince1970 ? @"worked on after the last review" : nil;
}
- (NSString *)modeKeeps:(MMFinding *)f mode:(MMMode)m review:(MMReview *)r {
    return m == MMModeProactive && [f.facts[@"young"] boolValue] ? @"Proactive waits 7 quiet days" : nil;
}
@end

#pragma mark - Test actions

@interface MMTestAction : NSObject <MMAction>
@property MMFinding *finding;
@property (copy) NSString *kind;
@property (copy) NSString *(^check)(void);
@property (copy) BOOL (^work)(MMUndoRecord *r, NSString **error);
@end
@implementation MMTestAction
- (NSString *)recheck { return self.check ? self.check() : nil; }
- (NSString *)dryRun { return @"would act on the fixture"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error { return self.work(record, error); }
@end
static MMTestAction *Action(MMFinding *f, NSString *kind, BOOL (^work)(MMUndoRecord *, NSString **)) {
    MMTestAction *a = [MMTestAction new];
    a.finding = f; a.kind = kind; a.work = work;
    return a;
}

@interface MMFakeNotifier : NSObject <MMNotifier>
@property NSMutableArray<NSDictionary *> *posts;
@end
@implementation MMFakeNotifier
- (void)post:(NSString *)title body:(NSString *)body undoRid:(NSString *)undoRid passive:(BOOL)passive expert:(NSString *)expert {
    [self.posts addObject:@{@"title": title ?: @"", @"body": body ?: @"", @"rid": undoRid ?: @"", @"passive": @(passive), @"expert": expert ?: @""}];
}
@end

static NSUInteger RecordCount(void) { return [MMUndo.shared recent:gExpert limit:0].count; }
static void SetSince(double ago) {
    Write([MMSupportDir() stringByAppendingPathComponent:@"watching-since"], [NSString stringWithFormat:@"%.0f\n", NSDate.date.timeIntervalSince1970 - ago]);
}

#pragma mark - Sections

static void Modes(void) {
    for (NSString *e in @[@"minmacs", @"locohost", @"workforest", @"noonoo", @"insomnia"])
        T([NSString stringWithFormat:@"%@ starts in Proactive", e], @"proactive", MMModeName(MMModeFor(e)));
    MMSetMode(gExpert, MMModeEager, @"test");
    T(@"a mode set is the mode read", @"eager", MMModeName(MMModeFor(gExpert)));
    MMSetMode(gExpert, MMModeIdle, @"test");
    T(@"Idle reads back", @"idle", MMModeName(MMModeFor(gExpert)));
    T(@"mode names parse in any case", @"2", @(MMModeFrom(@"Eager")).stringValue);
    T(@"an unknown mode name is -1", @"-1", @(MMModeFrom(@"lazy")).stringValue);
    MMSetMode(gExpert, MMModeProactive, @"test");

    T(@"before the first launch no mode may act", @"no", YN(MMWatchedLongEnough(gExpert)));
    T(@"before the first launch a whole day is left", @"86400", @((NSInteger)MMWatchingLeft(gExpert)).stringValue);
    MMStartWatching();
    T(@"the first launch starts the day of watching", @"yes", YN(Exists([MMSupportDir() stringByAppendingPathComponent:@"watching-since"])));
    T(@"right after it no mode may act", @"no", YN(MMWatchedLongEnough(gExpert)));
    SetSince(25 * 3600);
    MMStartWatching();
    T(@"a later launch does not restart the day", @"yes", YN(MMWatchedLongEnough(gExpert)));
    T(@"after a day nothing is left to wait", @"0", @((NSInteger)MMWatchingLeft(gExpert)).stringValue);
    // A stamp written while the clock ran ahead must not make every mode wait past a day.
    SetSince(-3 * 86400);
    T(@"a stamp in the future waits a day at most", @"86400", @((NSInteger)MMWatchingLeft(gExpert)).stringValue);
    MMStartWatching();
    double stamp = [[NSString stringWithContentsOfFile:[MMSupportDir() stringByAppendingPathComponent:@"watching-since"]
                                              encoding:NSUTF8StringEncoding error:nil] doubleValue];
    T(@"a later launch rewrites it", @"yes", YN(stamp > 0 && fabs(stamp - NSDate.date.timeIntervalSince1970) <= 60));
    SetSince(25 * 3600);
}

static void MustKeep(void) {
    MMTestPolicy *p = [MMTestPolicy new];
    MMProcKey k = Spawn(@"plain", 30);
    MMFinding *pf = ProcFinding(k);
    T(@"MustKeep: no finding cannot be verified", @"cannot verify: there is no finding", Or(MMMustKeep(nil, Gather(pf), nil, p)));
    T(@"MustKeep: no policy cannot be verified", @"cannot verify: the expert has no rules", Or(MMMustKeep(pf, Gather(pf), nil, nil)));
    MMFinding *uf = Remake(ProcFinding(k), ^(MMFindingBuilder *b) { b.facts = @{@"unverifiable": @YES}; });
    T(@"MustKeep: no fresh facts cannot be verified", @"cannot verify: fresh facts could not be gathered", Or(MMMustKeep(uf, Gather(uf), nil, p)));
    T(@"MustKeep: a live fixture process is free", @"nil", Or(MMMustKeep(pf, Gather(pf), nil, p)));
    Write(Path([NSString stringWithFormat:@"busy-%d", k.pid]), @"x");
    T(@"MustKeep: a work keep on fresh facts", @"an agent works here", Or(MMMustKeep(pf, Gather(pf), nil, p)));
    kill(k.pid, SIGTERM); WaitGone(k, 3);
    T(@"MustKeep: a process gone since the snapshot is kept", @"cannot verify: the process is gone", Or(MMMustKeep(pf, Gather(pf), nil, p)));

    NSString *file = Path(@"keep-file.txt");
    Write(file, @"one");
    MMFinding *ff = FileFinding(file);
    T(@"MustKeep: an unchanged fixture file is free", @"nil", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:5]} ofItemAtPath:file error:nil];
    T(@"MustKeep: a file changed after the snapshot is kept", @"changed since it was found", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    ff = Remake(FileFinding(file), ^(MMFindingBuilder *b) { b.keepReasons = @[@"3 uncommitted files"]; });
    T(@"MustKeep: a snapshot keep reason holds", @"3 uncommitted files", Or(MMMustKeep(ff, Gather(ff), nil, p)));

    NSString *wt = NSProcessInfo.processInfo.environment[@"ACT_WORKTREE"];
    MMFinding *tf = TreeFinding(wt);
    T(@"MustKeep: a clean fixture worktree is free", @"nil", Or(MMMustKeep(tf, Gather(tf), nil, p)));
    Write([wt stringByAppendingPathComponent:@"new.txt"], @"work");
    T(@"MustKeep: an untracked file in the worktree keeps it", @"1 change not committed", Or(MMMustKeep(tf, Gather(tf), nil, p)));
    [NSFileManager.defaultManager removeItemAtPath:[wt stringByAppendingPathComponent:@"new.txt"] error:nil];
    MMFinding *gone = TreeFinding(Path(@"no-such-worktree"));
    T(@"MustKeep: a worktree git cannot read is kept", @"cannot verify: git status failed", Or(MMMustKeep(gone, Gather(gone), nil, p)));

    ff = FileFinding(file);
    MMReview *r = Review(@[Verdict(ff, MMVerdictGo, 0.9)]);
    T(@"MustKeep: a fresh review that covers it lets it go", @"nil", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r.expert = @"other";
    T(@"MustKeep: a review of another expert keeps", @"the review is for another expert", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r.expert = gExpert; r.error = @"usage limit";
    T(@"MustKeep: a failed review keeps", @"the last review failed", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r.error = nil; r.at = [NSDate dateWithTimeIntervalSinceNow:-7 * 3600];
    T(@"MustKeep: an old review keeps", @"the last review is 7 hours old", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r.verdicts[ff.findingID].madeAt = r.at;
    r.at = NSDate.date;
    T(@"MustKeep: a fresh pass cannot renew an old verdict", @"the model verdict is too old", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r.verdicts = @{};
    T(@"MustKeep: a finding not in the review is kept", @"not in the last review", Or(MMMustKeep(ff, Gather(ff), r, p)));
    r = Review(@[Verdict(ff, MMVerdictGo, 0.9)]);
    ff = Remake(ff, ^(MMFindingBuilder *b) { b.fingerprint = @"fp2"; });
    T(@"MustKeep: a finding that moved since the review is kept", @"changed since the last review", Or(MMMustKeep(ff, Gather(ff), r, p)));
    NSNumber *mtime = ff.facts[@"mtime"];
    ff = Remake(ff, ^(MMFindingBuilder *b) {
        b.fingerprint = @"fp1";
        b.facts = @{@"mtime": mtime, @"lastWork": @(NSDate.date.timeIntervalSince1970 + 60)};
    });
    T(@"MustKeep: the expert's review keep holds", @"worked on after the last review", Or(MMMustKeep(ff, Gather(ff), r, p)));

    ff = FileFinding(file);
    [MMKeep keep:ff.stableKey expert:gExpert until:[NSDate dateWithTimeIntervalSinceNow:7 * 86400 + 60] by:@"test" name:@"fixture"];
    T(@"MustKeep: a timed keep holds by stable key", @"kept by you for 7 days more", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    MMFinding *again = Remake(FileFinding(file), ^(MMFindingBuilder *b) { b.instanceKey = @"another-instance"; });
    T(@"MustKeep: the timed keep survives a new instance", @"yes", YN([Or(MMMustKeep(again, Gather(again), nil, p)) hasPrefix:@"kept by you"]));
    [MMKeep keep:ff.stableKey expert:gExpert until:nil by:@"test" name:@"fixture"];
    T(@"MustKeep: an ended keep no longer holds", @"nil", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    [MMKeep keep:ff.stableKey expert:gExpert until:[NSDate dateWithTimeIntervalSinceNow:-1] by:@"test" name:@"fixture"];
    T(@"MustKeep: a passed keep no longer holds", @"nil", Or(MMMustKeep(ff, Gather(ff), nil, p)));

    NSString *rules = [MMExpertDir(gExpert) stringByAppendingPathComponent:@"rules.json"];
    // Use the finding's spelling. Standardizing /private/tmp changes it to /tmp,
    // while the prefix match deliberately compares literal strings.
    for (NSString *entry in @[ff.stableKey, [ff.path.stringByDeletingLastPathComponent stringByAppendingString:@"/*"], @"*keep-fi*"]) {
        Write(rules, [NSString stringWithFormat:@"{\"protect\": [\"%@\"]}", entry]);
        T([NSString stringWithFormat:@"MustKeep: the protect entry %@ holds", [entry hasPrefix:@"/"] ? @"<dir>/*" : entry], @"protected", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    }
    // An entry written with ~ matches a full path under home. Only strings are compared; no file is read.
    Write(rules, @"{\"protect\": [\"~/mm-act-fixture-none/*\"]}");
    T(@"MustKeep: a protect entry with ~ matches the full path", @"yes",
      YN([MMKeep isProtected:[NSHomeDirectory() stringByAppendingPathComponent:@"mm-act-fixture-none/x"] expert:gExpert]));
    Write(rules, @"{\"protect\": [\"other*\"]}");
    T(@"MustKeep: a protect entry that does not match lets go", @"nil", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    Write([MMExpertDir(@"core") stringByAppendingPathComponent:@"rules.json"], @"{\"protect\": [\"*keep-file*\"]}");
    T(@"MustKeep: the shared protect list holds for every expert", @"protected", Or(MMMustKeep(ff, Gather(ff), nil, p)));
    Write([MMExpertDir(@"core") stringByAppendingPathComponent:@"rules.json"], @"{\"protect\": []}");
}

static void Plans(void) {
    MMTestPolicy *p = [MMTestPolicy new];
    NSString *file = Path(@"plan-file.txt");
    Write(file, @"plan");
    MMFinding *f = FileFinding(file);
    MMFacts *facts = Gather(f);
    MMPlanEntry *(^one)(MMFinding *, MMReview *, MMMode) = ^(MMFinding *x, MMReview *r, MMMode m) {
        return MMPlan(@[x], facts, r, m, p).firstObject;
    };
    MMReview *sure = Review(@[Verdict(f, MMVerdictGo, 0.9)]);
    MMPlanEntry *e = one(f, sure, MMModeIdle);
    T(@"plan: Idle acts on nothing", @"no Idle mode only reports", [NSString stringWithFormat:@"%@ %@", YN(e.act), e.why]);
    T(@"plan: Proactive acts on a sure go", @"yes", YN(one(f, sure, MMModeProactive).act));
    MMReview *maybe = Review(@[Verdict(f, MMVerdictGo, 0.7)]);
    T(@"plan: Proactive keeps a go under 80%", @"no", YN(one(f, maybe, MMModeProactive).act));
    T(@"plan: Eager acts on a go of 70%", @"yes", YN(one(f, maybe, MMModeEager).act));
    MMReview *judged = Review(@[Verdict(f, MMVerdictGo, 0.5)]);
    judged.verdicts[f.findingID].judged = YES;
    T(@"plan: Eager acts on what the judge let go", @"yes", YN(one(f, judged, MMModeEager).act));
    T(@"plan: Eager keeps a go of 50% the judge did not make", @"no", YN(one(f, Review(@[Verdict(f, MMVerdictGo, 0.5)]), MMModeEager).act));
    MMReview *ev = Review(@[Verdict(f, MMVerdictGo, 0.95)]);
    ev.verdicts[f.findingID].keepEvidence = @"a PR is open";
    T(@"plan: keep evidence holds in Eager", @"evidence: a PR is open", one(f, ev, MMModeEager).why);
    T(@"plan: a keep verdict holds in Eager", @"no", YN(one(f, Review(@[Verdict(f, MMVerdictKeep, 0.9)]), MMModeEager).act));
    T(@"plan: no review, no action", @"no review yet", one(f, nil, MMModeEager).why);
    NSString *wt = NSProcessInfo.processInfo.environment[@"ACT_WORKTREE"];
    MMFinding *tf = TreeFinding(wt);
    MMReview *tr = Review(@[Verdict(tf, MMVerdictGo, 0.95)]);
    MMPlanEntry *te = MMPlan(@[tf], Gather(tf), tr, MMModeProactive, p).firstObject;
    T(@"plan: decision 7, Proactive keeps commits on no remote", @"no", YN(te.act));
    T(@"plan: decision 7, Eager may act on them", @"yes", YN(MMPlan(@[tf], Gather(tf), tr, MMModeEager, p).firstObject.act));
    MMFinding *force = Remake(FileFinding(file), ^(MMFindingBuilder *b) {
        b.proposal = [MMProposal verb:@"stop" title:@"Force Stop" reversibility:MMReversibleRestart needsForce:YES];
    });
    T(@"plan: a mode never makes a second request", @"no", YN(one(force, Review(@[Verdict(force, MMVerdictGo, 1)]), MMModeEager).act));
    NSNumber *fmtime = f.facts[@"mtime"];
    MMFinding *young = Remake(FileFinding(file), ^(MMFindingBuilder *b) { b.facts = @{@"mtime": fmtime, @"young": @YES}; });
    T(@"plan: the expert's mode rule holds", @"Proactive waits 7 quiet days", one(young, sure, MMModeProactive).why);
    T(@"plan: the expert's mode rule is only for its mode", @"yes", YN(one(young, sure, MMModeEager).act));
    MMFinding *none = Remake(FileFinding(file), ^(MMFindingBuilder *b) { b.proposal = nil; });
    T(@"plan: a finding with no proposal is left alone", @"nothing to do", one(none, sure, MMModeEager).why);
    MMFinding *kept = Remake(FileFinding(file), ^(MMFindingBuilder *b) { b.keepReasons = @[@"an agent works here"]; });
    T(@"plan: MustKeep comes before the mode", @"an agent works here", one(kept, sure, MMModeEager).why);
    SetSince(3600);
    e = one(f, sure, MMModeEager);
    T(@"plan: nothing acts during the day of watching", @"no", YN(e.act));
    T(@"plan: the day of watching says what it would do", @"would act", Pre(e.why, 9));
    SetSince(25 * 3600);
}

static void Runs(void) {
    MMTestPolicy *p = [MMTestPolicy new];
    gGather = ^MMFacts *(MMFinding *f) { return Gather(f); };
    NSString *file = Path(@"run-file.txt");
    Write(file, @"run");
    MMFinding *f = FileFinding(file);
    __block NSString *seen = nil;
    MMTestAction *a = Action(f, @"trash", ^BOOL(MMUndoRecord *r, NSString **error) {
        seen = @([MMUndo.shared record:r.rid].state).stringValue;
        NSError *e = nil;
        if (![MMUndo.shared trash:[NSURL fileURLWithPath:file] record:r error:&e]) { *error = e.localizedDescription; return NO; }
        return YES;
    });

    NSString *mainErr = nil;
    (void)MMRunAction(a, p, nil, @"manual", @"test", &mainErr);
    T(@"run: never on the main thread", @"an action never runs on the main thread", Or(mainErr));
    T(@"run: the file is untouched after a refused run", @"yes", YN(Exists(file)));

    MMUndoRecord *(^run)(id<MMAction>, MMReview *, NSString *, NSString **) = ^(id<MMAction> act, MMReview *r, NSString *by, NSString **err) {
        __block MMUndoRecord *rec = nil; __block NSString *e = nil;
        OffMain(^{ rec = MMRunAction(act, p, r, by, @"test", &e); });
        if (err) *err = e;
        return rec;
    };

    NSString *err = nil;
    a.check = ^NSString *{ return @"the menu row is out of date"; };
    NSUInteger before = RecordCount();
    T(@"run: a failed recheck stops it", @"nil", Or(run(a, nil, @"manual", &err).rid));
    T(@"run: a failed recheck says why", @"cannot run now: the menu row is out of date", Or(err));
    a.check = nil;

    [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:5]} ofItemAtPath:file error:nil];
    T(@"run: fresh facts right before acting keep it", @"nil", Or(run(a, nil, @"manual", &err).rid));
    T(@"run: the fresh keep says why", @"kept: changed since it was found", Or(err));
    T(@"run: a kept action writes no undo record", @(before).stringValue, @(RecordCount()).stringValue);
    f = FileFinding(file); a.finding = f;

    gGather = nil;
    T(@"run: without fresh facts nothing runs", @"kept: cannot verify: fresh facts could not be gathered",
      (run(a, nil, @"manual", &err), Or(err)));
    gGather = ^MMFacts *(MMFinding *x) { return Gather(x); };

    MMSetMode(gExpert, MMModeProactive, @"test");
    MMReview *r = Review(@[Verdict(f, MMVerdictGo, 0.9)]);
    run(a, r, @"eager", &err);
    T(@"run: a mode run checks the mode again", @"kept: the mode is now proactive", Or(err));
    run(a, nil, @"proactive", &err);
    T(@"run: a mode run needs a review", @"kept: no review yet", Or(err));
    SetSince(60);
    run(a, r, @"proactive", &err);
    T(@"run: a mode run waits for the day of watching", @"kept: MinMacs watches", Pre(err, 21));
    SetSince(25 * 3600);

    MMUndoRecord *rec = run(a, r, @"proactive", &err);
    T(@"run: the undo record was pending when the action ran", @(MMUndoPending).stringValue, Or(seen));
    T(@"run: the record ends done", @(MMUndoDone).stringValue, @(rec.state).stringValue);
    T(@"run: the record keeps who and why", @"proactive test trash", [NSString stringWithFormat:@"%@ %@ %@", rec.by, rec.why, rec.kind]);
    NSString *inTrash = [rec.payload[@"trashed"] firstObject][@"to"];
    T(@"undo: the file went to the Trash", @"no yes", [NSString stringWithFormat:@"%@ %@", YN(Exists(file)), YN(Exists(inTrash))]);
    T(@"undo: the record can be restored", @"yes", YN(rec.canRestore));
    T(@"undo: restore moves it back from the Trash", @"nil", Or([MMUndo.shared restore:rec.rid]));
    T(@"undo: it is back and the Trash no longer holds it", @"yes no", [NSString stringWithFormat:@"%@ %@", YN(Exists(file)), YN(Exists(inTrash))]);
    T(@"undo: the record is now restored", @(MMUndoRestored).stringValue, @([MMUndo.shared record:rec.rid].state).stringValue);
    T(@"undo: a second restore is refused", @"it was already restored", Or([MMUndo.shared restore:rec.rid]));

    f = FileFinding(file);
    MMTestAction *bad = Action(f, @"trash", ^BOOL(MMUndoRecord *x, NSString **error) { *error = @"the fixture said no"; return NO; });
    rec = run(bad, nil, @"manual", &err);
    T(@"run: a failed action leaves a failed record", @"failed the fixture said no",
      [NSString stringWithFormat:@"%@ %@", rec.state == MMUndoFailed ? @"failed" : @"other", rec.error]);
}

static void Stops(void) {
    MMProcKey one = { 1, KeyOf(1).startSec };
    T(@"stop: pid 1 is never signaled", @"pid 1 is never signaled", Or(MMStopWhyNot(one)));
    T(@"stop: MinMacs never signals itself", @"MinMacs never signals itself", Or(MMStopWhyNot(KeyOf(getpid()))));
    // A root process, found by a read-only sysctl. MMStopWhyNot only reads; nothing is signaled.
    int mib[3] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL };
    size_t len = 0; sysctl(mib, 3, NULL, &len, NULL, 0);
    struct kinfo_proc *all = malloc(len); MMProcKey rootKey = { 0, 0 };
    if (sysctl(mib, 3, all, &len, NULL, 0) == 0)
        for (size_t i = 0; i < len / sizeof *all; i++)
            if (all[i].kp_eproc.e_ucred.cr_uid == 0 && all[i].kp_proc.p_pid > 1 && all[i].kp_proc.p_stat != SZOMB) {
                rootKey.pid = all[i].kp_proc.p_pid; rootKey.startSec = (uint64_t)all[i].kp_proc.p_starttime.tv_sec; break;
            }
    free(all);
    T(@"stop: another user's process is never signaled", @"it belongs to another user", Or(MMStopWhyNot(rootKey)));

    MMProcKey k = Spawn(@"plain", 30);
    MMProcKey reused = { k.pid, k.startSec + 1 };
    T(@"stop: a reused pid is refused", @"its pid now belongs to another process", Or(MMStopWhyNot(reused)));
    MMStop(@[V(reused)], MMStopTerm, 0.5);
    T(@"stop: the process behind a reused pid keeps running", @"yes", YN(Running(k)));
    NSArray *left = MMStop(@[V(k)], MMStopKill, 0.5);
    T(@"stop: SIGKILL is never the first request", @"yes 1", [NSString stringWithFormat:@"%@ %lu", YN(Running(k)), (unsigned long)left.count]);
    left = MMStop(@[V(k)], MMStopTerm, 3);
    Reap();
    T(@"stop: SIGTERM stops a fixture", @"no 0", [NSString stringWithFormat:@"%@ %lu", YN(Running(k)), (unsigned long)left.count]);
    T(@"stop: a gone process is not signaled again", @"it has already exited", Or(MMStopWhyNot(k)));

    MMProcKey stubborn = Spawn(@"ignore-term", 30);
    left = MMStop(@[V(stubborn)], MMStopTerm, 1);
    T(@"stop: a fixture that ignores SIGTERM is still running", @"yes 1", [NSString stringWithFormat:@"%@ %lu", YN(Running(stubborn)), (unsigned long)left.count]);
    left = MMStop(@[V(stubborn)], MMStopKill, 3);
    Reap();
    T(@"stop: SIGKILL on the second request stops it", @"no 0", [NSString stringWithFormat:@"%@ %lu", YN(Running(stubborn)), (unsigned long)left.count]);

    MMProcKey plain = Spawn(@"plain", 30);
    left = MMQuitApps(@[V(plain)], MMStopTerm, 0.3);
    T(@"quit: a process that is not an app is not quit", @"yes 1", [NSString stringWithFormat:@"%@ %lu", YN(Running(plain)), (unsigned long)left.count]);
    left = MMQuitApps(@[V(KeyOf(getpid()))], MMStopKill, 0.1);
    T(@"quit: MinMacs never quits itself", @"1", @(left.count).stringValue);

    // A stop action with its restart command, then Undo starts it again.
    MMTestPolicy *p = [MMTestPolicy new];
    gGather = ^MMFacts *(MMFinding *x) { return Gather(x); };
    MMFinding *f = ProcFinding(plain);
    MMTestAction *a = Action(f, @"stop", ^BOOL(MMUndoRecord *r, NSString **error) {
        [MMUndo.shared note:r payload:@{@"restart": @{@"command": [NSString stringWithFormat:@"exec '%@' plain 20", gFixture],
                                                       @"cwd": gDir, @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
        if (MMStop(f.procs, MMStopTerm, 3).count) { *error = @"still running"; return NO; }
        return YES;
    });
    a.check = ^NSString *{ return Running(plain) ? nil : @"it has already exited"; };
    __block MMUndoRecord *rec = nil; __block NSString *err = nil;
    OffMain(^{
        rec = MMRunAction(a, p, nil, @"manual", @"test", &err);
    });
    Reap();
    T(@"stop action: the fixture is stopped and the record done", @"no done", [NSString stringWithFormat:@"%@ %@", YN(Running(plain)), rec.state == MMUndoDone ? @"done" : Or(err)]);
    T(@"stop action: undo runs the restart command", @"nil", Or([MMUndo.shared restore:rec.rid]));
    pid_t again = [[MMUndo.shared record:rec.rid].payload[@"restored"][@"restartedPid"] intValue];
    if (again > 0) {
        [gStarted addObject:V(KeyOf(again))];
        if (!MMTestRegisterSpawned(again)) abort();
    }
    usleep(300000);
    T(@"stop action: the restarted fixture runs", @"yes", YN(again > 0 && Running(KeyOf(again))));
    if (again > 0 && Running(KeyOf(again))) { MMStop(@[V(KeyOf(again))], MMStopTerm, 3); Reap(); }

    // Two restores of one stop record at once, as the notification's Undo and the menu's Undo can ask.
    // Only one may run the restart command.
    MMUndoRecord *twice = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"twice" subject:@"twice" why:@"test" by:@"proactive"
                                        parent:nil payload:@{@"restart": @{@"command": [NSString stringWithFormat:@"exec '%@' plain 20", gFixture],
                                                                           @"cwd": gDir, @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:twice ok:YES freed:0 error:nil];
    __block NSInteger ran = 0;
    dispatch_group_t g = dispatch_group_create();
    for (int i = 0; i < 2; i++)
        dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (![MMUndo.shared restore:twice.rid]) @synchronized (gStarted) { ran++; }
        });
    dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
    pid_t once = [[MMUndo.shared record:twice.rid].payload[@"restored"][@"restartedPid"] intValue];
    if (once > 0) {
        [gStarted addObject:V(KeyOf(once))];
        if (!MMTestRegisterSpawned(once)) abort();
    }
    T(@"undo: two restores at once run the restart once", @"1", @(ran).stringValue);

    // A stop that failed left its server running. Restoring its record must not start a second copy.
    NSString *marker = [gDir stringByAppendingPathComponent:@"failed-stop-restarted"];
    MMUndoRecord *failed = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"failed" subject:@"failed" why:@"test" by:@"manual"
                                         parent:nil payload:@{@"restart": @{@"command": [NSString stringWithFormat:@"touch '%@'", marker],
                                                                            @"cwd": gDir, @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:failed ok:NO freed:0 error:@"it ignored SIGTERM"];
    T(@"undo: a failed stop cannot be restored", @"no", YN([MMUndo.shared record:failed.rid].canRestore));
    T(@"undo: restoring a failed stop says why", @"the action failed and changed nothing, so there is nothing to restore",
      Or([MMUndo.shared restore:failed.rid]));
    usleep(300000);
    T(@"undo: restoring a failed stop runs no restart command", @"no", YN([NSFileManager.defaultManager fileExistsAtPath:marker]));
    usleep(200000);
    if (once > 0 && Running(KeyOf(once))) { MMStop(@[V(KeyOf(once))], MMStopTerm, 3); Reap(); }
}

static int UndoListener(int family, unsigned *port) {
    int fd = socket(family, SOCK_STREAM, 0);
    int onlyIPv6 = 1;
    uint16_t networkPort = htons((uint16_t)*port);
    struct sockaddr_in6 v6 = { .sin6_len = sizeof v6, .sin6_family = AF_INET6, .sin6_port = networkPort, .sin6_addr = IN6ADDR_LOOPBACK_INIT };
    struct sockaddr_in v4 = { .sin_len = sizeof v4, .sin_family = AF_INET, .sin_port = networkPort, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    struct sockaddr *address = family == AF_INET ? (struct sockaddr *)&v4 : (struct sockaddr *)&v6;
    socklen_t length = address->sa_len;
    BOOL listening = fd >= 0 && (family != AF_INET6 || setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &onlyIPv6, sizeof onlyIPv6) == 0) &&
                     bind(fd, address, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, address, &length) == 0;
    if (!listening) { if (fd >= 0) close(fd); return -1; }
    *port = ntohs(family == AF_INET ? v4.sin_port : v6.sin6_port);
    return fd;
}

static NSString *ListenPath(NSString *name, NSString *marker) { return Path([NSString stringWithFormat:@"%@-%@", name, marker]); }

static NSString *ListenModeCommand(NSString *name, NSString *mode, unsigned port) {
    return [NSString stringWithFormat:@"'%@' %@ 45 %u '%@' '%@' '%@' '%@'", gFixture, mode, port,
            ListenPath(name, @"started"), ListenPath(name, @"bind"), ListenPath(name, @"ready"), ListenPath(name, @"finish")];
}

static NSString *ListenCommand(NSString *name, int family, unsigned port) {
    return ListenModeCommand(name, family == AF_INET ? @"listen4" : @"listen", port);
}

static BOOL WaitForMarker(NSString *path) {
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 15;
    while (!Exists(path) && NSProcessInfo.processInfo.systemUptime < deadline) usleep(20000);
    return Exists(path);
}

static BOOL TimedOut(NSString *problem) {
    return [problem hasPrefix:@"the restart command did not restore its listeners"];
}

static void UndoOccupiedPort(void) {
    unsigned port = 0;
    int fd = UndoListener(AF_INET6, &port);
    T(@"undo: the IPv6-only fixture listens", @"yes", YN(fd >= 0));
    if (fd < 0) return;

    NSString *name = @"restart-occupied";
    NSString *started = ListenPath(name, @"started");
    NSString *gate = ListenPath(name, @"bind");
    // Keep the shell around so its child, rather than the shell itself, owns the listener on a successful retry.
    NSString *command = [ListenCommand(name, AF_INET6, port) stringByAppendingString:@"; exit $?"];
    MMUndoRecord *record = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"ipv6" subject:@"ipv6" why:@"test" by:@"manual"
                                         parent:nil payload:@{@"restart": @{@"command": command, @"port": @(port),
                                                                            @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:record ok:YES freed:0 error:nil];
    T(@"undo: a stopped server cannot restart on the occupied IPv6 port",
      [NSString stringWithFormat:@":%u is already taken", port], Or([MMUndo.shared restore:record.rid]));
    T(@"undo: the refused restart keeps its record done", @"yes", YN([MMUndo.shared record:record.rid].state == MMUndoDone));
    close(fd);

    __block NSString *problem = nil;
    dispatch_group_t restore = dispatch_group_create();
    dispatch_group_async(restore, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        problem = [MMUndo.shared restore:record.rid];
    });
    fd = WaitForMarker(started) ? UndoListener(AF_INET6, &port) : -1;
    T(@"undo: a competitor takes the port after the restart launches", @"yes", YN(fd >= 0));
    [NSData.data writeToFile:gate atomically:YES];
    dispatch_group_wait(restore, DISPATCH_TIME_FOREVER);
    T(@"undo: the competitor's listener does not complete the restart", @"yes", YN([problem hasPrefix:@"the restart command exited before listening"]));
    T(@"undo: a failed bind keeps the stop record done", @"yes", YN([MMUndo.shared record:record.rid].state == MMUndoDone));
    if (fd >= 0) close(fd);

    T(@"undo: the restart can be retried after the listener closes", @"nil", Or([MMUndo.shared restore:record.rid]));
    MMUndoRecord *restored = [MMUndo.shared record:record.rid];
    T(@"undo: a successful bind marks the record restored", @"yes", YN(restored.state == MMUndoRestored));
    Write(ListenPath(name, @"finish"), @"");
}

static void UndoSplitOwnership(void) {
    unsigned port = 0;
    int v6 = UndoListener(AF_INET6, &port);
    int v4 = v6 >= 0 ? UndoListener(AF_INET, &port) : -1;
    T(@"undo endpoints: both original endpoints are available", @"yes", YN(v4 >= 0 && v6 >= 0));
    if (v4 < 0 || v6 < 0) { if (v6 >= 0) close(v6); return; }

    NSArray *keys = @[V(KeyOf(getpid()))];
    unsigned otherPort = 0;
    int other = UndoListener(AF_INET, &otherPort);
    T(@"undo endpoints: an unrelated listener is open", @"yes", YN(other >= 0));
    NSArray *endpoints = MMTCPListenerEndpoints(keys, (uint16_t)port);
    NSSet *expected = [NSSet setWithArray:@[@{@"family": @(AF_INET), @"address": @"127.0.0.1", @"port": @(port)},
                                           @{@"family": @(AF_INET6), @"address": @"::1", @"port": @(port)}]];
    T(@"undo endpoints: capture keeps both listeners on the original port only", @"yes", YN([[NSSet setWithArray:endpoints] isEqual:expected]));
    MMEmulateListenerPIDReuse(getpid());
    T(@"undo endpoints: a new start time after the fd scan invalidates the listeners", @"0", @(MMTCPListenerEndpoints(keys, (uint16_t)port).count).stringValue);
    MMEmulateListenerPIDReuse(0);
    close(v4);
    close(v6);
    if (other >= 0) close(other);

    NSString *four = @"restart-split-v4", *six = @"restart-split-v6";
    NSString *command = [NSString stringWithFormat:@"%@ & %@; wait", ListenCommand(six, AF_INET6, port), ListenCommand(four, AF_INET, port)];
    MMUndoRecord *record = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"split" subject:@"split" why:@"test" by:@"manual" parent:nil
                                         payload:@{@"restart": @{@"command": command, @"port": @(port), @"endpoints": endpoints,
                                                                   @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:record ok:YES freed:0 error:nil];
    __block NSString *problem = nil;
    dispatch_group_t restore = dispatch_group_create();
    dispatch_group_async(restore, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ problem = [MMUndo.shared restore:record.rid]; });
    v4 = WaitForMarker(ListenPath(six, @"started")) ? UndoListener(AF_INET, &port) : -1;
    T(@"undo endpoints: a competitor takes the original IPv4 address after launch", @"yes", YN(v4 >= 0));
    Write(ListenPath(six, @"bind"), @"");
    T(@"undo endpoints: the restarted process owns its IPv6 listener", @"yes", YN(WaitForMarker(ListenPath(six, @"ready"))));
    dispatch_group_wait(restore, DISPATCH_TIME_FOREVER);
    T(@"undo endpoints: split ownership times out and keeps Undo available", @"yes", YN(TimedOut(problem) && [MMUndo.shared record:record.rid].state == MMUndoDone));
    if (v4 >= 0) close(v4);
    Write(ListenPath(four, @"bind"), @"");
    T(@"undo endpoints: the original IPv4 address is now owned by the restart", @"yes", YN(WaitForMarker(ListenPath(four, @"ready"))));
    T(@"undo endpoints: Undo completes once the restart owns both addresses", @"nil", Or([MMUndo.shared restore:record.rid]));
    Write(ListenPath(four, @"finish"), @"");
    Write(ListenPath(six, @"finish"), @"");
}

static void UndoSlowRestart(BOOL handoff) {
    NSString *name = handoff ? @"restart-handoff" : @"restart-live";
    unsigned port = 0;
    int fd = UndoListener(AF_INET6, &port);
    T([name stringByAppendingString:@": reserves its fixture port"], @"yes", YN(fd >= 0));
    if (fd < 0) return;
    close(fd);

    NSString *launches = ListenPath(name, @"launches");
    NSString *server = ListenCommand(name, AF_INET6, port);
    NSString *command = [NSString stringWithFormat:@"printf '%%s\\n' \"$$\" >> '%@'; %@", launches,
                         handoff ? [server stringByAppendingString:@" & exit 0"] : [@"exec " stringByAppendingString:server]];
    // Imported stops know the port but do not have the original endpoints. They still need to adopt the first launch.
    MMUndoRecord *record = [MMUndo.shared begin:@"locohost" kind:@"stop" finding:name subject:name why:@"test" by:@"manual" parent:nil
                                         payload:@{@"legacy": @{@"port": @(port)},
                                                   @"restart": @{@"command": command, @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:record ok:YES freed:0 error:nil];
    NSString *problem = [MMUndo.shared restore:record.rid];
    NSString *log = [NSString stringWithContentsOfFile:launches encoding:NSUTF8StringEncoding error:nil];
    pid_t launcher = log.intValue;
    BOOL expectedLauncherState = launcher > 1 && MMProcAlive(KeyOf(launcher)) == !handoff;
    T([name stringByAppendingString:@": times out with its original launcher in the expected state"], @"yes", YN(TimedOut(problem) && expectedLauncherState));
    T([name stringByAppendingString:@": timeout keeps a live attempt and an undoable record"], @"yes",
      YN([[MMUndo.shared record:record.rid].restartState isEqual:@"expired"] && [MMUndo.shared record:record.rid].state == MMUndoDone));
    if (handoff) {
        T(@"restart-handoff: a retry before bind waits for the earlier attempt", @"yes", YN(TimedOut([MMUndo.shared restore:record.rid])));
    }

    Write(ListenPath(name, @"bind"), @"");
    NSString *ready = ListenPath(name, @"ready");
    T([name stringByAppendingString:@": the first attempt binds before the retry"], @"yes", YN(WaitForMarker(ready)));
    T([name stringByAppendingString:@": retry adopts its live listener"], @"nil", Or([MMUndo.shared restore:record.rid]));
    MMUndoRecord *restored = [MMUndo.shared record:record.rid];
    pid_t pid = [[NSString stringWithContentsOfFile:ready encoding:NSUTF8StringEncoding error:nil] intValue];
    T([name stringByAppendingString:@": only one command launched and its listener restored the record"], @"yes",
      YN(log.length && [log isEqualToString:[NSString stringWithContentsOfFile:launches encoding:NSUTF8StringEncoding error:nil]] &&
         restored.state == MMUndoRestored && pid > 1 && [restored.payload[@"restored"][@"restartedPid"] intValue] == pid &&
         !restored.restartState));
    Write(ListenPath(name, @"finish"), @"");
}

/// Issue #308: a competitor binds 127.0.0.1 after the restart launches, while the restart serves the port another way:
/// on the IPv4 wildcard, which the specific bind shadows, or on [::1] only for a port-only record, which cannot say
/// which family its clients used. Undo must stay open, and a retry adopts the same listener once the competitor is gone.
static void UndoForeignLoopback(NSString *name, NSString *mode, BOOL portOnly) {
    unsigned port = 0;
    int fd = UndoListener(AF_INET, &port);
    T([name stringByAppendingString:@": reserves its fixture port"], @"yes", YN(fd >= 0));
    if (fd < 0) return;
    close(fd);

    NSMutableDictionary *restart = [@{@"command": [@"exec " stringByAppendingString:ListenModeCommand(name, mode, port)],
                                      @"port": @(port), @"env": @{@"PATH": @"/usr/bin:/bin"}} mutableCopy];
    if (!portOnly) restart[@"endpoints"] = @[@{@"family": @(AF_INET), @"address": @"0.0.0.0", @"port": @(port)}];
    MMUndoRecord *record = [MMUndo.shared begin:gExpert kind:@"stop" finding:name subject:name why:@"test" by:@"manual" parent:nil
                                        payload:@{@"restart": restart}];
    [MMUndo.shared finish:record ok:YES freed:0 error:nil];
    __block NSString *problem = nil;
    dispatch_group_t restore = dispatch_group_create();
    dispatch_group_async(restore, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ problem = [MMUndo.shared restore:record.rid]; });
    int competitor = WaitForMarker(ListenPath(name, @"started")) ? UndoListener(AF_INET, &port) : -1;
    T([name stringByAppendingString:@": a competitor takes 127.0.0.1 after the restart launches"], @"yes", YN(competitor >= 0));
    Write(ListenPath(name, @"bind"), @"");
    NSString *ready = ListenPath(name, @"ready");
    T([name stringByAppendingString:@": the restarted server listens beside it"], @"yes", YN(WaitForMarker(ready)));
    dispatch_group_wait(restore, DISPATCH_TIME_FOREVER);
    NSString *held = [NSString stringWithFormat:@"another process holds 127.0.0.1:%u", port];
    T([name stringByAppendingString:@": the competitor keeps Undo open and names its address"], @"yes",
      YN([problem containsString:held] && [MMUndo.shared record:record.rid].state == MMUndoDone));
    if (competitor >= 0) close(competitor);

    T([name stringByAppendingString:@": a retry adopts the listener once the competitor is gone"], @"nil", Or([MMUndo.shared restore:record.rid]));
    MMUndoRecord *restored = [MMUndo.shared record:record.rid];
    pid_t pid = [[NSString stringWithContentsOfFile:ready encoding:NSUTF8StringEncoding error:nil] intValue];
    T([name stringByAppendingString:@": the record names the one restarted listener"], @"yes",
      YN(restored.state == MMUndoRestored && pid > 1 && [restored.payload[@"restored"][@"restartedPid"] intValue] == pid));
    Write(ListenPath(name, @"finish"), @"");
}

/// Issue #308: a command that daemonizes its server into a new session, as setsid does, still restores it,
/// since the server carries the launch's token. Before, Undo said the command exited before listening.
static void UndoEscapedSession(void) {
    unsigned port = 0;
    int fd = UndoListener(AF_INET6, &port);
    T(@"restart-setsid: reserves its fixture port", @"yes", YN(fd >= 0));
    if (fd < 0) return;
    close(fd);

    NSString *name = @"restart-setsid";
    NSArray *endpoints = @[@{@"family": @(AF_INET6), @"address": @"::1", @"port": @(port)}];
    MMUndoRecord *record = [MMUndo.shared begin:gExpert kind:@"stop" finding:name subject:name why:@"test" by:@"manual" parent:nil
                                        payload:@{@"restart": @{@"command": [@"exec " stringByAppendingString:ListenModeCommand(name, @"listen-setsid", port)],
                                                                @"port": @(port), @"endpoints": endpoints, @"env": @{@"PATH": @"/usr/bin:/bin"}}}];
    [MMUndo.shared finish:record ok:YES freed:0 error:nil];
    __block NSString *problem = @"not run";
    dispatch_group_t restore = dispatch_group_create();
    dispatch_group_async(restore, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ problem = [MMUndo.shared restore:record.rid]; });
    NSString *started = ListenPath(name, @"started");
    pid_t server = WaitForMarker(started) ? [[NSString stringWithContentsOfFile:started encoding:NSUTF8StringEncoding error:nil] intValue] : 0;
    T(@"restart-setsid: the server runs in a session of its own", @"yes", YN(server > 1 && getsid(server) == server));
    Write(ListenPath(name, @"bind"), @"");
    dispatch_group_wait(restore, DISPATCH_TIME_FOREVER);
    T(@"restart-setsid: Undo completes for the server that left the session", @"nil", Or(problem));
    MMUndoRecord *restored = [MMUndo.shared record:record.rid];
    T(@"restart-setsid: the record names the escaped listener", @"yes",
      YN(restored.state == MMUndoRestored && [restored.payload[@"restored"][@"restartedPid"] intValue] == server));
    Write(ListenPath(name, @"finish"), @"");
}

static void Bundles(void) {
    NSString *wt = NSProcessInfo.processInfo.environment[@"ACT_WORKTREE"], *repo = NSProcessInfo.processInfo.environment[@"ACT_REPO"];
    NSString *err = nil;
    MMUndoRecord *main = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"main" why:@"test" by:@"manual" parent:nil payload:nil];
    T(@"bundle: a checkout with every commit on a remote needs none", @"every commit is on a remote, so no bundle is needed",
      ([MMUndo.shared bundle:repo record:main error:&err], Or(err)));
    [MMUndo.shared finish:main ok:NO freed:0 error:@"test"];

    NSString *head = nil; Git(wt, @[@"rev-parse", @"HEAD"], &head);
    MMTestPolicy *p = [MMTestPolicy new];
    gGather = ^MMFacts *(MMFinding *x) { return Gather(x); };
    MMFinding *f = TreeFinding(wt);
    MMTestAction *a = Action(f, @"remove", ^BOOL(MMUndoRecord *r, NSString **error) {
        NSString *e = nil;
        if (![MMUndo.shared bundle:wt record:r error:&e]) { *error = e; return NO; }   // no bundle, no removal
        if (![MMUndo.shared recover:@[@".env.local"] from:wt record:r error:&e]) { *error = e; return NO; }
        if (Git(repo, @[@"worktree", @"remove", wt], nil) != 0) { *error = @"git worktree remove refused"; return NO; }
        return YES;
    });
    __block MMUndoRecord *rec = nil; __block NSString *e2 = nil;
    OffMain(^{
        rec = MMRunAction(a, p, nil, @"manual", @"merged and quiet", &e2);
    });
    NSDictionary *b = rec.payload[@"bundle"];
    T(@"bundle: the worktree was removed after its bundle", @"done no", [NSString stringWithFormat:@"%@ %@", rec.state == MMUndoDone ? @"done" : Or(e2), YN(Exists(wt))]);
    T(@"bundle: it holds the one commit on no remote", @"1", [b[@"commits"] description]);
    NSString *heads = nil;
    Git(repo, @[@"bundle", @"list-heads", Or(b[@"path"])], &heads);
    T(@"bundle: git can read it, at the worktree's HEAD", @"yes", YN(head.length && [heads hasPrefix:head]));
    T(@"recovery: the ignored .env.local was saved", @"yes", YN(Exists([rec.payload[@"recovery"][@"dir"] stringByAppendingPathComponent:@".env.local"])));
    // Make the repo forget the commit, so restore must read it back from the bundle. The repo is a fixture.
    Git(repo, @[@"branch", @"-D", Or(b[@"branch"])], nil);
    Git(repo, @[@"reflog", @"expire", @"--expire=now", @"--all"], nil);
    Git(repo, @[@"gc", @"--prune=now", @"--quiet"], nil);
    T(@"bundle: the fixture repo lost the commit", @"no", YN(Git(repo, @[@"cat-file", @"-e", [Or(head) stringByAppendingString:@"^{commit}"]], nil) == 0));
    T(@"bundle: restore recreates the worktree", @"nil", Or([MMUndo.shared restore:rec.rid]));
    NSString *now = nil; Git(wt, @[@"rev-parse", @"HEAD"], &now);
    int symbolic = Git(wt, @[@"symbolic-ref", @"--quiet", @"HEAD"], NULL);
    T(@"bundle: it is back detached at its recorded commit", [NSString stringWithFormat:@"%@ 1", head],
      [NSString stringWithFormat:@"%@ %d", now, symbolic]);
    T(@"recovery: .env.local is back", @"secret=1",
      [[NSString stringWithContentsOfFile:[wt stringByAppendingPathComponent:@".env.local"] encoding:NSUTF8StringEncoding error:nil]
          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);

    MMUndoRecord *x = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"escape" why:@"test" by:@"manual" parent:nil payload:nil];
    [MMUndo.shared recover:@[@"../outside", @"/etc/hosts"] from:wt record:x error:&err];
    T(@"recovery: paths that leave the root are skipped", @"0 2",
      [NSString stringWithFormat:@"%lu %lu", (unsigned long)[[MMUndo.shared record:x.rid].payload[@"recovery"][@"saved"] count],
                                 (unsigned long)[[MMUndo.shared record:x.rid].payload[@"recovery"][@"skipped"] count]]);
    [MMUndo.shared finish:x ok:NO freed:0 error:@"test"];
}

static NSString *Mode(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 ? [NSString stringWithFormat:@"%o", st.st_mode & 07777] : @"missing";
}
static NSString *Inode(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 ? @(st.st_ino).stringValue : @"missing";
}

/// Issue #179 for the tracked recovery of a removed worktree: under an inherited umask of 0177 each folder Undo makes
/// for it still has the owner's rwx, so -linkTracked: links every file in, and a restore links each one back.
/// Git runs through a wrapper with umask 022, so only the folders MinMacs makes itself see the 0177.
/// The folders a restore makes in the person's worktree get the umask's mode plus the owner's rwx: 0700 under 0177,
/// and 0755 under 022, as Git's checkout would make them. The recovery folders are MinMacs's own and stay 0700.
static void TrackedUmask(void) {
    NSString *repo = NSProcessInfo.processInfo.environment[@"ACT_REPO"], *wt = Path(@"umask-tracked");
    NSArray *ident = @[@"-c", @"user.name=fixture", @"-c", @"user.email=fixture@example.com"];
    Git(repo, @[@"worktree", @"add", @"-q", @"-b", @"umask-tracked", wt, @"main"], nil);
    [NSFileManager.defaultManager createDirectoryAtPath:[wt stringByAppendingPathComponent:@"a/b"] withIntermediateDirectories:YES attributes:nil error:nil];
    Write([wt stringByAppendingPathComponent:@"a/b/t.txt"], @"tracked\n");
    Git(wt, @[@"add", @"a/b/t.txt"], nil);
    Git(wt, [ident arrayByAddingObjectsFromArray:@[@"commit", @"-qm", @"tracked file on no remote"]], nil);
    NSString *inode = Inode([wt stringByAppendingPathComponent:@"a/b/t.txt"]);
    // Folders that are there before the umask changes: workforest's own, and this expert's bundles.
    NSString *recovery = [MMExpertDir(@"workforest") stringByAppendingPathComponent:@"recovery"];
    MMUndoRecord *r = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"umask-tracked" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *err = nil;
    T(@"tracked umask: the fixture's commit is bundled", @"yes nil", [NSString stringWithFormat:@"%@ %@",
      YN([MMUndo.shared bundle:wt record:r error:&err] != nil), Or(err)]);

    mode_t was = umask(0177);
    BOOL linked = [MMUndo.shared linkTracked:@[@"a/b/t.txt"] from:wt record:r];
    umask(was);
    NSString *dir = [recovery stringByAppendingPathComponent:[r.rid stringByAppendingString:@".tracked"]];
    T(@"tracked umask: under umask 0177 linkTracked links the file in", @"yes", YN(linked));
    T(@"tracked umask: the folders it made are 0700, and the file is the same inode", [NSString stringWithFormat:@"700 700 700 %@", inode],
      [NSString stringWithFormat:@"%@ %@ %@ %@", Mode(dir), Mode([dir stringByAppendingPathComponent:@"a"]),
                                 Mode([dir stringByAppendingPathComponent:@"a/b"]), Inode([dir stringByAppendingPathComponent:@"a/b/t.txt"])]);
    struct stat st;
    T(@"tracked umask: the recovery folder has its owner's rwx", @"yes",
      YN(lstat(recovery.fileSystemRepresentation, &st) == 0 && (st.st_mode & S_IRWXU) == S_IRWXU));

    T(@"tracked umask: the fixture worktree is removed", @"0 no", [NSString stringWithFormat:@"%d %@",
      Git(repo, @[@"worktree", @"remove", @"--force", wt], nil), YN(Exists(wt))]);
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    NSString *git = Path(@"umask-git");
    Write(git, [NSString stringWithFormat:@"#!/bin/sh\numask 022\nexec '%@' \"$@\"\n", MMGitPath() ?: @"/usr/bin/git"]);
    chmod(git.fileSystemRepresentation, 0755);
    setenv("MINMACS_GIT", git.fileSystemRepresentation, 1);
    was = umask(0177);
    NSString *restored = [MMUndo.shared restore:r.rid];
    umask(was);
    unsetenv("MINMACS_GIT");
    T(@"tracked umask: under umask 0177 restore links the tracked file back", @"nil", Or(restored));
    T(@"tracked umask: it is the same inode, in folders made 0700", [NSString stringWithFormat:@"%@ 700 700 tracked", inode],
      [NSString stringWithFormat:@"%@ %@ %@ %@", Inode([wt stringByAppendingPathComponent:@"a/b/t.txt"]),
                                 Mode([wt stringByAppendingPathComponent:@"a"]), Mode([wt stringByAppendingPathComponent:@"a/b"]),
                                 [[NSString stringWithContentsOfFile:[wt stringByAppendingPathComponent:@"a/b/t.txt"] encoding:NSUTF8StringEncoding error:nil]
                                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"unreadable"]);

    // The same round trip under the usual umask 022, with a worktree of its own.
    NSString *wt022 = Path(@"umask-tracked-022");
    Git(repo, @[@"worktree", @"add", @"-q", @"-b", @"umask-tracked-022", wt022, @"main"], nil);
    [NSFileManager.defaultManager createDirectoryAtPath:[wt022 stringByAppendingPathComponent:@"a/b"] withIntermediateDirectories:YES attributes:nil error:nil];
    Write([wt022 stringByAppendingPathComponent:@"a/b/t.txt"], @"tracked\n");
    Git(wt022, @[@"add", @"a/b/t.txt"], nil);
    Git(wt022, [ident arrayByAddingObjectsFromArray:@[@"commit", @"-qm", @"tracked file on no remote, umask 022"]], nil);
    NSString *inode022 = Inode([wt022 stringByAppendingPathComponent:@"a/b/t.txt"]);
    MMUndoRecord *r022 = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"umask-tracked-022" why:@"test" by:@"manual" parent:nil payload:nil];
    err = nil;
    T(@"tracked umask 022: the fixture's commit is bundled", @"yes nil", [NSString stringWithFormat:@"%@ %@",
      YN([MMUndo.shared bundle:wt022 record:r022 error:&err] != nil), Or(err)]);
    was = umask(022);
    linked = [MMUndo.shared linkTracked:@[@"a/b/t.txt"] from:wt022 record:r022];
    umask(was);
    NSString *dir022 = [recovery stringByAppendingPathComponent:[r022.rid stringByAppendingString:@".tracked"]];
    T(@"tracked umask 022: linkTracked links the file into recovery folders that stay 0700",
      [NSString stringWithFormat:@"yes 700 700 700 %@", inode022],
      [NSString stringWithFormat:@"%@ %@ %@ %@ %@", YN(linked), Mode(dir022), Mode([dir022 stringByAppendingPathComponent:@"a"]),
                                 Mode([dir022 stringByAppendingPathComponent:@"a/b"]), Inode([dir022 stringByAppendingPathComponent:@"a/b/t.txt"])]);
    T(@"tracked umask 022: the fixture worktree is removed", @"0 no", [NSString stringWithFormat:@"%d %@",
      Git(repo, @[@"worktree", @"remove", @"--force", wt022], nil), YN(Exists(wt022))]);
    [MMUndo.shared finish:r022 ok:YES freed:0 error:nil];
    setenv("MINMACS_GIT", git.fileSystemRepresentation, 1);
    was = umask(022);
    restored = [MMUndo.shared restore:r022.rid];
    umask(was);
    unsetenv("MINMACS_GIT");
    T(@"tracked umask 022: restore links the tracked file back", @"nil", Or(restored));
    T(@"tracked umask 022: it is the same inode, in worktree folders made 0755", [NSString stringWithFormat:@"%@ 755 755 tracked", inode022],
      [NSString stringWithFormat:@"%@ %@ %@ %@", Inode([wt022 stringByAppendingPathComponent:@"a/b/t.txt"]),
                                 Mode([wt022 stringByAppendingPathComponent:@"a"]), Mode([wt022 stringByAppendingPathComponent:@"a/b"]),
                                 [[NSString stringWithContentsOfFile:[wt022 stringByAppendingPathComponent:@"a/b/t.txt"] encoding:NSUTF8StringEncoding error:nil]
                                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"unreadable"]);
}

/// Issue #305: a removed worktree's ignored files are held as its tracked files are. Each plain file is linked into the
/// recovery folder, also inside an ignored folder, so a write through a descriptor opened before the removal is kept.
/// A symlink stays a link, and the plain -recover:from:record: still copies.
static void IgnoredHold(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tree = Path(@"ignored-hold"), *env = [tree stringByAppendingPathComponent:@".env"];
    NSString *deep = [tree stringByAppendingPathComponent:@".cache/deep/a.txt"];
    [fm createDirectoryAtPath:deep.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    Write(env, @"KEEP=1");
    Write(deep, @"A=1");
    [fm createSymbolicLinkAtPath:[tree stringByAppendingPathComponent:@".cache/link"] withDestinationPath:@"deep/a.txt" error:nil];
    NSString *envInode = Inode(env), *deepInode = Inode(deep);
    int fd = open(env.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CLOEXEC);
    MMUndoRecord *r = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"ignored-hold" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *err = nil;
    NSString *saved = [MMUndo.shared recover:@[@".env", @".cache"] from:tree restoreTo:tree record:r error:&err];
    BOOL wrote = fd >= 0 && write(fd, "\nLATE=1", 7) == 7;
    if (fd >= 0) close(fd);
    [fm removeItemAtPath:tree error:nil];
    NSDictionary *payload = MMRecordDict([MMUndo.shared record:r.rid].payload, @"recovery");
    T(@"ignored hold: each plain file is the same inode in recovery, also inside a folder, and a symlink stays a link",
      [NSString stringWithFormat:@"%@ %@ deep/a.txt nil", envInode, deepInode],
      [NSString stringWithFormat:@"%@ %@ %@ %@", Inode([saved stringByAppendingPathComponent:@".env"]),
       Inode([saved stringByAppendingPathComponent:@".cache/deep/a.txt"]),
       [fm destinationOfSymbolicLinkAtPath:[saved stringByAppendingPathComponent:@".cache/link"] error:nil] ?: @"not a link", Or(err)]);
    T(@"ignored hold: the record names each saved entry and skips none", @".cache/deep/a.txt,.cache/link,.env 0",
      [NSString stringWithFormat:@"%@ %lu", [[MMRecordStrings(payload, @"saved") sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","],
       (unsigned long)MMRecordStrings(payload, @"skipped").count]);
    T(@"ignored hold: a write through a descriptor opened before the removal is kept", @"yes KEEP=1|LATE=1",
      [NSString stringWithFormat:@"%@ %@", YN(wrote),
       [[NSString stringWithContentsOfFile:[saved stringByAppendingPathComponent:@".env"] encoding:NSUTF8StringEncoding error:nil]
           stringByReplacingOccurrencesOfString:@"\n" withString:@"|"] ?: @"unreadable"]);
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];

    // A name already in the recovery folder, as .ENV is beside .env on a disk that folds case: the second file is
    // skipped, and neither the saved file nor the first original, which it is a link to, is written over.
    NSString *first = Path(@"ignored-collide/a"), *second = Path(@"ignored-collide/b");
    [fm createDirectoryAtPath:first withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:second withIntermediateDirectories:YES attributes:nil error:nil];
    Write([first stringByAppendingPathComponent:@".env"], @"FIRST=1");
    Write([second stringByAppendingPathComponent:@".env"], @"SECOND=1");
    MMUndoRecord *k = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"ignored-collide" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *kept = [MMUndo.shared recover:@[@".env"] from:first restoreTo:first record:k error:nil];
    (void)[MMUndo.shared recover:@[@".env"] from:second restoreTo:second record:k error:nil];
    NSDictionary *again = MMRecordDict([MMUndo.shared record:k.rid].payload, @"recovery");
    T(@"ignored hold: a name already saved is skipped, and nothing is written over", @"0 .env FIRST=1 FIRST=1 SECOND=1",
      [NSString stringWithFormat:@"%lu %@ %@ %@ %@", (unsigned long)MMRecordStrings(again, @"saved").count,
       [MMRecordStrings(again, @"skipped") componentsJoinedByString:@","],
       [NSString stringWithContentsOfFile:[kept stringByAppendingPathComponent:@".env"] encoding:NSUTF8StringEncoding error:nil] ?: @"unreadable",
       [NSString stringWithContentsOfFile:[first stringByAppendingPathComponent:@".env"] encoding:NSUTF8StringEncoding error:nil] ?: @"unreadable",
       [NSString stringWithContentsOfFile:[second stringByAppendingPathComponent:@".env"] encoding:NSUTF8StringEncoding error:nil] ?: @"unreadable"]);
    [MMUndo.shared finish:k ok:NO freed:0 error:@"test"];

    NSString *large = Path(@"ignored-large");
    [fm createDirectoryAtPath:large withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *names = [NSMutableArray array];
    BOOL complete = YES;
    for (int i = 0; i < 5; i++) {
        NSString *name = [NSString stringWithFormat:@"output\n%d", i];
        [names addObject:name];
        NSString *path = [large stringByAppendingPathComponent:name];
        Write(path, name);
        complete &= truncate(path.fileSystemRepresentation, 21 << 20) == 0;
    }
    MMUndoRecord *big = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"large" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *held = [MMUndo.shared recover:names from:large restoreTo:large record:big error:&err];
    NSDictionary *savedLarge = MMRecordDict([MMUndo.shared record:big.rid].payload, @"recovery");
    for (NSString *name in names)
        complete &= [Inode([large stringByAppendingPathComponent:name]) isEqual:Inode([held stringByAppendingPathComponent:name])];
    T(@"ignored hold: five 21 MiB files with newlines retain their inodes", @"yes",
      YN(complete && [MMRecordStrings(savedLarge, @"saved") isEqual:names] && !MMRecordStrings(savedLarge, @"skipped").count));
    [MMUndo.shared finish:big ok:NO freed:0 error:@"test"];

    NSString *plain = Path(@"ignored-copy/.env");
    [fm createDirectoryAtPath:plain.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    Write(plain, @"KEEP=2");
    MMUndoRecord *c = [MMUndo.shared begin:gExpert kind:@"remove" finding:@"x" subject:@"ignored-copy" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *copied = [MMUndo.shared recover:@[@".env"] from:plain.stringByDeletingLastPathComponent record:c error:nil];
    T(@"ignored hold: the plain recover still copies, to another inode", @"yes KEEP=2",
      [NSString stringWithFormat:@"%@ %@", YN(![Inode(plain) isEqualToString:Inode([copied stringByAppendingPathComponent:@".env"])]),
       [NSString stringWithContentsOfFile:[copied stringByAppendingPathComponent:@".env"] encoding:NSUTF8StringEncoding error:nil] ?: @"unreadable"]);
    [MMUndo.shared finish:c ok:NO freed:0 error:@"test"];
}

static void Tools(void) {
    NSString *tool = Path(@"tool.sh"), *junk = Path(@"tool-junk");
    Write(tool, [NSString stringWithFormat:@"#!/bin/sh\nif [ \"$1\" = --dry-run ]; then echo \"would remove tool-junk\"; exit 0; fi\n"
                                            "if [ \"$1\" = --fail-dry ]; then echo broken; exit 3; fi\nrm -f '%@'\necho removed\n", junk]);
    chmod(tool.fileSystemRepresentation, 0755);
    Write(junk, @"cache");
    MMToolCommand *c = [MMToolCommand tool:@"fixture-tool" path:tool args:@[@"prune"] dryRunArgs:@[@"--dry-run"] env:@{@"FIXTURE": @"1"}];
    NSString *err = nil;
    T(@"tool: the dry run reports and changes nothing", @"would remove tool-junk yes",
      [NSString stringWithFormat:@"%@ %@", [[c dryRun:&err] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet], YN(Exists(junk))]);
    MMUndoRecord *r = [MMUndo.shared begin:gExpert kind:@"tool" finding:@"t" subject:@"fixture-tool" why:@"test" by:@"manual" parent:nil payload:nil];
    NSString *out = nil;
    BOOL ok = [c runWithRecord:r output:&out error:&err];
    [MMUndo.shared finish:r ok:ok freed:0 error:err];
    MMUndoRecord *done = [MMUndo.shared record:r.rid];
    T(@"tool: the command ran after its dry run", @"yes no", [NSString stringWithFormat:@"%@ %@", YN(ok), YN(Exists(junk))]);
    T(@"tool: the record keeps the dry-run output", @"would remove tool-junk", [done.payload[@"dryRun"] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
    T(@"tool: the record keeps the command", [tool stringByAppendingString:@" prune"], Or(done.payload[@"command"]));
    T(@"tool: a tool's cleanup cannot be restored", @"no", YN(done.canRestore));
    T(@"tool: restore says why", @"a tool's own cleanup cannot be undone; its dry-run output is in the record", Or([MMUndo.shared restore:r.rid]));

    Write(junk, @"cache");
    MMToolCommand *failing = [MMToolCommand tool:@"fixture-tool" path:tool args:@[@"prune"] dryRunArgs:@[@"--fail-dry"] env:nil];
    MMUndoRecord *r2 = [MMUndo.shared begin:gExpert kind:@"tool" finding:@"t" subject:@"fixture-tool" why:@"test" by:@"manual" parent:nil payload:nil];
    ok = [failing runWithRecord:r2 output:&out error:&err];
    [MMUndo.shared finish:r2 ok:ok freed:0 error:err];
    T(@"tool: a failed dry run stops the command", @"no yes", [NSString stringWithFormat:@"%@ %@", YN(ok), YN(Exists(junk))]);

    MMToolCommand *bare = [MMToolCommand tool:@"fixture-tool" path:tool args:@[@"prune"] dryRunArgs:nil env:nil];
    err = @"unset";
    T(@"tool: no dry-run form gives nil and no error", @"nil nil", [NSString stringWithFormat:@"%@ %@", Or([bare dryRun:&err]), Or(err)]);
    MMUndoRecord *r3 = [MMUndo.shared begin:gExpert kind:@"tool" finding:@"t" subject:@"fixture-tool" why:@"test" by:@"manual" parent:nil payload:nil];
    ok = [bare runWithRecord:r3 output:&out error:&err];
    [MMUndo.shared finish:r3 ok:ok freed:0 error:err];
    T(@"tool: with no dry-run form the record keeps the command line", [tool stringByAppendingString:@" prune"], Or([MMUndo.shared record:r3.rid].payload[@"dryRun"]));
}

static void WrapUp(void) {
    NSString *a = Path(@"wrap-a.txt"), *b = Path(@"wrap-b.txt");
    Write(a, @"a"); Write(b, @"b");
    MMUndoRecord *parent = [MMUndo.shared begin:gExpert kind:@"wrapup" finding:@"w" subject:@"a workstream" why:@"test" by:@"manual" parent:nil payload:nil];
    for (NSString *path in @[a, b]) {
        MMUndoRecord *part = [MMUndo.shared begin:gExpert kind:@"trash" finding:path subject:path.lastPathComponent why:@"test" by:@"manual" parent:parent.rid payload:nil];
        [MMUndo.shared trash:[NSURL fileURLWithPath:path] record:part error:nil];
        [MMUndo.shared finish:part ok:YES freed:0 error:nil];
    }
    [MMUndo.shared finish:parent ok:YES freed:0 error:nil];
    T(@"wrap up: both parts went to the Trash", @"no no", [NSString stringWithFormat:@"%@ %@", YN(Exists(a)), YN(Exists(b))]);
    T(@"wrap up: the parent record can be restored", @"yes", YN([MMUndo.shared record:parent.rid].canRestore));
    T(@"wrap up: restoring it restores every part", @"nil", Or([MMUndo.shared restore:parent.rid]));
    T(@"wrap up: both parts are back", @"yes yes", [NSString stringWithFormat:@"%@ %@", YN(Exists(a)), YN(Exists(b))]);
    NSUInteger restored = 0;
    for (MMUndoRecord *r in [MMUndo.shared recent:gExpert limit:0]) if ([r.parentRid isEqual:parent.rid] && r.state == MMUndoRestored) restored++;
    T(@"wrap up: each part's record says restored", @"2", @(restored).stringValue);
}

static NSUInteger OurAssertions(void) {
    CFDictionaryRef byPid = NULL;
    NSUInteger n = 0;
    if (IOPMCopyAssertionsByProcess(&byPid) == kIOReturnSuccess && byPid) {
        NSArray *ours = ((__bridge NSDictionary *)byPid)[@(getpid())];
        for (NSDictionary *a in ours) if ([a[@"AssertName"] hasPrefix:@"MinMacs keeps the Mac awake"]) n++;
        CFRelease(byPid);
    }
    return n;
}

static void Awake(void) {
    MMProcKey k = Spawn(@"plain", 30);
    [MMAwake holdFor:k reason:@"an agent works"];
    T(@"awake: a hold is tied to the agent's pid", @"an agent works", Or(MMAwake.held[MMProcKeyString(k)]));
    T(@"awake: it holds the pair caffeinate takes", @"2", @(OurAssertions()).stringValue);
    kill(k.pid, SIGTERM);
    for (int i = 0; i < 60 && MMAwake.held.count; i++) usleep(50000);
    Reap();
    T(@"awake: the hold ends when the agent exits", @"0 0", [NSString stringWithFormat:@"%lu %lu", (unsigned long)MMAwake.held.count, (unsigned long)OurAssertions()]);
    [MMAwake holdFor:k reason:@"gone"];
    T(@"awake: a process that has exited is never held", @"0", @(MMAwake.held.count).stringValue);
    MMProcKey a = Spawn(@"plain", 30), b = Spawn(@"plain", 30);
    [MMAwake holdFor:a reason:@"one"]; [MMAwake holdFor:b reason:@"two"];
    [MMAwake release:a];
    T(@"awake: release ends one hold", @"1", @(MMAwake.held.count).stringValue);
    [MMAwake releaseAll];
    T(@"awake: releaseAll ends every hold", @"0 0", [NSString stringWithFormat:@"%lu %lu", (unsigned long)MMAwake.held.count, (unsigned long)OurAssertions()]);
    MMStop(@[V(a), V(b)], MMStopTerm, 3); Reap();
}

static void Notify(void) {
    MMFakeNotifier *fake = [MMFakeNotifier new];
    fake.posts = [NSMutableArray new];
    MMUseNotifier(fake);
    setenv("MINMACS_TEST_DISK_FREE", "900000000000", 1);
    MMUndoRecord *asked = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"n" subject:@"x" why:@"test" by:@"manual" parent:nil payload:nil];
    MMNotify(gExpert, @"Stopped 1 Server", @"It used 200 MB.", asked.rid);
    T(@"notify: nothing after an action the person asked for", @"0", @(fake.posts.count).stringValue);
    MMUndoRecord *mode = [MMUndo.shared begin:gExpert kind:@"stop" finding:@"n" subject:@"x" why:@"test" by:@"proactive" parent:nil payload:nil];
    MMNotify(gExpert, @"Stopped 1 Server.", @"It used 200 MB.", mode.rid);
    NSDictionary *n = fake.posts.lastObject;
    T(@"notify: one after an action nobody asked for", @"1", @(fake.posts.count).stringValue);
    T(@"notify: the title has no final period", @"Stopped 1 Server", Or(n[@"title"]));
    T(@"notify: it carries Undo for its record", mode.rid, Or(n[@"rid"]));
    T(@"notify: it is passive when the disk has room", @"1", [n[@"passive"] description]);
    MMNotify(@"locohost", @"Stopped 2 Servers", @"Again.", mode.rid);
    T(@"notify: one per review across every expert", @"1", @(fake.posts.count).stringValue);
    MMSetPref(@"act.notifyGap", @0);
    setenv("MINMACS_TEST_DISK_FREE", "1000000", 1);
    MMNotify(gExpert, @"Cleaned 3 Caches", @"The disk is nearly full.", nil);
    T(@"notify: it is not passive when the disk is nearly full", @"0", [fake.posts.lastObject[@"passive"] description]);
    unsetenv("MINMACS_TEST_DISK_FREE");
    MMUseNotifier(nil);
}

#pragma mark - The peak of a mode's run

static double FootprintMB(BOOL peak) {
    struct rusage_info_v4 ri;
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&ri) != 0) return -1;
    return (double)(peak ? ri.ri_lifetime_max_phys_footprint : ri.ri_phys_footprint) / 1048576.0;
}

/// acttest peak <dir> <records> <actions>: the 04:15 run on 2026-11-25, in a process of its own so its peak is its
/// own. The log first holds `records` finished trash records of about 6.4 KB each, as the field log's 376 were. Then
/// one block off main runs `actions` trash actions one after the other through MMRunAction, with no pool of its
/// own, as Noo-Noo's -watch: does, each reading its record again in perform as MMClutterAction does. It prints
/// the footprint before, the peak, and the peak over before, in MB.
static int Peak(NSString *dir, NSUInteger records, NSUInteger actions) {
    NSMutableArray *audit = [NSMutableArray new];
    for (int i = 0; i < 40; i++)
        [audit addObject:@{@"path": [NSString stringWithFormat:@"%@/scratch/session-%04d/render-%02d", dir, i * 37, i], @"exists": @YES,
                           @"allocated": @(96403456 + i), @"files": @(302 + i), @"mtime": @(1795481108 + i)}];
    for (NSUInteger i = 0; i < records; i++) @autoreleasepool {
        MMUndoRecord *r = [MMUndo.shared begin:@"noonoo" kind:@"trash" finding:[NSString stringWithFormat:@"noonoo:clutter:old-%lu", (unsigned long)i]
                                       subject:@"Claude Code scratch" why:@"nothing has used it for 25 hours" by:@"proactive" parent:nil
                                       payload:@{@"kindID": @"claude-code-scratch", @"audit": @{@"before": audit}}];
        [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    }
    NSMutableArray<MMTestAction *> *acts = [NSMutableArray new];
    for (NSUInteger i = 0; i < actions; i++) {
        NSString *item = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"scratch-%lu", (unsigned long)i]];
        [NSFileManager.defaultManager createDirectoryAtPath:item withIntermediateDirectories:YES attributes:nil error:nil];
        Write([item stringByAppendingPathComponent:@"file.txt"], @"scratch");
        MMFinding *f = Remake(Finding(@"dir", item.lastPathComponent), ^(MMFindingBuilder *b) { b.path = item; });
        [acts addObject:Action(f, @"trash", ^BOOL(MMUndoRecord *r, NSString **error) {
            [MMUndo.shared note:r payload:@{@"paths": @[item], @"audit": @{@"before": audit}}];
            NSError *e = nil;
            BOOL ok = [MMUndo.shared trash:[NSURL fileURLWithPath:item] record:r error:&e] != nil;
            if (!ok) *error = e.localizedDescription;
            MMUndoRecord *now = [MMUndo.shared record:r.rid];
            [MMUndo.shared note:r payload:@{@"audit": now.payload[@"audit"] ?: @{}}];
            return ok;
        })];
    }
    MMTestPolicy *p = [MMTestPolicy new];
    MMGraph.shared.source = [ACTSource new];
    gGather = ^MMFacts *(MMFinding *f) { return Gather(f); };
    double before = FootprintMB(NO);
    __block NSUInteger done = 0;
    __block NSString *firstErr = nil;
    OffMain(^{
        for (MMTestAction *a in acts) {
            NSString *err = nil;
            if (MMRunAction(a, p, nil, @"manual", @"test", &err).state == MMUndoDone) done++;
            else if (!firstErr) firstErr = err ?: @"failed";
        }
    });
    if (firstErr) fprintf(stderr, "peak: %s\n", firstErr.UTF8String);
    double peak = FootprintMB(YES);
    printf("records %lu actions %lu done %lu before %.1f MB peak %.1f MB over %.1f MB\n", (unsigned long)records,
           (unsigned long)actions, (unsigned long)done, before, peak, peak - before);
    return done == actions ? 0 : 1;
}

/// Git and tool output kept in a record is cut to its tail. A cut that lands inside an emoji starts after it, so no
/// half character reaches the record, its JSON or the error a person reads.
static void UndoTail(void) {
    NSString *tail = MMUndoTailForTests(@"ab\U0001F600cd", 3);   // a, b, the two halves of 😀, c, d: the cut lands in 😀
    T(@"act: an output tail cut inside an emoji starts after it", @"cd", tail);
    T(@"act: an output tail cut before an emoji keeps it whole", @"\U0001F600cd", MMUndoTailForTests(@"ab\U0001F600cd", 4));
    T(@"act: an output tail cut inside a flag starts after it", @"!",
      MMUndoTailForTests(@"x\U0001F1F3\U0001F1F4!", 3));
    T(@"act: a short output tail stays whole", @"ok", MMUndoTailForTests(@"ok", 300));
    T(@"act: no output tails to empty", @"", MMUndoTailForTests(nil, 300));
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"output": tail} options:0 error:nil];
    T(@"act: an output tail cut inside an emoji writes as JSON", @"yes", YN(json != nil));
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 5 && !strcmp(argv[1], "peak")) {
            if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) { fprintf(stderr, "MINMACS_HOME is not set\n"); return 2; }
            return Peak(@(argv[2]), (NSUInteger)atol(argv[3]), (NSUInteger)atol(argv[4]));
        }
        if (argc < 3) { fprintf(stderr, "usage: acttest <fixture> <dir>\n"); return 2; }
        gFixture = @(argv[1]); gDir = @(argv[2]);
        gStarted = [NSMutableArray new];
        if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) { fprintf(stderr, "MINMACS_HOME is not set\n"); return 2; }
        MMGraph.shared.source = [ACTSource new];
        UndoTail();
        Modes();
        MustKeep();
        Plans();
        Runs();
        Stops();
        UndoOccupiedPort();
        MMSetRestartTestTimeout(4);
        UndoSplitOwnership();
        UndoSlowRestart(YES);
        UndoSlowRestart(NO);
        UndoForeignLoopback(@"restart-shadow", @"listen-any", NO);
        UndoForeignLoopback(@"restart-split", @"listen", YES);
        UndoEscapedSession();
        MMSetRestartTestTimeout(30);
        Bundles();
        Tools();
        WrapUp();
        Awake();
        Notify();
        TrackedUmask();
        IgnoredHold();
        // Stop only what this test started, and only while its start time still matches.
        for (NSValue *v in gStarted) { MMProcKey k; [v getValue:&k size:sizeof k]; if (MMProcAlive(k)) kill(k.pid, SIGKILL); }
        Reap();
        printf("END\n");
    }
    return 0;
}
