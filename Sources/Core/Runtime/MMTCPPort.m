#import "Core/Runtime/MMTCPPort.h"
#import <errno.h>
#import <fcntl.h>
#import <arpa/inet.h>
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

static BOOL Holds(NSArray<NSDictionary *> *owned, int family, NSString *address) {
    for (NSDictionary *endpoint in owned)
        if ([endpoint[@"family"] intValue] == family && [endpoint[@"address"] isEqual:address]) return YES;
    return NO;
}

static NSString *AddressText(int family, const void *address) {
    char text[INET6_ADDRSTRLEN];
    return inet_ntop(family, address, text, sizeof text) ? @(text) : nil;
}

static NSString *EndpointText(int family, NSString *address, uint16_t port) {
    return [NSString stringWithFormat:family == AF_INET6 ? @"[%@]:%u" : @"%@:%u", address, port];
}

/// With reuse, a bind fails as in use only on an exact address that a listener or another unconnected socket holds.
/// Connections, also those in TIME_WAIT, never count.
static BOOL HeldExactly(const struct sockaddr *address) { return BindError(address, YES) == EADDRINUSE; }

NSString *MMTCPForeignListener(uint16_t port, NSArray<NSDictionary *> *owned, BOOL portOnly) {
    uint16_t networkPort = htons(port);
    struct sockaddr_in loopback4 = {
        .sin_len = sizeof loopback4, .sin_family = AF_INET, .sin_port = networkPort, .sin_addr.s_addr = htonl(INADDR_LOOPBACK),
    }, any4 = { .sin_len = sizeof any4, .sin_family = AF_INET, .sin_port = networkPort };
    struct sockaddr_in6 loopback6 = {
        .sin6_len = sizeof loopback6, .sin6_family = AF_INET6, .sin6_port = networkPort, .sin6_addr = IN6ADDR_LOOPBACK_INIT,
    }, any6 = { .sin6_len = sizeof any6, .sin6_family = AF_INET6, .sin6_port = networkPort };
    const struct { int family; NSString *any, *loopback; const struct sockaddr *anyAddress, *loopbackAddress; } families[] = {
        { AF_INET, @"0.0.0.0", @"127.0.0.1", (const struct sockaddr *)&any4, (const struct sockaddr *)&loopback4 },
        { AF_INET6, @"::", @"::1", (const struct sockaddr *)&any6, (const struct sockaddr *)&loopback6 },
    };
    // Without the address list, loopback, which local clients use, is still checked.
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) interfaces = NULL;
    NSString *found = nil;
    for (size_t f = 0; f < sizeof families / sizeof *families && !found; f++) {
        int family = families[f].family;
        if (!Holds(owned, family, families[f].any)) {
            // A port-only record does not say which family its clients used. Loopback must not reach someone else.
            if (portOnly && !Holds(owned, family, families[f].loopback)) {
                if (HeldExactly(families[f].loopbackAddress)) found = EndpointText(family, families[f].loopback, port);
                else if (HeldExactly(families[f].anyAddress)) found = EndpointText(family, families[f].any, port);
            }
            continue;
        }
        // A wildcard listener serves every address that no one holds more specifically.
        if (!Holds(owned, family, families[f].loopback) && HeldExactly(families[f].loopbackAddress))
            found = EndpointText(family, families[f].loopback, port);
        for (const struct ifaddrs *link = interfaces; link && !found; link = link->ifa_next) {
            const struct sockaddr *address = link->ifa_addr;
            if (!address || address->sa_family != family) continue;
            const void *bytes;
            struct sockaddr_storage local;
            if (family == AF_INET) {
                struct sockaddr_in *in = (struct sockaddr_in *)memcpy(&local, address, sizeof(struct sockaddr_in));
                in->sin_port = networkPort;
                bytes = &in->sin_addr;
            } else {
                struct sockaddr_in6 *in6 = (struct sockaddr_in6 *)memcpy(&local, address, sizeof(struct sockaddr_in6));
                in6->sin6_port = networkPort;
                bytes = &in6->sin6_addr;
            }
            NSString *text = AddressText(family, bytes);
            if (text && !Holds(owned, family, text) && HeldExactly((const struct sockaddr *)&local))
                found = EndpointText(family, text, port);
        }
    }
    if (interfaces) freeifaddrs(interfaces);
    return found;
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
