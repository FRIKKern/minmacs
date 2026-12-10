// Standalone checks via knowtool resilience. Every file and executable belongs to this run.
#import <Foundation/Foundation.h>
#import "Core/Know/MMAppInsides.h"
#import "Core/Know/MMRegistry.h"
#import "Core/Know/MMSessions.h"
#import "Core/Know/MMSizer.h"
#import "Core/Know/MMTreeDisk.h"
#import "Core/Runtime/MMRuntime.h"
#import "../test-time.h"
#include <sqlite3.h>
#include <err.h>
#include <errno.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

@interface MMAgentEvents (MMKnowChecks)
- (void)take:(NSData *)bytes;
+ (MMAgentEvent *)eventFromFrame:(NSData *)line;
@end

@interface MMKnowProc : MMProc
@property uint64_t born;
@end
@implementation MMKnowProc
- (pid_t)pid { return 2000000000; }
- (uint64_t)startSec { return self.born; }
- (MMProcKey)key { return (MMProcKey){self.pid, self.startSec}; }
@end

@interface MMKnowSample : MMSample
@property (strong) MMKnowProc *fixture;
@property (copy) NSArray<NSString *> *argv;
@property double cpu;
@end
@implementation MMKnowSample
- (NSDictionary *)procs { return @{@(self.fixture.pid): self.fixture}; }
- (MMProc *)proc:(pid_t)pid { return self.procs[@(pid)]; }
- (NSArray *)treeOf:(pid_t)pid limit:(NSUInteger)max { return @[@(pid)]; }
- (NSArray *)childrenOf:(pid_t)pid { return @[]; }
- (NSArray *)argsOf:(pid_t)pid { return self.argv; }
- (NSString *)cwdOf:(pid_t)pid { return nil; }
- (double)treeCPU:(pid_t)pid { return self.cpu; }
- (uint64_t)treeFootprint:(pid_t)pid { return 0; }
@end

static int passed, failed;
static NSFileManager *Files(void) { return NSFileManager.defaultManager; }

static void Check(BOOL ok, const char *name) {
    if (ok) passed++; else failed++;
    printf("%s %s\n", ok ? "ok" : "FAIL", name);
    fflush(stdout);
}

static NSString *Dir(NSString *root, NSString *name) {
    NSString *path = [root stringByAppendingPathComponent:name];
    NSError *error;
    if (![Files() createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:&error])
        errx(2, "creating fixture directory: %s", error.description.UTF8String);
    return path;
}

static NSData *JSON(id value) { return [NSJSONSerialization dataWithJSONObject:value options:0 error:nil]; }

static void Write(NSString *dir, NSString *name, NSData *bytes) {
    NSError *error;
    if (![bytes writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&error])
        errx(2, "writing fixture %s: %s", name.UTF8String, error.description.UTF8String);
}

static void Put(NSString *dir, NSString *name, NSString *text) {
    Write(dir, name, [text dataUsingEncoding:NSUTF8StringEncoding]);
}

static void Env(const char *key, NSString *path) { if (setenv(key, path.fileSystemRepresentation, 1)) err(2, "setting fixture %s", key); }

static void Registry(NSString *home) {
    NSString *rows = Dir(home, @"rows");
    NSString *sessions = Dir(home, @"registry-sessions");
    Put(sessions, @"ready.json", @"{}");
    Write(rows, @"fixture.json", JSON(@{@"id": @"fixture", @"surfaces": @[@{@"process": @{@"names": @[@"fixture"]},
        @"kind": NSNull.null, @"session_id_args": @[@"--session"]}], @"working_signals": @[
        @{@"signal": @[]}, @{@"signal": NSNull.null}, @{@"signal": @"tree_cpu", @"floor_percent": @3},
        @{@"signal": @"transcript_write"}], @"session_store": @{@"per_session": [sessions stringByAppendingPathComponent:@"{session_id}.json"]}}));
    Put(rows, @"broken.json", @"{\"id\":");
    Put(rows, @"empty-id.json", @"{\"id\":\"\",\"surfaces\":[],\"working_signals\":[]}");
    NSString *fifo = [rows stringByAppendingPathComponent:@"pipe.json"];
    if (mkfifo(fifo.fileSystemRepresentation, 0600)) err(2, "creating fixture fifo");
    MMRegistry *registry = [[MMRegistry alloc] initWithRowDirectories:@[rows]];
    Check(registry.rows.count == 1 && registry.skipped.count == 3, "registry skips corrupt, empty-id and non-regular rows");
    MMKnowSample *s = [MMKnowSample new];
    s.fixture = [MMKnowProc new]; s.fixture.born = 100; s.argv = @[@"fixture"];
    s.cpu = 10;
    MMAgent *agent = [registry agentsIn:s power:nil].firstObject;
    Check(agent.state == MMAgentWorking && agent.signal == MMAgentSignalTreeCPU && [agent.surface isEqualToString:@"tui"],
          "valid row signals survive wrongly typed siblings");
    s.cpu = 0;
    Check([registry agentsIn:s power:nil].firstObject.state == MMAgentWorking, "working state is held for the same process");
    s.fixture.born = 101;
    Check([registry agentsIn:s power:nil].firstObject.state == MMAgentIdle, "working state expires on pid reuse");
    s.argv = @[@"fixture", @"--session", @"*"];
    Check([registry agentsIn:s power:nil].firstObject.state == MMAgentIdle, "a session id cannot widen the transcript glob");
    s.argv = @[@"fixture", @"--session", @"ready"];
    Check([registry agentsIn:s power:nil].firstObject.signal == MMAgentSignalTranscript, "a literal session id still finds its transcript");
}

static NSData *Cmux(NSString *title, NSString *tty, NSString *uid) {
    NSDictionary *tab = @{@"ref": @"t", @"title": title, @"tty": tty, @"url": @"http://[::1]:8080/",
        @"processes": @[@{@"pid": @42, @"name": @"terminal"}, @{@"pid": @4294967338LL}, @{@"pid": @42.5}, @{@"pid": @YES}],
        @"foreground_pgids": @[NSNull.null, @4294967338LL, @42],
        @"resources": @{@"cpu_percent": @1e308, @"memory_bytes": @(UINT64_MAX)}};
    return JSON(@{@"windows": @[@{@"workspaces": @[@{@"id": uid, @"panes": @[@{@"surfaces": @[tab]}]}]}]});
}

static void Insides(NSString *home) {
    NSString *title = [[@"" stringByPaddingToLength:119 withString:@"a" startingAtIndex:0] stringByAppendingString:@"🐕 end"];
    NSData *answer = Cmux(title, @"ttys001", @"workspace-a");
    MMInsidesAnswer *parsed = [MMCmuxInsides parse:answer];
    MMInsidesNode *tab = parsed.root.children.firstObject.children.firstObject.children.firstObject.children.firstObject;
    Check(parsed.known == MMInsidesFound && tab.title.length == 119 && [tab.title canBeConvertedToEncoding:NSUTF8StringEncoding],
          "cmux title truncation keeps whole characters");
    Check(tab.pid == 42 && [tab.pids isEqual:@[@42]], "cmux ignores wrapping, fractional and boolean pids");
    Check([tab.url isEqualToString:@"http://[::1]:8080/"] && tab.bytes == UINT64_MAX &&
          JSON(parsed.json).length > 0, "cmux keeps IPv6 localhost and serializes large finite resource numbers");
    Check(![parsed.stamp isEqual:[MMCmuxInsides parse:Cmux(title, @"ttys002", @"workspace-a")].stamp] &&
          ![parsed.stamp isEqual:[MMCmuxInsides parse:Cmux(title, @"ttys001", @"workspace-b")].stamp],
          "tty and workspace id changes invalidate answer reuse");
    Check([MMCmuxInsides parse:[NSData dataWithBytes:"\xff" length:1]].known == MMInsidesOlder,
          "invalid cmux UTF-8 gives no tree");

    NSString *dir = Dir(home, @"cmux");
    NSString *fake = [dir stringByAppendingPathComponent:@"cmux"];
    NSString *ready = [dir stringByAppendingPathComponent:@"ready"];
    Write(dir, @"answer", answer);
    Put(dir, @"cmux", @"#!/bin/sh\nbase=$(/usr/bin/dirname \"$0\")\n: >\"$base/ready\"\nwhile [ ! -f \"$base/go\" ]; do /bin/sleep 0.02; done\nexec /bin/cat \"$base/answer\"\n");
    if (chmod(fake.fileSystemRepresentation, 0700)) err(2, "making the cmux fixture executable");
    Env("MINMACS_CMUX", fake);
    MMAppInsides *insides = [MMAppInsides new];
    insides.every = 0; insides.limit = 5;
    Check([insides readNow:MMAppInsidesCmux] == nil, "synchronous insides read refuses main");
    Check([insides want:MMAppInsidesCmux], "cmux look queues");
    for (int i = 0; i < 250 && ![Files() fileExistsAtPath:ready]; i++) usleep(10000);
    Check([Files() fileExistsAtPath:ready] && [insides knownFor:MMAppInsidesCmux].looking, "cmux fixture read is in flight");
    [insides forget];
    Check(![insides knownFor:MMAppInsidesCmux], "forget clears a look immediately");
    Put(dir, @"go", @"");
    dispatch_queue_t q = MMQueue(@"core", @"insides", QOS_CLASS_UTILITY);
    dispatch_sync(q, ^{});
    Check(![insides knownFor:MMAppInsidesCmux], "a completed read cannot refill a forgotten answer");
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block MMInsidesAnswer *first, *second;
    __block NSDate *original;
    dispatch_async(q, ^{
        first = [insides readNow:MMAppInsidesCmux];
        original = first.at;
        second = [insides readNow:MMAppInsidesCmux];
        dispatch_semaphore_signal(done);
    });
    BOOL finished = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MMTestTime(12) * NSEC_PER_SEC))) == 0;
    Check(finished && original && first.known == MMInsidesFound && second.known == MMInsidesFound &&
          first.root == second.root && first != second && first.at == original,
          "reusing cmux structure leaves published answers unchanged");
}

static void Sessions(NSString *home) {
    NSString *claude = Dir(home, @"claude"), *codex = Dir(home, @"codex 🐕%?#"), *pi = Dir(home, @"pi");
    Env("CLAUDE_CONFIG_DIR", claude); Env("CODEX_HOME", codex); Env("PI_CODING_AGENT_SESSION_DIR", pi);
    NSString *status = Dir(claude, @"sessions"), *projects = Dir(claude, @"projects/p");
    NSString *file = [NSString stringWithFormat:@"%d.json", getpid()];
    NSMutableDictionary *live = [@{@"pid": @(getpid()), @"sessionId": @"live", @"status": @"busy", @"procStart": @"invalid"} mutableCopy];
    Write(status, file, JSON(live));
    Put(projects, @"claude.jsonl", @"{\"cwd\":\"/lost\"\n"
        "{\"type\":\"user\",\"cwd\":\"/fixture\",\"gitBranch\":\"main\",\"timestamp\":\"2026-12-08T01:00:00Z\"}\n"
        "{\"aiTitle\":\"Valid title\"}\n"
        "{\"timestamp\":\"2026-12-08T01:01:00Z\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Edit\",\"input\":{}},"
        "{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"file_path\":\"/not-an-edit\"}},"
        "{\"type\":\"tool_use\",\"name\":\"Write\",\"input\":{\"file_path\":\"/edited\"}}]}}\n"
        "{\"aiTitle\":\"truncated\"");
    NSString *longMessage = [@"" stringByPaddingToLength:600 * 1024 withString:@"x" startingAtIndex:0];
    NSString *longLine = [NSString stringWithFormat:@"{\"messageType\":{\"cwd\":\"/nested\"},"
        "\"cwd\":\"/caf\\u00e9/\\\"work\\\"\",\"gitBranch\":\"topic/long\",\"timestamp\":\"2026-12-08T01:00:00Z\","
        "\"message\":\"%@\"}\n", longMessage];
    Put(projects, @"long-first-record.jsonl", longLine);
    Put(projects, @"rewrite.jsonl", @"{\"cwd\":\"/before\"}\n");
    NSString *piHeader = @"{\"type\":\"session\",\"id\":\"pi-valid\",\"cwd\":\"/café\"}\n";
    NSString *piBody = [[@"" stringByPaddingToLength:16383 - [piHeader lengthOfBytesUsingEncoding:NSUTF8StringEncoding]
        withString:@" " startingAtIndex:0] stringByAppendingString:@"é"];
    Put(Dir(pi, @"p"), @"p_pi-old.jsonl", [piHeader stringByAppendingString:piBody]);

    sqlite3 *db = NULL;
    const char *sql = "CREATE TABLE threads(id,cwd,title,git_branch,rollout_path,created_at,updated_at,archived);"
                      "INSERT INTO threads VALUES ('valid-codex','/fixture',NULL,NULL,NULL,unixepoch(),unixepoch(),0);"
                      "INSERT INTO threads VALUES (CAST(x'61620063' AS TEXT),NULL,NULL,NULL,NULL,NULL,unixepoch(),0);";
    if (sqlite3_open([codex stringByAppendingPathComponent:@"state_5.sqlite"].fileSystemRepresentation, &db) != SQLITE_OK ||
        sqlite3_exec(db, sql, NULL, NULL, NULL) != SQLITE_OK)
        errx(2, "creating fixture database: %s", sqlite3_errmsg(db));
    if (sqlite3_close(db) != SQLITE_OK) errx(2, "closing fixture database");
    MMSessions *sessions = [MMSessions new];
    [sessions refreshAll];
    MMSession *transcript = [sessions withID:@"claude"];
    Check([transcript.title isEqualToString:@"Valid title"] && [transcript.cwd isEqualToString:@"/fixture"],
          "malformed JSONL records cannot supply a Claude title or working directory");
    MMSession *longRecord = [sessions withID:@"long-first-record"];
    NSDate *started = [NSISO8601DateFormatter.new dateFromString:@"2026-12-08T01:00:00Z"];
    Check([longRecord.cwd isEqualToString:@"/café/\"work\""] && [longRecord.branch isEqualToString:@"topic/long"] &&
          [longRecord.started isEqualToDate:started], "Claude keeps metadata within the head of an oversized first record");
    Check(transcript.toolUseTimes.count == 3 && [transcript.edits.allKeys isEqual:@[@"/edited"]],
          "edits use the input of their own content block");
    Check([[sessions withID:@"pi-valid"].cwd isEqualToString:@"/café"], "pi reads UTF-8 in the header independently of the cut head");
    Check([sessions withID:@"valid-codex"] && ![sessions withID:@"ab"], "Codex opens Unicode URI paths and skips NUL-bearing ids");
    Check(![sessions forPid:getpid()], "a malformed procStart cannot mark a session live");
    [live removeObjectForKey:@"procStart"];
    Write(status, file, JSON(live));
    [sessions refreshAll];
    Check([sessions forPid:getpid()].stillWorking && [sessions forPid:getpid()].pidStart > 0,
          "a legacy status file retains the identity of its live process");
    live[@"pid"] = @((uint64_t)getpid() + (1ULL << 32));
    Write(status, file, JSON(live));
    [sessions refreshAll];
    Check(![sessions forPid:getpid()], "an out-of-range status pid cannot wrap onto a live process");

    NSString *rewrite = [projects stringByAppendingPathComponent:@"rewrite.jsonl"];
    struct stat st;
    if (stat(rewrite.fileSystemRepresentation, &st)) err(2, "reading fixture transcript details");
    Put(projects, @"rewrite.jsonl", @"{\"cwd\":\"/second\"}\n");
    struct timespec times[] = {st.st_atimespec, st.st_mtimespec};
    if (utimensat(AT_FDCWD, rewrite.fileSystemRepresentation, times, 0)) err(2, "restoring fixture transcript mtime");
    [sessions refreshAll];
    Check([[sessions withID:@"rewrite"].cwd isEqualToString:@"/second"],
          "a same-size transcript replacement with the same mtime invalidates its cache");

    [sessions startWatching];
    [sessions refreshAll];
    dispatch_semaphore_t changed = dispatch_semaphore_create(0);
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:MMSessionsDidChangeNotification object:sessions queue:nil
        usingBlock:^(NSNotification *note) {
            if ([note.userInfo[MMSessionsTranscriptsOnlyKey] boolValue]) return;
            [sessions stopWatching];
            dispatch_semaphore_signal(changed);
        }];
    Put(status, file, @"{}");
    BOOL stopped = dispatch_semaphore_wait(changed, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MMTestTime(6) * NSEC_PER_SEC))) == 0;
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    [sessions stopWatching];
    Check(stopped, "a status-file watch can stop from its own notification");
}

static void Events(void) {
    NSData *valid = JSON(@{@"name": @"agent.hook.Stop", @"payload": @{@"_ppid": @"42"}});
    NSData *bad = JSON(@{@"name": @"agent.hook.Stop", @"occurred_at": @"broken", @"payload": @{@"_ppid": @42}});
    NSData *badPid = JSON(@{@"name": @"agent.hook.Stop", @"payload": @{@"_ppid": @"42junk"}});
    Check([MMAgentEvents eventFromFrame:valid].ppid == 42 && ![MMAgentEvents eventFromFrame:bad] &&
          [MMAgentEvents eventFromFrame:badPid].ppid == 0, "event frames validate explicit timestamps and pids");
    MMAgentEvents *reader = [MMAgentEvents new];
    __block NSInteger seen = 0;
    id token = [reader observe:^(MMAgentEvent *event) { seen++; }];
    [reader take:[NSMutableData dataWithLength:1024 * 1024 + 1]];
    NSMutableData *frames = [valid mutableCopy];
    [frames appendBytes:"\n" length:1];
    [frames appendData:valid];
    [frames appendBytes:"\n" length:1];
    [reader take:frames];
    [reader stopObserving:token];
    Check(seen == 1, "the end of an oversized event frame is discarded before the next frame");
}

@interface MMKnowTreeDisk : MMTreeDisk
@property (copy) dispatch_block_t beforeWalk;
@end

@implementation MMKnowTreeDisk
- (NSArray<NSString *> *)cacheNames {
    // The walk has read the checkout's initial stamp by the time it asks for cache names.
    if (self.beforeWalk) self.beforeWalk();
    return super.cacheNames;
}
@end

static int DenySizerOpen(const char *path, int flags) {
    errno = EACCES;
    return -1;
}

static void TreeDisk(NSString *home) {
    NSDictionary *bad = @{@"allocated": @[], @"freed": @0, @"cache": @0, @"files": @0, @"at": @1};
    NSMutableDictionary *negative = [bad mutableCopy]; negative[@"allocated"] = @(-1);
    Check(![MMTreeDiskFacts fromJSON:bad] && ![MMTreeDiskFacts fromJSON:negative], "bad disk cache values are rejected");
    NSString *root = Dir(home, @"tree"), *nested = Dir(root, @"nested"), *outside = Dir(home, @"other");
    NSString *cache = Dir(root, @"node_modules");
    Put(cache, @"cache", @"cache");
    Put(nested, @".git", @"gitdir: /fixture");
    Put(nested, @"file", @"nested checkout file");
    Put(outside, @"file", @"outside the checkout");
    Put(root, @".git", @"gitdir: /fixture");
    Put(root, @"first", @"first");
    if (symlink(outside.fileSystemRepresentation, [root stringByAppendingPathComponent:@"link"].fileSystemRepresentation))
        err(2, "creating link inside fixture checkout");
    NSString *alias = [home stringByAppendingPathComponent:@"link-root"];
    if (symlink(root.fileSystemRepresentation, alias.fileSystemRepresentation)) err(2, "creating link to fixture checkout");
    Put(home, @"treedisk.json", @"{\"incomplete\":");
    Check(![[MMTreeDisk new] lastWalkOf:root], "a truncated disk cache reads as a miss");
    Write(home, @"treedisk.json", JSON(@{root: @{@"fp": @"old", @"at": @1, @"value": bad}}));
    MMKnowTreeDisk *disk = [MMKnowTreeDisk new];
    Check(![disk lastWalkOf:root], "a corrupt cached walk reads as a miss");
    Check(![disk factsFor:[alias stringByAppendingString:@"/"] read:MMTreeDiskNow], "a linked checkout root is not walked");
    MMTreeDiskFacts *first = [disk factsFor:root read:MMTreeDiskFresh];
    Check(first.files == 3 && first.cacheBytes > 0, "disk counts the cache separately and skips git files and linked targets");
    Put(cache, @"next", @"second cache file");
    struct stat cached, changed, replacement;
    if (stat(root.fileSystemRepresentation, &cached)) err(2, "reading cached fixture checkout details");
    MMTreeDiskFacts *second = [disk factsFor:root read:MMTreeDiskNow];
    Check(second && second.files == first.files + 1 && [disk lastWalkOf:root].files == second.files,
          "a forced walk replaces a cached result with the same root mtime");
    Check(second && [MMTreeDiskFacts fromJSON:second.json].files == second.files, "a valid disk walk round-trips");
    uint64_t generation = disk.generation;
    MMUseSizerOpen(DenySizerOpen);
    MMTreeDiskFacts *partial = [disk factsFor:root read:MMTreeDiskNow];
    MMUseSizerOpen(NULL);
    Check(!partial && disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:second.json],
          "a sizer root open failure keeps the last complete totals and timestamp");
    if (chmod(cache.fileSystemRepresentation, 0000)) err(2, "making fixture cache unreadable");
    BOOL unreadable = ![Files() contentsOfDirectoryAtPath:cache error:nil];
    partial = [disk factsFor:root read:MMTreeDiskNow];
    Check(unreadable && !partial, "a forced disk walk refuses an unreadable nested directory");
    Check(disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:second.json],
          "an incomplete disk walk keeps the last complete totals and timestamp");
    disk.beforeWalk = ^{ Put(root, @"new", @"new top-level file"); };
    partial = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    if (chmod(cache.fileSystemRepresentation, 0700)) err(2, "restoring fixture cache permissions");
    if (stat(root.fileSystemRepresentation, &changed)) err(2, "reading changed fixture checkout details");
    Check(!partial && cached.st_dev == changed.st_dev && cached.st_ino == changed.st_ino &&
          (cached.st_mtimespec.tv_sec != changed.st_mtimespec.tv_sec || cached.st_mtimespec.tv_nsec != changed.st_mtimespec.tv_nsec),
          "the incomplete disk walk sees a changed mtime on the same checkout");
    Check(disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:second.json],
          "an incomplete disk walk with a changed root mtime keeps the last complete totals and timestamp");
    disk.beforeWalk = ^{
        struct timespec newer[] = {changed.st_atimespec, changed.st_mtimespec};
        newer[1].tv_sec++;
        if (utimensat(AT_FDCWD, root.fileSystemRepresentation, newer, 0)) err(2, "touching fixture checkout during the walk");
    };
    partial = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    Check(!partial && disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:second.json],
          "a readable checkout touched during the walk keeps the last complete totals and timestamp");
    NSError *error;
    if (![Files() moveItemAtPath:root toPath:[home stringByAppendingPathComponent:@"old-tree"] error:&error])
        errx(2, "moving fixture checkout: %s", error.description.UTF8String);
    Dir(home, @"tree");
    Put(root, @"replacement", @"new checkout");
    struct timespec times[] = {cached.st_atimespec, cached.st_mtimespec};
    if (utimensat(AT_FDCWD, root.fileSystemRepresentation, times, 0)) err(2, "restoring fixture checkout mtime");
    if (stat(root.fileSystemRepresentation, &replacement)) err(2, "reading replacement fixture checkout details");
    Check((replacement.st_dev != cached.st_dev || replacement.st_ino != cached.st_ino) &&
          replacement.st_mtimespec.tv_sec == cached.st_mtimespec.tv_sec && replacement.st_mtimespec.tv_nsec == cached.st_mtimespec.tv_nsec,
          "the replacement checkout has a different identity and the cached checkout mtime");
    Check([disk factsFor:root read:MMTreeDiskFresh].files == 1, "a replacement checkout invalidates the cache even with the same mtime");
    if (![Files() moveItemAtPath:root toPath:[home stringByAppendingPathComponent:@"old-replacement"] error:&error])
        errx(2, "moving replacement fixture checkout: %s", error.description.UTF8String);
    NSString *blocked = Dir(Dir(home, @"tree"), @"blocked");
    Put(blocked, @"file", @"unreadable replacement file");
    if (utimensat(AT_FDCWD, root.fileSystemRepresentation, times, 0)) err(2, "restoring unreadable replacement checkout mtime");
    generation = disk.generation;
    if (chmod(blocked.fileSystemRepresentation, 0000)) err(2, "making replacement fixture directory unreadable");
    unreadable = ![Files() contentsOfDirectoryAtPath:blocked error:nil];
    partial = [disk factsFor:root read:MMTreeDiskNow];
    if (chmod(blocked.fileSystemRepresentation, 0700)) err(2, "restoring replacement fixture directory permissions");
    Check(unreadable && !partial, "the first walk of a replacement with the cached mtime fails on an unreadable directory");
    Check(disk.generation == generation + 1 && ![disk lastWalkOf:root],
          "an incomplete replacement walk drops the old checkout totals and timestamp");
    Check([disk factsFor:root read:MMTreeDiskNow].files == 1, "the replacement is cached once its walk can finish");
    if (![Files() moveItemAtPath:root toPath:[home stringByAppendingPathComponent:@"old-blocked-tree"] error:&error])
        errx(2, "moving formerly unreadable fixture checkout: %s", error.description.UTF8String);
    Check(![disk factsFor:root read:MMTreeDiskNow] && ![disk lastWalkOf:root], "a vanished checkout drops its cached walk");
}

int MMKnowResilience(void) {
    NSString *home = Dir(@(getenv("MINMACS_HOME")), NSUUID.UUID.UUIDString);
    Env("MINMACS_HOME", home);
    Sessions(home);
    Registry(home);
    Insides(home);
    Events();
    TreeDisk(home);
    printf("Know resilience: %d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
