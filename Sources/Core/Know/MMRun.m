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
#import <spawn.h>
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

static void NonBlocking(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); }

/// Reads what fd holds now into d. NO once the writer closed it or it failed.
static BOOL Drain(int fd, NSMutableData *d) {
    char buf[65536];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n > 0) { [d appendBytes:buf length:(NSUInteger)n]; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) return YES;
        return NO;
    }
}

static MMRunResult RunChild(pid_t pid, NSPipe *out, NSPipe *err, NSPipe *in, NSData *input, NSTimeInterval timeout,
                            BOOL (^alive)(void), void (^stop)(int), int (^reap)(void), NSData **outData, NSData **errData) {
    MMRunResult r = { .status = -1, .didRun = YES };
    // Our copies of the child's ends close now, so EOF arrives when the child and its children close theirs.
    [out.fileHandleForWriting closeFile];
    [err.fileHandleForWriting closeFile];
    if (in) [in.fileHandleForReading closeFile];
    int ofd = out.fileHandleForReading.fileDescriptor, efd = err.fileHandleForReading.fileDescriptor;
    int wfd = in ? in.fileHandleForWriting.fileDescriptor : -1;
    NonBlocking(ofd); NonBlocking(efd);
    if (wfd >= 0) {
        NonBlocking(wfd);
        fcntl(wfd, F_SETNOSIGPIPE, 1);   // a child that exits without reading its input gives EPIPE, not a signal
    }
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

    for (;;) {
        BOOL running = !exited && alive();
        if (!outOpen && !errOpen && !inOpen && !running) break;
        NSDate *now = NSDate.date;
        if (!r.timedOut && [now compare:deadline] != NSOrderedAscending) {
            r.timedOut = YES;
            if (running) stop(SIGTERM);
            killAt = [now dateByAddingTimeInterval:kKillAfter];
        }
        if (killAt && [now compare:killAt] != NSOrderedAscending) {
            killAt = nil;
            // Only the child this call started, and only while it still runs.
            if (!exited && alive()) stop(SIGKILL);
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
        if (got < 0 && errno != EINTR) break;
        if (got <= 0) continue;
        for (nfds_t i = 0; i < n; i++) {
            if (!p[i].revents) continue;
            if (p[i].fd == kq) {
                struct kevent got1; struct timespec zero = {0, 0};
                if (kevent(kq, NULL, 0, &got1, 1, &zero) > 0) { exited = YES; exitWait = (int)got1.data; }
            } else if (p[i].fd == ofd) outOpen = Drain(ofd, o);
            else if (p[i].fd == efd) errOpen = Drain(efd, x);
            else if (p[i].fd == wfd) {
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
    if (r.timedOut) {
        if (!exited && alive()) stop(SIGKILL);
        reap();
        return r;   // the output of a child that ran past its limit is not used
    }
    if (exitWait >= 0 && WIFEXITED(exitWait)) r.status = WEXITSTATUS(exitWait);
    else r.status = reap();
    if (outData) *outData = o;
    if (errData) *errData = x;
    return r;
}

MMRunResult MMRunTask(NSTask *t, NSData *input, NSTimeInterval timeout, NSData **outData, NSData **errData) {
    if (outData) *outData = nil;
    if (errData) *errData = nil;
    if (!t) return (MMRunResult){ .status = -1 };
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe], *in = input ? [NSPipe pipe] : nil;
    t.standardOutput = out;
    t.standardError = err;
    t.standardInput = in ?: [NSFileHandle fileHandleWithNullDevice];
    if (![t launchAndReturnError:nil]) return (MMRunResult){ .status = -1 };
    pid_t pid = t.processIdentifier;
    return RunChild(pid, out, err, in, input, timeout, ^BOOL{ return t.running; }, ^(int sig) {
        if (sig == SIGTERM) [t terminate];
        else if (pid > 1) kill(pid, sig);
    }, ^int{
        [t waitUntilExit];
        return t.terminationStatus;
    }, outData, errData);
}

static int SpawnChdir(posix_spawn_file_actions_t *actions, int directory) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (__builtin_available(macOS 26.0, *)) return posix_spawn_file_actions_addfchdir(actions, directory);
#endif
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return posix_spawn_file_actions_addfchdir_np(actions, directory);
#pragma clang diagnostic pop
}

static int SpawnChild(NSString *path, NSArray<NSString *> *argv, NSArray<NSString *> *env, int directory,
                      int out, int err, pid_t *pid) {
    __attribute__((objc_precise_lifetime)) NSMutableData *args = [NSMutableData dataWithLength:(argv.count + 1) * sizeof(char *)];
    __attribute__((objc_precise_lifetime)) NSMutableData *vars = [NSMutableData dataWithLength:(env.count + 1) * sizeof(char *)];
    char **cargv = args.mutableBytes, **cenv = vars.mutableBytes;
    for (NSUInteger i = 0; i < argv.count; i++) if (!(cargv[i] = (char *)argv[i].fileSystemRepresentation)) return EINVAL;
    for (NSUInteger i = 0; i < env.count; i++) if (!(cenv[i] = (char *)env[i].UTF8String)) return EINVAL;
    posix_spawn_file_actions_t actions;
    int status = posix_spawn_file_actions_init(&actions);
    if (status) return status;
    posix_spawnattr_t attrs;
    status = posix_spawnattr_init(&attrs);
    if (!status) {
        status = posix_spawnattr_setflags(&attrs, POSIX_SPAWN_CLOEXEC_DEFAULT);
        if (!status) status = SpawnChdir(&actions, directory);
        if (!status) status = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
        if (!status) status = posix_spawn_file_actions_adddup2(&actions, out, STDOUT_FILENO);
        if (!status) status = posix_spawn_file_actions_adddup2(&actions, err, STDERR_FILENO);
        if (!status) status = posix_spawn(pid, path.fileSystemRepresentation, &actions, &attrs, cargv, cenv);
        posix_spawnattr_destroy(&attrs);
    }
    posix_spawn_file_actions_destroy(&actions);
    return status;
}

MMRunResult MMRunInDirectory(NSString *path, NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *env,
                             int directory, NSTimeInterval timeout, NSData **outData, NSData **errData) {
    if (outData) *outData = nil;
    if (errData) *errData = nil;
    MMRunResult no = { .status = -1 };
    if (!path.length || directory < 0) return no;
    NSMutableDictionary *e = [CleanEnvironment() mutableCopy];
    [e addEntriesFromDictionary:env ?: @{}];
    __attribute__((objc_precise_lifetime)) NSMutableArray<NSString *> *vars = [NSMutableArray new];
    for (NSString *key in e) [vars addObject:[NSString stringWithFormat:@"%@=%@", key, e[key]]];
    __attribute__((objc_precise_lifetime)) NSArray<NSString *> *argv = [@[path] arrayByAddingObjectsFromArray:args ?: @[]];
    NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
    int ofd = fcntl(out.fileHandleForWriting.fileDescriptor, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
    int efd = fcntl(err.fileHandleForWriting.fileDescriptor, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
    pid_t pid = 0;
    int status = ofd < 0 || efd < 0 ? EBADF : SpawnChild(path, argv, vars, directory, ofd, efd, &pid);
    if (ofd >= 0) close(ofd);
    if (efd >= 0) close(efd);
    if (status) return no;

    __block BOOL reaped = NO;
    __block int waitStatus = -1;
    BOOL (^waitForChild)(int) = ^BOOL(int options) {
        if (!reaped) {
            pid_t got;
            do { got = waitpid(pid, &waitStatus, options); } while (got < 0 && errno == EINTR);
            reaped = got != 0;
        }
        return reaped;
    };
    int (^reap)(void) = ^int{
        waitForChild(0);
        return WIFEXITED(waitStatus) ? WEXITSTATUS(waitStatus) : WIFSIGNALED(waitStatus) ? WTERMSIG(waitStatus) : -1;
    };
    MMRunResult result = RunChild(pid, out, err, nil, nil, timeout, ^BOOL{ return !waitForChild(WNOHANG); },
                                 ^(int sig) { if (pid > 1) kill(pid, sig); }, reap, outData, errData);
    reap();   // kqueue can report exit before the child has been reaped
    return result;
}

MMRunResult MMRun(NSString *path, NSArray<NSString *> *args, NSData *input, NSDictionary<NSString *, NSString *> *env,
                  NSString *cwd, NSTimeInterval timeout, NSData **outData, NSData **errData) {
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
    return MMRunTask(t, input, timeout, outData, errData);
}
