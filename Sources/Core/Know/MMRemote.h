// Remote hosts: the servers that make this Mac reachable from another machine, such as Rex Server, Remote Login or
// Screen Sharing, and the client sessions attached to them now. Rows are data, registry/remote/*.json, as the agent
// registry's are. registry/remote-schema.json describes the fields, and registry/remote/README.md says how each row
// is told. The detector reads one Senses sample and launchd's own override files, never runs a process, and is cheap
// enough for every rebuild: names are compared to a set, and args are read only for a process whose name matched.
#import <Foundation/Foundation.h>
#import "Core/Senses/MMSenses.h"

/// One row of registry/remote/*.json.
@interface MMRemoteRow : NSObject
@property (readonly, copy) NSString *hostID, *name;     // "rex", "Rex Server"
@property (readonly, copy) NSString *kind;              // relay, listener, screen, tunnel or app
@property (readonly) NSDictionary *json;                // the whole row
/// The row from a dictionary, or nil with the reason in why when a field is missing or of the wrong kind.
+ (instancetype)rowFrom:(NSDictionary *)json why:(NSString **)why;
@end

/// One remote host this Mac serves through now: its server runs, or launchd listens for it.
@interface MMRemoteHost : NSObject
@property (readonly) MMRemoteRow *row;
@property (readonly, copy) NSString *hostID, *name;
/// The server process, or { 0, 0 } when launchd itself listens for it, as for Remote Login and Screen Sharing.
@property (readonly) MMProcKey key;
/// YES when a client could reach the Mac through it now: its relay connection is up, its port listens, or launchd
/// has it on. NO when the server runs but cannot be reached, as with no relay connection.
@property (readonly) BOOL available;
@property (readonly, copy) NSString *how;               // "connected to its relay", "Remote Login is on"
/// The client sessions live now, by their processes, such as the login children of Rex Server.
@property (readonly) NSArray<NSValue *> *sessions;      // MMProcKey values
/// What runs in the first session, from the sample alone: the name of its first child, such as "zsh". nil when none.
@property (readonly, copy) NSString *sessionWhat;
@property (readonly) NSInteger attached;                // sessions.count
@end

/// The loaded rows and the detector.
@interface MMRemoteHosts : NSObject
+ (instancetype)shared;                                 // bundled rows, then the user's in the support folder
+ (NSArray<NSString *> *)defaultRowDirectories;
/// Rows from each folder in turn. A later row with the same id replaces an earlier one. For tests.
- (instancetype)initWithRowDirectories:(NSArray<NSString *> *)dirs;
@property (readonly) NSArray<MMRemoteRow *> *rows;
@property (readonly) NSArray<NSString *> *rejected;     // "file: why" for each row that did not load
/// Every host in s, in row order, with launchd's overrides read from MMLaunchdDisabled.
- (NSArray<MMRemoteHost *> *)hostsIn:(MMSample *)s;
/// The same with launchd's overrides given, label to disabled, for tests.
- (NSArray<MMRemoteHost *> *)hostsIn:(MMSample *)s disabled:(NSDictionary<NSString *, NSNumber *> *)disabled;
@end

/// launchd's overrides of the system domain: label to YES when disabled, from
/// /private/var/db/com.apple.xpc.launchd/disabled.plist, which any user may read. The file is read again only when its
/// modification time or size changed, so a call costs one stat. Safe from any queue.
NSDictionary<NSString *, NSNumber *> *MMLaunchdDisabled(void);
/// The same from the given files, read now, later files winning. For tests.
NSDictionary<NSString *, NSNumber *> *MMLaunchdDisabledFrom(NSArray<NSString *> *paths);
