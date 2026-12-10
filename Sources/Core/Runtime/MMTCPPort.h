#import <Foundation/Foundation.h>

/// Whether a TCP port can bind on both address families. For a restart, allow reuse of addresses left by closed connections.
BOOL MMTCPPortAvailable(NSInteger port, BOOL reuseAddress);

/// Probes both loopback addresses in one 50 ms window, capped by a systemUptime deadline.
/// A connection that sends data or closes cleanly can count as ready sooner.
BOOL MMTCPLoopbackListening(uint16_t port, NSTimeInterval deadline);
