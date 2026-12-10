#import "Core/Runtime/MMTCPPort.h"
#import <errno.h>
#import <ifaddrs.h>
#import <netinet/in.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>

static int BindError(const struct sockaddr *address, BOOL reuseAddress) {
    int family = address->sa_family;
    int fd = socket(family, SOCK_STREAM, 0);
    if (fd < 0) return errno;
    int on = 1, result = 0;
    if (family == AF_INET6) result = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, sizeof on);
    if (!result && reuseAddress) result = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    if (!result) result = bind(fd, address, address->sa_len);
    int error = result == 0 ? 0 : errno;
    close(fd);
    return error;
}

static BOOL FamilyAvailable(const struct sockaddr *wildcard, uint16_t port, BOOL reuseAddress) {
    int error = BindError(wildcard, NO);
    if (!error) return YES;
    if (!reuseAddress || error != EADDRINUSE || BindError(wildcard, YES)) return NO;

    // On Darwin, SO_REUSEADDR can bind a wildcard even while a specific address is held by a listener.
    // Check each local address with reuse too, so only a closed connection can be bypassed.
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return NO;
    BOOL available = YES;
    for (const struct ifaddrs *link = interfaces; link && available; link = link->ifa_next) {
        const struct sockaddr *address = link->ifa_addr;
        if (!address || address->sa_family != wildcard->sa_family) continue;
        if (address->sa_family == AF_INET) {
            struct sockaddr_in local = *(const struct sockaddr_in *)address;
            local.sin_port = port;
            available = BindError((const struct sockaddr *)&local, YES) == 0;
        } else {
            struct sockaddr_in6 local = *(const struct sockaddr_in6 *)address;
            local.sin6_port = port;
            available = BindError((const struct sockaddr *)&local, YES) == 0;
        }
    }
    freeifaddrs(interfaces);
    return available;
}

BOOL MMTCPPortAvailable(NSInteger port, BOOL reuseAddress) {
    if (port < 1 || port > UINT16_MAX) return NO;
    uint16_t networkPort = htons((uint16_t)port);
    struct sockaddr_in ipv4 = {
        .sin_len = sizeof ipv4, .sin_family = AF_INET, .sin_port = networkPort,
    };
    struct sockaddr_in6 ipv6 = {
        .sin6_len = sizeof ipv6, .sin6_family = AF_INET6, .sin6_port = networkPort,
    };
    return FamilyAvailable((const struct sockaddr *)&ipv4, networkPort, reuseAddress) &&
           FamilyAvailable((const struct sockaddr *)&ipv6, networkPort, reuseAddress);
}

BOOL MMTCPStillConnected(int fd, NSTimeInterval deadline) {
    // macOS 27 can report a completed handshake on a full listen queue just before sending a reset.
    struct pollfd watch = { .fd = fd, .events = POLLIN };
    NSTimeInterval until = MIN(deadline, NSProcessInfo.processInfo.systemUptime + 0.05);
    for (;;) {
        NSTimeInterval remaining = until - NSProcessInfo.processInfo.systemUptime;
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
