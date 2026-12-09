// The field's hang of 2026-11-29: the test tool of test/stuck.sh. Built with all of Core, the kit, the CLI and the
// five experts under -DMM_TESTS, and run inside the section's MINMACS_HOME. Nothing real is held: a check's hook
// holds the session read on a fixture folder as macOS held an open() for its privacy prompt, and a check's
// classifier makes a fixture folder read as a removable volume.
//   tool hang <held folder>     Core runs while the session read sits on that folder: ping, awake --json, the
//                               graph, the busy line, the stall's notice, and the late read once it is let go
//   tool volumes <fixture>      the volume check and what the passes leave alone without Full Disk Access
//   tool fda <fixture>          the same folder with Full Disk Access: read
//   tool roots <fixture> granted|denied [text|app|lock]   scan fixture roots with a fake Full Disk Access probe
// Each prints one line per check, CHECK<TAB>name<TAB>want<TAB>got, and END last.
#import <Cocoa/Cocoa.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Core/Senses/MMPermissions.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Experts/LocoHost/MMLocoHost.h"
#import "Experts/Insomnia/MMInsomnia.h"
#import "Experts/MinMacs/MMMinMacs.h"
#import "Experts/NooNoo/MMNooNoo.h"
#import <objc/runtime.h>
#include <stdatomic.h>

static void T(NSString *name, NSString *want, NSString *got) { printf("CHECK\t%s\t%s\t%s\n", name.UTF8String, want.UTF8String, (got ?: @"(nil)").UTF8String); fflush(stdout); }
static NSString *YN(BOOL b) { return b ? @"yes" : @"no"; }

static BOOL Spin(double seconds, BOOL (^done)(void)) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done()) {
        if (until.timeIntervalSinceNow < 0) return NO;
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return YES;
}

/// One request through core.sock off main, as another process sends it, while main spins: the reply and its time.
static NSDictionary *Ask(NSDictionary *req, NSTimeInterval timeout, double *ms) {
    __block NSDictionary *reply;
    __block _Atomic bool done = false;
    NSDate *t0 = NSDate.date;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ reply = [MMCoreSocket ask:req timeout:timeout]; atomic_store(&done, true); });
    Spin(timeout + 2, ^BOOL { return atomic_load(&done); });
    if (ms) *ms = -t0.timeIntervalSinceNow * 1000;
    return reply;
}

static NSDictionary *CLI(NSArray<NSString *> *words, double *ms) {
    return Ask(@{@"verb": @"cli", @"cli": words, @"program": @"minmacs", @"cwd": NSFileManager.defaultManager.currentDirectoryPath, @"noPerson": @YES}, 30, ms);
}

/// No Full Disk Access, or all of it, as the probe answers. Nothing real is asked.
@interface SProbe : NSObject <MMPermProbe>
@property NSInteger disk;
@end
@implementation SProbe
- (NSInteger)fullDiskAccess { return self.disk; }
- (void)notificationSettings:(void (^)(MMNoteSettings))done { done((MMNoteSettings){0}); }
- (NSArray<MMAutoTarget *> *)automation { return @[]; }
- (BOOL)settingsWindow:(CGRect *)frame { return NO; }
@end

static void UseDisk(NSInteger disk) { SProbe *p = [SProbe new]; p.disk = disk; MMUsePermProbe(p); }

static NSString *NoticeAbout(NSString *needle) {
    for (MMLogEntry *e in [MMLog.shared rows:@[MMLogNoticeTable] before:0 limit:100]) {
        NSString *text = [NSString stringWithFormat:@"%@|%@", e.body[@"title"], e.body[@"text"]];
        if ([text containsString:needle]) return text;
    }
    return nil;
}

static int Hang(NSString *held) {
    UseDisk(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    __block _Atomic int holding = 0;
    // The session read's open() of the held folder waits as one waits for a privacy prompt nobody answers.
    MMSessionsUseOpenHook(^(NSString *path) {
        if (![path.stringByStandardizingPath hasPrefix:held]) return;
        atomic_fetch_add(&holding, 1);
        dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
        dispatch_semaphore_signal(release);   // every later open goes through too
    });
    __block _Atomic int counted = 0;
    dispatch_semaphore_t line = dispatch_semaphore_create(0);
    MMCoreServe(@"cli", ^NSDictionary *(NSDictionary *req) { return MMCLIReply(req); });
    MMCoreServe(@"_hold", ^NSDictionary *(NSDictionary *req) { dispatch_semaphore_wait(line, DISPATCH_TIME_FOREVER); return @{@"ok": @YES}; });
    MMCoreServe(@"_count", ^NSDictionary *(NSDictionary *req) { atomic_fetch_add(&counted, 1); return @{@"ok": @YES}; });
    for (id<MMExpert> e in @[MMMinMacsExpert.shared, MMLocoHost.shared, MMWorkForestExpert.shared, MMNooNooExpert.shared, MMInsomniaExpert.shared])
        MMRegisterExpert(e);
    MMCoreStart();

    T(@"stuck: the session read sits in the held folder's open()", @"yes", YN(Spin(10, ^BOOL { return atomic_load(&holding) > 0; })));
    double ms = 0;
    NSDictionary *ping = Ask(@{@"verb": @"ping"}, 1, &ms);
    T(@"stuck: ping answers while the read sits there", @"1", [ping[@"ok"] description]);
    T(@"  within a second", @"yes", ms < 1000 ? @"yes" : [NSString stringWithFormat:@"%.0f ms", ms]);

    // The graph builds without the read: the first snapshot comes after the read's 2-second wait.
    BOOL first = Spin(8, ^BOOL { return MMGraph.shared.latest != nil; });
    T(@"stuck: the graph publishes a snapshot while the read sits there", @"yes", YN(first));
    T(@"  with the other facts in it, such as the sample", @"yes", YN(MMGraph.shared.latest.facts.sample.procs.count > 0));
    uint64_t g0 = MMGraph.shared.latest.generation;
    [MMGraph.shared rebuild:@"stuck-check"];
    T(@"  and it builds again", @"yes", YN(Spin(8, ^BOOL { return MMGraph.shared.latest.generation > g0; })));
    T(@"stuck: the read is still held", @"1", [@(atomic_load(&holding)) description]);

    NSDictionary *awake = CLI(@[@"awake", @"--json"], &ms);
    T(@"stuck: awake --json answers through core.sock", @"0", [awake[@"status"] description]);
    T(@"  within a second", @"yes", ms < 1000 ? @"yes" : [NSString stringWithFormat:@"%.0f ms", ms]);
    id parsed = [awake[@"out"] isKindOfClass:NSString.class] ? [NSJSONSerialization JSONObjectWithData:[awake[@"out"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    T(@"  with its JSON", @"yes", YN([parsed isKindOfClass:NSDictionary.class]));

    // 40 status-line calls at once, more than the listen backlog of 16: every one is answered.
    __block _Atomic int answered = 0;
    dispatch_group_t g = dispatch_group_create();
    NSDate *t0 = NSDate.date;
    for (int i = 0; i < 40; i++)
        dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSDictionary *r = [MMCoreSocket ask:@{@"verb": @"cli", @"cli": @[@"awake", @"--json"], @"program": @"minmacs", @"noPerson": @YES} timeout:10];
            if ([r[@"status"] isEqual:@0]) atomic_fetch_add(&answered, 1);
        });
    Spin(15, ^BOOL { return dispatch_group_wait(g, DISPATCH_TIME_NOW) == 0; });
    T(@"stuck: 40 calls at once are all answered", @"40", [@(atomic_load(&answered)) description]);
    T(@"  within 5 seconds", @"yes", YN(-t0.timeIntervalSinceNow < 5));

    // status names what is stuck for more than 5 seconds, and after the check's few seconds one notice names it with the folder.
    Spin(6, ^BOOL { return MMStallsStuck(5.5).count > 0; });
    NSDictionary *status = Ask(@{@"verb": @"status"}, 2, NULL);
    NSDictionary *stuck = [status[@"stuck"] firstObject];
    T(@"stuck: status lists the read", @"The agent session read", stuck[@"what"]);
    T(@"  at the held folder", @"yes", YN([[stuck[@"path"] stringByStandardizingPath] hasPrefix:held]));
    [MMGraph.shared rebuild:@"stuck-notice"];
    BOOL noticed = Spin(10, ^BOOL { [MMGraph.shared rebuild:@"stuck-notice"]; return NoticeAbout(@"The agent session read") != nil; });
    T(@"stuck: one notice names the read", @"yes", YN(noticed));
    T(@"  and the folder", @"yes", YN([NoticeAbout(@"The agent session read") containsString:held.lastPathComponent]));
    __block NSUInteger notices = 0;
    for (MMLogEntry *e in [MMLog.shared rows:@[MMLogNoticeTable] before:0 limit:100]) if ([e.body[@"text"] containsString:@"The agent session read"]) notices++;
    T(@"  once", @"1", [@(notices) description]);

    // A handler that holds the line: ping still answers, and the next request is told busy after the line's wait
    // and never runs later.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [MMCoreSocket ask:@{@"verb": @"_hold"} timeout:60]; });
    Spin(0.3, ^BOOL { return NO; });
    ping = Ask(@{@"verb": @"ping"}, 1, &ms);
    T(@"line: ping answers while a handler holds the line", @"1", [ping[@"ok"] description]);
    NSDictionary *busy = Ask(@{@"verb": @"_count"}, 30, &ms);
    T(@"line: the next request is told busy", @"1", [busy[@"busy"] description]);
    T(@"  after the line's wait, not later", @"yes", ms >= MMCoreSocketLineWait * 1000 - 100 && ms < MMCoreSocketLineWait * 1000 + 2000 ? @"yes" : [NSString stringWithFormat:@"%.0f ms", ms]);
    T(@"  with a status and words the CLI prints", @"1 yes", [NSString stringWithFormat:@"%@ %@", busy[@"status"], YN([busy[@"err"] containsString:@"busy"])]);
    dispatch_semaphore_signal(line);
    Spin(1, ^BOOL { return NO; });
    T(@"line: the busy request never ran", @"0", [@(atomic_load(&counted)) description]);
    T(@"  and the line runs the next one", @"1 1", [NSString stringWithFormat:@"%@ %d", [Ask(@{@"verb": @"_count"}, 2, NULL)[@"ok"] description], atomic_load(&counted)]);

    // Let go: the late read ends, and the index gets the held folder's session.
    dispatch_semaphore_signal(release);
    BOOL late = Spin(10, ^BOOL { for (MMSession *s in MMSessions.shared.all) if ([s.sessionID isEqualToString:@"held-session"]) return YES; return NO; });
    T(@"stuck: once let go, the late read ends with the held session", @"yes", YN(late));
    T(@"  and nothing is stuck any more", @"0", [@(MMStallsStuck(0).count) description]);
    MMCoreStop();
    printf("END\n");
    return 0;
}

/// The fixture: <f>/usb reads as a removable volume, <f>/local does not, and links point into each.
static int Volumes(NSString *f, NSInteger disk) {
    UseDisk(disk);
    for (id<MMExpert> e in @[MMMinMacsExpert.shared, MMLocoHost.shared, MMWorkForestExpert.shared, MMNooNooExpert.shared, MMInsomniaExpert.shared])
        MMRegisterExpert(e);
    char real[PATH_MAX];
    NSString *usb = [@(realpath(f.fileSystemRepresentation, real) ?: f.fileSystemRepresentation) stringByAppendingPathComponent:@"usb"];
    MMVolumesUseClassifier(^NSString *(NSString *p) { return [p isEqualToString:usb] ? @"on a removable volume, usb" : nil; });
    NSMutableArray<NSString *> *opened = [NSMutableArray new];
    MMSessionsUseOpenHook(^(NSString *path) { @synchronized (opened) { [opened addObject:path]; } });
    if (disk == 0) {
        T(@"volumes: a path on the fixture volume is guarded", @"on a removable volume, usb", MMPathGuardedWhy([usb stringByAppendingPathComponent:@"x/y"]));
        T(@"volumes: so is a link into it", @"on a removable volume, usb", MMPathGuardedWhy([f stringByAppendingPathComponent:@"tousb/deeper"]));
        T(@"volumes: a plain folder is not", @"(nil)", MMPathGuardedWhy([f stringByAppendingPathComponent:@"local/x"]));
        T(@"volumes: nor a link to one", @"(nil)", MMPathGuardedWhy([f stringByAppendingPathComponent:@"tolocal"]));
        T(@"volumes: nor the home folder", @"(nil)", MMPathGuardedWhy(NSHomeDirectory()));
        T(@"volumes: Documents is", @"in Documents", MMPathGuardedWhy([NSHomeDirectory() stringByAppendingPathComponent:@"Documents/GitHub"]));
        T(@"volumes: and a link loop is no hang", @"(nil)", MMPathGuardedWhy([f stringByAppendingPathComponent:@"loop/x"]));
    }
    [MMSessions.shared refresh];
    NSMutableArray *ids = [NSMutableArray new];
    for (MMSession *s in MMSessions.shared.all) [ids addObject:s.sessionID];
    [ids sortUsingSelector:@selector(compare:)];
    BOOL touched = NO;
    @synchronized (opened) { for (NSString *p in opened) if ([p containsString:@"/tousb"] || [p containsString:@"/usb/"]) touched = YES; }
    NSString *mode = disk ? @"fda" : @"volumes";
    T([mode stringByAppendingString:@": the sessions read"], disk ? @"local-session,usb-session" : @"local-session", [ids componentsJoinedByString:@","]);
    T([mode stringByAppendingString:@": it opened the linked project folder"], YN(disk != 0), YN(touched));
    NSDictionary *r = MMCLIReply(@{@"cli": @[@"worktrees", @"rules", @"--json"], @"program": @"minmacs"});
    id j = [r[@"out"] isKindOfClass:NSString.class] ? [NSJSONSerialization JSONObjectWithData:[r[@"out"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    NSDictionary *alone = [j isKindOfClass:NSDictionary.class] ? j[@"leftAlone"] : nil;
    T([mode stringByAppendingString:@": worktrees rules names the root on it"], disk ? @"" : @"on a removable volume, usb",
      [alone[[f stringByAppendingPathComponent:@"usb/repos"]] description] ?: @"");
    if (!disk) {
        r = MMCLIReply(@{@"cli": @[@"worktrees", @"rules"], @"program": @"minmacs"});
        T(@"volumes: and says it needs Full Disk Access", @"yes", YN([r[@"out"] containsString:@"leaves alone"] && [r[@"out"] containsString:@"Full Disk Access"]));
        [MMRepoIndex.shared refresh:nil];
        BOOL inUsb = NO, inLocal = NO;
        Spin(10, ^BOOL { for (MMWorktree *w in MMRepoIndex.shared.worktrees) if ([w.path containsString:@"/local/"]) return YES; return NO; });
        for (MMWorktree *w in MMRepoIndex.shared.worktrees) { if ([w.path containsString:@"/usb/"]) inUsb = YES; if ([w.path containsString:@"/local/"]) inLocal = YES; }
        T(@"volumes: the walk finds the repo on the plain root", @"yes", YN(inLocal));
        T(@"volumes: and none on the guarded one", @"no", YN(inUsb));
    }
    printf("END\n");
    return 0;
}

static void FailScanLock(void) {
    // Model MMStateFile returning before calling its block when it cannot lock the inventory.
    Method m = class_getInstanceMethod(MMStateFile.class, @selector(update:));
    IMP update = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^BOOL(MMStateFile *file, id (^change)(id)) {
        if ([file.path.lastPathComponent isEqualToString:@"repo-scan.json"]) return NO;
        return ((BOOL (*)(id, SEL, id (^)(id)))update)(file, @selector(update:), change);
    }));
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *cmd = argc > 1 ? @(argv[1]) : @"";
        NSString *arg = argc > 2 ? @(argv[2]).stringByStandardizingPath : @"";
        if ([cmd isEqualToString:@"_walk"]) return MMWorkerChildMain();   // the worker child is this same binary
        if ([cmd isEqualToString:@"hang"]) return Hang(arg);
        if ([cmd isEqualToString:@"volumes"]) return Volumes(arg, 0);
        if ([cmd isEqualToString:@"fda"]) return Volumes(arg, 1);
        if ([cmd isEqualToString:@"roots"]) {
            char real[PATH_MAX];
            NSString *guarded = [@(realpath(arg.fileSystemRepresentation, real) ?: arg.fileSystemRepresentation) stringByAppendingPathComponent:@"guarded"];
            UseDisk(argc > 3 && !strcmp(argv[3], "denied") ? 0 : 1);
            MMVolumesUseClassifier(^NSString *(NSString *p) { return [p isEqualToString:guarded] ? @"in Documents" : nil; });
            NSString *mode = argc > 4 ? @(argv[4]) : @"";
            if ([mode isEqualToString:@"app"]) {
                MMRepoIndex *index = MMRepoIndex.shared;
                [index refresh:nil];
                BOOL done = Spin(30, ^BOOL { return [index.stats[@"walksDone"] integerValue] > 0; });
                return done && index.walked ? 0 : 1;
            }
            if ([mode isEqualToString:@"lock"]) FailScanLock();
            MMRegisterExpert(MMWorkForestExpert.shared);
            const char *words[] = {"minmacs", "status", "--json"};
            return MMRunCLI([mode isEqualToString:@"text"] ? 2 : 3, words);
        }
        fprintf(stderr, "usage: tool hang <folder> | volumes <fixture> | fda <fixture>\n");
        return 2;
    }
}
