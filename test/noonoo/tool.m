// Noo-Noo's test tool. test/noonoo.sh builds it with all of Core, the kit, the CLI's MMArgs and the expert, under -DMM_TESTS.
// It runs as the app does for a handed-over verb: MMArgs says inApp, so a verb that changes things runs here.
// Every path it reads or acts on sits under $MINMACS_CLUTTER_ROOT or $MINMACS_HOME, which the test made:
// MMClutterRoot refuses a root outside MINMACS_HOME, and MMClutterToolPath runs only the fakes in $MINMACS_TOOLS.
//   tool verb <clutter|clean|status|window|performance> [words...]   one verb as the app runs it
//   tool scan                                     every row now, then the item count
//   tool scan-due [--json]                         only due rows, then 0 or 1 as text, or JSON with the inventory
//   tool walls <dir>                              every path under dir that the walls let through, one per line
//   tool record <kind> <days> <from> <to>         a recorded trend: one point a day for days back, today left out
//   tool points <kind>                            how many points the log holds for the row
//   tool modes                                    each actionable finding: row, section, and whether Proactive and Eager take it
//   tool undo                                     Noo-Noo's undo records as JSON
//   tool render <folder>                          the menu and cards to PNG in four appearances, plus checks.txt
//   tool ask <path> <by>                          the row's own command for the item at path, through MMRunAction as by asks;
//                                                 NN_CMD_TIMEOUT sets its time limit. Prints the record as JSON, or the refusal
//   tool freed <text>                             what MMClutterFreedFromOutput reads from text
//   tool disk-account <used,others,free,total> <walk JSON, or -> [hours old]   the account of made-up numbers, with the
//                                                 NN_DISK_SHOWN=<used>,<used>,.. are the same walk's readings shown before it;
//                                                 menu's header and summary as they fit the menu
//   tool disk-walk <root> <home> <full 0|1> <budget> [file]   one walk of the volume at root, with what the volume says;
//                                                 file grows by 1 MB once the walk has begun. crossed counts
//                                                 the folders it entered on another volume. NN_DISK_HOOK is a command run once
//                                                 the walk has begun, or, with NN_DISK_LATE, right before it opens the folder of
//                                                 that name. NN_DISK_NO=mounts or reading makes that read fail
//                                                 NN_DISK_SNAPSHOTS is JSON, a list of names or null for each volume, by the
//                                                 last part of its mount path; volumes it does not name have none
//   tool index-words <hours old, or -> <updating 0|1> <failed 0|1> [project folders not read]   what Observatory says of the index, and whether a scan is due
//   tool disk-save <walk JSON>                    keeps a walk as the app does, timed now
//   tool tail                                     cuts of a tool output tail inside, before and in a flag after an emoji
// NN_RUNNING_APPS names the bundle ids that count as running, comma separated, for the rows' quitFirst.
// NN_PROJECTS names the checkouts, colon separated, as the index keeps them, each with its resolved path as realPath. NN_MERGED names the worktree whose git facts say squash-merged.
// NN_AGENT_CWD adds a working agent session in that folder. With NN_AGENT_PID it runs as that process, and the facts
// carry a process sample taken now.
#import <Cocoa/Cocoa.h>
#import "Core/MMCore.h"
#import "Core/Act/MMNotice.h"
#import "Core/Know/MMClutterIndex.h"
#import "Core/Senses/MMPermissions.h"
#import "Experts/NooNoo/MMNooNoo.h"
#import "CLI/MMArgs.h"
#import "CLI/MMCLI.h"
#import "UI/MMUI.h"
#import "UI/MMSettings.h"
#import "UI/MMSpecMenu.h"
#import "Shell/MMPermsController.h"
#import "Shell/MMWindowCLI.h"
#import "Shell/MMWindowFeed.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <objc/runtime.h>
#include <sys/mount.h>
#include <sys/stat.h>

// MMClutterItem reads an item back from JSON in its own file; the dryrun command builds one with several members.
@interface MMClutterItem (NNTest)
+ (instancetype)fromJSON:(NSDictionary *)j kind:(MMClutterKind *)k;
@end

@interface MMClutterCatalog (NNTest)
- (BOOL)verifyTrashMeasurement;
@end

static NSString *Env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }

@interface NNPermProbe : NSObject <MMPermProbe>
@property NSInteger disk;
@end
@implementation NNPermProbe
- (NSInteger)fullDiskAccess { return self.disk; }
- (void)notificationSettings:(void (^)(MMNoteSettings))done { done((MMNoteSettings){0}); }
- (NSArray<MMAutoTarget *> *)automation { return @[]; }
- (BOOL)settingsWindow:(CGRect *)frame { return NO; }
@end

static char gDeniedTrash[PATH_MAX];
static int OpenWithTrashDenied(const char *path, int flags) {
    if (strcmp(path, gDeniedTrash) == 0) { errno = EPERM; return -1; }
    return open(path, flags);
}

// Fail one of the two reads in a scoped Chrome fixture.
extern void MMUseChromeCloneScanIO(struct dirent *(*readDir)(DIR *), int (*refreshStat)(const char *, struct stat *),
                                  NSTimeInterval (*uptime)(void));
static NSString *gChromeReadError, *gChromeStatError;
static BOOL gReadClone;
static NSUInteger gChromeReadFailures;
static NSTimeInterval gChromeUptime;
static NSTimeInterval ChromeFixtureUptime(void) { return gChromeUptime; }

static struct dirent *ReadChromeWithError(DIR *dir) {
    char path[PATH_MAX];
    BOOL target = fcntl(dirfd(dir), F_GETPATH, path) == 0 && strcmp(path, gChromeReadError.fileSystemRepresentation) == 0;
    if (target && gReadClone) { gChromeReadFailures++; errno = EIO; return NULL; }
    errno = 0;
    struct dirent *entry = readdir(dir);
    if (target && entry && entry->d_type == DT_DIR && fnmatch("code_sign_clone.??????", entry->d_name, 0) == 0) gReadClone = YES;
    return entry;
}

static int StatChromeWithError(const char *path, struct stat *st) {
    if (!strcmp(path, gChromeStatError.fileSystemRepresentation)) { errno = EACCES; return -1; }
    return lstat(path, st);
}

static NSArray<NSString *> *Projects(void) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *p in [Env(@"NN_PROJECTS") componentsSeparatedByString:@":"]) if (p.length) [out addObject:p];
    return out;
}

#pragma mark Facts

/// Worktrees and git facts as WorkForest will hand them over, made here, since git facts come in phase 2.
@interface TSource : NSObject <MMFactSource>
@end
@implementation TSource
- (MMFacts *)factsFor:(uint64_t)generation {
    NSMutableArray *trees = [NSMutableArray new];
    NSMutableDictionary *git = [NSMutableDictionary new];
    NSString *main = Projects().firstObject;
    for (NSString *p in Projects()) {
        MMWorktree *w = [MMWorktree new];
        [w setValue:p forKey:@"path"]; [w setValue:main forKey:@"repo"];
        char real[PATH_MAX];   // as the index stores it: the path with every link resolved
        [w setValue:(realpath(p.fileSystemRepresentation, real) ? @(real) : p) forKey:@"realPath"];
        [w setValue:@([p isEqualToString:main]) forKey:@"isMain"];
        [w setValue:p.lastPathComponent forKey:@"branch"];
        [trees addObject:w];
        MMGitFacts *g = [MMGitFacts new];
        [g setValue:@"0123456789abcdef" forKey:@"head"];
        [g setValue:@([p isEqualToString:Env(@"NN_MERGED")] ? MMMergedSquash : MMMergedNone) forKey:@"merged"];
        git[p] = g;
    }
    [MMSessions.shared refresh];
    NSMutableArray *sessions = [MMSessions.shared.all ?: @[] mutableCopy];
    MMSample *sample = nil;
    if (Env(@"NN_AGENT_CWD").length) {
        MMSession *x = [MMSession new];
        [x setValue:@"claude-code" forKey:@"agent"]; [x setValue:@"nn-agent" forKey:@"sessionID"];
        [x setValue:Env(@"NN_AGENT_CWD") forKey:@"cwd"]; [x setValue:@"busy" forKey:@"liveStatus"];
        if (Env(@"NN_AGENT_PID").intValue > 0) {
            [x setValue:@(Env(@"NN_AGENT_PID").intValue) forKey:@"pid"];
            sample = MMSenses.shared.sampleNow;
        }
        [sessions addObject:x];
    }
    NSString *free = Env(@"NN_DATA_VOLUME_FREE");
    NSString *disk = Env(@"NN_TEST_DISK_TOTAL");
    MMPower *power = disk ? MMPowerFrom(@{@"diskTotal": @(disk.longLongValue)}) : free ? MMPowerFrom(@{}) : nil;
    if ([power respondsToSelector:NSSelectorFromString(@"dataVolumeFreeBytes")])
        [power setValue:@(free.longLongValue) forKey:@"dataVolumeFreeBytes"];
    return [[MMFacts generation:generation sample:sample power:power agents:@[] sessions:sessions
                      worktrees:trees clutter:MMClutterCatalog.shared.items git:git] withDiskAccount:MMDiskAccount.current];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:0]; }
@end

static void PrintJSON(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

static uint64_t TrashBytes(MMClutterCatalog *catalog) {
    for (MMClutterItem *item in catalog.items) if ([item.kind.kindID isEqualToString:@"trash"]) return item.size.allocated;
    return 0;
}

static NSDictionary *VerbJSON(MMVerbSpec *verb, NSArray<NSString *> *words) {
    MMArgs *a = [MMArgs verb:verb.verb words:words usage:verb.usage];
    a.inApp = YES;
    a.outBuffer = [NSMutableString new];
    if (verb.run(a) != MMExitOK) return nil;
    return [NSJSONSerialization JSONObjectWithData:[a.outBuffer dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
}

static MMVerbSpec *FindVerb(NSArray<MMVerbSpec *> *verbs, NSString *name) {
    for (MMVerbSpec *verb in verbs) if ([verb.verb isEqualToString:name]) return verb;
    return nil;
}

static NSDictionary *TrashViews(MMVerbSpec *clutter, MMVerbSpec *performance) {
    NSArray *json = @[@"--json"];
    NSDictionary *list = VerbJSON(clutter, @[@"list", @"--json"]);
    NSDictionary *window = VerbJSON(MMWindowVerbSpec(), json);
    NSDictionary *perf = VerbJSON(performance, json);
    return list && window && perf ? @{@"clutter": list, @"window": window, @"performance": perf} : nil;
}

static int TrashRevocation(MMClutterCatalog *c, MMNooNooExpert *e, NNPermProbe *probe, NSString *first) {
    MMVerbSpec *clutter = FindVerb(e.verbs, @"clutter"), *performance = FindVerb(MMCoreVerbs(), @"performance");
    BOOL settingsFirst = [first isEqualToString:@"settings"];
    BOOL toggle = [first isEqualToString:@"toggle"];
    if (!clutter || !performance || (!toggle && !settingsFirst && ![first isEqualToString:@"permissions"])) return 2;
    [c verifyTrashMeasurement];
    MMGraph *graph = MMGraph.shared;
    [graph addExpert:e];
    [graph start];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!graph.latest && until.timeIntervalSinceNow > 0) [NSThread sleepForTimeInterval:0.01];
    MMSnapshot *published = graph.latest;
    if (!published) return 1;
    [graph stop];   // Keep the already-published snapshot while the verbs run.
    NSDictionary *before = TrashViews(clutter, performance);
    if (!before) return 1;
    if (toggle) {
        dispatch_queue_t q = MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY);
        dispatch_semaphore_t busy = dispatch_semaphore_create(0), release = dispatch_semaphore_create(0);
        dispatch_async(q, ^{
            dispatch_semaphore_signal(busy);
            dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
        });
        if (dispatch_semaphore_wait(busy, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) != 0) {
            dispatch_semaphore_signal(release);
            return 1;
        }
        BOOL off = MMWindowSetElevatedSwitch(MMSettingsMeasureTrash, NO, @"test");
        probe.disk = 0;
        BOOL on = MMWindowSetElevatedSwitch(MMSettingsMeasureTrash, YES, @"test");
        NSDictionary *after = TrashViews(clutter, performance);
        BOOL sameSnapshot = graph.latest == published;
        dispatch_semaphore_signal(release);
        dispatch_sync(q, ^{});
        if (!off || !on || !after) return 1;
        PrintJSON(@{@"before": before, @"after": after, @"sameSnapshot": @(sameSnapshot),
                    @"optedIn": @(MMElevatedEnabled(MMElevatedTrashMeasurement)), @"afterProbeBytes": @(TrashBytes(c))});
        return 0;
    }
    probe.disk = 0;
    NSDictionary *permission = VerbJSON(settingsFirst ? MMSettingsVerbSpec() : MMPermsVerbSpec(), @[@"--json"]);
    NSDictionary *after = TrashViews(clutter, performance);
    if (!permission || !after) return 1;
    PrintJSON(@{@"before": before, @"permission": permission, @"after": after, @"sameSnapshot": @(graph.latest == published)});
    return 0;
}

#pragma mark Render

static int Render(NSString *out) {
    [NSApplication sharedApplication];
    [NSFileManager.defaultManager createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    MMNooNooExpert *e = MMNooNooExpert.shared;
    MMSnapshot *s = [e snapshotNow];
    (void)[e findingsFrom:s.facts];   // the growth threshold pref and the undo list, as a rebuild reads them
    MMMenuSpec *spec = [e menuFor:s];
    NSMutableDictionary<NSString *, MMCardSpec *> *cards = [NSMutableDictionary new];
    for (MMFinding *f in [s findingsFor:@"noonoo"]) cards[f.findingID] = [e cardFor:f snapshot:s];
    NSMenu *menu = MMMenuFromSpec(spec, ^MMCardSpec *(NSString *fid) { return cards[fid]; }, nil, nil);
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (NSString *p in MMMenuProblems(menu)) [lines addObject:[@"FAIL menu: " stringByAppendingString:p]];
    // One card per section, named by the row it hangs under.
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary new];
    for (MMSectionSpec *sec in spec.sections) {
        MMRowSpec *r = sec.rows.firstObject;
        if (r.findingID) names[r.findingID] = [[sec.title componentsSeparatedByString:@" "].firstObject lowercaseString];
    }
    for (NSString *fid in names) for (NSString *p in [MMCardFromSpec(cards[fid]) layoutProblems]) [lines addObject:[NSString stringWithFormat:@"FAIL card %@: %@", names[fid], p]];
    NSDictionary<NSString *, NSAppearance *> *aps = MMRenderAppearances();
    BOOL first = YES;
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = aps[mode];
        if (!ap) { [lines addObject:[@"FAIL appearance missing: " stringByAppendingString:mode]]; continue; }
        NSArray *cut = MMRenderMenu(menu, [out stringByAppendingFormat:@"/noonoo-menu-%@.png", mode], ap);
        if (!cut) [lines addObject:@"FAIL menu PNG not written"];
        if (first && cut.count) [lines addObject:[@"FAIL menu cut off: " stringByAppendingString:[cut componentsJoinedByString:@", "]]];
        for (NSString *fid in names) {
            NSMenu *cm = [MMCardFromSpec(cards[fid]) menu];
            cut = MMRenderMenu(cm, [out stringByAppendingFormat:@"/noonoo-card-%@-%@.png", names[fid], mode], ap);
            if (!cut) [lines addObject:[@"FAIL card PNG not written: " stringByAppendingString:names[fid]]];
            if (first && cut.count) [lines addObject:[NSString stringWithFormat:@"FAIL card %@ cut off: %@", names[fid], [cut componentsJoinedByString:@", "]]];
        }
        first = NO;
    }
    [lines addObject:[NSString stringWithFormat:@"TEXT header %@ %@ | %@", spec.headerBig, spec.headerUnit, spec.headerLine]];
    [lines addObject:[@"TEXT summary " stringByAppendingString:spec.summary ?: @""]];
    for (MMActionSpec *a in spec.actions) [lines addObject:[NSString stringWithFormat:@"TEXT action %@ | %@", a.title, a.tail ?: @""]];
    for (MMSectionSpec *sec in spec.sections) {
        [lines addObject:[@"TEXT section " stringByAppendingString:sec.title]];
        for (MMRowSpec *row in sec.rows) [lines addObject:[NSString stringWithFormat:@"TEXT row %@ | %@ | %ld", row.name, [row.facts componentsJoinedByString:@" · "], (long)row.mark]];
    }
    for (MMActionSpec *a in spec.more) [lines addObject:[NSString stringWithFormat:@"TEXT more %@ | %@", a.title, a.tail ?: @""]];
    for (NSString *fid in [names.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        MMCardSpec *c = cards[fid];
        [lines addObject:[NSString stringWithFormat:@"TEXT card %@ | %@ | %@ %@", names[fid], c.title, c.statusWord, c.statusText]];
        for (MMCardFact *f in c.facts) [lines addObject:[NSString stringWithFormat:@"TEXT fact %@ | %@ | %@", names[fid], f.label, f.value]];
        for (MMActionSpec *a in c.actions) [lines addObject:[NSString stringWithFormat:@"TEXT cardaction %@ | %@ | %@", names[fid], a.title, a.disabledReason ?: @""]];
    }
    [lines addObject:[@"TEXT a11y " stringByAppendingString:[e accessibilityStateFor:s]]];
    [[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:[out stringByAppendingPathComponent:@"checks.txt"]
                                                                                atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return 0;
}

#pragma mark The account of the disk

static NSDictionary *WalkJSON(NSString *text, double hoursOld) {
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *walk = [d mutableCopy];
    walk[@"at"] = @(NSDate.date.timeIntervalSince1970 - hoursOld * 3600);
    return walk;
}

static int DiskAccount(NSArray<NSString *> *args) {
    NSArray<NSString *> *n = [args[1] componentsSeparatedByString:@","];
    if (n.count != 4) return 2;
    MMDiskReading r = { strtoull(n[0].UTF8String, NULL, 10), strtoull(n[1].UTF8String, NULL, 10),
                        strtoull(n[2].UTF8String, NULL, 10), strtoull(n[3].UTF8String, NULL, 10) };
    MMDiskAccount *shown = nil;
    // The same walk behind them all, unless NN_DISK_OLDER puts what showed on a walk of an hour before.
    NSDictionary *walk = WalkJSON(args[2], args.count > 3 ? args[3].doubleValue : 0);
    NSDictionary *behind = Env(@"NN_DISK_OLDER") ? WalkJSON(args[2], 1) : walk;
    for (NSString *used in [Env(@"NN_DISK_SHOWN") componentsSeparatedByString:@","]) {
        MMDiskReading before = r;
        before.used = strtoull(used.UTF8String, NULL, 10);
        shown = [MMDiskAccount accountOf:behind reading:before now:NSDate.date after:shown];
    }
    MMDiskAccount *a = [MMDiskAccount accountOf:walk reading:r now:NSDate.date after:shown];
    MMNNView *v = [MMNNView new];
    MMNNRow *row = [MMNNRow new];
    row.name = @"pip cache"; row.section = MMNNCaches; row.freed = 3006477107; row.actionTitle = @"Move to Trash"; row.findingID = @"x";
    v.rows = @[row]; v.modeName = @"Idle"; v.disk = a;
    MMMenuSpec *m = MMNNMenuFor(v, nil);
    NSMutableDictionary *j = [a.json mutableCopy];
    j[@"adds"] = a.measured + a.notYet + a.cannotSee == r.used ? @YES : @NO;
    j[@"header"] = [NSString stringWithFormat:@"%@ %@", m.headerBig, m.headerUnit];
    j[@"line"] = m.headerLine ?: @"";
    j[@"fits"] = MMFitSentences(m.summary, [NSFont systemFontOfSize:12.5], MMMenuWidth - 2 * MMMenuInset, MMMaxSummaryLines);
    j[@"spoken"] = MMNNAccessibility(v);
    j[@"lines"] = a.lines; j[@"next"] = @(a.nextWalkAfter); j[@"row"] = @(a.nextRow); j[@"said"] = [a valueForKey:@"said"];
    j[@"sections"] = a.observatorySections;
    j[@"command"] = a.diagnosticCommand ?: @"none"; j[@"note"] = a.diagnosticNote ?: @"none";
    j[@"observatory"] = a.observatoryLine ? [NSString stringWithFormat:@"%@ | %@", a.observatoryLine, a.observatoryWhy] : @"quiet";
    PrintJSON(j);
    return 0;
}

static Method Swap(Class c, NSString *name, id block, IMP *was) {
    Method m = class_getInstanceMethod(c, NSSelectorFromString(name));
    if (m && was) *was = method_getImplementation(m);
    if (m) method_setImplementation(m, imp_implementationWithBlock(block));
    return m;
}

static int DiskWalk(NSArray<NSString *> *args) {
    struct stat root;
    if (stat(args[1].fileSystemRepresentation, &root) != 0) return 1;
    dev_t dev = root.st_dev;
    __block int crossed = 0, hooked = 0;
    static IMP walked, opened;
    NSString *hook = Env(@"NN_DISK_HOOK"), *late = Env(@"NN_DISK_LATE");
    Class walker = NSClassFromString(@"MMDiskWalker"), meta = object_getClass(MMDiskAccount.class);
    Swap(walker, @"walk:length:depth:part:split:", ^(id me, int fd, size_t len, int depth, id part, BOOL split) {
        struct stat st;
        if (fstat(fd, &st) == 0 && st.st_dev != dev) crossed++;
        if (!depth && hook && !late) hooked = system(hook.UTF8String) == 0;
        ((void (*)(id, SEL, int, size_t, int, id, BOOL))walked)(me, NSSelectorFromString(@"walk:length:depth:part:split:"), fd, len, depth, part, split);
    }, &walked);
    if (late) Swap(walker, @"open:in:", ^int(id me, const char *name, int fd) {
        if (!strcmp(name, late.UTF8String)) hooked = system(hook.UTF8String) == 0;
        return ((int (*)(id, SEL, const char *, int))opened)(me, NSSelectorFromString(@"open:in:"), name, fd);
    }, &opened);
    if ([Env(@"NN_DISK_NO") isEqualToString:@"mounts"]) Swap(meta, @"readMounts:", ^int(id me, struct statfs **out) { return -1; }, NULL);
    if ([Env(@"NN_DISK_NO") isEqualToString:@"reading"]) Swap(meta, @"readVolume:into:", ^BOOL(id me, NSString *path, MMDiskReading *out) { return NO; }, NULL);
    NSData *snaps = [Env(@"NN_DISK_SNAPSHOTS") dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *named = snaps ? [NSJSONSerialization JSONObjectWithData:snaps options:0 error:nil] : nil;
    if (named) Swap(meta, @"readSnapshots:", ^NSArray *(id me, NSString *mount) {
        id names = named[mount.lastPathComponent] ?: @[];
        return names == NSNull.null ? nil : names;
    }, NULL);
    __block BOOL grown = args.count < 6;
    NSDictionary *walk = MMDiskWalk(args[1], args[2], args[3].boolValue, args[4].doubleValue, ^BOOL {
        if (!grown) {
            grown = YES;
            NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:args[5]];
            [h seekToEndOfFile];
            [h writeData:[NSMutableData dataWithLength:1 << 20]];
            [h closeFile];
        }
        return NO;
    });
    MMDiskReading r;
    if (!walk) { printf("no walk\n"); return 0; }
    if (!MMReadDisk(args[1], &r)) return 1;
    MMDiskAccount *a = [MMDiskAccount accountOf:walk reading:r now:NSDate.date];
    NSMutableDictionary *j = [walk mutableCopy];
    j[@"crossed"] = @(crossed); j[@"hooked"] = @(hooked); j[@"used"] = @(r.used); j[@"others"] = @(r.others); j[@"state"] = a.json[@"state"];
    j[@"sections"] = a.observatorySections; j[@"lines"] = a.lines;
    j[@"cannotSee"] = @(a.cannotSee); j[@"notYet"] = @(a.notYet); j[@"lockedMissing"] = @(a.lockedMissing);
    j[@"adds"] = a.measured + a.notYet + a.cannotSee == r.used ? @YES : @NO;
    PrintJSON(j);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: tool <command> ...\n"); return 2; }
        NSMutableArray<NSString *> *args = [NSMutableArray new];
        for (int i = 1; i < argc; i++) [args addObject:@(argv[i])];
        NSString *cmd = args[0];
        if (!Env(@"MINMACS_HOME").length || !MMClutterRoot().length) { fprintf(stderr, "tool: MINMACS_HOME and MINMACS_CLUTTER_ROOT inside it must be set\n"); return 9; }
        gChromeReadError = Env(@"NN_CHROME_READ_ERROR");
        gChromeStatError = Env(@"NN_CHROME_STAT_ERROR");
        MMUseChromeCloneScanIO(gChromeReadError.length ? ReadChromeWithError : NULL,
                               gChromeStatError.length ? StatChromeWithError : NULL, NULL);
        BOOL trashWorker = [Env(@"NN_TRASH_WORKER_EPERM") boolValue];
        if ([cmd isEqualToString:@"_walk"]) {
            if (trashWorker) {
                NSString *trash = [MMClutterHome() stringByAppendingPathComponent:@".Trash"].stringByStandardizingPath;
                strlcpy(gDeniedTrash, trash.fileSystemRepresentation, sizeof gDeniedTrash);
                MMUseSizerOpen(OpenWithTrashDenied);
            }
            return MMWorkerChildMain();
        }
        if ([cmd isEqualToString:@"disk-account"] && args.count > 2) return DiskAccount(args);
        if ([cmd isEqualToString:@"disk-walk"] && args.count > 4) return DiskWalk(args);
        if ([cmd isEqualToString:@"index-words"] && args.count > 3) {
            NSDate *now = NSDate.date, *updated = [args[1] isEqualToString:@"-"] ? nil : [now dateByAddingTimeInterval:-args[1].doubleValue * 3600];
            printf("%s | due %d\n", [MMClutterIndex wordsFor:updated updating:args[2].boolValue failed:args[3].boolValue
                                                      unread:args.count > 4 ? (NSUInteger)args[4].integerValue : 0 now:now].UTF8String,
                   [MMClutterIndex dueAfter:updated now:now]);
            return 0;
        }
        if ([cmd isEqualToString:@"disk-save"] && args.count > 1) {
            NSDictionary *walk = WalkJSON(args[1], 0);
            return [[MMStateFile fileNamed:@"disk-account" expert:@"core"] update:^id(id disk) { return walk; }] ? 0 : 1;
        }
        NNPermProbe *probe = [NNPermProbe new];
        probe.disk = Env(@"NN_FULL_DISK").integerValue;
        MMUsePermProbe(probe);
        if ([cmd isEqualToString:@"opt-in"]) {
            if (args.count != 3 || ![@[@"trash", @"temp"] containsObject:args[1]] || ![@[@"on", @"off"] containsObject:args[2]]) return 2;
            MMElevatedScope scope = [args[1] isEqualToString:@"trash"] ? MMElevatedTrashMeasurement : MMElevatedTempCleanup;
            MMSetPref(MMElevatedPrefKey(scope), @([args[2] isEqualToString:@"on"]));
            return 0;
        }
        MMClutterCatalog *c = MMClutterCatalog.shared;
        c.sizeWithWorker = trashWorker;
        c.projects = Projects();
        MMNooNooExpert *e = MMNooNooExpert.shared;
        MMGraph.shared.source = [TSource new];
        MMStartWatching();
        if (Env(@"NN_RUNNING_APPS")) {
            NSArray *apps = [Env(@"NN_RUNNING_APPS") componentsSeparatedByString:@","];
            MMClutterUseRunningApps(^NSArray<NSString *> *{ return apps; });
        }

        if ([cmd isEqualToString:@"trash-revocation"] && args.count == 2) return TrashRevocation(c, e, probe, args[1]);
        if ([cmd isEqualToString:@"trash-cache"]) {
            uint64_t before = TrashBytes(c);
            [c scanDue];
            printf("%llu %llu\n", (unsigned long long)before, (unsigned long long)TrashBytes(c));
            return 0;
        }
        if ([cmd isEqualToString:@"render"] || [cmd isEqualToString:@"verb"]) [c verifyTrashMeasurement];
        if ([cmd isEqualToString:@"render"]) return args.count > 1 ? Render(args[1]) : 2;
        if ([cmd isEqualToString:@"verb"] && args.count > 1) {
            NSString *name = args[1];
            BOOL window = [name isEqualToString:@"window"], performance = [name isEqualToString:@"performance"];
            if (window || performance || Env(@"MINMACS_TEST_DISK_ACCOUNT")) MMRegisterExpert(e);
            NSArray *verbs = e.verbs;
            if (window) verbs = @[MMWindowVerbSpec()];
            else if (performance || [name isEqualToString:@"status"]) verbs = MMCoreVerbs();
            for (MMVerbSpec *v in verbs) if ([v.verb isEqualToString:name]) {
                MMArgs *a = [MMArgs verb:v.verb words:[args subarrayWithRange:NSMakeRange(2, args.count - 2)] usage:v.usage];
                a.inApp = YES; a.program = @"minmacs"; a.cwd = NSFileManager.defaultManager.currentDirectoryPath;
                return v.run(a);
            }
            fprintf(stderr, "tool: no verb %s\n", args[1].UTF8String);
            return 2;
        }
        if ([cmd isEqualToString:@"scan"]) {
            [c forgetScanTimes];
            printf("%lu\n", (unsigned long)[c scan].count);
            return 0;
        }
        if ([cmd isEqualToString:@"scan-due"]) {
            BOOL changed = [c scanDue];
            if ([args containsObject:@"--json"])
                PrintJSON(@{@"changed": @(changed), @"chromeClones": c.chromeCloneInventory.json ?: NSNull.null});
            else printf("%d\n", changed);
            return 0;
        }
        if ([cmd isEqualToString:@"chrome-retries"] && gChromeReadError.length) {
            MMUseChromeCloneScanIO(ReadChromeWithError, NULL, ChromeFixtureUptime);
            __block NSUInteger projectReads = 0;
            c.projectsProvider = ^NSArray<NSString *> *{ projectReads++; return @[]; };
            NSMutableArray *steps = [NSMutableArray new];
            for (NSString *step in [args subarrayWithRange:NSMakeRange(1, args.count - 1)]) {
                if ([step isEqualToString:@"recover"]) {
                    MMUseChromeCloneScanIO(NULL, NULL, ChromeFixtureUptime);
                    continue;
                }
                if ([step isEqualToString:@"fail"]) {
                    MMUseChromeCloneScanIO(ReadChromeWithError, NULL, ChromeFixtureUptime);
                    continue;
                }
                gChromeUptime = step.doubleValue;
                [c scanDue];
                [steps addObject:@{@"failures": @(gChromeReadFailures), @"projectReads": @(projectReads),
                                   @"items": [c.items valueForKey:@"json"],
                                   @"inventory": c.chromeCloneInventory.json ?: NSNull.null}];
            }
            NSArray *notices = [MMLog.shared rows:@[MMLogNoticeTable] before:0 limit:20];
            PrintJSON(@{@"steps": steps, @"notices": [notices valueForKey:@"body"]});
            return 0;
        }
        if ([cmd isEqualToString:@"recheck-with-scope-off"] && args.count == 2) {
            for (MMFinding *f in [[e snapshotNow] findingsFor:@"noonoo"]) {
                if (![f.path isEqualToString:args[1]]) continue;
                id<MMAction> action = [e actionFor:f step:MMStopTerm];
                MMSetPref(MMElevatedPrefKey(MMElevatedTempCleanup), @NO);
                puts(([action recheck] ?: @"allowed").UTF8String);
                return action ? 0 : 1;
            }
            return 1;
        }
        if ([cmd isEqualToString:@"walls"] && args.count > 1) {
            NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtPath:args[1]];
            NSString *rel;
            while ((rel = [en nextObject])) {
                NSString *p = [args[1] stringByAppendingPathComponent:rel];
                if (![c whyNot:p kind:nil]) printf("%s\n", p.UTF8String);
            }
            return 0;
        }
        if ([cmd isEqualToString:@"record"] && args.count > 4) {
            NSInteger days = args[2].integerValue;
            double from = args[3].doubleValue, to = args[4].doubleValue;
            NSDate *now = NSDate.date;
            for (NSInteger d = days; d >= 1; d--) {
                double v = from + (to - from) * (double)(days - d) / (double)MAX(1, days - 1);
                [MMLog.shared addPoint:MMClutterSeries(args[1]) value:v at:[now dateByAddingTimeInterval:-86400.0 * d] bucket:86400];
            }
            return 0;
        }
        if ([cmd isEqualToString:@"points"] && args.count > 1) {
            printf("%lu\n", (unsigned long)([MMLog.shared points:MMClutterSeries(args[1]) since:nil].length / sizeof(MMTrendPoint)));
            return 0;
        }
        if ([cmd isEqualToString:@"modes"]) {
            // For each finding with an action: its row, its section, and whether Proactive and Eager may take it.
            id<MMExpertPolicy> pol = MMNNPolicy();
            for (MMFinding *f in [[e snapshotNow] findingsFor:@"noonoo"]) {
                if (!f.proposal) continue;
                printf("%s %s %s %s\n", [f.facts[@"kindID"] UTF8String], [f.facts[@"section"] UTF8String],
                       [pol modeKeeps:f mode:MMModeProactive review:nil] ? "keep" : "go", [pol modeKeeps:f mode:MMModeEager review:nil] ? "keep" : "go");
            }
            return 0;
        }
        if ([cmd isEqualToString:@"keeps"]) {
            // The reason each mode keeps a finding: the why the tidy plan, the window and the log show.
            id<MMExpertPolicy> pol = MMNNPolicy();
            for (MMFinding *f in [[e snapshotNow] findingsFor:@"noonoo"]) {
                if (!f.proposal) continue;
                for (NSNumber *m in @[@(MMModeProactive), @(MMModeEager)]) {
                    NSString *why = [pol modeKeeps:f mode:(MMMode)m.integerValue review:nil];
                    if (why) printf("%s %s\n", [f.facts[@"kindID"] UTF8String], why.UTF8String);
                }
            }
            return 0;
        }
        if ([cmd isEqualToString:@"dryrun"] && args.count > 3) {
            // The dry run of a Trash item of the row args[1] that holds the folders args[2...], as an item read back from JSON.
            MMClutterItem *i = [MMClutterItem fromJSON:@{@"path": args[2], @"members": [args subarrayWithRange:NSMakeRange(2, args.count - 2)]}
                                                  kind:[c kind:args[1]]];
            MMClutterAction *act = i ? [MMClutterAction actionFor:[MMFinding new] item:i catalog:c] : nil;
            if (!act) return 1;
            printf("%s\n", act.dryRun.UTF8String);
            return 0;
        }
        if ([cmd isEqualToString:@"freed"] && args.count > 1) {
            printf("%lld\n", (long long)MMClutterFreedFromOutput([[args subarrayWithRange:NSMakeRange(1, args.count - 1)] componentsJoinedByString:@" "]));
            return 0;
        }
        if ([cmd isEqualToString:@"tail"]) {
            // a, b, the two halves of 😀, c, d: a cut of 3 lands inside 😀, a cut of 4 just before it. A flag is two
            // composed halves of two units each.
            NSString *inside = MMClutterOutputTailForTests(@"ab\U0001F600cd", 3);
            NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"output": inside} options:0 error:nil];
            printf("%s %lu %lu %s %lu %s\n", inside.UTF8String ?: "(half)", (unsigned long)MMClutterOutputTailForTests(@"ab\U0001F600cd", 4).length,
                   (unsigned long)MMClutterOutputTailForTests(@"x\U0001F1F3\U0001F1F4!", 3).length, MMClutterOutputTailForTests(@"ok", 300).UTF8String,
                   (unsigned long)MMClutterOutputTailForTests(nil, 300).length, json ? "json" : "no-json");
            return 0;
        }
        if ([cmd isEqualToString:@"ask"] && args.count > 2) {
            MMFinding *f = nil;
            for (MMFinding *x in [[e snapshotNow] findingsFor:@"noonoo"]) if ([x.facts[@"path"] isEqual:args[1]]) f = x;
            MMClutterCommandAction *act = f ? [e commandFor:f by:args[2]] : nil;
            if (!act) { fprintf(stderr, "tool: no command for %s\n", args[1].UTF8String); return 1; }
            if (Env(@"NN_CMD_TIMEOUT")) act.timeout = Env(@"NN_CMD_TIMEOUT").doubleValue;
            __block MMUndoRecord *r = nil;
            __block NSString *err = nil;
            dispatch_group_t g = dispatch_group_create();
            dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                r = MMRunAction(act, MMNNPolicy(), nil, args[2], @"asked by the test", &err);
            });
            dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
            if (!r) { printf("refused: %s\n", err.UTF8String); return 1; }
            PrintJSON(@{@"rid": r.rid, @"kind": r.kind ?: @"", @"state": @[@"pending", @"done", @"failed", @"restored"][r.state],
                        @"error": r.error ?: @"", @"canRestore": @(r.canRestore), @"payload": r.payload ?: @{}});
            return r.state == MMUndoDone ? 0 : 1;
        }
        if ([cmd isEqualToString:@"undo"]) {
            NSMutableArray *out = [NSMutableArray new];
            for (MMUndoRecord *r in [MMUndo.shared recent:@"noonoo" limit:100])
                [out addObject:@{@"rid": r.rid, @"kind": r.kind ?: @"", @"state": @[@"pending", @"done", @"failed", @"restored"][r.state],
                                 @"findingID": r.findingID ?: @"", @"by": r.by ?: @"", @"payload": r.payload ?: @{}, @"error": r.error ?: @"",
                                 @"canRestore": @(r.canRestore), @"freedBytes": @(r.freedBytes)}];
            PrintJSON(out);
            return 0;
        }
        fprintf(stderr, "tool: unknown command %s\n", cmd.UTF8String);
        return 2;
    }
}
