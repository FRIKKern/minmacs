// LocoHost's ports, from MMLHCLI.m. See MMLHPorts.h.
#import "Experts/LocoHost/MMLHPorts.h"
#import <netinet/in.h>
#import <sys/socket.h>
#import <arpa/inet.h>
#import <unistd.h>

static BOOL Connects(const char *addr, int family, NSInteger port) {
    int fd = socket(family, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    struct sockaddr_storage ss = {0}; socklen_t len;
    if (family == AF_INET) {
        struct sockaddr_in *a = (struct sockaddr_in *)&ss; a->sin_family = AF_INET; a->sin_port = htons((uint16_t)port);
        inet_pton(AF_INET, addr, &a->sin_addr); len = sizeof *a;
    } else {
        struct sockaddr_in6 *a = (struct sockaddr_in6 *)&ss; a->sin6_family = AF_INET6; a->sin6_port = htons((uint16_t)port);
        inet_pton(AF_INET6, addr, &a->sin6_addr); len = sizeof *a;
    }
    BOOL ok = connect(fd, (struct sockaddr *)&ss, len) == 0;
    close(fd);
    return ok;
}

BOOL MMLHListening(NSInteger port) { return Connects("127.0.0.1", AF_INET, port) || Connects("::1", AF_INET6, port); }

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

static NSInteger HTTPStatus(NSInteger port) {
    __block NSInteger status = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = 2;
    NSURLSession *s = [NSURLSession sessionWithConfiguration:cfg];
    [[s dataTaskWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%ld/", (long)port]]
      completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        if ([resp isKindOfClass:NSHTTPURLResponse.class]) status = ((NSHTTPURLResponse *)resp).statusCode;
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    [s invalidateAndCancel];
    return status;
}

BOOL MMLHWaitReady(NSInteger port, BOOL http, double timeout, NSInteger *status, double *seconds) {
    NSDate *start = NSDate.date;
    BOOL ready = NO;
    NSInteger st = 0;
    while (!ready && -start.timeIntervalSinceNow < timeout) {
        if (MMLHListening(port)) {
            st = http ? HTTPStatus(port) : 0;
            ready = !http || (st > 0 && st < 500);
        }
        if (!ready) [NSThread sleepForTimeInterval:0.25];
    }
    if (status) *status = ready ? st : 0;
    if (seconds) *seconds = -start.timeIntervalSinceNow;
    return ready;
}
