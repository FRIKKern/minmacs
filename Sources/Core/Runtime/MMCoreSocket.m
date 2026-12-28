// core.sock and the instance lock, pattern P63. Ported from NN internal/ipc/server.go:82-160:
// an flock instance lock first, then the socket, then a same-uid check on every connection with getpeereid.
// One request and one reply per connection, each one JSON object on one line.
// The lock lives in <support folder>/core.lock and the socket in <support folder>/core.sock.
#import "Core/Runtime/MMCoreSocket.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"
#import <os/log.h>
#include <errno.h>
#include <stdatomic.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static const size_t kMaxRequest = 4 << 20;     // a request line past 4 MB is refused
static const size_t kMaxReply = 64 << 20;      // a reply carries a verb's whole output, so it may run to 64 MB
static const NSTimeInterval kReadLimit = 2;     // a peer that sends nothing for this long is closed
NSTimeInterval const MMCoreSocketLineWait = 5;  // a request that waits this long for the handler's line is told busy

NSString *MMCoreSocketPath(void) { return [MMSupportDir() stringByAppendingPathComponent:@"core.sock"]; }
static NSString *LockPath(void) { return [MMSupportDir() stringByAppendingPathComponent:@"core.lock"]; }

static os_log_t SocketLog(void) {
    static os_log_t log; static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("no.guerrilla.minmacs", "socket"); });
    return log;
}

/// Fills addr for path. NO when the path does not fit in sun_path.
static BOOL Address(NSString *path, struct sockaddr_un *addr) {
    memset(addr, 0, sizeof *addr);
    addr->sun_family = AF_UNIX;
    const char *p = path.fileSystemRepresentation;
    if (!p || strlen(p) >= sizeof addr->sun_path) return NO;
    strlcpy(addr->sun_path, p, sizeof addr->sun_path);
    addr->sun_len = (uint8_t)SUN_LEN(addr);
    return YES;
}

#ifdef MM_TEST_SOCKET
extern void MMTestSocketBeforeMove(const char *path);
extern void MMTestSocketRequestQueued(void);
#endif

static BOOL SocketFolder(NSString *path, char *dir, size_t size) {
    NSString *template = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@".XXXXXX"];
    const char *p = template.fileSystemRepresentation;
    if (!p || strlcpy(dir, p, size) > size - sizeof "/s") { errno = ENAMETOOLONG; return NO; }
    if (!mkdtemp(dir)) return NO;
    // A umask the process inherited, such as 0177, takes the folder's x bit, and then nothing can be bound or moved in it.
    MMOwnerOpensMadeFolder(AT_FDCWD, dir);
    return YES;
}

static BOOL SameSocket(const struct stat *entry, const struct stat *expected) {
    return S_ISSOCK(entry->st_mode) && entry->st_dev == expected->st_dev && entry->st_ino == expected->st_ino;
}

/// Moves the observed socket out of the public pathname before checking what was actually moved.
static int RemoveSocket(NSString *path, const struct stat *expected) {
    const char *p = path.fileSystemRepresentation;
    struct stat entry;
    if (lstat(p, &entry) != 0) return errno == ENOENT ? 0 : errno;
    if (!SameSocket(&entry, expected)) return EEXIST;

    char dir[sizeof(((struct sockaddr_un *)0)->sun_path)];
    if (!SocketFolder(path, dir, sizeof dir)) return errno;
    char staged[sizeof dir];
    snprintf(staged, sizeof staged, "%s/s", dir);
#ifdef MM_TEST_SOCKET
    MMTestSocketBeforeMove(p);
#endif
    int why = 0;
    if (renamex_np(p, staged, RENAME_EXCL) != 0) {
        if (errno != ENOENT) why = errno;
    } else {
        if (lstat(staged, &entry) != 0) why = errno;
        else if (!SameSocket(&entry, expected)) why = EEXIST;
        else if (unlink(staged) != 0) why = errno;
        // If someone filled the public pathname again, leave the staged entry where it can be recovered.
        if (why && renamex_np(staged, p, RENAME_EXCL) != 0)
            os_log_error(SocketLog(), "could not restore core.sock entry; kept at %{public}s", staged);
    }
    rmdir(dir);
    return why;
}

/// Prepares a listening socket in a private folder, then publishes it without changing the process's umask.
static BOOL BindPrivately(int fd, NSString *path, const struct sockaddr_un *to, struct stat *bound, NSString **why) {
    char dir[sizeof to->sun_path];
    if (!SocketFolder(path, dir, sizeof dir)) {
        *why = [NSString stringWithFormat:@"core.sock folder: %s", strerror(errno)];
        return NO;
    }
    struct sockaddr_un at = { .sun_family = AF_UNIX };
    snprintf(at.sun_path, sizeof at.sun_path, "%s/s", dir);
    at.sun_len = (uint8_t)SUN_LEN(&at);
    // Leave room for a burst of 40 clients and a follow-up before the accept queue gets a turn.
    BOOL ready = bind(fd, (struct sockaddr *)&at, at.sun_len) == 0 &&
                 chmod(at.sun_path, 0600) == 0 && listen(fd, 64) == 0 && lstat(at.sun_path, bound) == 0;
    if (!ready) *why = [NSString stringWithFormat:@"core.sock: %s", strerror(errno)];
    // The instance lock is held. Replace a stale socket left by an earlier server, and preserve other files.
    if (ready) {
        struct stat old;
        if (lstat(to->sun_path, &old) == 0) {
            errno = S_ISSOCK(old.st_mode) && old.st_uid == getuid() ? RemoveSocket(path, &old) : EEXIST;
            ready = errno == 0;
        } else ready = errno == ENOENT;
        if (ready) ready = renamex_np(at.sun_path, to->sun_path, RENAME_EXCL) == 0;
        if (!ready) *why = [NSString stringWithFormat:@"core.sock: %s", strerror(errno)];
    }
    unlink(at.sun_path);
    rmdir(dir);
    return ready;
}

static double Now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / (double)NSEC_PER_SEC; }

static BOOL ConfigureSocket(int fd) {
    return fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0;
}

/// Waits until fd is readable or writable, at most until deadline. NO on timeout or error.
static BOOL WaitFor(int fd, short events, double deadline) {
    for (;;) {
        double left = deadline - Now();
        if (left <= 0) return NO;
        struct pollfd p = { .fd = fd, .events = events };
        int r = poll(&p, 1, (int)fmin(ceil(left * 1000), INT_MAX));
        if (r > 0) return (p.revents & (events | POLLHUP | POLLERR)) != 0;
        if (r < 0 && errno != EINTR) return NO;
    }
}

/// Reads one line, or everything until the peer closes. nil on timeout, error or a line past max bytes.
static NSData *ReadLine(int fd, double deadline, size_t max) {
    NSMutableData *d = [NSMutableData new];
    char buf[16384];
    for (;;) {
        if (!WaitFor(fd, POLLIN, deadline)) return nil;
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n < 0) return nil;
        if (n == 0) return d.length ? d : nil;
        char *nl = memchr(buf, '\n', (size_t)n);
        size_t len = nl ? (size_t)(nl - buf) : (size_t)n;
        if (len > max - d.length) return nil;
        [d appendBytes:buf length:len];
        if (nl) return d;
    }
}

static BOOL WriteAll(int fd, NSData *d, double deadline) {
    const uint8_t *p = d.bytes; size_t left = d.length;
    while (left > 0) {
        if (!WaitFor(fd, POLLOUT, deadline)) return NO;
        ssize_t n = write(fd, p, left);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) return NO;
        p += n; left -= (size_t)n;
    }
    return YES;
}

static NSData *Line(NSDictionary *obj) {
    NSData *j = [NSJSONSerialization isValidJSONObject:obj]
        ? [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingSortedKeys error:nil] : nil;
    NSMutableData *d = [j ?: [@"{\"error\":\"the reply is not JSON\"}" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [d appendBytes:"\n" length:1];
    return d;
}

static void Answer(int c, NSDictionary *(^handler)(NSDictionary *),
                   BOOL (^concurrentRequest)(NSDictionary *), BOOL (^admit)(void), dispatch_queue_t socketQueue);

NSDictionary *MMCoreSocketBusyReply(NSString *what) {
    NSString *err = [NSString stringWithFormat:@"minmacs: MinMacs is busy with %@ and did not get to this one; try again in a moment.\n", what ?: @"something"];
    return @{@"busy": @YES, @"error": err, @"status": @1, @"out": @"", @"err": err};
}

static NSDictionary *StoppedReply(void) {
    return @{@"error": @"Core stopped", @"status": @1, @"out": @"", @"err": @"minmacs: Core stopped\n"};
}

/// The instance lock this process holds while it serves, or -1. Touched under @synchronized (MMCoreSocket.class).
static int gLockFd = -1;

static int OpenInstanceLock(void) {
    int fd = open(LockPath().fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    struct stat st;
    int why = 0;
    if (fstat(fd, &st) != 0) why = errno;
    else if (!S_ISREG(st.st_mode) || st.st_uid != getuid()) why = EPERM;
    if (!why) return fd;
    close(fd);
    errno = why;
    return -1;
}

@implementation MMCoreSocket {
    int _listen;
    _Atomic bool _serving;
    dispatch_source_t _accept;
    NSDictionary *(^_handler)(NSDictionary *);
    BOOL (^_concurrentRequest)(NSDictionary *);
    NSString *_path;
    struct stat _bound;
}

+ (instancetype)serve:(NSDictionary *(^)(NSDictionary *request))handler error:(NSString **)error {
    return [self serve:handler concurrentRequest:nil error:error];
}

+ (instancetype)serve:(NSDictionary *(^)(NSDictionary *request))handler
    concurrentRequest:(BOOL (^)(NSDictionary *request))concurrentRequest error:(NSString **)error {
    @synchronized (MMCoreSocket.class) {
        if (gLockFd >= 0) { if (error) *error = @"this process already serves core.sock"; return nil; }
        // 1. The instance lock. A second MinMacs stops here, so it never removes the first one's socket.
        int lock = OpenInstanceLock();
        if (lock < 0) { if (error) *error = [NSString stringWithFormat:@"cannot open core.lock: %s", strerror(errno)]; return nil; }
        if (flock(lock, LOCK_EX | LOCK_NB) != 0) {
            close(lock);
            if (error) *error = @"another MinMacs holds the instance lock";
            return nil;
        }
        NSString *path = MMCoreSocketPath();
        struct sockaddr_un addr;
        if (!Address(path, &addr)) { close(lock); if (error) *error = @"the support folder path is too long for core.sock"; return nil; }
        // 2. The socket. The instance lock lets us reclaim a stale socket left by a crash.
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) { close(lock); if (error) *error = [NSString stringWithFormat:@"socket: %s", strerror(errno)]; return nil; }
        // Bound in a folder of its own that only this uid can enter, set to 0600 there, then renamed into place, so
        // no other uid can connect before the chmod. Never through umask: the umask is the whole process's, and a
        // folder another thread made in that moment was made 0600, with no way in, which is how core/ once lost
        // its x bit and every move to the Trash was refused.
        NSString *why = nil;
        struct stat bound;
        if (!ConfigureSocket(fd) || !BindPrivately(fd, path, &addr, &bound, &why)) {
            if (!why) why = [NSString stringWithFormat:@"core.sock: %s", strerror(errno)];
            close(fd);
            close(lock);
            if (error) *error = why;
            return nil;
        }
        MMCoreSocket *s = [MMCoreSocket new];
        s->_listen = fd;
        s->_handler = [handler copy];
        s->_concurrentRequest = [concurrentRequest copy];
        s->_path = path;
        s->_bound = bound;
        // Connections are taken on a queue of their own, never the handler's line: a handler that sits in a call
        // macOS holds, as the session read once did for a privacy prompt, must not stop the accepts, or the backlog
        // fills and every CLI call is refused, ping too.
        dispatch_queue_t q = MMQueue(@"core", @"socket.accept", QOS_CLASS_UTILITY);
        s->_accept = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, q);
        if (!s->_accept) {
            RemoveSocket(path, &bound);
            close(fd);
            close(lock);
            if (error) *error = @"could not watch core.sock for connections";
            return nil;
        }
        __weak MMCoreSocket *weak = s;
        dispatch_source_set_event_handler(s->_accept, ^{ [weak acceptAll]; });
        dispatch_source_set_cancel_handler(s->_accept, ^{ close(fd); });
        gLockFd = lock;
        atomic_store(&s->_serving, true);
        dispatch_resume(s->_accept);
        return s;
    }
}

/// Runs on the accept queue: takes each waiting connection and hands it on at once.
/// Reading and writing happen off the socket queue, so a peer that connects and sends nothing never holds up
/// the next one. Only the handler runs on the socket queue, one request at a time.
- (void)acceptAll {
    dispatch_queue_t socketQueue = MMQueue(@"core", @"socket", QOS_CLASS_UTILITY);
    NSDictionary *(^handler)(NSDictionary *) = _handler;
    BOOL (^concurrentRequest)(NSDictionary *) = _concurrentRequest;
    __weak MMCoreSocket *generation = self;
    BOOL (^admit)(void) = ^BOOL{
        MMCoreSocket *server = generation;
        return server && atomic_load(&server->_serving);
    };
    for (;;) {
        int c = accept(_listen, NULL, NULL);
        if (c < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            return;   // EAGAIN: nothing more waits
        }
        if (!ConfigureSocket(c) || fcntl(c, F_SETNOSIGPIPE, 1) != 0) {
            close(c);
            continue;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool { Answer(c, handler, concurrentRequest, admit, socketQueue); }
            close(c);
        });
    }
}

/// 3. The same-uid check, then one request and one reply. The handler runs on socketQueue.
static void Answer(int c, NSDictionary *(^handler)(NSDictionary *),
                   BOOL (^concurrentRequest)(NSDictionary *), BOOL (^admit)(void), dispatch_queue_t socketQueue) {
    uid_t uid = (uid_t)-1; gid_t gid;
    if (getpeereid(c, &uid, &gid) != 0 || uid != getuid()) {
        os_log(SocketLog(), "closed a core.sock peer with uid %d", (int)uid);
        return;   // closed without a reply
    }
    NSData *line = ReadLine(c, Now() + kReadLimit, kMaxRequest);
    id req = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:nil] : nil;
    __block NSDictionary *reply;
    if (![req isKindOfClass:NSDictionary.class]) reply = @{@"error": @"the request is not a JSON object"};
    else if (!admit()) reply = StoppedReply();
    else {
        void (^run)(void) = ^{
            // Admission and stop are ordered by this generation's flag. Work already admitted can finish.
            if (!admit()) { reply = StoppedReply(); return; }
            @try { reply = handler ? handler(req) : nil; }
            @catch (NSException *e) { reply = @{@"error": e.reason ?: e.name}; }
        };
        // Ping and independent restores skip the line, so a slow listener leaves the other verbs responsive.
        if ([req[@"verb"] isEqual:@"ping"] || (concurrentRequest && concurrentRequest(req))) run();
        else {
            // The line waits at most MMCoreSocketLineWait for its turn. A request that has not started by then is told
            // busy and never runs later, so a change it asks for cannot happen after the CLI gave up on it. One that
            // started runs to its end: a verb's own wait, such as a review, has its own limit.
            __block _Atomic int state = 0;   // 0 waiting, 1 started, 2 given up
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            dispatch_async(socketQueue, ^{
                int waiting = 0;
                if (!atomic_compare_exchange_strong(&state, &waiting, 1)) return;
                run();
                dispatch_semaphore_signal(done);
            });
#ifdef MM_TEST_SOCKET
            MMTestSocketRequestQueued();
#endif
            if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MMCoreSocketLineWait * NSEC_PER_SEC))) != 0) {
                int waiting = 0;
                if (atomic_compare_exchange_strong(&state, &waiting, 2))
                    reply = admit() ? MMCoreSocketBusyReply(@"another request") : StoppedReply();
                else dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
            }
        }
        if (![reply isKindOfClass:NSDictionary.class]) reply = @{@"error": @"no reply"};
    }
    WriteAll(c, Line(reply), Now() + kReadLimit);
}

- (void)stop {
    @synchronized (MMCoreSocket.class) {
        if (!_accept) return;
        atomic_store(&_serving, false);
        dispatch_source_cancel(_accept);
        _accept = nil;
        RemoveSocket(_path, &_bound);
        if (gLockFd >= 0) { flock(gLockFd, LOCK_UN); close(gLockFd); gLockFd = -1; }
    }
}

- (void)dealloc { [self stop]; }

+ (NSDictionary *)ask:(NSDictionary *)request timeout:(NSTimeInterval)timeout {
    if (![NSJSONSerialization isValidJSONObject:request ?: @{}]) return nil;
    struct sockaddr_un addr;
    if (!Address(MMCoreSocketPath(), &addr)) return nil;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    if (!ConfigureSocket(fd) || fcntl(fd, F_SETNOSIGPIPE, 1) != 0) { close(fd); return nil; }
    double deadline = Now() + (isfinite(timeout) ? MAX(timeout, 0.01) : 0.01);
    NSDictionary *reply = nil;
    int r;
    do { r = connect(fd, (struct sockaddr *)&addr, addr.sun_len); } while (r < 0 && errno == EINTR && Now() < deadline);
    BOOL connected = r == 0 || errno == EISCONN;
    if (!connected && (errno == EINPROGRESS || errno == EALREADY) && WaitFor(fd, POLLOUT, deadline)) {
        int soerr;
        socklen_t len = sizeof soerr;
        connected = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &len) == 0 && soerr == 0;
    }
    if (connected) {
        if (WriteAll(fd, Line(request ?: @{}), deadline)) {
            NSData *line = ReadLine(fd, deadline, kMaxReply);
            id j = line ? [NSJSONSerialization JSONObjectWithData:line options:0 error:nil] : nil;
            if ([j isKindOfClass:NSDictionary.class]) reply = j;
        }
    }
    close(fd);
    return reply;
}

@end

BOOL MMAnotherInstanceRuns(void) {
    @synchronized (MMCoreSocket.class) {
        if (gLockFd >= 0) return NO;   // this process holds it
        int fd = OpenInstanceLock();
        if (fd < 0) return NO;
        BOOL held = flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK;
        if (!held) flock(fd, LOCK_UN);
        close(fd);
        return held;
    }
}
