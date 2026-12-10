#import "Core/Runtime/MMTCPPort.h"
#import <errno.h>
#import <fcntl.h>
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

static int StartConnect(const struct sockaddr *address) {
    int fd = socket(address->sa_family, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0 &&
        (connect(fd, address, address->sa_len) == 0 || errno == EINPROGRESS)) {
        return fd;
    }
    close(fd);
    return -1;
}

static BOOL StillConnected(int fd) {
    int error = 0;
    socklen_t length = sizeof error;
    struct sockaddr_storage peer;
    socklen_t peerLength = sizeof peer;
    return getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 && error == 0 &&
           getpeername(fd, (struct sockaddr *)&peer, &peerLength) == 0;
}

BOOL MMTCPLoopbackListening(uint16_t port, NSTimeInterval deadline) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (deadline <= now) return NO;
    NSTimeInterval until = MIN(deadline, now + 0.05);
    struct sockaddr_in ipv4 = {
        .sin_len = sizeof ipv4, .sin_family = AF_INET, .sin_port = htons(port),
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    };
    struct sockaddr_in6 ipv6 = {
        .sin6_len = sizeof ipv6, .sin6_family = AF_INET6, .sin6_port = ipv4.sin_port,
        .sin6_addr = IN6ADDR_LOOPBACK_INIT,
    };
    struct pollfd probes[] = {
        { .fd = StartConnect((const struct sockaddr *)&ipv4), .events = POLLOUT },
        { .fd = StartConnect((const struct sockaddr *)&ipv6), .events = POLLOUT },
    };
    const nfds_t count = sizeof probes / sizeof *probes;
    BOOL ready = NO;
    while (!ready && (probes[0].fd >= 0 || probes[1].fd >= 0)) {
        NSTimeInterval remaining = until - NSProcessInfo.processInfo.systemUptime;
        int events = remaining > 0 ? poll(probes, count, (int)ceil(remaining * 1000)) : 0;
        if (events < 0 && errno == EINTR) continue;
        if (events < 0) break;
        for (nfds_t i = 0; i < count; i++) {
            struct pollfd *probe = &probes[i];
            if (probe->fd < 0 || (events > 0 && !probe->revents)) continue;
            BOOL connected = probe->events == POLLIN;
            if ((connected || (events > 0 && (probe->revents & POLLOUT))) && StillConnected(probe->fd)) {
                if (connected) {
                    ready = YES;
                    break;
                }
                // A full listen queue can complete the handshake and then reset on macOS 27.
                // Keep watching both sockets until data, a clean close, or the shared deadline.
                probe->events = POLLIN;
                continue;
            }
            close(probe->fd);
            probe->fd = -1;
        }
        if (events == 0) break;
    }
    for (nfds_t i = 0; i < count; i++) {
        if (probes[i].fd >= 0) close(probes[i].fd);
    }
    return ready;
}
