#import <Foundation/Foundation.h>

/// Whether a TCP port can bind on both address families. For a restart, allow reuse of addresses left by closed connections.
BOOL MMTCPPortAvailable(NSInteger port, BOOL reuseAddress);
