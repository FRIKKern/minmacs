#import <Foundation/Foundation.h>

/// Whether a TCP port can bind on both address families. For a restart, allow reuse of addresses left by closed connections.
BOOL MMTCPPortAvailable(NSInteger port, BOOL reuseAddress);

/// A local address where a socket outside owned holds port and would take clients the owned listeners serve, as
/// "127.0.0.1:3000" or "[::1]:3000", or nil when there is none. owned lists {family, address, port} listeners.
/// A wildcard listener is shadowed by any more specific bind on one of this Mac's addresses. When portOnly is set,
/// the clients' family is not known, so a family the owned listeners do not serve on loopback must be free there too.
NSString *MMTCPForeignListener(uint16_t port, NSArray<NSDictionary *> *owned, BOOL portOnly);

/// Probes both loopback addresses in one 50 ms window, capped by a systemUptime deadline.
/// A connection that sends data or closes cleanly can count as ready sooner.
BOOL MMTCPLoopbackListening(uint16_t port, NSTimeInterval deadline);
