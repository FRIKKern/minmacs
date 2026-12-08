// LocoHost's ports, from MMLHCLI.m. See MMLHPorts.h.
#import "Experts/LocoHost/MMLHPorts.h"
#import <netinet/in.h>
#import <sys/socket.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <poll.h>
#import <unistd.h>

static const double kProbeInterval = 0.25;

static double Uptime(void) { return NSProcessInfo.processInfo.systemUptime; }

static BOOL Connects(const char *addr, int family, NSInteger port, double timeout) {
    if (timeout <= 0) return NO;
    int fd = socket(family, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0) { close(fd); return NO; }
    struct sockaddr_storage ss = {0}; socklen_t len;
    if (family == AF_INET) {
        struct sockaddr_in *a = (struct sockaddr_in *)&ss; a->sin_family = AF_INET; a->sin_port = htons((uint16_t)port);
        inet_pton(AF_INET, addr, &a->sin_addr); len = sizeof *a;
    } else {
        struct sockaddr_in6 *a = (struct sockaddr_in6 *)&ss; a->sin6_family = AF_INET6; a->sin6_port = htons((uint16_t)port);
        inet_pton(AF_INET6, addr, &a->sin6_addr); len = sizeof *a;
    }
    BOOL ok = connect(fd, (struct sockaddr *)&ss, len) == 0;
    if (!ok && errno == EINPROGRESS) {
        struct pollfd p = { .fd = fd, .events = POLLOUT };
        int error = 0;
        socklen_t n = sizeof error;
        ok = poll(&p, 1, (int)ceil(timeout * 1000)) > 0 &&
             getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &n) == 0 && error == 0;
    }
    close(fd);
    return ok;
}

BOOL MMLHListening(NSInteger port) {
    return Connects("127.0.0.1", AF_INET, port, kProbeInterval) ||
           Connects("::1", AF_INET6, port, kProbeInterval);
}

BOOL MMLHPortFree(NSInteger port) {
    if (MMLHListening(port)) return NO;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons((uint16_t)port); a.sin_addr.s_addr = htonl(INADDR_ANY);
    BOOL ok = bind(fd, (struct sockaddr *)&a, sizeof a) == 0;
    close(fd);
    return ok;
}

NSInteger MMLHFreePort(NSInteger start, NSDictionary<NSNumber *, id> *holds, NSArray **skipped) {
    NSMutableArray *passed = [NSMutableArray new];
    NSInteger found = 0;
    for (NSInteger p = start; p < 65536 && !found; p++) {
        id hold = holds[@(p)];
        if (hold) [passed addObject:hold];   // held for a server MinMacs may start again: its Restore needs this port
        else if (MMLHPortFree(p)) found = p;
    }
    if (skipped) *skipped = passed;
    return found;
}

static NSInteger HTTPStatus(NSInteger port, double deadline) {
    double until = MIN(Uptime() + 2, deadline);
    double timeout = until - Uptime();
    if (timeout <= 0) return 0;
    __block NSInteger status = 0;
    NSArray<NSString *> *hosts = @[@"127.0.0.1", @"[::1]"];
    __block NSUInteger pending = hosts.count;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = timeout;
    NSURLSession *s = [NSURLSession sessionWithConfiguration:cfg];
    // The session calls completions on a serial queue. The first usable reply wins.
    for (NSString *host in hosts) {
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:%ld/", host, (long)port]];
        [[s dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            if (status) return;
            NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            if (code > 0 && code < 500) {
                status = code;
                dispatch_semaphore_signal(sem);
            } else if (--pending == 0) {
                dispatch_semaphore_signal(sem);
            }
        }] resume];
    }
    double remaining = until - Uptime();
    BOOL answered = remaining > 0 &&
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC))) == 0;
    [s invalidateAndCancel];
    return answered ? status : 0;
}

BOOL MMLHWaitReady(NSInteger port, BOOL http, double timeout, NSInteger *status, double *seconds) {
    double start = Uptime(), deadline = start + timeout;
    BOOL ready = NO;
    NSInteger st = 0;
    while (!ready && Uptime() < deadline) {
        if (http) {
            st = HTTPStatus(port, deadline);
            ready = st > 0;
        } else {
            ready = Connects("127.0.0.1", AF_INET, port, MIN(kProbeInterval, deadline - Uptime())) ||
                    Connects("::1", AF_INET6, port, MIN(kProbeInterval, deadline - Uptime()));
        }
        double remaining = deadline - Uptime();
        if (!ready && remaining > 0) {
            [NSThread sleepForTimeInterval:MIN(kProbeInterval, remaining)];
        }
    }
    if (status) *status = ready ? st : 0;
    if (seconds) *seconds = Uptime() - start;
    return ready;
}
