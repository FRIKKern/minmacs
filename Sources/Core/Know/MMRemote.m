// MMRemoteHosts. See MMRemote.h. New code for serving: when this Mac is reachable as a remote machine.
// A row says how to find the server process, when it is available and what an attached session looks like:
//   server     { names, path_contains?, args_word?, args_contain? }  the process, by p_comm and, for our own
//              processes, by args. A row that needs args never matches a process whose args cannot be read.
//   available  [ { when: running | established | listening | launchd | attached, ... } ]  any one is enough
//   attached   [ { children: [names] } | { processes: { names, ... }, parent: "launchd" } ]  each match is a session
#import "Core/Know/MMRemote.h"
#import "Core/Store/MMStore.h"
#import <mach-o/dyld.h>
#import <os/lock.h>
#import <sys/stat.h>

static const NSUInteger kComm = 16;   // MAXCOMLEN: p_comm holds at most 16 characters

static NSString *Comm(NSString *name) { return name.length > kComm ? [name substringToIndex:kComm] : name; }

#pragma mark - Rows

@interface MMRemoteRow ()
@property (readwrite, copy) NSString *hostID, *name, *kind;
@property (readwrite) NSDictionary *json;
@end

static BOOL Strings(id a) {
    if (![a isKindOfClass:NSArray.class] || ![a count]) return NO;
    for (id x in a) if (![x isKindOfClass:NSString.class] || ![x length]) return NO;
    return YES;
}

/// A process match: names, and the optional path_contains, args_word and args_contain strings.
static NSString *MatchWhy(id m) {
    if (![m isKindOfClass:NSDictionary.class]) return @"a match is not an object";
    if (!Strings(m[@"names"])) return @"a match has no names";
    for (NSString *k in @[@"path_contains", @"args_word", @"args_contain"])
        if (m[k] && (![m[k] isKindOfClass:NSString.class] || ![m[k] length])) return [k stringByAppendingString:@" is not a string"];
    return nil;
}

/// YES for a JSON integer that can be a port: an NSNumber, not a boolean or a fraction. Established compares ports as numbers.
static BOOL IsPort(id n) {
    if (![n isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) return NO;
    double d = [n doubleValue];
    return d >= 0 && d <= 65535 && d == floor(d);
}

@implementation MMRemoteRow
+ (instancetype)rowFrom:(NSDictionary *)j why:(NSString **)why {
    NSString *problem = nil;
    NSArray *kinds = @[@"relay", @"listener", @"screen", @"tunnel", @"app"];
    NSArray *whens = @[@"running", @"established", @"listening", @"launchd", @"attached"];
    if (![j isKindOfClass:NSDictionary.class]) problem = @"not an object";
    else if (![j[@"id"] isKindOfClass:NSString.class] || ![j[@"id"] length]) problem = @"no id";
    else if (![j[@"name"] isKindOfClass:NSString.class] || ![j[@"name"] length]) problem = @"no name";
    else if (![kinds containsObject:j[@"kind"] ?: @""]) problem = @"kind is not relay, listener, screen, tunnel or app";
    else if (j[@"server"] && (problem = MatchWhy(j[@"server"]))) {}
    else if (![j[@"available"] isKindOfClass:NSArray.class] || ![j[@"available"] count]) problem = @"no available list";
    if (!problem) for (NSDictionary *a in j[@"available"]) {
        NSString *when = [a isKindOfClass:NSDictionary.class] ? a[@"when"] : nil;
        if (![whens containsObject:when ?: @""]) { problem = @"an available entry has no known when"; break; }
        BOOL needsServer = [@[@"running", @"established", @"listening"] containsObject:when] && !a[@"match"];
        if (needsServer && !j[@"server"]) { problem = [when stringByAppendingString:@" needs a server or a match"]; break; }
        if (a[@"match"] && (problem = MatchWhy(a[@"match"]))) break;
        if ([when isEqualToString:@"launchd"] && (![a[@"label"] isKindOfClass:NSString.class] || ![@[@"disabled", @"enabled"] containsObject:a[@"default"] ?: @""])) {
            problem = @"launchd needs a label and a default of disabled or enabled"; break;
        }
        if (a[@"remote_ports"] && ![a[@"remote_ports"] isKindOfClass:NSArray.class]) { problem = @"remote_ports is not a list"; break; }
        for (id port in a[@"remote_ports"]) if (!IsPort(port)) { problem = @"remote_ports holds a non-number"; break; }
        if (problem) break;
    }
    if (!problem && j[@"attached"]) {
        if (![j[@"attached"] isKindOfClass:NSArray.class]) problem = @"attached is not a list";
        else for (NSDictionary *a in j[@"attached"]) {
            if (![a isKindOfClass:NSDictionary.class]) { problem = @"an attached entry is not an object"; break; }
            if (a[@"children"]) { if (!Strings(a[@"children"]) || !j[@"server"]) { problem = @"children needs names and a server"; break; } }
            else if ((problem = MatchWhy(a[@"processes"]))) break;
            if (a[@"parent"] && ![a[@"parent"] isEqual:@"launchd"]) { problem = @"parent is only launchd"; break; }
        }
    }
    if (problem) { if (why) *why = problem; return nil; }
    MMRemoteRow *r = [self new];
    r.hostID = j[@"id"]; r.name = j[@"name"]; r.kind = j[@"kind"]; r.json = j;
    return r;
}
@end

#pragma mark - Hosts

@interface MMRemoteHost ()
@property (readwrite) MMRemoteRow *row;
@property (readwrite, copy) NSString *hostID, *name, *how, *sessionWhat;
@property (readwrite) MMProcKey key;
@property (readwrite) BOOL available;
@property (readwrite) NSArray<NSValue *> *sessions;
@end
@implementation MMRemoteHost
- (NSInteger)attached { return (NSInteger)self.sessions.count; }
@end

/// YES when p matches m. Args are read only once the name matched, and only when m asks for them.
static BOOL Matches(MMSample *s, MMProc *p, NSDictionary *m, NSSet<NSString *> *names) {
    if (![names containsObject:p.name ?: @""]) return NO;
    NSString *path = m[@"path_contains"], *word = m[@"args_word"], *contain = m[@"args_contain"];
    if (!path && !word && !contain) return YES;
    NSArray<NSString *> *args = [s argsOf:p.pid];
    if (!args.count) return NO;
    if (path && ![args[0] containsString:path]) return NO;
    if (word && ![args containsObject:word]) return NO;
    if (contain && ![[args componentsJoinedByString:@" "] containsString:contain]) return NO;
    return YES;
}

static NSSet<NSString *> *NamesOf(NSDictionary *m) {
    NSMutableSet *set = [NSMutableSet new];
    for (NSString *n in m[@"names"]) [set addObject:Comm(n)];
    return set;
}

/// The pids in s that match m, sorted.
static NSArray<NSNumber *> *Find(MMSample *s, NSArray<NSNumber *> *sorted, NSDictionary *m) {
    NSSet *names = NamesOf(m);
    NSMutableArray *out = [NSMutableArray new];
    for (NSNumber *pid in sorted) if (Matches(s, s.procs[pid], m, names)) [out addObject:pid];
    return out;
}

static BOOL Established(MMSample *s, NSArray<NSNumber *> *pids, NSArray *ports, BOOL listen) {
    for (NSNumber *pid in pids)
        for (NSValue *v in [s socketsOf:pid.intValue]) {
            MMSocket k; [v getValue:&k];
            if (listen) { if (k.state == MMSocketListen) return YES; continue; }
            if (k.state != MMSocketEstablished) continue;
            if (!ports.count || [ports containsObject:@(k.remotePort)]) return YES;
        }
    return NO;
}

static NSString *How(NSDictionary *a, MMRemoteRow *row) {
    if ([a[@"how"] isKindOfClass:NSString.class]) return a[@"how"];
    NSString *when = a[@"when"];
    if ([when isEqualToString:@"established"]) return @"connected to its relay";
    if ([when isEqualToString:@"listening"]) return @"listening";
    if ([when isEqualToString:@"launchd"]) return [row.name stringByAppendingString:@" is on"];
    if ([when isEqualToString:@"attached"]) return @"a session is open";
    return @"running";
}

@implementation MMRemoteHosts {
    NSArray<MMRemoteRow *> *_rows;
    NSArray<NSString *> *_rejected;
}

+ (instancetype)shared {
    static MMRemoteHosts *h; static dispatch_once_t once;
    dispatch_once(&once, ^{ h = [[MMRemoteHosts alloc] initWithRowDirectories:[self defaultRowDirectories]]; });
    return h;
}

+ (NSArray<NSString *> *)defaultRowDirectories {
    NSMutableArray *dirs = [NSMutableArray new];
    char buf[PATH_MAX]; uint32_t size = sizeof buf; char real[PATH_MAX];
    if (_NSGetExecutablePath(buf, &size) == 0 && realpath(buf, real)) {
        NSString *contents = [@(real).stringByDeletingLastPathComponent stringByDeletingLastPathComponent];
        [dirs addObject:[contents stringByAppendingPathComponent:@"Resources/registry/remote"]];
    }
    [dirs addObject:[MMSupportDir() stringByAppendingPathComponent:@"registry/remote"]];   // the user's rows win
    return dirs;
}

- (instancetype)initWithRowDirectories:(NSArray<NSString *> *)dirs {
    if ((self = [super init])) {
        NSMutableArray<MMRemoteRow *> *rows = [NSMutableArray new];
        NSMutableArray *rejected = [NSMutableArray new];
        for (NSString *dir in dirs) {
            NSArray *files = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
            for (NSString *f in files) {
                if (![f.pathExtension isEqualToString:@"json"]) continue;
                NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
                id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                NSString *why = nil;
                MMRemoteRow *r = [MMRemoteRow rowFrom:j why:&why];
                if (!r) { [rejected addObject:[NSString stringWithFormat:@"%@: %@", f, why ?: @"not JSON"]]; continue; }
                NSUInteger i = [rows indexOfObjectPassingTest:^BOOL(MMRemoteRow *x, NSUInteger n, BOOL *stop) { return [x.hostID isEqualToString:r.hostID]; }];
                if (i == NSNotFound) [rows addObject:r]; else rows[i] = r;
            }
        }
        _rows = rows; _rejected = rejected;
    }
    return self;
}

- (NSArray<MMRemoteRow *> *)rows { return _rows; }
- (NSArray<NSString *> *)rejected { return _rejected; }

- (NSArray<MMRemoteHost *> *)hostsIn:(MMSample *)s { return [self hostsIn:s disabled:MMLaunchdDisabled()]; }

- (NSArray<MMRemoteHost *> *)hostsIn:(MMSample *)s disabled:(NSDictionary<NSString *, NSNumber *> *)disabled {
    if (!s || !_rows.count) return @[];
    // Only the names some row asks for are looked at, so a pass over every process is one set lookup each.
    NSMutableSet *wanted = [NSMutableSet new];
    for (MMRemoteRow *r in _rows) {
        NSDictionary *j = r.json;
        if (j[@"server"]) [wanted unionSet:NamesOf(j[@"server"])];
        for (NSDictionary *a in j[@"available"]) if (a[@"match"]) [wanted unionSet:NamesOf(a[@"match"])];
        for (NSDictionary *a in j[@"attached"]) if (a[@"processes"]) [wanted unionSet:NamesOf(a[@"processes"])];
    }
    NSMutableArray<NSNumber *> *candidates = [NSMutableArray new];
    [s.procs enumerateKeysAndObjectsUsingBlock:^(NSNumber *pid, MMProc *p, BOOL *stop) {
        if ([wanted containsObject:p.name ?: @""]) [candidates addObject:pid];
    }];
    [candidates sortUsingSelector:@selector(compare:)];

    NSMutableArray<MMRemoteHost *> *out = [NSMutableArray new];
    for (MMRemoteRow *r in _rows) {
        NSDictionary *j = r.json;
        NSArray<NSNumber *> *servers = j[@"server"] ? Find(s, candidates, j[@"server"]) : @[];
        if (j[@"server"] && !servers.count) continue;
        // Sessions first, since "attached" is one way to be available.
        NSMutableArray<NSNumber *> *sessions = [NSMutableArray new];
        for (NSDictionary *a in j[@"attached"]) {
            if (a[@"children"]) {
                NSMutableSet *names = [NSMutableSet new];
                for (NSString *n in a[@"children"]) [names addObject:Comm(n)];
                for (NSNumber *srv in servers)
                    for (NSNumber *k in [s childrenOf:srv.intValue])
                        if ([names containsObject:[s proc:k.intValue].name ?: @""] && ![sessions containsObject:k]) [sessions addObject:k];
            } else {
                for (NSNumber *k in Find(s, candidates, a[@"processes"])) {
                    if ([a[@"parent"] isEqual:@"launchd"] && [s proc:k.intValue].ppid != 1) continue;
                    if (![servers containsObject:k] && ![sessions containsObject:k]) [sessions addObject:k];
                }
            }
        }
        [sessions sortUsingSelector:@selector(compare:)];
        BOOL available = NO; NSString *how = nil;
        for (NSDictionary *a in j[@"available"]) {
            NSString *when = a[@"when"];
            NSArray *pids = a[@"match"] ? Find(s, candidates, a[@"match"]) : servers;
            if ([when isEqualToString:@"running"]) available = pids.count > 0;
            else if ([when isEqualToString:@"established"]) available = Established(s, pids, a[@"remote_ports"], NO);
            else if ([when isEqualToString:@"listening"]) available = Established(s, pids, nil, YES);
            else if ([when isEqualToString:@"attached"]) available = sessions.count > 0;
            else if ([when isEqualToString:@"launchd"]) {
                NSNumber *off = disabled[a[@"label"]];
                available = off ? !off.boolValue : [a[@"default"] isEqualToString:@"enabled"];
            }
            if (available) { how = How(a, r); break; }
        }
        if (!servers.count && !available && !sessions.count) continue;
        // A row that is reachable only while a session is open, such as Tailscale SSH, says nothing without one.
        BOOL onlyAttached = YES;
        for (NSDictionary *a in j[@"available"]) onlyAttached = onlyAttached && [a[@"when"] isEqualToString:@"attached"];
        if (onlyAttached && !sessions.count) continue;
        MMRemoteHost *h = [MMRemoteHost new];
        h.row = r; h.hostID = r.hostID; h.name = r.name; h.available = available || sessions.count > 0;
        h.how = how ?: (sessions.count ? @"a session is open" : @"running, not reachable now");
        MMProc *srv = servers.count ? [s proc:servers[0].intValue] : nil;
        h.key = srv ? srv.key : (MMProcKey){ 0, 0 };
        NSMutableArray *keys = [NSMutableArray new];
        for (NSNumber *k in sessions) {
            MMProc *p = [s proc:k.intValue];
            if (!p) continue;
            MMProcKey pk = p.key;
            [keys addObject:[NSValue valueWithBytes:&pk objCType:@encode(MMProcKey)]];
        }
        h.sessions = keys;
        if (sessions.count) {
            NSArray *kids = [s childrenOf:sessions[0].intValue];
            NSString *what = kids.count ? [s proc:[kids[0] intValue]].name : nil;
            if ([what hasPrefix:@"-"]) what = [what substringFromIndex:1];
            h.sessionWhat = what.length ? what : nil;
        }
        [out addObject:h];
    }
    return out;
}

@end

#pragma mark - launchd

NSDictionary<NSString *, NSNumber *> *MMLaunchdDisabledFrom(NSArray<NSString *> *paths) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (NSString *p in paths) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:p];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        [d enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
            if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSNumber.class]) out[k] = @([v boolValue]);
        }];
    }
    return out;
}

NSDictionary<NSString *, NSNumber *> *MMLaunchdDisabled(void) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSDictionary *last; static struct timespec mtime; static off_t size = -1;
    NSString *path = @"/private/var/db/com.apple.xpc.launchd/disabled.plist";
    struct stat st;
    BOOL have = stat(path.fileSystemRepresentation, &st) == 0;
    os_unfair_lock_lock(&lock);
    NSDictionary *d = last;
    BOOL same = d && have && st.st_size == size && st.st_mtimespec.tv_sec == mtime.tv_sec && st.st_mtimespec.tv_nsec == mtime.tv_nsec;
    if (!have) { d = @{}; last = d; size = -1; }
    else if (!same) {
        d = MMLaunchdDisabledFrom(@[path]);
        last = d; size = st.st_size; mtime = st.st_mtimespec;
    }
    os_unfair_lock_unlock(&lock);
    return d ?: @{};
}
