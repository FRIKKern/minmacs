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
#include <stdatomic.h>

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

/// A Codex database at path holding one thread with this id.
static void CodexDB(NSString *path, NSString *threadID) {
    sqlite3 *db = NULL;
    NSString *sql = [NSString stringWithFormat:@"CREATE TABLE threads(id,cwd,title,git_branch,rollout_path,created_at,updated_at,archived);"
                     "INSERT INTO threads VALUES ('%@','/fixture',NULL,NULL,NULL,unixepoch(),unixepoch(),0);", threadID];
    unlink(path.fileSystemRepresentation);
    if (sqlite3_open(path.fileSystemRepresentation, &db) != SQLITE_OK || sqlite3_exec(db, sql.UTF8String, NULL, NULL, NULL) != SQLITE_OK)
        errx(2, "creating fixture database: %s", sqlite3_errmsg(db));
    if (sqlite3_close(db) != SQLITE_OK) errx(2, "closing fixture database");
}

/// The Codex threads one refreshAll reads, and whether it came back within a few seconds.
static NSString *CodexRead(BOOL *quick) {
    MMSessions *sessions = [MMSessions new];
    NSDate *start = NSDate.date;
    [sessions refreshAll];
    if (quick) *quick = -start.timeIntervalSinceNow < MMTestTime(5);
    NSMutableArray *ids = [NSMutableArray new];
    for (MMSession *s in sessions.all) if ([s.agent isEqual:@"codex"]) [ids addObject:s.sessionID];
    [ids sortUsingSelector:@selector(compare:)];
    return [ids componentsJoinedByString:@","];
}

/// Issue #114: the Codex database is opened first, with O_NONBLOCK and no links followed, and read only through a
/// descriptor fstat found to be a regular file of this user's. What sits at the path after the check is never read.
static void CodexGuard(NSString *home) {
    NSString *codex = Dir(home, @"codex-guard"), *other = [Dir(home, @"codex-other") stringByAppendingPathComponent:@"other.sqlite"];
    NSString *db = [codex stringByAppendingPathComponent:@"state_5.sqlite"];
    NSString *pristine = [codex stringByAppendingPathComponent:@"pristine.sqlite"];
    NSString *before = @(getenv("CODEX_HOME") ?: "");
    Env("CODEX_HOME", codex);
    CodexDB(pristine, @"guard-codex");
    CodexDB(other, @"other-codex");
    void (^restore)(void) = ^{
        unlink(db.fileSystemRepresentation);
        if (![Files() copyItemAtPath:pristine toPath:db error:NULL]) errx(2, "restoring fixture database");
    };
    BOOL quick = NO;
    restore();
    Check([CodexRead(&quick) isEqual:@"guard-codex"] && quick, "codex guard: a plain database is read as before");

    unlink(db.fileSystemRepresentation);
    if (symlink(other.fileSystemRepresentation, db.fileSystemRepresentation)) err(2, "linking fixture database");
    Check([CodexRead(&quick) isEqual:@""] && quick, "codex guard: a link to another database is refused");

    unlink(db.fileSystemRepresentation);
    if (mkfifo(db.fileSystemRepresentation, 0600)) err(2, "creating fixture fifo");
    Check([CodexRead(&quick) isEqual:@""] && quick, "codex guard: a named pipe is refused, at once");

    // The swaps happen in the open hook, after the plain-file checks and right before SQLite's open.
    NSString *swap = [codex stringByAppendingPathComponent:@"swap"];
    __block NSString *kind = nil;
    __block _Atomic int swapped = 0;
    MMSessionsUseOpenHook(^(NSString *path) {
        if (![path.lastPathComponent isEqual:@"state_5.sqlite"] || !kind) return;
        unlink(swap.fileSystemRepresentation);
        int r = [kind isEqual:@"fifo"] ? mkfifo(swap.fileSystemRepresentation, 0600) : symlink(other.fileSystemRepresentation, swap.fileSystemRepresentation);
        if (!r && !rename(swap.fileSystemRepresentation, db.fileSystemRepresentation)) atomic_fetch_add(&swapped, 1);
    });
    restore();
    kind = @"fifo";
    NSString *read = CodexRead(&quick);
    Check(atomic_load(&swapped) == 1 && [read isEqual:@""] && quick, "codex guard: a named pipe swapped in after the check is refused, at once");
    restore();
    kind = @"link";
    read = CodexRead(&quick);
    Check(atomic_load(&swapped) == 2 && [read isEqual:@""] && quick, "codex guard: a link swapped in after the check is refused");
    kind = nil;
    MMSessionsUseOpenHook(nil);

    restore();
    NSString *linked = [home stringByAppendingPathComponent:@"codex-linked"];
    if (symlink(codex.fileSystemRepresentation, linked.fileSystemRepresentation)) err(2, "linking fixture Codex home");
    Env("CODEX_HOME", linked);
    Check([CodexRead(&quick) isEqual:@"guard-codex"] && quick, "codex guard: a Codex home that is a link to a folder is still read");

    // The guard is per thread and per read: SQLite elsewhere in the process still follows a link to its database.
    sqlite3 *plain = NULL;
    NSString *link = [home stringByAppendingPathComponent:@"plain-link.sqlite"];
    if (symlink(other.fileSystemRepresentation, link.fileSystemRepresentation)) err(2, "linking fixture database");
    sqlite3_stmt *st = NULL;
    BOOL outside = sqlite3_open_v2(link.fileSystemRepresentation, &plain, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK &&
                   sqlite3_prepare_v2(plain, "SELECT id FROM threads", -1, &st, NULL) == SQLITE_OK && sqlite3_step(st) == SQLITE_ROW &&
                   !strcmp((const char *)sqlite3_column_text(st, 0), "other-codex");
    sqlite3_finalize(st);
    sqlite3_close(plain);
    Check(outside, "codex guard: other SQLite opens in the process are left as they were");
    if (before.length) Env("CODEX_HOME", before); else unsetenv("CODEX_HOME");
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
    // A walk reads the cache names right after the checkout's first stamp, and walks right after.
    if (self.beforeWalk) self.beforeWalk();
    return super.cacheNames;
}
@end

static int DenySizerOpen(const char *path, int flags) {
    errno = EACCES;
    return -1;
}

/// The Sizer pass as it is, but with no error, so only the fts pass can find a walk short.
static MMSize QuickWithNoErrors(NSString *root) {
    MMSize q = [MMSizer quick:root];
    q.errors = 0;
    q.permissionDenied = NO;
    return q;
}

static uint64_t Walks(MMTreeDisk *disk) { return [disk.stats[@"walks"] unsignedLongLongValue]; }

static void MoveAway(NSString *path, NSString *to) {
    NSError *error;
    if (![Files() moveItemAtPath:path toPath:to error:&error]) errx(2, "moving fixture checkout: %s", error.description.UTF8String);
}

/// Issue #320, in the model of #352: a disk walk counts only when it read the whole checkout. A short walk keeps the
/// last whole one of the same folder for lastWalkOf:, and reads give no size for it until a whole walk.
static void TreeDisk(NSString *home) {
    NSString *root = Dir(home, @"tree"), *cache = Dir(root, @"node_modules");
    Put(root, @"first", @"first");
    Put(cache, @"cache", @"cache");
    NSString *alias = [home stringByAppendingPathComponent:@"tree-link"];
    if (symlink(root.fileSystemRepresentation, alias.fileSystemRepresentation)) err(2, "creating link to fixture checkout");
    MMKnowTreeDisk *disk = [MMKnowTreeDisk new];
    __weak MMKnowTreeDisk *weakDisk = disk;
    Check(![disk factsFor:alias read:MMTreeDiskNow] && ![disk lastWalkOf:alias], "disk: a link to a checkout is not walked as one");
    MMTreeDiskFacts *first = [disk factsFor:root read:MMTreeDiskFresh];
    Check(first.files == 2 && first.cacheBytes > 0, "disk: a whole walk counts the checkout");

    // The checkout's own stamp stays that of the whole walk, so only the short walk can make its size unknown.
    uint64_t generation = disk.generation;
    MMUseSizerOpen(DenySizerOpen);
    MMTreeDiskFacts *partial = [disk factsFor:root read:MMTreeDiskNow];
    uint64_t walks = Walks(disk);
    MMTreeDiskFacts *fresh = [disk factsFor:root read:MMTreeDiskFresh];
    MMUseSizerOpen(NULL);
    Check(!partial && disk.generation == generation + 1 && [[disk lastWalkOf:root].json isEqualToDictionary:first.json],
          "disk: a Sizer pass with errors keeps the last whole walk, and moves the generation once as the size is no longer known");
    Check(!fresh && Walks(disk) == walks + 1 && disk.generation == generation + 1,
          "disk: after a short walk a fresh read of the unchanged checkout walks again and gives no size, not the kept walk");
    // What the last walk found is kept in treedisk.json with its walk, so another process, such as the CLI, or the next
    // launch knows no size either, and walks again rather than give the kept walk as fresh.
    MMUseSizerOpen(DenySizerOpen);
    [disk saveForTesting];
    MMKnowTreeDisk *next = [MMKnowTreeDisk new];
    MMTreeDiskFacts *nextFresh = [next factsFor:root read:MMTreeDiskFresh];
    MMUseSizerOpen(NULL);
    Check(!nextFresh && Walks(next) == 1 && [[next lastWalkOf:root].json isEqualToDictionary:first.json],
          "disk: after a short walk another process walks again on a fresh read and gives no size, not the kept walk");

    Put(root, @"second", @"second");
    generation = disk.generation;
    if (chmod(cache.fileSystemRepresentation, 0000)) err(2, "making fixture cache unreadable");
    BOOL unreadable = ![Files() contentsOfDirectoryAtPath:cache error:nil];
    // A Sizer pass with no errors, so the walk is short only when fts's own check finds the folder it could not read.
    MMTreeDiskTestQuick = QuickWithNoErrors;
    partial = [disk factsFor:root read:MMTreeDiskNow];
    MMTreeDiskTestQuick = NULL;
    walks = Walks(disk);
    MMTreeDiskFacts *cached = [disk factsFor:root read:MMTreeDiskCached];
    [disk waitForWalksForTesting];
    if (chmod(cache.fileSystemRepresentation, 0700)) err(2, "restoring fixture cache permissions");
    Check(unreadable && !partial && disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:first.json],
          "disk: a folder fts may not read keeps the last whole walk and moves no generation again");
    Check(!cached && Walks(disk) == walks,
          "disk: after a short walk a cached read gives no size and walks no more for 15 minutes");
    MMTreeDiskTestSkew = 16 * 60;
    [disk factsFor:root read:MMTreeDiskCached];
    [disk waitForWalksForTesting];
    MMTreeDiskTestSkew = 0;
    MMTreeDiskFacts *whole = [disk lastWalkOf:root];
    Check(Walks(disk) == walks + 1 && whole.files == 3 && disk.generation == generation + 1,
          "disk: past 15 minutes a cached read walks again and keeps the whole walk");

    generation = disk.generation;
    disk.beforeWalk = ^{ Put(root, @"during", @"made during the walk"); };
    partial = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    Check(!partial && disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:whole.json],
          "disk: a walk the checkout's top changed under keeps the last whole walk");

    MMTreeDiskFacts *settled = [disk factsFor:root read:MMTreeDiskNow];
    Check(settled.files == 4, "disk: the next walk keeps the checkout as it is now");

    // A walk the watch saw a change inside the checkout during may mix totals from before and after the change. It is
    // no size, not even for the read that asked for it, and replaces no walk. A cached read then gives the kept walk
    // and walks no more for 15 minutes, and a fresh read walks again rather than take the kept walk as fresh.
    generation = disk.generation;
    disk.beforeWalk = ^{ [weakDisk markForTesting:root]; };
    MMTreeDiskFacts *mixed = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    walks = Walks(disk);
    cached = [disk factsFor:root read:MMTreeDiskCached];
    [disk waitForWalksForTesting];
    Check(!mixed && disk.generation == generation && [[disk lastWalkOf:root].json isEqualToDictionary:settled.json],
          "disk: a walk the watch saw a change during gives no size and keeps the last settled walk");
    Check([cached.json isEqualToDictionary:settled.json] && Walks(disk) == walks,
          "disk: after it a cached read gives the kept walk and walks no more for 15 minutes");
    fresh = [disk factsFor:root read:MMTreeDiskFresh];
    Check(fresh.files == 4 && Walks(disk) == walks + 1 && disk.generation == generation,
          "disk: after it a fresh read walks again rather than take the kept walk as fresh");

    struct stat walked, replacement;
    if (stat(root.fileSystemRepresentation, &walked)) err(2, "reading fixture checkout details");
    MoveAway(root, [home stringByAppendingPathComponent:@"old-tree"]);
    Put(Dir(home, @"tree"), @"replacement", @"another checkout");
    struct timespec times[] = {walked.st_atimespec, walked.st_mtimespec};
    if (utimensat(AT_FDCWD, root.fileSystemRepresentation, times, 0)) err(2, "giving the replacement the walked mtime");
    if (stat(root.fileSystemRepresentation, &replacement)) err(2, "reading replacement fixture details");
    Check(replacement.st_ino != walked.st_ino && replacement.st_mtimespec.tv_sec == walked.st_mtimespec.tv_sec &&
          replacement.st_mtimespec.tv_nsec == walked.st_mtimespec.tv_nsec,
          "disk: the replacement has another inode and the walked change time");
    Check([disk factsFor:root read:MMTreeDiskFresh].files == 1,
          "disk: a folder put in the checkout's place with the same change time is walked again");

    MoveAway(root, [home stringByAppendingPathComponent:@"old-replacement"]);
    NSString *blocked = Dir(Dir(home, @"tree"), @"blocked");
    Put(blocked, @"file", @"a file in a folder the walk may not read");
    generation = disk.generation;
    if (chmod(blocked.fileSystemRepresentation, 0000)) err(2, "making replacement fixture folder unreadable");
    unreadable = ![Files() contentsOfDirectoryAtPath:blocked error:nil];
    partial = [disk factsFor:root read:MMTreeDiskNow];
    if (chmod(blocked.fileSystemRepresentation, 0700)) err(2, "restoring replacement fixture folder permissions");
    Check(unreadable && !partial && disk.generation == generation + 1 && ![disk lastWalkOf:root],
          "disk: a short walk of a folder put in the checkout's place drops the old walk");
    Check([disk factsFor:root read:MMTreeDiskNow].files == 1, "disk: that folder is kept once its walk reads it all");

    // A walk begun on one folder, with another put in its place while it runs and walked whole by a later read: the
    // older walk, which ends torn, neither drops nor replaces what the later one kept.
    NSString *other = Dir(home, @"tree-other");
    Put(other, @"one", @"one");
    Put(other, @"two", @"two");
    __block MMTreeDiskFacts *later = nil;
    __block BOOL swapped = NO;
    disk.beforeWalk = ^{
        if (swapped) return;
        swapped = YES;
        MoveAway(root, [home stringByAppendingPathComponent:@"old-overtaken"]);
        MoveAway(other, root);
        later = [weakDisk factsFor:root read:MMTreeDiskNow];
    };
    MMTreeDiskFacts *overtaken = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    Check(swapped && !overtaken && later.files == 2 && [[disk lastWalkOf:root].json isEqualToDictionary:later.json],
          "disk: a walk a later one overtook leaves the later walk of the folder now in its place");

    // forget: keeps the ticket of the walk that last decided a folder it drops, so a walk begun before that one stores
    // nothing when it ends, as with the folder kept. With no ticket kept, such a walk could also drop what a later walk
    // kept of a folder put in its place.
    __block BOOL forgot = NO;
    disk.beforeWalk = ^{
        if (forgot) return;
        forgot = YES;
        later = [weakDisk factsFor:root read:MMTreeDiskNow];
        [weakDisk forget:[NSSet set]];
    };
    MMTreeDiskFacts *begunBefore = [disk factsFor:root read:MMTreeDiskNow];
    disk.beforeWalk = nil;
    Check(forgot && later.files == 2 && begunBefore.files == 2 && ![disk lastWalkOf:root],
          "disk: after forget: a walk begun before the last deciding walk of the dropped folder keeps nothing");
    Check([disk factsFor:root read:MMTreeDiskNow].files == 2 && [disk lastWalkOf:root].files == 2,
          "disk: a walk begun after forget: keeps the folder again");

    MoveAway(root, [home stringByAppendingPathComponent:@"old-blocked"]);
    generation = disk.generation;
    Check(![disk factsFor:root read:MMTreeDiskNow] && ![disk lastWalkOf:root] && disk.generation == generation + 1,
          "disk: a vanished checkout drops its walk");
    Check(![disk factsFor:root read:MMTreeDiskNow] && disk.generation == generation + 1,
          "disk: walking it again moves no generation, since nothing was kept");
}

int MMKnowResilience(void) {
    NSString *home = Dir(@(getenv("MINMACS_HOME")), NSUUID.UUID.UUIDString);
    Env("MINMACS_HOME", home);
    Sessions(home);
    CodexGuard(home);
    Registry(home);
    Insides(home);
    Events();
    TreeDisk(home);
    printf("Know resilience: %d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
