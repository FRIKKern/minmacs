// The Know checks' tool. It links all of Sources/Core, so samples come from the real Senses, and prints JSON.
// Usage: knowtool <command> [args]
//   rows <dir>...                         rows loaded, in order, later folders winning, and the files skipped with why
//   agents [--rows <dir>]... [--hold s] [--events s]   detected agents. --events starts the cmux reader first
//   sessions [--pid n] [--id x] [--latest-in dir] [--open-at epoch --folders a,b]
//   where <pid>                           MMWhereIs with wait YES
//   goto <pid>                            MMWhereIs, then MMGoTo
//   events <seconds>                      the events MMAgentEvents read in that time
//   cache                                 MMFactCache checks, one line each
//   run                                   MMRun checks, one line each
//   where-prune <pid>                     MMWhereIs caches pid's place, ends pid, and the cache drops it
//   sizer quick <path> | exact <path>...  MMSizer in process
//   plain <path> <max> head|tail|whole    MMReadPlain, issue #96
//   resilience                            fixture-only Core/Know regressions
//   within <seconds> <command> [args]     any command on a thread of its own: "stuck" and exit 3 past seconds
#import <Cocoa/Cocoa.h>
#import "Core/Know/MMRegistry.h"
#import "Core/Know/MMSessions.h"
#import "Core/Know/MMWhere.h"
#import "Core/Know/MMGit.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Senses/MMFolders.h"
#import "Core/Store/MMStore.h"
#import "Core/Know/MMPulls.h"
#import "Core/Know/MMRemote.h"
#import "Core/Know/MMSizer.h"
#import "Core/Runtime/MMRuntime.h"
#import <sys/resource.h>
#import <sys/stat.h>
#import <sys/wait.h>

@interface MMFactCache (Drain)
- (void)drain;
@end
@interface MMRepoIndex (CursorCheck)
- (void)dropStatus:(MMWorktree *)tree;
@end
BOOL MMWhereCached(MMProcKey key);   // MMWhere.m
int MMKnowResilience(void);          // resilience.m

/// Two passes half a second apart, so the second has CPU over that time, as the app's 5-second pass does.
static MMSample *LiveSample(void) {
    [MMSenses.shared sampleNow];
    usleep(500000);
    return [MMSenses.shared sampleNow];
}

static NSString *State(MMAgentState s) {
    switch (s) { case MMAgentWorking: return @"working"; case MMAgentWaiting: return @"waiting"; case MMAgentIdle: return @"idle"; default: return @"unknown"; }
}
static NSString *Signal(MMAgentSignal s) {
    NSArray *n = @[@"none", @"status_file", @"event", @"caffeinate", @"child", @"assertion", @"transcript", @"tree_cpu", @"hosted", @"state_file"];
    return (NSUInteger)s < n.count ? n[s] : @"?";
}
static NSString *Kind(MMPlaceKind k) {
    NSArray *n = @[@"unknown", @"cmux", @"tmux", @"terminal", @"iterm", @"app"];
    return (NSUInteger)k < n.count ? n[k] : @"?";
}

static void Print(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys | NSJSONWritingPrettyPrinted error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
}

static void Wait(double seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static NSDictionary *AgentJSON(MMAgent *a) {
    NSMutableDictionary *j = [@{ @"id": a.harnessID, @"state": State(a.state), @"signal": Signal(a.signal), @"why": a.why ?: @"",
                                 @"pid": @(a.key.pid), @"surface": a.surface ?: @"", @"cwd": a.cwd ?: @"",
                                 @"session": a.sessionID ?: NSNull.null } mutableCopy];
    NSMutableArray *h = [NSMutableArray new];
    for (MMAgent *x in a.hosted) [h addObject:@{ @"id": x.harnessID, @"state": State(x.state), @"pid": @(x.key.pid) }];
    if (h.count) j[@"hosted"] = h;
    return j;
}

static NSDictionary *SessionJSON(MMSession *s) {
    if (!s) return (id)NSNull.null;
    return @{ @"agent": s.agent ?: @"", @"id": s.sessionID ?: @"", @"title": s.title ?: @"", @"cwd": s.cwd ?: @"",
              @"branch": s.branch ?: @"", @"transcript": s.transcript ?: @"", @"pid": @(s.pid),
              @"live": s.liveStatus ?: NSNull.null, @"stillWorking": @(s.stillWorking),
              @"started": @(round(s.started.timeIntervalSince1970)), @"lastActive": @(round(s.lastActive.timeIntervalSince1970)),
              @"toolUses": s.toolUseTimes ? @(s.toolUseTimes.count) : NSNull.null,
              @"edited": s.edits ? [s.edits.allKeys sortedArrayUsingSelector:@selector(compare:)] : NSNull.null,
              @"activityFrom": s.activityFrom ? @(round(s.activityFrom.timeIntervalSince1970)) : NSNull.null };
}

static NSDictionary *PlaceJSON(MMPlace *w) {
    if (!w) return (id)NSNull.null;
    return @{ @"kind": Kind(w.kind), @"app": w.app ?: @"", @"label": w.label ?: @"", @"tab": w.tab ?: @"", @"window": w.window ?: @"",
              @"workspace": w.workspace ?: @"", @"surface": w.surface ?: @"", @"target": w.target ?: @"", @"tty": w.tty ?: @"",
              @"appPid": @(w.appPid) };
}

static NSString *Opt(NSArray *args, NSString *flag) {
    NSUInteger i = [args indexOfObject:flag];
    return i != NSNotFound && i + 1 < args.count ? args[i + 1] : nil;
}

static int Agents(NSArray<NSString *> *args) {
    NSMutableArray *dirs = [NSMutableArray new];
    for (NSUInteger i = 0; i + 1 < args.count; i++) if ([args[i] isEqualToString:@"--rows"]) [dirs addObject:args[i + 1]];
    MMRegistry *r = dirs.count ? [[MMRegistry alloc] initWithRowDirectories:dirs] : MMRegistry.shared;
    if (Opt(args, @"--hold")) r.holdSeconds = Opt(args, @"--hold").doubleValue;
    else r.holdSeconds = 0;
    NSString *ev = Opt(args, @"--events");
    if (ev) { [MMAgentEvents.shared start]; Wait(ev.doubleValue); }
    [MMSessions.shared refresh];
    MMSample *sample = LiveSample();
    NSArray<MMAgent *> *agents = [r agentsIn:sample power:MMSenses.shared.power];
    if (ev) [MMAgentEvents.shared stop];
    NSMutableArray *list = [NSMutableArray new];
    NSInteger w = 0, i = 0, wt = 0, u = 0;
    for (MMAgent *a in agents) {
        [list addObject:AgentJSON(a)];
        if (a.state == MMAgentWorking) w++; else if (a.state == MMAgentIdle) i++; else if (a.state == MMAgentWaiting) wt++; else u++;
    }
    Print(@{ @"agents": list, @"working": @(w), @"idle": @(i), @"waiting": @(wt), @"unknown": @(u),
             @"events": MMAgentEvents.shared.unavailableReason ?: @"reading" });
    return 0;
}

static int Sessions(NSArray<NSString *> *args) {
    MMSessions *s = MMSessions.shared;
    [s refresh];
    NSMutableDictionary *j = [NSMutableDictionary new];
    NSMutableArray *all = [NSMutableArray new];
    for (MMSession *x in s.all) [all addObject:SessionJSON(x)];
    j[@"all"] = all;
    // Issue #183: why a harness's sessions went unread, or null.
    j[@"unread"] = @{@"claude-code": MMSessionsUnreadWhy(@"claude-code") ?: NSNull.null, @"codex": MMSessionsUnreadWhy(@"codex") ?: NSNull.null,
                     @"pi": MMSessionsUnreadWhy(@"pi") ?: NSNull.null};
    if (Opt(args, @"--pid")) j[@"forPid"] = SessionJSON([s forPid:Opt(args, @"--pid").intValue]);
    if (Opt(args, @"--id")) j[@"withID"] = SessionJSON([s withID:Opt(args, @"--id")]);
    if (Opt(args, @"--latest-in")) j[@"latestIn"] = SessionJSON([s latestIn:Opt(args, @"--latest-in")]);
    if (Opt(args, @"--open-at"))
        j[@"openAt"] = SessionJSON([s openAt:[NSDate dateWithTimeIntervalSince1970:Opt(args, @"--open-at").doubleValue]
                                   inFolders:[Opt(args, @"--folders") componentsSeparatedByString:@","] ?: @[]]);
    Print(j);
    return 0;
}

static MMProcKey KeyFor(pid_t pid) {
    MMProc *p = [[MMSenses.shared sampleNow] proc:pid];
    return (MMProcKey){ pid, p.startSec };
}

static int Events(double seconds) {
    NSMutableArray *got = [NSMutableArray new];
    id token = [MMAgentEvents.shared observe:^(MMAgentEvent *e) {
        @synchronized (got) {
            [got addObject:@{ @"agent": e.agent ?: @"", @"event": e.event ?: @"", @"session": e.sessionID ?: @"", @"cwd": e.cwd ?: @"",
                              @"ppid": @(e.ppid), @"at": @(round(e.at.timeIntervalSince1970)) }];
        }
    }];
    [MMAgentEvents.shared start];
    Wait(seconds);
    [MMAgentEvents.shared stop];
    [MMAgentEvents.shared stopObserving:token];
    @synchronized (got) { Print(@{ @"events": got, @"reason": MMAgentEvents.shared.unavailableReason ?: @"reading" }); }
    return 0;
}

static void Line(NSString *name, id value) { printf("%s=%s\n", name.UTF8String, [value description].UTF8String); }

// A failed flush must leave the event replayable, even at the first checkpoint.
// Simulate a clock rollback before both a full drop and RepoIndex's status-only edit.
static int Cursor(void) {
    NSString *pathOnDisk = [MMSupportDir() stringByAppendingPathComponent:@"git.json"];
    NSDictionary *future = @{@"fp": @"", @"at": @(NSDate.date.timeIntervalSince1970 + 86400),
                             @"value": @{@"sfp": @"clean", @"hfp": @"head"}};
    NSData *seed = [NSJSONSerialization dataWithJSONObject:@{@"removed": future, @"edited": future, @"other": future} options:0 error:nil];
    if (![seed writeToFile:pathOnDisk atomically:YES]) return 1;
    MMFactCache *git = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSString *lock = [pathOnDisk stringByAppendingString:@".lock"];
    NSString *cursor = [MMSupportDir() stringByAppendingPathComponent:@"cursor.eventid"];
    if (mkdir(lock.fileSystemRepresentation, 0700)) return 2;
    MMFolderWatch *w = [MMFolderWatch replayingWatchNamed:@"cursor" changed:^(NSSet *dirs, BOOL rescan) {
        [git drop:@"removed"];
        [git setValue:@{@"hfp": @"head"} for:@"edited" fingerprint:@""];
    }];
    [w setValue:[^BOOL{ return [git saveNow]; } copy] forKey:@"beforeSave"];
    char *path = "/fixture";
    FSEventStreamEventFlags flags = 0;
    FSEventStreamEventId event = 41;
    [w handle:1 paths:&path flags:&flags ids:&event];
    if ([NSFileManager.defaultManager fileExistsAtPath:cursor] || rmdir(lock.fileSystemRepresentation)) return 3;
    event++;
    [w handle:1 paths:&path flags:&flags ids:&event];
    if ([[NSString stringWithContentsOfFile:cursor encoding:NSUTF8StringEncoding error:nil] integerValue] != 42) return 4;
    MMFactCache *again = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    if ([again peek:@"removed"] || [again peek:@"edited"][@"sfp"]) return 5;
    if (![[again peek:@"other"][@"sfp"] isEqual:@"clean"]) return 6;

    // The index loaded before a second writer cached this checkout. Its event
    // must invalidate the on-disk status even though the index has no local row.
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:git forKey:@"git"];
    [again setValue:@{@"sfp": @"clean", @"status": @{@"dirty": @0, @"untracked": @0}} for:key fingerprint:@""];
    if (![again saveNow] || [git peek:key]) return 7;
    NSDictionary *(^disk)(void) = ^{
        return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:pathOnDisk] options:0 error:nil];
    };
    NSDictionary *before = disk();
    NSNumber *at = before[@"other"][@"at"];
    if (![before[@"removed"][@"at"] isEqual:at] || ![before[@"edited"][@"at"] isEqual:at]) return 10;
    if (![before[key][@"value"][@"sfp"] isEqual:@"clean"]) return 8;
    MMFolderWatch *next = [MMFolderWatch replayingWatchNamed:@"cursor" changed:^(NSSet *dirs, BOOL rescan) {
        [index dropStatus:tree];
    }];
    [next setValue:[^BOOL{
        if (![git saveNow]) return NO;
        NSDictionary *saved = disk();
        return [saved[key][@"deleted"] isEqual:@YES] && !saved[key][@"value"] && [saved[@"other"][@"value"][@"sfp"] isEqual:@"clean"];
    } copy] forKey:@"beforeSave"];
    event++;
    [next handle:1 paths:&path flags:&flags ids:&event];
    return [[NSString stringWithContentsOfFile:cursor encoding:NSUTF8StringEncoding error:nil] integerValue] == 43 ? 0 : 9;
}

// Control edit times and flush order independently, without racing the 0.2 s timer.
@interface MMBufferedCache : MMFactCache
@property NSTimeInterval now;
@end
@implementation MMBufferedCache
- (NSTimeInterval)editTime { return self.now; }
- (void)saveSoon {}
@end

// Prune either the pending status drop itself or an older snapshot after the drop reached disk.
static int PrunedStatusWriters(void) {
    NSString *file = [MMSupportDir() stringByAppendingPathComponent:@"git.json"];
    NSDictionary *clean = @{@"sfp": @"clean", @"status": @{@"dirty": @0, @"untracked": @0}};
    for (NSString *key in @[@"pending", @"persisted", @"tombstone", @"older-drop"]) {
        MMBufferedCache *writer = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
        MMBufferedCache *watcher = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
        MMBufferedCache *pruner = watcher;
        [writer setValue:clean for:key fingerprint:@"" observedAt:102];
        [watcher setValue:clean for:key fingerprint:@"" observedAt:90];
        if (![key isEqual:@"pending"]) {
            if (![watcher saveNow]) return 1;
            pruner = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
            pruner.now = 100;
        }
        watcher.now = 105;
        if ([key isEqual:@"tombstone"]) {
            [watcher drop:key];
        } else {
            MMRepoIndex *index = [MMRepoIndex new];
            [index setValue:watcher forKey:@"git"];
            [index dropStatus:[MMWorktree path:key real:key repo:key branch:@"main" locked:NO]];
        }
        if (pruner != watcher && ![watcher saveNow]) return 2;
        if ([key isEqual:@"older-drop"])
            [pruner setValue:@{@"status": clean[@"status"]} for:key fingerprint:@"" observedAt:100];
        [pruner forget:[NSSet set]];
        if (![pruner saveNow]) return 3;
        if (pruner == watcher) [pruner setValue:clean for:key fingerprint:@"" observedAt:102];
        if ([pruner peek:key] || [pruner.keys containsObject:key]) return 3;
        if (![writer saveNow] || [writer peek:key]) return 4;
        NSDictionary *disk = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:nil];
        if (![disk[key] isEqual:@{@"deleted": @YES, @"at": @105}]) return 5;
        [writer setValue:clean for:key fingerprint:@"" observedAt:110];
        if (![writer saveNow]) return 6;
        MMBufferedCache *again = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
        NSTimeInterval at = 0;
        if (![[again peek:key observedAt:&at] isEqual:clean] || at != 110) return 7;
    }

    // The prune is queued against 90, but reaches disk after both the invalidation and a new status.
    NSString *key = @"refreshed";
    NSDictionary *dirty = @{@"sfp": @"dirty", @"status": @{@"dirty": @1, @"untracked": @0}};
    MMBufferedCache *(^openCache)(void) = ^{
        return [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    };
    MMBufferedCache *watcher = openCache(), *writer = openCache();
    [watcher setValue:clean for:key fingerprint:@"" observedAt:90];
    if (![watcher saveNow]) return 8;
    MMBufferedCache *pruner = openCache();
    pruner.now = 100;
    [pruner forget:[NSSet set]];
    [writer setValue:clean for:key fingerprint:@"" observedAt:102];
    watcher.now = 105;
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:watcher forKey:@"git"];
    [index dropStatus:[MMWorktree path:key real:key repo:key branch:@"main" locked:NO]];
    if (![watcher saveNow]) return 9;
    [watcher setValue:dirty for:key fingerprint:@"" observedAt:110];
    if (![watcher saveNow] || ![pruner saveNow] || ![writer saveNow] || [writer peek:key]) return 10;
    NSTimeInterval at = 0;
    MMBufferedCache *fresh = openCache();
    if (![[fresh peek:key observedAt:&at] isEqual:dirty] || at != 110) return 11;

    // A later prune must hide the row while still rejecting a sample taken before the prune.
    [writer setValue:clean for:key fingerprint:@"" observedAt:115];
    fresh.now = 120;
    [fresh forget:[NSSet set]];
    if ([fresh peek:key] || fresh.keys.count || ![fresh saveNow]) return 12;
    if (![writer saveNow] || [writer peek:key]) return 13;
    NSDictionary *disk = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:nil];
    if (![disk[key] isEqual:@{@"deleted": @YES, @"at": @120}]) return 14;
    MMBufferedCache *again = openCache();
    [again setValue:clean for:key fingerprint:@"" observedAt:120];
    if ([again peek:key] || again.keys.count) return 15;
    [again setValue:clean for:key fingerprint:@"" observedAt:125];
    if (![again saveNow] || ![[openCache() peek:key observedAt:&at] isEqual:clean] || at != 125) return 16;

    // The invalidation and identical refresh reach disk together. Only the date distinguishes 110 from 90.
    key = @"coalesced";
    [watcher setValue:clean for:key fingerprint:@"" observedAt:90];
    if (![watcher saveNow]) return 17;
    pruner = openCache();
    pruner.now = 100;
    [pruner forget:[NSSet set]];
    [writer setValue:dirty for:key fingerprint:@"" observedAt:102];
    watcher.now = 105;
    [index dropStatus:[MMWorktree path:key real:key repo:key branch:@"main" locked:NO]];
    if ([watcher peek:key observedAt:&at][@"sfp"] || at != 105) return 18;
    [watcher setValue:clean for:key fingerprint:@"" observedAt:110];
    if (![watcher saveNow] || ![[openCache() peek:key observedAt:&at] isEqual:clean] || at != 110) return 19;
    if (![pruner saveNow] || ![[openCache() peek:key observedAt:&at] isEqual:clean] || at != 110) return 20;
    if (![writer saveNow] || [writer peek:key]) return 21;
    if (![[openCache() peek:key observedAt:&at] isEqual:clean] || at != 110) return 22;

    // An identical observation also advances the local date without an intervening invalidation.
    [watcher setValue:clean for:key fingerprint:@"" observedAt:115];
    if (![[watcher peek:key observedAt:&at] isEqual:clean] || at != 115) return 23;
    return 0;
}

// A status-only drop keeps the rest of the row. Neither delayed sample may replace it.
static int DelayedStatusWriters(void) {
    MMBufferedCache *a = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMBufferedCache *b = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMBufferedCache *watcher = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:watcher forKey:@"git"];
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    NSDictionary *clean = @{@"sfp": @"clean", @"status": @{@"dirty": @0, @"untracked": @0}};
    [watcher setValue:clean for:key fingerprint:@"" observedAt:90];
    [a setValue:clean for:key fingerprint:@"" observedAt:100];
    [b setValue:clean for:key fingerprint:@"" observedAt:102];
    watcher.now = 105;
    [index dropStatus:tree];
    // The same index finishes a sample after the drop, before either edit is flushed.
    // RepoIndex strips sfp in this case but keeps the original observation time.
    NSDictionary *pending = [watcher peek:key];
    [watcher setValue:@{@"history": @{@"merged": @"old"}} for:key fingerprint:@"" observedAt:100];
    [watcher setValue:clean for:key fingerprint:@"" observedAt:100];
    [watcher setValue:clean for:key fingerprint:@"" observedAt:105];
    NSTimeInterval at = 0;
    if (![[watcher peek:key observedAt:&at] isEqual:pending] || at != 105) return 8;
    if (![watcher saveNow]) return 1;

    NSDictionary *(^readRow)(void) = ^{
        NSString *file = [MMSupportDir() stringByAppendingPathComponent:@"git.json"];
        return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:nil][key];
    };
    NSDictionary *invalidated = readRow();
    if (![invalidated[@"at"] isEqual:@105] || !invalidated[@"value"] || invalidated[@"value"][@"sfp"]) return 2;
    if (![a saveNow] || [a peek:key] || ![readRow() isEqual:invalidated]) return 3;
    if (![b saveNow] || [b peek:key] || ![readRow() isEqual:invalidated]) return 4;
    [b setValue:clean for:key fingerprint:@"" observedAt:105];
    if (![b saveNow] || [b peek:key] || ![readRow() isEqual:invalidated]) return 5;

    MMBufferedCache *c = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    [c setValue:clean for:key fingerprint:@"" observedAt:105];
    if ([c peek:key][@"sfp"]) return 9;
    [c setValue:pending for:key fingerprint:@"" observedAt:107];
    if (![c saveNow] || ![readRow()[@"at"] isEqual:@107]) return 10;
    [c setValue:clean for:key fingerprint:@"" observedAt:110];
    if (![c saveNow]) return 6;
    NSDictionary *fresh = readRow();
    return [fresh[@"at"] isEqual:@110] && [fresh[@"value"] isEqual:clean] ? 0 : 7;
}

// Two changes before git status runs again: the second keeps the row's history, and still beats a clean status another
// writer saved after the first. With the clock set back behind the row's date, the whole row goes.
static int RepeatedStatusDrops(void) {
    MMBufferedCache *(^openCache)(void) = ^{
        return [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    };
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    NSDictionary *kept = @{@"hfp": @"head", @"history": @{@"merged": @"none"}, @"status": @{@"dirty": @0, @"untracked": @0}};
    NSMutableDictionary *clean = [kept mutableCopy];
    clean[@"sfp"] = @"clean";
    MMBufferedCache *watcher = openCache();
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:watcher forKey:@"git"];
    [watcher setValue:[clean copy] for:key fingerprint:@"" observedAt:90];
    watcher.now = 100;
    [index dropStatus:tree];
    NSTimeInterval at = 0;
    if (![[watcher peek:key observedAt:&at] isEqual:kept] || at != 100 || ![watcher saveNow]) return 1;
    MMBufferedCache *writer = openCache();
    [writer setValue:[clean copy] for:key fingerprint:@"" observedAt:102];
    if (![writer saveNow] || ![openCache() peek:key][@"sfp"]) return 2;
    watcher.now = 105;
    [index dropStatus:tree];
    if (![[watcher peek:key observedAt:&at] isEqual:kept] || at != 105 || ![watcher saveNow]) return 3;
    if (![[openCache() peek:key observedAt:&at] isEqual:kept] || at != 105) return 4;
    // A sample taken between the two drops stays out.
    [watcher setValue:[clean copy] for:key fingerprint:@"" observedAt:103];
    if (![[watcher peek:key observedAt:&at] isEqual:kept] || at != 105) return 5;

    [writer setValue:[clean copy] for:key fingerprint:@"" observedAt:107];
    if (![writer saveNow]) return 6;
    watcher.now = 50;
    [index dropStatus:tree];
    return ![watcher peek:key] && [watcher saveNow] && ![openCache() peek:key] ? 0 : 7;
}

// A history refresh reuses the status sample's timestamp, both before and after a flush.
static int HistoryRefresh(void) {
    MMBufferedCache *cache = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSString *key = @"checkout";
    NSDictionary *live = @{@"sfp": @"clean", @"status": @{@"dirty": @0, @"untracked": @0}};
    [cache setValue:live for:key fingerprint:@"" observedAt:100];
    NSMutableDictionary *updated = [live mutableCopy];
    updated[@"history"] = @{@"unpushed": @1};
    [cache setValue:[updated copy] for:key fingerprint:@"" observedAt:100];
    if (![[cache peek:key] isEqual:updated] || ![cache saveNow]) return 1;
    updated[@"history"] = @{@"unpushed": @2};
    [cache setValue:updated for:key fingerprint:@"" observedAt:100];
    [cache setValue:live for:key fingerprint:@"" observedAt:99];
    if (![[cache peek:key] isEqual:updated] || ![cache saveNow]) return 2;
    MMBufferedCache *again = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSTimeInterval at = 0;
    return [[again peek:key observedAt:&at] isEqual:updated] && at == 100 ? 0 : 3;
}

static int DelayedWriter(void) {
    MMBufferedCache *writer = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMBufferedCache *watcher = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:watcher forKey:@"git"];
    NSDictionary *clean = @{@"sfp": @"clean", @"status": @{@"dirty": @0, @"untracked": @0}};
    writer.now = 100;
    [writer setValue:clean for:key fingerprint:@""];
    watcher.now = 105;
    [index dropStatus:tree];
    [watcher setValue:nil for:key fingerprint:nil observedAt:100];
    [watcher setValue:clean for:key fingerprint:@"" observedAt:105];
    if ([watcher peek:key]) return 6;
    if (![watcher saveNow] || ![writer saveNow]) return 1;
    MMFactCache *again = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    if ([writer peek:key] || [again peek:key] || [again.keys containsObject:key]) return 2;
    [again setValue:clean for:key fingerprint:@"" observedAt:105];
    if ([again peek:key]) return 7;

    writer.now = 105;
    [writer setValue:clean for:key fingerprint:@""];
    if (![writer saveNow] || [writer peek:key]) return 3;
    writer.now = 110;
    [writer setValue:clean for:key fingerprint:@""];
    if (![writer saveNow]) return 4;
    again = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    return [[again peek:key] isEqual:clean] ? 0 : 5;
}

// Another writer drops the status on disk while the index still holds the original clean row.
static int IdenticalStatusRefresh(void) {
    MMBufferedCache *(^openCache)(void) = ^{
        return [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    };
    MMBufferedCache *writer = openCache();
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:writer forKey:@"git"];
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    writer.now = 90;
    if (![index factsFor:tree wait:YES] || ![writer saveNow]) return 1;
    MMBufferedCache *delayed = openCache();
    NSTimeInterval at = 0;
    NSDictionary *clean = [delayed peek:key observedAt:&at];
    if (!clean[@"sfp"] || at != 90) return 2;
    delayed.now = 100;
    [delayed drop:key];
    if (![delayed saveNow]) return 3;
    NSMutableDictionary *dirty = [clean mutableCopy];
    dirty[@"status"] = @{@"dirty": @1, @"untracked": @0};
    [delayed setValue:dirty for:key fingerprint:@"" observedAt:102];
    if (![[delayed peek:key observedAt:&at] isEqual:dirty] || at != 102) return 4;

    writer.now = 110;
    if (![index factsFor:tree wait:YES] || ![writer saveNow]) return 5;
    if (![[openCache() peek:key observedAt:&at] isEqual:clean] || at != 110) return 6;
    if (![delayed saveNow] || [delayed peek:key]) return 7;
    return [[openCache() peek:key observedAt:&at] isEqual:clean] && at == 110 ? 0 : 8;
}

// The other writer invalidates the checkout after status ran but before the index stores its answer.
static int InFlightStatus(void) {
    MMBufferedCache *writer = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMBufferedCache *watcher = [[MMBufferedCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    MMRepoIndex *index = [MMRepoIndex new];
    [index setValue:writer forKey:@"git"];
    NSString *key = [MMSupportDir() stringByAppendingPathComponent:@"checkout"];
    MMWorktree *tree = [MMWorktree path:key real:key repo:key branch:@"main" locked:NO];
    NSString *file = [MMSupportDir() stringByAppendingPathComponent:@"git.json"];
    __block BOOL dropped = NO;
    writer.now = 100;
    MMRepoIndexTestStep = ^(NSString *step, NSString *path) {
        if (![step isEqual:@"write"]) return;
        watcher.now = 105;
        [watcher drop:path];
        dropped = [watcher saveNow];
        writer.now = 110;
    };
    [index factsFor:tree wait:YES];
    MMRepoIndexTestStep = nil;
    if (!dropped || ![writer peek:key][@"sfp"] || ![writer saveNow] || [writer peek:key]) return 1;
    NSDictionary *disk = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:file] options:0 error:nil];
    if (![disk[key] isEqual:@{@"deleted": @YES, @"at": @105}]) return 2;

    [index factsFor:tree wait:YES];
    if (![writer saveNow]) return 3;
    MMFactCache *again = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
    NSTimeInterval at = 0;
    return [again peek:key observedAt:&at][@"sfp"] && at == 110 ? 0 : 4;
}

static int Cache(void) {
    __block int computed = 0;
    MMFactCache<NSString *> *c = [[MMFactCache alloc] initWithName:@"know-check" maxAge:0 persist:YES];
    NSString *(^work)(void) = ^NSString *{ computed++; return [NSString stringWithFormat:@"v%d", computed]; };
    Line(@"wait_yes_computes", [c valueFor:@"a" fingerprint:@"1" orCompute:work wait:YES]);
    Line(@"same_fingerprint_is_cached", [c valueFor:@"a" fingerprint:@"1" orCompute:work wait:YES]);
    Line(@"changed_reports_yes", @([c changed:@"a" fingerprint:@"2"]));
    Line(@"new_fingerprint_recomputes", [c valueFor:@"a" fingerprint:@"2" orCompute:work wait:YES]);
    Line(@"wait_no_miss_returns_nil", [c valueFor:@"b" fingerprint:@"1" orCompute:work wait:NO] ?: @"nil");
    [c drain];
    Line(@"wait_no_fills_in_background", [c peek:@"b"] ?: @"nil");
    Line(@"stale_read_returns_old_value", [c valueFor:@"b" fingerprint:@"9" orCompute:work wait:NO] ?: @"nil");
    [c drain];
    Line(@"then_the_fresh_one", [c peek:@"b"] ?: @"nil");
    [c forget:[NSSet setWithObject:@"a"]];
    Line(@"forget_drops_dead_keys", [c peek:@"b"] ?: @"nil");
    [c drain];
    MMFactCache<NSString *> *again = [[MMFactCache alloc] initWithName:@"know-check" maxAge:0 persist:YES];
    Line(@"persist_survives_a_new_instance", [again valueFor:@"a" fingerprint:@"2" orCompute:^NSString *{ return @"recomputed"; } wait:YES]);
    dispatch_semaphore_t finish = dispatch_semaphore_create(0);
    [c valueFor:@"edited" fingerprint:@"old" orCompute:^NSString *{
        dispatch_semaphore_wait(finish, DISPATCH_TIME_FOREVER);
        return @"stale";
    } wait:NO];
    [c valueFor:@"dropped" fingerprint:@"old" orCompute:^NSString *{ return @"stale"; } wait:NO];
    [c setValue:@"new" for:@"edited" fingerprint:@"new"];
    [c drop:@"dropped"];
    dispatch_semaphore_signal(finish);
    [c drain];
    Line(@"pending_compute_respects_edits", [NSString stringWithFormat:@"%@:%@", [c peek:@"edited"], [c peek:@"dropped"] ?: @"nil"]);
    MMFactCache<NSString *> *aged = [[MMFactCache alloc] initWithName:@"know-aged" maxAge:0.3 persist:NO];
    [aged valueFor:@"k" fingerprint:@"1" orCompute:^NSString *{ return @"first"; } wait:YES];
    usleep(400000);
    Line(@"max_age_expires", [aged valueFor:@"k" fingerprint:@"1" orCompute:^NSString *{ return @"second"; } wait:YES]);
    return 0;
}

static int KeptCache(void) {
    MMFactCache<NSString *> *c = [[MMFactCache alloc] initWithName:@"know-corrupt" maxAge:0 persist:YES];
    Print(@{ @"valid": [c peek:@"good"] ?: NSNull.null, @"corrupt": [c peek:@"bad"] ?: NSNull.null,
             @"truncated": [c peek:@"truncated"] ?: NSNull.null });
    return 0;
}

static int KeptPulls(void) {
    MMPulls *p = [MMPulls new];
    NSData *many = [@"[{\"number\":1},{\"number\":2}]" dataUsingEncoding:NSUTF8StringEncoding];
    Print(@{ @"valid": [p knownFor:@"fixture" branch:@"none" head:@""].json[@"known"],
             @"corrupt": [p knownFor:@"fixture" branch:@"corrupt" head:@""].json[@"known"],
             @"overLimit": @((BOOL)(MMPullParse(many) != nil)) });
    return 0;
}

static int RemoteRows(NSString *path) {
    MMRemoteHosts *remote = [[MMRemoteHosts alloc] initWithRowDirectories:@[path]];
    MMRemoteHost *host = [remote hostsIn:[MMSample new] disabled:@{}].firstObject;
    Print(@{ @"rows": @(remote.rows.count), @"rejected": @(remote.rejected.count),
             @"available": @(host.available), @"server": @(host.key.pid) });
    return 0;
}

static NSString *Out(NSData *d) { return [[[NSString alloc] initWithData:d ?: NSData.data encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]; }

static int Run(void) {
    NSData *o = nil, *e = nil;
    MMRunResult r = MMRun(@"/bin/echo", @[@"hello"], nil, nil, nil, 5, &o, &e);
    Line(@"output", Out(o)); Line(@"status", @(r.status)); Line(@"didRun", @(r.didRun));
    r = MMRun(@"/bin/cat", @[], [@"from stdin" dataUsingEncoding:NSUTF8StringEncoding], nil, nil, 5, &o, NULL);
    Line(@"stdin", Out(o));
    r = MMRun(@"/bin/sh", @[@"-c", @"echo ${MINMACS_HOME:-unset} $ADDED; echo err >&2; exit 3"], nil, @{ @"ADDED": @"added" }, nil, 5, &o, &e);
    Line(@"clean_env", Out(o)); Line(@"stderr", Out(e)); Line(@"exit_status", @(r.status));
    r = MMRun(@"/bin/pwd", @[], nil, nil, @"/usr", 5, &o, NULL);
    Line(@"cwd", Out(o));
    NSDate *t0 = NSDate.date;
    r = MMRun(@"/bin/sleep", @[@"5"], nil, nil, nil, 0.5, &o, NULL);
    Line(@"timed_out", @(r.timedOut)); Line(@"timed_out_status", @(r.status));
    Line(@"stopped_within_2s", @(-t0.timeIntervalSinceNow < 2));
    // A child that ignores SIGTERM gets SIGKILL a second later.
    t0 = NSDate.date;
    r = MMRun(@"/bin/sh", @[@"-c", @"trap '' TERM; sleep 5"], nil, nil, nil, 0.5, &o, NULL);
    Line(@"term_ignored_killed_within_3s", @(r.timedOut && -t0.timeIntervalSinceNow < 3));
    // A child that exits without reading 4 MB of input. Without F_SETNOSIGPIPE, SIGPIPE ends this tool here.
    r = MMRun(@"/usr/bin/true", @[], [NSMutableData dataWithLength:4 * 1024 * 1024], nil, nil, 5, &o, NULL);
    usleep(200000);
    Line(@"unread_input_status", @(r.status));
    Line(@"unread_input_incomplete", @(!r.inputComplete));
    for (NSString *kind in @[@"read", @"poll"]) {
        setenv("MINMACS_TEST_RUN_CAPTURE_ERROR", kind.UTF8String, 1);
        r = MMRun(@"/bin/sh", @[@"-c", @"printf partial; exec /bin/sleep 1"], nil, nil, nil, 5, &o, &e);
        unsetenv("MINMACS_TEST_RUN_CAPTURE_ERROR");
        Line([kind stringByAppendingString:@"_capture_failed"], @(r.didRun && r.status == -1 && !r.timedOut && !o && !e));
    }
    // A grandchild that keeps the pipes open past the limit. The call still returns, and stops reading.
    NSString *gpid = [NSProcessInfo.processInfo.environment[@"MINMACS_HOME"] stringByAppendingPathComponent:@"know-grandchild.pid"];
    t0 = NSDate.date;
    r = MMRun(@"/bin/sh", @[@"-c", [NSString stringWithFormat:@"sleep 30 & echo $! > '%@'; exec sleep 30", gpid]], nil, nil, nil, 0.5, &o, NULL);
    Line(@"held_pipes_return_within_3s", @(r.timedOut && -t0.timeIntervalSinceNow < 3));
    pid_t g = [[NSString stringWithContentsOfFile:gpid encoding:NSUTF8StringEncoding error:nil] intValue];
    if (g > 1) kill(g, SIGTERM);   // the grandchild this check started
    r = MMRun(@"/no/such/tool", @[], nil, nil, nil, 1, &o, NULL);
    Line(@"missing_didRun", @(r.didRun)); Line(@"missing_status", @(r.status));
    struct rusage before = {0}, after = {0};
    getrusage(RUSAGE_SELF, &before);
    r = MMRun(@"/bin/dd", @[@"if=/dev/zero", @"bs=1m", @"count=96"], nil, nil, nil, 12, NULL, &e);
    getrusage(RUSAGE_SELF, &after);
    Line(@"discarded_output", @(r.status == 0 && e.length && after.ru_maxrss - before.ru_maxrss < 32 * 1024 * 1024));
    return 0;
}

/// Issue #96: what MMReadPlain gives for one path, as {nil, length, text}. part is head, tail or whole.
static int Plain(NSString *path, NSUInteger max, NSString *part) {
    MMPlainPart p = [part isEqualToString:@"tail"] ? MMPlainTail : [part isEqualToString:@"whole"] ? MMPlainWhole : MMPlainHead;
    NSData *d = MMReadPlain(path, max, p);
    NSString *text = d ? [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN(d.length, 64))] encoding:NSUTF8StringEncoding] : nil;
    Print(@{ @"nil": d ? @NO : @YES, @"length": @(d.length), @"text": text ?: @"" });
    return 0;
}

static int Command(NSString *cmd, NSArray<NSString *> *rest);

/// Runs one command on a thread of its own and gives it seconds. One that has not returned by then prints "stuck"
/// and the tool ends at once with _exit, so a read that waits for ever fails its check and never holds the run: the
/// thread that waits goes with the process.
static int Within(double seconds, NSString *cmd, NSArray<NSString *> *rest) {
    __block int status = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSThread *t = [[NSThread alloc] initWithBlock:^{ status = Command(cmd, rest); fflush(stdout); dispatch_semaphore_signal(done); }];
    [t start];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC))) != 0) {
        printf("stuck\n");
        fflush(stdout);
        _exit(3);
    }
    return status;
}

static int Command(NSString *cmd, NSArray<NSString *> *rest) {
    @autoreleasepool {
        if ([cmd isEqualToString:@"rows"]) {
            MMRegistry *r = [[MMRegistry alloc] initWithRowDirectories:rest];
            NSMutableArray *names = [NSMutableArray new];
            for (MMAgentRow *row in r.rows) [names addObject:[NSString stringWithFormat:@"%@=%@", row.harnessID, row.name]];
            NSMutableArray *skipped = [NSMutableArray new];
            for (NSArray<NSString *> *x in r.skipped) [skipped addObject:[NSString stringWithFormat:@"%@: %@", x[0].lastPathComponent, x[1]]];
            Print(@{ @"count": @(r.rows.count), @"rows": names, @"skipped": skipped, @"defaults": MMRegistry.defaultRowDirectories });
            return 0;
        }
        if ([cmd isEqualToString:@"agents"]) return Agents(rest);
        if ([cmd isEqualToString:@"sessions"]) return Sessions(rest);
        if ([cmd isEqualToString:@"where"] && rest.count) { Print(@{ @"place": PlaceJSON(MMWhereIs(KeyFor([rest[0] intValue]), nil, YES)) }); return 0; }
        if ([cmd isEqualToString:@"where-later"] && rest.count) {
            MMProcKey k = KeyFor([rest[0] intValue]);
            MMPlace *first = MMWhereIs(k, nil, NO);
            Wait(2);
            Print(@{ @"first": PlaceJSON(first), @"later": PlaceJSON(MMWhereIs(k, nil, NO)) });
            return 0;
        }
        if ([cmd isEqualToString:@"goto"] && rest.count) {
            NSString *err = nil;
            BOOL ok = MMGoTo(MMWhereIs(KeyFor([rest[0] intValue]), nil, YES), &err);
            Print(@{ @"ok": @(ok), @"error": err ?: @"" });
            return 0;
        }
        if ([cmd isEqualToString:@"events"]) return Events(rest.count ? [rest[0] doubleValue] : 2);
        if ([cmd isEqualToString:@"cache-writer"] && rest.count == 1) {
            MMFactCache *cache = [[MMFactCache alloc] initWithName:@"git" maxAge:0 persist:YES];
            NSString *key = rest.firstObject;
            // Replaying the same observation must leave the cache file untouched.
            [cache setValue:@{@"writer": key, @"sfp": @"clean"} for:key fingerprint:@"same" observedAt:100];
            [cache saveIfDue];
            [cache saveNow];
            return 0;
        }
        if ([cmd isEqualToString:@"cursor"]) return Cursor();
        if ([cmd isEqualToString:@"delayed-writer"]) return DelayedWriter();
        if ([cmd isEqualToString:@"delayed-status-writers"]) return DelayedStatusWriters();
        if ([cmd isEqualToString:@"pruned-status-writers"]) return PrunedStatusWriters();
        if ([cmd isEqualToString:@"repeated-status-drops"]) return RepeatedStatusDrops();
        if ([cmd isEqualToString:@"history-refresh"]) return HistoryRefresh();
        if ([cmd isEqualToString:@"identical-status-refresh"]) return IdenticalStatusRefresh();
        if ([cmd isEqualToString:@"in-flight-status"]) return InFlightStatus();
        if ([cmd isEqualToString:@"cache"]) return Cache();
        if ([cmd isEqualToString:@"kept-cache"]) return KeptCache();
        if ([cmd isEqualToString:@"kept-pulls"]) return KeptPulls();
        if ([cmd isEqualToString:@"remote-rows"] && rest.count) return RemoteRows(rest[0]);
        if ([cmd isEqualToString:@"run"]) return Run();
        if ([cmd isEqualToString:@"resilience"]) return MMKnowResilience();
        if ([cmd isEqualToString:@"where-prune"] && rest.count) {
            pid_t pid = [rest[0] intValue];
            MMProcKey k = KeyFor(pid);
            MMPlace *w = MMWhereIs(k, nil, YES);
            BOOL before = MMWhereCached(k);
            MMWhereIs(k, nil, NO);
            dispatch_sync(MMQueue(@"core", @"where", QOS_CLASS_UTILITY), ^{});
            if (pid > 1) kill(pid, SIGTERM);   // the fixture know.sh started for this check; never 0, our process group
            for (int i = 0; i < 40 && MMProcAlive(k); i++) usleep(50000);
            MMPlace *after = MMWhereIs(k, nil, NO);
            Print(@{ @"kind": w ? PlaceJSON(w)[@"kind"] : @"none", @"cachedBefore": @(before),
                     @"cachedAfter": @(MMWhereCached(k)), @"returnedAfter": @((BOOL)(after != nil)) });
            return 0;
        }
        if ([cmd isEqualToString:@"sizer"] && rest.count > 1) {
            NSArray *paths = [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)];
            if ([rest[0] isEqualToString:@"quick"]) {
                MMSize z = [MMSizer quick:paths[0]], o = MMSizerQuickAllInodes(paths[0]);
                // Issue #352: the lean tally gives what the tally that kept every inode gave.
                BOOL same = z.allocated == o.allocated && z.freedIfDeleted == o.freedIfDeleted && z.files == o.files && z.errors == o.errors;
                Print(@{ @"allocated": @(z.allocated), @"freed": @(z.freedIfDeleted), @"files": @(z.files), @"errors": @(z.errors),
                         @"shared": @(z.sharedFiles), @"sameAsAllInodes": @(same) });
            } else Print(@{ @"freed": @([MMSizer exact:paths]) });
            return 0;
        }
        if ([cmd isEqualToString:@"plain"] && rest.count > 2) return Plain(rest[0], (NSUInteger)rest[1].longLongValue, rest[2]);
        fprintf(stderr, "usage: knowtool rows|agents|sessions|where|where-later|goto|events|cache|run|plain|resilience|within\n");
        return 2;
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // Fixtures only: every file this tool reads or writes is under MINMACS_HOME and the agent homes test.sh sets.
        if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) { fprintf(stderr, "knowtool: set MINMACS_HOME\n"); return 2; }
        NSMutableArray<NSString *> *args = [NSMutableArray new];
        for (int i = 1; i < argc; i++) [args addObject:@(argv[i])];
        NSString *cmd = args.firstObject ?: @"";
        NSArray *rest = args.count > 1 ? [args subarrayWithRange:NSMakeRange(1, args.count - 1)] : @[];
        if ([cmd isEqualToString:@"within"] && rest.count > 1)
            return Within([rest[0] doubleValue], rest[1], [rest subarrayWithRange:NSMakeRange(2, rest.count - 2)]);
        return Command(cmd, rest);
    }
}
