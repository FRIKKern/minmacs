// A mode pass of the servers rule, for test/log.sh: LocoHost's own pass after a review, run in a fixture home on one
// server it planned to stop. The server is no process at all, pid 0 and a port nobody listens on, so the fresh check
// before the stop keeps it and nothing is ever signaled. The pass writes its run row to this home's log, and the
// check reads it back through `minmacs log --json`. It links Sources but main.m and Shell, as test/locohost does.
// Usage: MINMACS_HOME=<fixture home> pass
#import <Foundation/Foundation.h>
#import <signal.h>
#import <sqlite3.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import "Experts/LocoHost/MMLocoHost.h"

@interface MMLocoHost (LogPass)
- (void)autoStop:(NSArray<NSArray *> *)todo review:(MMReview *)r mode:(MMMode)mode;
@end

static MMLogEntry *Append(MMLog *log, NSString *rid) {
    return [log append:@"undo" rid:rid expert:@"test" subject:nil state:@"pending" body:@{@"saved": @YES}];
}

static int Recovery(void) {
    NSString *path = [MMSupportDir() stringByAppendingPathComponent:@"minmacs.sqlite"];
    MMLog *log = [[MMLog alloc] initWithPath:path];
    if (!Append(log, @"before")) return 2;

    // A small RETURNING insert yields its row before SQLite adds the commit frames to the WAL.
    // Cap file growth only in this fixture process and restore it immediately after the append.
    struct stat wal;
    struct rlimit original;
    if (stat([path stringByAppendingString:@"-wal"].fileSystemRepresentation, &wal) != 0 ||
        getrlimit(RLIMIT_FSIZE, &original) != 0) return 2;
    struct rlimit cap = original;
    cap.rlim_cur = (rlim_t)wal.st_size;
    signal(SIGXFSZ, SIG_IGN);
    if (setrlimit(RLIMIT_FSIZE, &cap) != 0) return 2;
    MMLogEntry *failed = Append(log, @"cannot-commit");
    if (setrlimit(RLIMIT_FSIZE, &original) != 0) return 2;
    printf("commit\t%d\t%lu\n", failed != nil, (unsigned long)[log history:@"cannot-commit"].count);
    printf("retry\t%d\t%lu\n", Append(log, @"after") != nil, (unsigned long)[log history:@"before"].count);

    sqlite3 *db = NULL;
    const char *sql = "INSERT INTO rows (rid,tbl,at,body) VALUES ('truncated','undo',1,'{\"saved\":'),"
                      "('invalid-utf8','undo',1,CAST(x'7B227361766564223A317DFF' AS TEXT));";
    int rc = sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL);
    if (rc == SQLITE_OK) rc = sqlite3_exec(db, sql, NULL, NULL, NULL);
    sqlite3_close(db);
    if (rc != SQLITE_OK) return 2;
    printf("corrupt\t%lu\t%lu\t%lu\n", (unsigned long)[log history:@"truncated"].firstObject.body.count,
           (unsigned long)[log history:@"invalid-utf8"].firstObject.body.count, (unsigned long)[log history:@"after"].firstObject.body.count);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *home = getenv("MINMACS_HOME");
        if (!home || !strstr(home, "minmacs-test")) { fprintf(stderr, "pass: runs only in a test home\n"); return 2; }
        if (argc > 1 && !strcmp(argv[1], "recovery")) return Recovery();
        MMSetPref(@"locohost.mode", @"proactive");
        MMFinding *f = [MMFinding expert:@"locohost" kind:@"server" stableKey:@"logpass#dev" build:^(MMFindingBuilder *b) {
            b.title = @":1 Vite logpass"; b.instanceKey = @"logpass#dev";
            b.facts = @{@"ports": @[@1], @"pid": @0, @"framework": @"Vite", @"name": @"logpass"};
            b.proposal = [MMProposal verb:@"stop" title:@"Stop" reversibility:MMReversibleRestart];
        }];
        // On a queue of its own, as on the expert's act queue: no action runs on the main thread.
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_queue_create("no.guerrilla.minmacs.test.logpass", DISPATCH_QUEUE_SERIAL), ^{
            [MMLocoHost.shared autoStop:@[@[f, @"idle for 6 h"]] review:nil mode:MMModeProactive];
            dispatch_semaphore_signal(done);
        });
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC))) { fprintf(stderr, "pass: did not end\n"); return 1; }
        printf("END\n");
    }
    return 0;
}
