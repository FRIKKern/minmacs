// MMRun and MMRunTask, pattern P23. Ported from WFGitInput in WorkForest's Common.m.
// The rest of MMGit.h comes in phase 2. Where uses MMRun to ask cmux and tmux, and the review broker runs
// claude and codex through MMRunTask.
//
// One thread does all the pipe work with poll: it feeds stdin and drains stdout and stderr, so a child that
// fills one pipe never blocks on it, and nothing reads on another thread after the call returns.
// Past the time limit the child gets SIGTERM, then SIGKILL one second later. Half a second after that the
// pipes are closed even when a grandchild still holds them open.
// The child's exit and its status come from a kqueue NOTE_EXIT with NOTE_EXITSTATUS in the same poll. That does
// not reap the child, so NSTask still does, on its own queue. NSTask notices the exit tens of milliseconds late,
// so a child that exited normally is not waited for through waitUntilExit. A signal, a time-out, or an exit
// the kqueue missed still go through NSTask.
#import "Core/Know/MMGit.h"
#import <errno.h>
#import <fcntl.h>
#import <poll.h>
#import <sys/event.h>
#import <sys/wait.h>
#import <signal.h>
#import <unistd.h>

static const NSTimeInterval kKillAfter = 1;      // SIGKILL this long after SIGTERM
static const NSTimeInterval kDrainAfter = 0.5;   // pipes are closed this long after SIGKILL

/// The environment a child starts from. env adds to this, never to the app's own environment.
static NSDictionary<NSString *, NSString *> *CleanEnvironment(void) {
    NSDictionary *ours = NSProcessInfo.processInfo.environment;
    NSMutableDictionary *e = [@{ @"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin", @"LC_ALL": @"C" } mutableCopy];
    for (NSString *k in @[@"HOME", @"USER", @"LOGNAME", @"TMPDIR"]) if (ours[k]) e[k] = ours[k];
    return e;
}

static BOOL NonBlocking(int fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

/// Reads what fd holds now. Returns 1 for more to come, 0 at EOF and -1 on a capture error.
static int Drain(int fd, NSMutableData *d) {
    char buf[65536];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n > 0) { [d appendBytes:buf length:(NSUInteger)n]; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) return 1;
        return n < 0 ? -1 : 0;
    }
}

static MMRunResult RunTask(NSTask *t, NSData *input, NSFileHandle *stdinFile, NSTimeInterval timeout,
                           NSData **outData, NSData **errData) {
    MMRunResult r = { .status = -1, .timedOut = NO, .didRun = NO };
    if (outData) *outData = nil;
    if (errData) *errData = nil;
    if (!t) return r;
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe], *in = input ? [NSPipe pipe] : nil;
    if (!out || !err || (input && !in)) return r;
    t.standardOutput = out;
    t.standardError = err;
    t.standardInput = in ?: stdinFile ?: [NSFileHandle fileHandleWithNullDevice];
    int ofd = out.fileHandleForReading.fileDescriptor, efd = err.fileHandleForReading.fileDescriptor;
    int wfd = in ? in.fileHandleForWriting.fileDescriptor : -1;
    if (!NonBlocking(ofd) || !NonBlocking(efd) ||
        (in && (!NonBlocking(wfd) || fcntl(wfd, F_SETNOSIGPIPE, 1) != 0))) return r;
    if (![t launchAndReturnError:nil]) return r;
    r.didRun = YES;
    pid_t pid = t.processIdentifier;

    // Our copies of the child's ends close now, so EOF arrives when the child and its children close theirs.
    [out.fileHandleForWriting closeFile];
    [err.fileHandleForWriting closeFile];
    if (in) [in.fileHandleForReading closeFile];
    // A kqueue fd can be polled. It turns readable when the child exits.
    int kq = kqueue();
    BOOL exited = NO;
    int exitWait = -1;                    // the wait status NOTE_EXITSTATUS gave, -1 when none
    if (kq >= 0) {
        struct kevent ke;
        EV_SET(&ke, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT | NOTE_EXITSTATUS, 0, NULL);
        if (kevent(kq, &ke, 1, NULL, 0, NULL) < 0) { exited = errno == ESRCH; close(kq); kq = -1; }
    }
    BOOL outOpen = YES, errOpen = YES, inOpen = wfd >= 0;
    if (inOpen && !input.length) { [in.fileHandleForWriting closeFile]; inOpen = NO; }
    NSUInteger written = 0;
    NSMutableData *o = [NSMutableData new], *x = [NSMutableData new];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(timeout, 0)], *killAt = nil, *stopAt = nil;
    BOOL captureFailed = NO;
#ifdef MM_TESTS
    NSString *testError = getenv("MINMACS_HOME") && getenv("MINMACS_TEST_RUN_CAPTURE_ERROR") ?
                          @(getenv("MINMACS_TEST_RUN_CAPTURE_ERROR")) : nil;
#endif

    while (!captureFailed) {
        BOOL running = !exited && t.running;
        if (!outOpen && !errOpen && !inOpen && !running) break;
        NSDate *now = NSDate.date;
        if (!r.timedOut && [now compare:deadline] != NSOrderedAscending) {
            r.timedOut = YES;
            if (running) [t terminate];
            killAt = [now dateByAddingTimeInterval:kKillAfter];
        }
        if (killAt && [now compare:killAt] != NSOrderedAscending) {
            killAt = nil;
            // Only the child this call started, and only while it still runs.
            if (t.running && pid > 1) kill(pid, SIGKILL);
            stopAt = [now dateByAddingTimeInterval:kDrainAfter];
        }
        if (stopAt && [now compare:stopAt] != NSOrderedAscending) break;   // a grandchild may hold the pipes
        if (r.timedOut && !killAt && !stopAt && !running) stopAt = [now dateByAddingTimeInterval:kDrainAfter];

        struct pollfd p[4]; nfds_t n = 0;
        if (kq >= 0 && !exited) p[n++] = (struct pollfd){ .fd = kq, .events = POLLIN };
        if (outOpen) p[n++] = (struct pollfd){ .fd = ofd, .events = POLLIN };
        if (errOpen) p[n++] = (struct pollfd){ .fd = efd, .events = POLLIN };
        if (inOpen) p[n++] = (struct pollfd){ .fd = wfd, .events = POLLOUT };
        NSDate *next = stopAt ?: killAt ?: deadline;
        double wait = MIN(MAX(next.timeIntervalSinceNow, 0), 0.05);   // a short step also notices the exit
        int got = poll(n ? p : NULL, n, (int)ceil(wait * 1000));
#ifdef MM_TESTS
        if (o.length && [testError isEqualToString:@"poll"]) { got = -1; errno = EIO; }
#endif
        if (got < 0 && errno != EINTR) { captureFailed = YES; break; }
        if (got <= 0) continue;
        for (nfds_t i = 0; i < n; i++) {
            if (!p[i].revents) continue;
            if (p[i].fd == kq) {
                struct kevent got1; struct timespec zero = {0, 0};
                if (kevent(kq, NULL, 0, &got1, 1, &zero) > 0) { exited = YES; exitWait = (int)got1.data; }
            } else if (p[i].fd == ofd || p[i].fd == efd) {
                BOOL stdoutPipe = p[i].fd == ofd;
                int drained = p[i].revents & (POLLERR | POLLNVAL) ? -1 : Drain(p[i].fd, stdoutPipe ? o : x);
#ifdef MM_TESTS
                if (o.length && [testError isEqualToString:@"read"]) drained = -1;
#endif
                if (drained < 0) { captureFailed = YES; break; }
                if (stdoutPipe) outOpen = drained > 0; else errOpen = drained > 0;
            } else if (p[i].fd == wfd) {
                ssize_t w = write(wfd, (const uint8_t *)input.bytes + written, input.length - written);
                if (w > 0) written += (NSUInteger)w;
                if ((w < 0 && errno != EAGAIN && errno != EINTR) || written >= input.length || (p[i].revents & (POLLERR | POLLHUP))) {
                    [in.fileHandleForWriting closeFile];
                    inOpen = NO;
                }
            }
        }
    }
    if (kq >= 0) close(kq);
    [out.fileHandleForReading closeFile];
    [err.fileHandleForReading closeFile];
    if (inOpen) [in.fileHandleForWriting closeFile];
    if (captureFailed && t.running) {
        [t terminate];
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:kKillAfter];
        while (t.running && until.timeIntervalSinceNow > 0) usleep(10000);
    }
    if (r.timedOut || captureFailed) {
        if (t.running && pid > 1) kill(pid, SIGKILL);
        [t waitUntilExit];
        return r;
    }
    if (exitWait >= 0 && WIFEXITED(exitWait)) r.status = WEXITSTATUS(exitWait);
    else { [t waitUntilExit]; r.status = t.terminationStatus; }
    if (outData) *outData = o;
    if (errData) *errData = x;
    r.inputComplete = written == input.length;
    return r;
}

MMRunResult MMRunTask(NSTask *task, NSData *input, NSTimeInterval timeout, NSData **outData, NSData **errData) {
    return RunTask(task, input, nil, timeout, outData, errData);
}

static MMRunResult Run(NSString *path, NSArray<NSString *> *args, NSData *input, NSFileHandle *stdinFile,
                      NSDictionary<NSString *, NSString *> *env, NSString *cwd, NSTimeInterval timeout,
                      NSData **outData, NSData **errData) {
    MMRunResult r = { .status = -1, .timedOut = NO, .didRun = NO };
    if (outData) *outData = nil;
    if (errData) *errData = nil;
    if (!path.length || ![NSFileManager.defaultManager isExecutableFileAtPath:path]) return r;
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args ?: @[];
    NSMutableDictionary *e = [CleanEnvironment() mutableCopy];
    [e addEntriesFromDictionary:env ?: @{}];
    t.environment = e;
    if (cwd.length) t.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
    return RunTask(t, input, stdinFile, timeout, outData, errData);
}

MMRunResult MMRun(NSString *path, NSArray<NSString *> *args, NSData *input, NSDictionary<NSString *, NSString *> *env,
                  NSString *cwd, NSTimeInterval timeout, NSData **outData, NSData **errData) {
    return Run(path, args, input, nil, env, cwd, timeout, outData, errData);
}

MMRunResult MMRunWithStdin(NSString *path, NSArray<NSString *> *args, NSFileHandle *stdinFile,
                           NSDictionary<NSString *, NSString *> *env, NSTimeInterval timeout,
                           NSData **outData, NSData **errData) {
    return Run(path, args, nil, stdinFile, env, nil, timeout, outData, errData);
}
