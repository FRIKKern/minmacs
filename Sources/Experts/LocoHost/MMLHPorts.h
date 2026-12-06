// LocoHost's ports: who answers on a loopback port, which port is free, and when a port is ready.
// Split out of MMLHCLI.m. Each call probes the port itself with a connect or a bind, so only a verb calls these.
#import <Foundation/Foundation.h>

/// Anything answers a TCP connect on 127.0.0.1 or ::1.
BOOL MMLHListening(NSInteger port);
/// Nothing listens on port, and it binds on every address.
BOOL MMLHPortFree(NSInteger port);
/// The first free port from start up to 65535 that holds does not name, or 0 when there is none.
/// holds maps a port to what keeps it, such as a stopped server MinMacs can still start again on it, so that port is
/// never handed out. *skipped gets the holds passed over on the way, in port order.
NSInteger MMLHFreePort(NSInteger start, NSDictionary<NSNumber *, id> *holds, NSArray **skipped);
/// Waits up to timeout seconds until port accepts a connection, and with http until a GET of / answers below 500.
/// *status gets the HTTP status, 0 without http, and *seconds how long it waited. NO when it timed out.
BOOL MMLHWaitReady(NSInteger port, BOOL http, double timeout, NSInteger *status, double *seconds);
