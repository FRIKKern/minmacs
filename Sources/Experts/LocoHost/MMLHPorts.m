// LocoHost's ports, from MMLHCLI.m. See MMLHPorts.h.
#import "Experts/LocoHost/MMLHPorts.h"
#import "Core/Runtime/MMTCPPort.h"

static const double kProbeInterval = 0.25;

static double Uptime(void) { return NSProcessInfo.processInfo.systemUptime; }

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
            // Core's probe, shared with Wrap Up's tab restore: both loopback families in one 50 ms window, and a
            // connect that a full listen queue resets right after the handshake does not count, issues #334 and #341.
            ready = MMTCPLoopbackListening((uint16_t)port, deadline);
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
