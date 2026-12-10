#import <Foundation/Foundation.h>

/// Whether a TCP port can bind on both address families. For a restart, allow reuse of addresses left by closed connections.
BOOL MMTCPPortAvailable(NSInteger port, BOOL reuseAddress);

/// Confirms a finished TCP connect after waiting up to 50 ms for a reset, within a systemUptime deadline.
/// A peer that sends data or closes cleanly during the wait still counts.
BOOL MMTCPStillConnected(int fd, NSTimeInterval deadline);
