// LocoHost's ports, from MMLHCLI.m. See MMLHPorts.h.
#import "Experts/LocoHost/MMLHPorts.h"
#import "Core/Runtime/MMTCPPort.h"
#import <netinet/in.h>
#import <sys/socket.h>
#import <errno.h>
#import <fcntl.h>
#import <poll.h>
#import <unistd.h>

static const double kProbeInterval = 0.25;
/// How long a finished connect must stay up before the port counts as ready. A reset ends the wait at once.
static const double kResetGrace = 0.05;

static double Uptime(void) { return NSProcessInfo.processInfo.systemUptime; }

/// macOS 27 finishes the handshake with a listener whose queue is full, then resets the connection. poll can
/// report the connect done, with no error, a few microseconds before the reset. So a connect counts only when it is
/// still up, with its peer, a moment later. A server that sends at once or closes cleanly still counts.
static BOOL StillConnected(int fd) {
    struct pollfd watch = { .fd = fd, .events = POLLIN };
    double until = Uptime() + kResetGrace;
    for (;;) {
        double remaining = until - Uptime();
        if (remaining <= 0) break;
        if (poll(&watch, 1, (int)ceil(remaining * 1000)) < 0 && errno == EINTR) continue;
        break;
    }
    int error = 0;
    socklen_t length = sizeof error;
    struct sockaddr_storage peer;
    socklen_t peerLength = sizeof peer;
    return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0 &&
           getpeername(fd, (struct sockaddr *)&peer, &peerLength) == 0;
}

static int StartConnect(const struct sockaddr *address, socklen_t length, BOOL *connected) {
    int fd = socket(address->sa_family, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) == 0) {
        if (connect(fd, address, length) == 0) {
            if (StillConnected(fd)) {
                *connected = YES;
                return fd;
            }
        } else if (errno == EINPROGRESS) {
            return fd;
        }
    }
    close(fd);
    return -1;
}

static BOOL Connects(NSInteger port, double deadline) {
    if (Uptime() >= deadline) return NO;
    struct sockaddr_in ipv4 = {
        .sin_family = AF_INET, .sin_port = htons((uint16_t)port),
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    struct sockaddr_in6 ipv6 = {
        .sin6_family = AF_INET6, .sin6_port = ipv4.sin_port, .sin6_addr = IN6ADDR_LOOPBACK_INIT,
    };
    BOOL connected = NO;
    struct pollfd probes[] = {
        { .fd = StartConnect((const struct sockaddr *)&ipv4, sizeof ipv4, &connected), .events = POLLOUT },
        { .fd = StartConnect((const struct sockaddr *)&ipv6, sizeof ipv6, &connected), .events = POLLOUT },
    };
    const nfds_t count = sizeof probes / sizeof *probes;
    // A pending connect on one family must leave the other free to finish.
    while (!connected && (probes[0].fd >= 0 || probes[1].fd >= 0)) {
        double remaining = deadline - Uptime();
        if (remaining <= 0) break;
        int events = poll(probes, count, (int)ceil(remaining * 1000));
        if (events < 0 && errno == EINTR) continue;
        if (events <= 0) break;
        for (nfds_t i = 0; i < count; i++) {
            struct pollfd *probe = &probes[i];
            if (!probe->revents) continue;
            int error = 0;
            socklen_t length = sizeof error;
            if ((probe->revents & POLLOUT) &&
                getsockopt(probe->fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0 &&
                StillConnected(probe->fd)) {
                connected = YES;
                break;
            }
            close(probe->fd);
            probe->fd = -1;
        }
    }
    for (nfds_t i = 0; i < count; i++) {
        if (probes[i].fd >= 0) close(probes[i].fd);
    }
    return connected;
}

NSInteger MMLHFreePort(NSInteger start, NSDictionary<NSNumber *, id> *holds, NSArray **skipped) {
    NSMutableArray *passed = [NSMutableArray new];
    NSInteger found = 0;
    for (NSInteger p = start; p < 65536 && !found; p++) {
        id hold = holds[@(p)];
        if (hold) [passed addObject:hold];   // held for a server MinMacs may start again: its Restore needs this port
        else if (MMTCPPortAvailable(p, NO)) found = p;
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
            ready = Connects(port, MIN(Uptime() + kProbeInterval, deadline));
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
