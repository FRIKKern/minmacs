// Runtime fixtures. The stubs isolate the support folder and the fixture's process identity.
#import "Core/Runtime/MMCoreSocket.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMSelfCost.h"
#import "Core/Runtime/MMStall.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Store/MMStore.h"
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

NSString *MMSupportDir(void) { return @(getenv("MINMACS_HOME")); }
BOOL MMProcAlive(MMProcKey key) { return key.pid == getpid(); }
// Store's folder helpers (issue #179), as in MMStore.m, so the fixture stays Foundation-only and links no Store.
BOOL MMOwnerOpensMadeFolder(int dirfd, const char *name) {
    struct stat st;
    if (fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) return NO;
    if ((st.st_mode & S_IRWXU) == S_IRWXU) return YES;
    return fchmodat(dirfd, name, (st.st_mode & 07777) | S_IRWXU, AT_SYMLINK_NOFOLLOW) == 0;
}
BOOL MMMakeFolders(NSString *dir) {
    if (!dir.length) return NO;
    struct stat st;
    if (stat(dir.fileSystemRepresentation, &st) == 0) return S_ISDIR(st.st_mode);
    NSString *parent = dir.stringByDeletingLastPathComponent;
    if (parent.length && ![parent isEqualToString:dir] && !MMMakeFolders(parent)) return NO;
    if (mkdir(dir.fileSystemRepresentation, 0777) != 0)
        return errno == EEXIST && stat(dir.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
    return MMOwnerOpensMadeFolder(AT_FDCWD, dir.fileSystemRepresentation);
}

static NSString *Path(NSString *name) { return [MMSupportDir() stringByAppendingPathComponent:name]; }
static void Check(BOOL ok, const char *name) { printf("%s %s\n", ok ? "yes" : "no", name); }
static void Put(NSString *text, NSString *path) {
    if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) exit(2);
}
static NSString *Text(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}
static BOOL IsType(NSString *path, mode_t type) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && (st.st_mode & S_IFMT) == type;
}

static NSString *gSocketReplacement;
static dispatch_semaphore_t gSocketQueued, gSocketReadReply;

void MMTestSocketBeforeMove(const char *path) {
    if (!gSocketReplacement) return;
    NSString *replacement = Path(@"socket-replacement");
    Put(gSocketReplacement, replacement);
    if (rename(replacement.fileSystemRepresentation, path) != 0) exit(2);
    gSocketReplacement = nil;
}

static void WaitSocketFixture(dispatch_semaphore_t semaphore) {
    if (dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0) exit(2);
}

void MMTestSocketRequestQueued(void) {
    dispatch_semaphore_signal(gSocketQueued);
    // Let the queued block finish before Answer starts its line timeout.
    WaitSocketFixture(gSocketReadReply);
}

static void LeaveStaleSocket(NSString *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (fd < 0 || strlcpy(addr.sun_path, path.fileSystemRepresentation, sizeof addr.sun_path) >= sizeof addr.sun_path)
        exit(2);
    addr.sun_len = (uint8_t)SUN_LEN(&addr);
    if (bind(fd, (struct sockaddr *)&addr, addr.sun_len) != 0) exit(2);
    close(fd);
}

static void SocketStopQueued(void) {
    __block BOOL ranMutation = NO;
    NSString *error = nil;
    MMCoreSocket *server = [MMCoreSocket serve:^NSDictionary *(NSDictionary *request) {
        ranMutation = [request[@"verb"] isEqual:@"cli"];
        return @{@"ok": @YES};
    } error:&error];
    if (!server) exit(2);

    gSocketQueued = dispatch_semaphore_create(0);
    gSocketReadReply = dispatch_semaphore_create(0);
    dispatch_semaphore_t received = dispatch_semaphore_create(0);
    dispatch_queue_t line = MMQueue(@"core", @"socket", QOS_CLASS_UTILITY);
    dispatch_suspend(line);
    __block NSDictionary *reply;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        reply = [MMCoreSocket ask:@{@"verb": @"cli"} timeout:10];
        dispatch_semaphore_signal(received);
    });
    WaitSocketFixture(gSocketQueued);
    [server stop];
    MMCoreSocket *next = [MMCoreSocket serve:^NSDictionary *(NSDictionary *request) {
        return @{@"ok": @([request[@"verb"] isEqual:@"ping"])};
    } error:&error];
    if (!next) exit(2);
    dispatch_resume(line);
    dispatch_sync(line, ^{});
    dispatch_semaphore_signal(gSocketReadReply);
    WaitSocketFixture(received);
    Check(!ranMutation && [reply[@"error"] isEqual:@"Core stopped"] && [reply[@"status"] isEqual:@1] &&
          [reply[@"err"] isEqual:@"minmacs: Core stopped\n"], "stop refuses a queued CLI request after restart");
    [server stop]; // Keep the old generation alive while the request drains.
    NSDictionary *ping = [MMCoreSocket ask:@{@"verb": @"ping"} timeout:1];
    Check([ping[@"ok"] boolValue],
          "the restarted socket still admits new requests");
    [next stop];
}

// The shipped path: MMCoreStop does [gSocket stop]; gSocket = nil;, so a request queued behind the line
// finds its generation already released and admit() reads a nil weak reference.
static void SocketStopReleased(void) {
    __block BOOL ranMutation = NO;
    NSString *error = nil;
    MMCoreSocket *server;
    // The pool drains any autoreleased return, so the local below is the only strong reference.
    @autoreleasepool {
        server = [MMCoreSocket serve:^NSDictionary *(NSDictionary *request) {
            ranMutation = [request[@"verb"] isEqual:@"cli"];
            return @{@"ok": @YES};
        } error:&error];
    }
    if (!server) exit(2);
    __weak MMCoreSocket *generation = server;

    gSocketQueued = dispatch_semaphore_create(0);
    gSocketReadReply = dispatch_semaphore_create(0);
    dispatch_semaphore_t received = dispatch_semaphore_create(0);
    dispatch_queue_t line = MMQueue(@"core", @"socket", QOS_CLASS_UTILITY);
    dispatch_suspend(line);
    __block NSDictionary *reply;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        reply = [MMCoreSocket ask:@{@"verb": @"cli"} timeout:10];
        dispatch_semaphore_signal(received);
    });
    WaitSocketFixture(gSocketQueued);
    [server stop];
    server = nil;
    // An accept turn still in flight holds the generation until it returns; wait it out.
    dispatch_sync(MMQueue(@"core", @"socket.accept", QOS_CLASS_UTILITY), ^{});
    BOOL released = generation == nil;
    dispatch_resume(line);
    dispatch_sync(line, ^{});
    dispatch_semaphore_signal(gSocketReadReply);
    WaitSocketFixture(received);
    Check(released, "the stopped generation is released before its queued request runs");
    Check(!ranMutation && [reply[@"error"] isEqual:@"Core stopped"] && [reply[@"status"] isEqual:@1] &&
          [reply[@"err"] isEqual:@"minmacs: Core stopped\n"],
          "a released generation refuses its queued CLI request without running the handler");
}

static void Socket(void) {
    NSString *path = MMCoreSocketPath();
    NSDictionary *(^handler)(NSDictionary *) = ^NSDictionary *(NSDictionary *r) {
        return @{@"bytes": @([r[@"body"] length])};
    };
    Put(@"keep this file", path);
    NSString *error = nil;
    MMCoreSocket *failed = [MMCoreSocket serve:handler error:&error];
    Check(!failed && error.length && [Text(path) isEqual:@"keep this file"], "serve preserves a regular file at core.sock");
    [failed stop];
    unlink(path.fileSystemRepresentation);

    MMCoreSocket *server = [MMCoreSocket serve:handler error:&error];
    if (!server) { fprintf(stderr, "%s\n", error.UTF8String); exit(2); }
    NSUInteger limit = 4 << 20;
    NSUInteger overhead = [NSJSONSerialization dataWithJSONObject:@{@"verb": @"ping", @"body": @""} options:0 error:nil].length;
    NSString *fits = [@"" stringByPaddingToLength:limit - overhead withString:@"x" startingAtIndex:0];
    NSDictionary *exact = [MMCoreSocket ask:@{@"verb": @"ping", @"body": fits} timeout:5];
    Check([exact[@"bytes"] unsignedIntegerValue] == fits.length, "a split request exactly at 4 MiB gets a reply");
    NSDictionary *oversize = [MMCoreSocket ask:@{@"verb": @"ping", @"body": [fits stringByAppendingString:@"x"]} timeout:5];
    Check([oversize[@"error"] isEqual:@"the request is not a JSON object"], "a newline does not exempt a request from the size limit");

    // Leave the live server bound to its inode while another fixture takes the public pathname.
    if (unlink(path.fileSystemRepresentation) != 0) exit(2);
    Put(@"replacement", path);
    [server stop];
    Check([Text(path) isEqual:@"replacement"], "stop preserves a replaced socket pathname");
    unlink(path.fileSystemRepresentation);
    server = [MMCoreSocket serve:handler error:&error];
    NSDictionary *reply = [MMCoreSocket ask:@{@"verb": @"ping", @"body": @"abc"} timeout:1];
    Check([reply[@"bytes"] isEqual:@3], "a fresh server can bind and answer after stop");
    [server stop];
    Check(!IsType(path, S_IFSOCK), "stop clears its own socket");

    LeaveStaleSocket(path);
    gSocketReplacement = @"startup replacement";
    failed = [MMCoreSocket serve:handler error:&error];
    Check(!failed && !gSocketReplacement && [Text(path) isEqual:@"startup replacement"],
          "serve preserves a file published after inspecting a stale socket");
    unlink(path.fileSystemRepresentation);

    LeaveStaleSocket(path);
    server = [MMCoreSocket serve:handler error:&error];
    if (!server) exit(2);
    gSocketReplacement = @"shutdown replacement";
    [server stop];
    Check(!gSocketReplacement && [Text(path) isEqual:@"shutdown replacement"],
          "stop preserves a file published after inspecting its own socket");
    unlink(path.fileSystemRepresentation);
    SocketStopQueued();
}

// Inject outcomes between the path check and the completed read, using only descriptors opened by this fixture.
static int gOpenError, gStatError, gReadError, gPlainFd;
static BOOL gShortRead;
static NSString *gOpenInstead;

int MMTestPlainOpenAt(int dir, const char *path, int flags, ...) {
    if (gOpenError) { errno = gOpenError; gOpenError = 0; return -1; }
    gPlainFd = gOpenInstead ? open(gOpenInstead.fileSystemRepresentation, flags) : openat(dir, path, flags);
    return gPlainFd;
}
int MMTestPlainStat(int fd, struct stat *st) {
    if (gStatError) { errno = gStatError; gStatError = 0; return -1; }
    return fstat(fd, st);
}
ssize_t MMTestPlainRead(int fd, void *buf, size_t count, off_t offset) {
    if (gReadError) { errno = gReadError; gReadError = 0; return -1; }
    return pread(fd, buf, gShortRead ? MIN(count, 2u) : count, offset);
}
static void Plain(void) {
    NSString *file = Path(@"file"), *fifo = Path(@"fifo"), *link = Path(@"link");
    Put(@"abcdef", file);
    if (mkfifo(fifo.fileSystemRepresentation, 0600) || symlink(file.fileSystemRepresentation, link.fileSystemRepresentation)) exit(2);
    int why;
    gOpenError = gStatError = gReadError = EINTR;
    gShortRead = YES;
    NSData *tail = MMReadPlainWhy(file, 4, MMPlainTail, &why);
    Check(why == 0 && [tail isEqual:[@"cdef" dataUsingEncoding:NSUTF8StringEncoding]], "plain reads retry interrupted calls and finish short reads");
    gOpenError = gReadError = 0;
    gStatError = EIO;
    NSData *data = MMReadPlainWhy(file, 6, MMPlainWhole, &why);
    Check(!data && why == EIO && fcntl(gPlainFd, F_GETFD) == -1 && errno == EBADF, "plain reads preserve fstat errors and close the fd");
    gOpenInstead = MMSupportDir();
    data = MMReadPlainWhy(file, 6, MMPlainWhole, &why);
    Check(!data && why == EISDIR, "plain reads classify a directory swapped in after stat");
    gOpenInstead = fifo;
    data = MMReadPlainWhy(file, 6, MMPlainWhole, &why);
    Check(!data && why == EFTYPE, "plain reads reject a FIFO swapped in after stat");
    gOpenInstead = nil;
    data = MMReadPlainWhy(link, 6, MMPlainWhole, &why);
    Check(data.length == 6 && why == 0, "ordinary reads follow a link to a plain file");
    data = MMReadOwnPlain(link, 6, &why);
    Check(!data && why == ELOOP, "own-file reads refuse a final symlink");
}

static _Atomic uint64_t gUptime;
uint64_t MMTestUptime(clockid_t clock) {
    uint64_t at = atomic_load(&gUptime);
    return at ? at : clock_gettime_nsec_np(clock);
}

static void Job(void) {
    gUptime = 10 * NSEC_PER_SEC;
    dispatch_queue_t q = MMQueue(@"runtime-test", @"job", QOS_CLASS_UTILITY);
    __block int ran = 0;
    void (^work)(MMJob *) = ^(MMJob *job) {
        ran++;
        if (ran == 1) {
            Check(!job.pastDeadline, "a job starts within its budget");
            gUptime += 4 * NSEC_PER_SEC;
            Check(job.pastDeadline, "a job exceeds its budget on the uptime clock");
        }
    };
    for (int i = 0; i < 3; i++) [MMJob run:@"clock" expert:@"runtime-test" on:q budget:3 work:work];
    dispatch_sync(q, ^{});
    Check(ran == 2, "an overrun skips exactly the next turn");
}

static void Stall(void) {
    gUptime = 10 * NSEC_PER_SEC;
    MMStall *first = [MMStall enter:@"first"];
    gUptime += 2 * NSEC_PER_SEC;
    MMStall *second = [MMStall enter:@"second"];
    gUptime += NSEC_PER_SEC;
    Check([MMStallsStuck(2) isEqual:@[first]], "stall age follows uptime");
    Check(MMStallsNewlyStuck(NAN).count == 0, "an invalid stall threshold does not consume notices");
    Check([MMStallsNewlyStuck(1) isEqual:(@[first, second])], "stall notices arrive oldest first");
    Check(MMStallsNewlyStuck(0).count == 0, "each stall is reported once");
    [first leave];
    [first leave];
    Check([MMStallsStuck(0) isEqual:@[second]], "leaving twice only removes that stall");
    [second leave];
}

static void Self(void) {
    MMSelfRead before = {.ok = YES, .cpu = 1, .running = 4, .start = 10};
    MMSelfRead after = {.ok = YES, .cpu = 2, .running = 6, .start = 10};
    NSDictionary *j = MMSelfReport(getpid(), before, after, 2);
    Check([j[@"now"][@"cpuPercent"] isEqual:@50], "two valid reads report the interval rate");
    j = MMSelfReport(getpid(), before, after, INFINITY);
    Check(!j[@"now"], "an infinite interval leaves out the rate");
    after.start++;
    j = MMSelfReport(getpid(), before, after, 2);
    Check(!j[@"now"], "a reused pid leaves out the interval rate");
    before.ok = NO;
    after.start = before.start;
    Check(!MMSelfReport(getpid(), before, after, 2)[@"now"], "a missing baseline leaves out the interval rate");
    Check(MMSelfReadPid(getpid()).start > 0 && MMSelfOnBuild() != nil, "the running process has a start identity and a report");
}

static int gCrumbWrites;
ssize_t MMTestCrumbWrite(int fd, const void *buf, size_t size, off_t offset) {
    if (gCrumbWrites++ == 0) { errno = EINTR; return -1; }
    return pwrite(fd, buf, MIN(size, 2u), offset);
}

static void Crumb(void) {
    NSString *dir = Path(@"running");
    if (mkdir(dir.fileSystemRepresentation, 0700)) exit(2);
    Put(@"keep", Path(@"target"));
    NSString *link = Path(@"running/2147483647-1");
    NSString *subdir = Path(@"running/2147483647-2");
    if (symlink(Path(@"target").fileSystemRepresentation, link.fileSystemRepresentation) ||
        mkdir(subdir.fileSystemRepresentation, 0700)) exit(2);
    Put(@"keep", [subdir stringByAppendingPathComponent:@"child"]);
    Put(@"runtime.crashed\n", Path(@"running/2147483647-3"));
    Check([MMBreadcrumbLeftOver() isEqual:@"runtime.crashed"], "startup reads an earlier plain breadcrumb");
    Check(IsType(link, S_IFLNK) && IsType(subdir, S_IFDIR), "startup leaves links and directories alone");

    struct kinfo_proc proc;
    size_t size = sizeof proc;
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    if (sysctl(mib, 4, &proc, &size, NULL, 0) || size != sizeof proc) exit(2);
    NSString *mine = [dir stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%d-%ld", getpid(), proc.kp_proc.p_starttime.tv_sec]];
    MMBreadcrumbEnter(@"runtime", @"working");
    Check([Text(mine) isEqual:@"runtime.working\n"], "breadcrumb writes retry EINTR and finish short writes");
    MMBreadcrumbLeave(@"runtime", @"working");
    Check([Text(mine) isEqual:@""], "leaving the last job clears the breadcrumb");
    if (!IsType(mine, S_IFREG) || rename(mine.fileSystemRepresentation, Path(@"saved").fileSystemRepresentation)) exit(2);
    Put(@"replacement", mine);
    // The shell reads the replacement after the exit hook has run.
    Put(mine.lastPathComponent, Path(@"crumb-name"));
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2 || !getenv("MINMACS_HOME")) return 2;
        if (!strcmp(argv[1], "socket")) Socket();
        else if (!strcmp(argv[1], "socket-released")) SocketStopReleased();
        else if (!strcmp(argv[1], "plain")) Plain();
        else if (!strcmp(argv[1], "job")) Job();
        else if (!strcmp(argv[1], "self")) Self();
        else if (!strcmp(argv[1], "stall")) Stall();
        else if (!strcmp(argv[1], "crumb")) Crumb();
        else return 2;
        return 0;
    }
}
