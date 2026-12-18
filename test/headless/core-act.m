#import "Core/Act/MMAct.h"
#import "Core/Act/MMClutterAct.h"
#import "Core/Act/MMNotice.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Know/MMGit.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMStore.h"
#include <fcntl.h>
#include <sqlite3.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <sys/wait.h>

static NSUInteger passed, failed;

static void Check(BOOL ok, NSString *name) {
    if (ok) passed++;
    else { failed++; fprintf(stderr, "FAIL %s\n", name.UTF8String); }
}

static void Require(BOOL ok, NSString *setup) {
    if (!ok) { fprintf(stderr, "Fixture setup failed: %s\n", setup.UTF8String); exit(2); }
}

static NSString *Path(NSString *name) { return [MMSupportDir() stringByAppendingPathComponent:name]; }
static NSString *Read(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }

static void Directory(NSString *path) {
    Require([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil], path);
}

static void Write(NSString *path, NSString *contents) {
    Directory(path.stringByDeletingLastPathComponent);
    Require([contents writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil], path);
}

static void PathsAndOutput(void) {
    NSString *file = Path(@"entry"), *linkPath = Path(@"entry-link"), *hard = Path(@"entry-hardlink");
    Write(file, @"file");
    Require(symlink(file.fileSystemRepresentation, linkPath.fileSystemRepresentation) == 0, linkPath);
    Require(link(file.fileSystemRepresentation, hard.fileSystemRepresentation) == 0, hard);
    Check([MMRemovalRealPath(linkPath) isEqualToString:linkPath], @"the real path names a symlink itself");
    Check([MMRemovalRealPath(hard) isEqualToString:hard], @"the real path names the requested hard link");
    unichar tail[] = {0, 'x'};
    NSString *embedded = [file stringByAppendingString:[NSString stringWithCharacters:tail length:2]];
    Check(MMRemovalOpenItem(embedded, NULL) == -1 && !MMRemovalRealPath(embedded), @"embedded NUL does not alias an existing item");
    Check([MMNoticeLines((id)@[@"bad", @[@1, NSNull.null], @[@"a", @"busy"], @[@"b", @"busy"], @[@"c", @"busy"], @[@"d", @"busy"]])
           isEqualToString:@"something: it failed\na, b and 2 more: busy"], @"notices handle damaged rows and keep the subject bound");
    Check(MMClutterFreedFromOutput(@"would free 9223372036854775808 B") == -1, @"a cleanup size above INT64_MAX is rejected");
    Check(MMClutterFreedFromOutput(@"would free 1.5 KiB") == 1536, @"a representable cleanup size is parsed");
}

static void RunCommands(void) {
    NSString *work = Path(@"child-directory");
    Directory(work);
    int directory = open(work.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    Require(directory >= 0, @"open the fixture working directory");
    NSData *out = nil;
    MMRunResult result = MMRunInDirectory(@"/bin/pwd", @[@"-P"], nil, directory, 5, &out, NULL);
    close(directory);
    NSString *pwd = [[NSString alloc] initWithData:out ?: NSData.data encoding:NSUTF8StringEncoding];
    Check(result.didRun && !result.timedOut && result.status == 0 && [pwd isEqualToString:[work stringByAppendingString:@"\n"]],
          @"the child starts in the directory held by the descriptor");

    result = MMRun(@"/bin/sh", @[@"-c", @"while :; do printf child-output; done"], nil, nil, work, 0.2, NULL, NULL);
    Check(result.didRun && result.timedOut && result.status == -1, @"continuous output still reaches the child runner's deadline");
}

static void Lid(void) {
    __block BOOL installed, on;
    __block NSString *error;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *local = nil;
        installed = [MMLidOverride installRule:&local];
        on = [MMLidOverride set:YES error:&local];
        error = local;
        dispatch_semaphore_signal(done);
    });
    Require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) == 0, @"lid fake answers");
    Check(installed && [Read(Path(@"script")) containsString:@"printf '%s\\\\n'"], @"the AppleScript preserves the shell printf escape");
    Check(!on && error.length == 4096, @"lid command failure includes bounded stderr");
    [MMLidOverride clearWithoutWaiting];
    for (NSUInteger i = 0; i < 100 && !Read(Path(@"cleared")).intValue; i++) usleep(20000);
    pid_t child = Read(Path(@"cleared")).intValue;
    Check(child > 1, @"clearing the lid override launches only the fixture command");
    // waitid with WNOWAIT observes the child without reaping it on behalf of the code under test.
    int status = 0;
    for (NSUInteger i = 0; child > 1 && i < 100; i++) {
        siginfo_t info = {0};
        status = waitid(P_PID, (id_t)child, &info, WEXITED | WNOHANG | WNOWAIT);
        if (status < 0 && errno == ECHILD) break;
        usleep(20000);
    }
    Check(child > 1 && status < 0 && errno == ECHILD, @"the detached lid command is reaped");
}

@interface MMHeadlessAction : NSObject <MMAction, MMExpertPolicy, MMFactSource>
@property (strong) MMFinding *finding;
@property BOOL performed;
@end

@implementation MMHeadlessAction
- (NSString *)kind { return @"trash"; }
- (NSString *)recheck { return nil; }
- (NSString *)dryRun { return @"fixture"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error { self.performed = YES; return YES; }
- (NSString *)workKeeps:(MMFinding *)finding facts:(MMFacts *)facts { return nil; }
- (NSString *)reviewKeeps:(MMFinding *)finding review:(MMReview *)review { return nil; }
- (MMFacts *)factsFor:(uint64_t)generation {
    return [MMFacts generation:generation sample:nil power:nil agents:nil sessions:nil worktrees:nil clutter:nil git:nil];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:0]; }
@end

/// The words a mode's plan gives for a go the review is not sure enough of. 0.796 rounds to 80%, which is what
/// Proactive needs, so the words would say it is sure enough and still keep it.
static NSString *ShortWhy(double confidence, MMMode mode) {
    MMHeadlessAction *policy = [MMHeadlessAction new];
    MMFinding *f = [MMFinding expert:@"core" kind:@"cache" stableKey:@"sure-fixture" build:^(MMFindingBuilder *b) {
        b.title = @"fixture";
        b.path = Path(@"sure-target");
        b.proposal = [MMProposal verb:@"clean" title:@"Clean" reversibility:MMReversibleTrash];
    }];
    MMVerdict *v = [MMVerdict new];
    v.kind = MMVerdictGo; v.word = @"go"; v.confidence = confidence; v.findingID = f.findingID; v.madeAt = NSDate.date;
    MMReview *r = [MMReview new];
    r.expert = @"core"; r.at = NSDate.date; r.mode = mode; r.verdicts = @{f.findingID: v};
    MMPlanEntry *e = MMPlan(@[f], [policy factsFor:0], r, mode, policy).firstObject;
    return e.act ? @"act" : e.why;
}

static void ShortConfidence(void) {
    Check([ShortWhy(0.796, MMModeProactive) isEqualToString:@"the review is 79% sure; Proactive needs 80%"],
          @"a confidence just under Proactive's is never shown as 80%");
    Check([ShortWhy(0.75, MMModeProactive) isEqualToString:@"the review is 75% sure; Proactive needs 80%"],
          @"a whole percent under Proactive's is shown as it is");
    Check([ShortWhy(0.596, MMModeEager) isEqualToString:@"the review is 59% sure"],
          @"a confidence just under Eager's is never shown as 60%");
}

static atomic_uint rejectedCommits;

static int RejectCommit(void *context) {
    atomic_fetch_add(&rejectedCommits, 1);
    return 1;
}

static void CheckUndoWriteRefused(NSString *phase) {
    MMHeadlessAction *action = [MMHeadlessAction new];
    action.finding = [MMFinding expert:@"core" kind:@"cache" stableKey:@"fixture" build:^(MMFindingBuilder *b) {
        b.title = @"fixture";
        b.path = Path(@"audit-target");
    }];
    MMGraph.shared.source = action;
    __block MMUndoRecord *r;
    __block NSString *error;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *local = nil;
        r = MMRunAction(action, action, nil, @"window", @"fixture", &local);
        error = local;
        dispatch_semaphore_signal(done);
    });
    Require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) == 0, @"action handles the refused write");
    Check(r == nil && !action.performed, [@"the action does not run when the undo write fails " stringByAppendingString:phase]);
    Check([error isEqualToString:@"it did not run"], [@"the undo write failure uses the existing notice reason " stringByAppendingString:phase]);
}

static void UnwritableUndoLog(void) {
    Require([MMLog.shared latest:@"undo" expert:nil subject:nil since:nil limit:1].count == 0, @"initialize the empty fixture log");
    sqlite3 *db = NULL;
    Require(sqlite3_open(Path(@"minmacs.sqlite").fileSystemRepresentation, &db) == SQLITE_OK, @"open the fixture log");
    const char *sql = "CREATE TRIGGER fixture_reject_undo BEFORE INSERT ON rows WHEN NEW.tbl='undo' "
                      "BEGIN SELECT RAISE(ABORT, 'fixture write refused'); END;";
    Require(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK, @"make the fixture reject new undo rows");
    CheckUndoWriteRefused(@"before RETURNING");
    Require(sqlite3_exec(db, "DROP TRIGGER fixture_reject_undo", NULL, NULL, NULL) == SQLITE_OK, @"remove the insert trigger");
    sqlite3_close(db);

    // The commit hook runs when SQLite finishes the statement, after it has handed back the RETURNING row.
    [MMLog.shared setTestCommitHook:RejectCommit];
    CheckUndoWriteRefused(@"at commit");
    [MMLog.shared setTestCommitHook:NULL];
    Check(atomic_load(&rejectedCommits) == 1, @"SQLite attempts and rejects the undo commit");
    Check([MMLog.shared latest:@"undo" expert:@"core" subject:@"fixture" since:nil limit:1].count == 0,
          @"the rejected undo write leaves no record in the log");
}

int main(void) {
    @autoreleasepool {
        Require(NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length && NSProcessInfo.processInfo.environment[@"MINMACS_INSOMNIA_CMD"].length,
                @"run through core-act.sh");
        PathsAndOutput();
        ShortConfidence();
        RunCommands();
        Lid();
        UnwritableUndoLog();
        printf("Core Act headless: %lu passed, %lu failed\n", (unsigned long)passed, (unsigned long)failed);
        return failed ? 1 : 0;
    }
}
