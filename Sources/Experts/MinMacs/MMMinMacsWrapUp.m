// Wrap Up, issue #27: MinMacs's parts are the helpers a finished workstream left behind, and its localhost tabs.
// A helper is a process of the person's whose parent exited, so launchd adopted it, whose folder is inside the
// worktree, that listens on no port and is no shell and no agent. A headless browser or a file watcher left by a test
// run is one. Read from the shared sample in the snapshot. A server is LocoHost's part, and a process with a live
// parent, such as one in a terminal, is no leftover, so it keeps the worktree.
// A localhost tab is a tab on localhost, 127.0.0.1 or ::1 at a port one of the plan's server parts stops. Tabs are read
// through the tab bridge only: at once where the caller may wait, else in the background on
// no.guerrilla.minmacs.minmacs.tabs, and there only when the bridge says no prompt would show.
#import "Experts/MinMacs/MMMinMacs.h"
#import "Core/Runtime/MMTCPPort.h"
#import "UI/MMFormat.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static NSString *const kExpert = @"minmacs";
static const NSTimeInterval kGrace = 5;

static BOOL Within(NSString *path, NSString *folder) {
    if (!path.length || !folder.length) return NO;
    return [path isEqualToString:folder] || [path hasPrefix:[folder stringByAppendingString:@"/"]];
}

static NSString *Quoted(NSArray<NSString *> *argv) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *a in argv) {
        BOOL plain = a.length && [a rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\n\"'\\$`*?&|;<>()#~{}[]!"]].location == NSNotFound;
        [parts addObject:plain ? a : [NSString stringWithFormat:@"'%@'", [a stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]];
    }
    return [parts componentsJoinedByString:@" "];
}

static NSValue *Box(MMProcKey k) { return [NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]; }

/// YES for a shell, a terminal multiplexer or git: what a person works in, never a leftover.
static BOOL NeverAHelper(NSString *name) {
    static NSSet *names; static dispatch_once_t once;
    dispatch_once(&once, ^{ names = [NSSet setWithArray:@[@"zsh", @"-zsh", @"bash", @"-bash", @"sh", @"fish", @"login", @"tmux", @"screen", @"git", @"ssh"]]; });
    return !name.length || [names containsObject:name];
}

/// Why pid is not a helper of folder in this sample, or nil when it is.
static NSString *NotAHelper(MMSample *s, MMProc *p, NSString *folder, NSSet<NSNumber *> *agentPids) {
    if (p.pid <= 1 || p.pid == getpid() || p.uid != getuid()) return @"not one of yours";
    if (p.ppid != 1) return @"its parent still runs";
    if (NeverAHelper(p.name)) return @"a shell or a tool you work in";
    if ([agentPids containsObject:@(p.pid)]) return @"an agent";
    if (!Within([s cwdOf:p.pid], folder)) return @"it runs outside the worktree";
    for (NSValue *v in [s socketsOf:p.pid]) { MMSocket k; [v getValue:&k size:sizeof k]; if (k.state == MMSocketListen) return @"a server"; }
    return nil;
}

NSString *MMMinMacsHelperName(NSString *process, NSArray<NSString *> *args) {
    static NSSet *interpreters, *exts; static dispatch_once_t once;
    dispatch_once(&once, ^{
        interpreters = [NSSet setWithArray:@[@"node", @"python", @"python3", @"ruby", @"bun", @"deno", @"perl"]];
        exts = [NSSet setWithArray:@[@"js", @"mjs", @"cjs", @"ts", @"mts", @"cts", @"jsx", @"tsx", @"py", @"rb", @"pl"]];
    });
    NSString *name = process.length ? process : @"helper", *program = name.lowercaseString;
    if (![interpreters containsObject:program]) return name;
    NSString *script = nil;
    for (NSUInteger i = 1; i < args.count && !script; i++) {
        NSString *a = args[i];
        if (!a.length || [a hasPrefix:@"-"]) continue;
        if (([program isEqualToString:@"bun"] || [program isEqualToString:@"deno"]) && [a isEqualToString:@"run"]) continue;
        script = a;
    }
    NSString *base = script.lastPathComponent;
    if (!base.length || [base isEqualToString:@"/"]) return name;
    if ([exts containsObject:base.pathExtension.lowercaseString]) base = base.stringByDeletingPathExtension;
    if ([@[@"index", @"cli", @"main"] containsObject:base]) {
        NSArray<NSString *> *c = script.pathComponents;
        NSUInteger at = NSNotFound;
        for (NSUInteger i = c.count; i-- > 0;) if ([c[i] isEqualToString:@"node_modules"]) { at = i; break; }
        if (at != NSNotFound && at + 2 < c.count) {
            base = c[at + 1];
            if ([base hasPrefix:@"@"] && at + 3 < c.count) base = [base stringByAppendingFormat:@"/%@", c[at + 2]];
        }
    }
    return base.length ? base : name;
}

NSArray<NSString *> *MMMinMacsHelperKeys(NSString *worktree, NSArray<NSString *> *names) {
    NSSet *reserved = [NSSet setWithArray:names];
    NSMutableDictionary<NSString *, NSNumber *> *seen = [NSMutableDictionary new];
    NSMutableArray *keys = [NSMutableArray new];
    for (NSString *n in names) {
        NSUInteger k = [seen[n] unsignedIntegerValue];
        NSString *name = n;
        do {
            if (++k > 1) name = [NSString stringWithFormat:@"%@#%lu", n, (unsigned long)k];
        } while (k > 1 && [reserved containsObject:name]);
        seen[n] = @(k);
        [keys addObject:[NSString stringWithFormat:@"%@#%@", worktree, name]];
    }
    return keys;
}

static NSSet<NSNumber *> *AgentPids(MMFacts *facts) {
    NSMutableSet *out = [NSMutableSet new];
    for (MMAgent *a in facts.agents) { [out addObject:@(a.key.pid)]; for (MMAgent *h in a.hosted) [out addObject:@(h.key.pid)]; }
    return out;
}

#pragma mark - The policy

/// On fresh facts: the same process still runs, still in the worktree, and is still a leftover.
@interface MMMMHelperKeeps : NSObject <MMExpertPolicy>
@end
@implementation MMMMHelperKeeps
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    NSNumber *pid = f.facts[@"pid"], *start = f.facts[@"start"];
    MMProc *p = [facts.sample proc:pid.intValue];
    if (!p || p.startSec != start.unsignedLongLongValue) return @"cannot verify: it exited or its pid was reused";
    NSString *why = NotAHelper(facts.sample, p, f.facts[@"worktree"], AgentPids(facts));
    return why ? [@"no longer a leftover: " stringByAppendingString:why] : nil;
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

static id<MMExpertPolicy> HelperPolicy(void) {
    static MMMMHelperKeeps *p; static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [MMMMHelperKeeps new]; });
    return p;
}

#pragma mark - The action

/// Stops one helper and what it started through Core's MMStop, its first request only, after MMStop checks pid and start time.
/// The record keeps its command line and folder, so restore starts it again.
@interface MMMMHelperStop : NSObject <MMAction>
@property (strong) MMFinding *finding;
@end
@implementation MMMMHelperStop
- (NSString *)kind { return @"stop"; }
- (MMProcKey)root { MMProcKey k = { [self.finding.facts[@"pid"] intValue], [self.finding.facts[@"start"] unsignedLongLongValue] }; return k; }
- (NSString *)recheck { return MMProcAlive(self.root) ? nil : @"it has already exited"; }
- (NSString *)command { NSArray *a = self.finding.facts[@"args"]; return a.count ? Quoted(a) : nil; }
- (NSString *)dryRun {
    NSString *cmd = self.command;
    return [NSString stringWithFormat:@"would stop %@, pid %@, and wait %.0f seconds for it to end.%@", self.finding.facts[@"name"], self.finding.facts[@"pid"], kGrace,
            cmd ? [@" Restore starts it again with: " stringByAppendingString:cmd] : @" It has no command line to start it again."];
}
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    NSString *cmd = self.command;
    // PATH in the record makes restore run the command through /bin/sh, not a login shell.
    if (cmd) [MMUndo.shared note:record payload:@{@"restart": @{@"command": cmd, @"cwd": self.finding.facts[@"cwd"] ?: @"",
                                                                  @"env": @{@"PATH": @"/usr/bin:/bin:/usr/sbin:/sbin"}}}];
    // MMStop checks each pid and start time, signals each, then waits for all.
    (void)MMStop(self.finding.procs, MMStopTerm, kGrace);
    if (!MMProcAlive(self.root)) return YES;
    if (error) *error = @"it did not stop on the first request, so the worktree stays. Quit it yourself and try again";
    return NO;
}
@end


#pragma mark - Localhost tabs

static const NSTimeInterval kTabsFresh = 60;       // a background read is used this long
static const NSTimeInterval kPortWait = 15;        // restore waits this long for the servers to listen again

/// One read of one browser instance's tabs.
@interface MMMMTabRead : NSObject
@property NSTimeInterval at;
@property (copy) NSArray<MMMinMacsTab *> *tabs;
@end
@implementation MMMMTabRead
@end

static NSMutableDictionary<NSString *, MMMMTabRead *> *TabReads(void) {
    static NSMutableDictionary *d; static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [NSMutableDictionary new]; });
    return d;
}
static NSMutableSet<NSString *> *TabReadsQueued(void) {
    static NSMutableSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSMutableSet new]; });
    return s;
}

/// NO on main and on the graph queue, which must never wait on an Apple event.
static BOOL MayWaitHere(void) {
    if (NSThread.isMainThread) return NO;
    const char *label = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    return !(label && !strcmp(label, "no.guerrilla.minmacs.core.graph"));
}

static MMMMTabRead *ReadTabs(MMProcKey key, NSString *bid) {
    MMMMTabRead *r = [MMMMTabRead new];
    r.at = NSProcessInfo.processInfo.systemUptime;
    NSArray *tabs = MMProcAlive(key) ? [MMMinMacsTabBridgeNow() tabsOf:key.pid bundleID:bid error:NULL] : nil;
    r.tabs = tabs && MMProcAlive(key) ? tabs : @[];
    return r;
}

static BOOL CanMatchTab(MMMinMacsTab *t) { return !t.privateWindow && t.url.length && t.windowID && t.tabID; }
static NSArray *TabKey(MMMinMacsTab *t) { return @[t.windowID, t.tabID, t.url]; }

static NSSet<NSArray *> *TabKeysOf(MMMMTabRead *r) {
    NSMutableSet *out = [NSMutableSet new];
    for (MMMinMacsTab *t in r.tabs) if (CanMatchTab(t)) [out addObject:TabKey(t)];
    return out;
}

static BOOL KeepRead(NSString *key, MMMMTabRead *r) {
    @synchronized (TabReads()) {
        MMMMTabRead *before = TabReads()[key];
        if (before && before.at > r.at) return NO;
        if (!before && TabReads().count >= 64) [TabReads() removeAllObjects];
        TabReads()[key] = r;
        NSSet *keys = TabKeysOf(r);
        return ![keys isEqualToSet:TabKeysOf(before)] || (keys.count && r.at - before.at >= kTabsFresh);
    }
}

/// The tabs of one browser instance. wait YES reads now. wait NO returns the last read, and queues a read when that
/// is missing or older than a minute and the bridge says it can read with no prompt. A read that changed what is
/// open asks the graph for a rebuild, so the plan shows it.
static MMMMTabRead *TabsOf(MMProcKey k, NSString *bid, BOOL wait) {
    NSString *key = [NSString stringWithFormat:@"%@|%@", bid, MMProcKeyString(k)];
    if (wait) { MMMMTabRead *r = ReadTabs(k, bid); KeepRead(key, r); return r; }
    MMMMTabRead *have;
    @synchronized (TabReads()) { have = TabReads()[key]; }
    if (have && NSProcessInfo.processInfo.systemUptime - have.at < kTabsFresh) return have;
    @synchronized (TabReadsQueued()) {
        if ([TabReadsQueued() containsObject:key]) return nil;
        [TabReadsQueued() addObject:key];
    }
    dispatch_async(MMQueue(@"minmacs", @"tabs", QOS_CLASS_UTILITY), ^{
        id<MMMinMacsTabBridge> b = MMMinMacsTabBridgeNow();
        NSTimeInterval at = NSProcessInfo.processInfo.systemUptime;
        BOOL may = MMProcAlive(k) && [b respondsToSelector:@selector(mayReadWithoutAsking:bundleID:)] &&
                   [b mayReadWithoutAsking:k.pid bundleID:bid];
        MMMMTabRead *r;
        if (may) r = ReadTabs(k, bid);
        else { r = [MMMMTabRead new]; r.at = at; r.tabs = @[]; }
        BOOL changed = KeepRead(key, r);
        @synchronized (TabReadsQueued()) { [TabReadsQueued() removeObject:key]; }
        if (changed) [MMGraph.shared rebuild:@"minmacs localhost tabs"];
    });
    return nil;
}

/// The tabs on localhost, 127.0.0.1 or ::1 at one of ports, outside private windows.
static NSArray<MMMinMacsTab *> *LocalTabs(NSArray<MMMinMacsTab *> *tabs, NSSet<NSNumber *> *ports) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMMinMacsTab *t in tabs) {
        if (!CanMatchTab(t)) continue;
        if (!MMMinMacsIsLocalHost([NSURL URLWithString:t.url].host)) continue;
        NSInteger port = MMMinMacsPortOf(t.url);
        if (port && [ports containsObject:@(port)]) [out addObject:t];
    }
    return out;
}

/// Why the rules or an agent keep this browser's tabs, or nil. verdict is the rules' word for it.
static NSString *BrowserKept(NSString *name, NSString *verdict, NSString *agent) {
    if ([verdict isEqualToString:@"keep"]) return [name stringByAppendingString:@" is on your keep list, so its tabs stay"];
    if (![verdict isEqualToString:@"close"]) return [name stringByAppendingString:@" is on no list in your rules, so MinMacs never touches it"];
    if (agent.length) return [NSString stringWithFormat:@"%@ started %@ and is working", agent, name];
    return nil;
}

static NSString *TabsTitle(NSUInteger n, NSString *name) {
    return [NSString stringWithFormat:@"Close %lu localhost tab%@ in %@", (unsigned long)n, n == 1 ? @"" : @"s", name];
}

static NSString *PortWords(NSArray<NSNumber *> *ports) {
    NSMutableArray *w = [NSMutableArray new];
    for (NSNumber *p in ports) [w addObject:[@":" stringByAppendingString:p.stringValue]];
    if (w.count <= 1) return w.firstObject ?: @"";
    return [NSString stringWithFormat:@"%@ and %@", [[w subarrayWithRange:NSMakeRange(0, w.count - 1)] componentsJoinedByString:@", "], w.lastObject];
}

#pragma mark - The tabs policy

@interface MMMinMacsExpert (MMWrapUpLookup)
- (MMFinding *)appMatching:(NSString *)findingID instance:(NSString *)instance in:(MMFacts *)facts otherInstance:(BOOL *)other;
@end

/// On fresh facts: the browser is still on the close list and no working agent started it. A browser that quit
/// has nothing to close, so it does not keep the worktree.
@interface MMMMTabsKeeps : NSObject <MMExpertPolicy>
@end
@implementation MMMMTabsKeeps
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    NSString *bid = f.facts[@"bundleID"], *name = f.facts[@"name"] ?: bid;
    if (!bid.length) return @"cannot verify: the part names no browser";
    MMProcKey key = MMMinMacsProcKey(f.instanceKey);
    MMProc *p = [facts.sample proc:key.pid];
    if (!p || p.startSec != key.startSec) return nil;
    MMFinding *now = [MMMinMacsExpert.shared appMatching:[@"minmacs:app:" stringByAppendingString:bid]
                                              instance:f.instanceKey in:facts otherInstance:NULL];
    if (!now) return @"it is no longer running";
    return BrowserKept(name, now.facts[@"verdict"], now.facts[@"agent"]);
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

static id<MMExpertPolicy> TabsPolicy(void) {
    static MMMMTabsKeeps *p; static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [MMMMTabsKeeps new]; });
    return p;
}

#pragma mark - The tabs action

/// Closes the localhost tabs the plan read, in one browser instance, through the tab bridge. A tab whose URL changed
/// since is kept, both since the plan's read and since the read right before closing. The browser keeps running.
/// The record keeps the tabs that closed and how to open them again.
@interface MMMMTabsClose : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSSet<NSArray *> *plannedTabs;
@end
@implementation MMMMTabsClose
- (NSString *)kind { return @"tabs"; }
- (MMProcKey)key { return MMMinMacsProcKey(self.finding.instanceKey); }
/// Nothing here holds the worktree back: a browser that quit or tabs that closed leave nothing to do.
- (NSString *)recheck { return nil; }
- (NSString *)dryRun {
    NSArray *urls = self.finding.facts[@"urls"];
    return [NSString stringWithFormat:@"would close %@ in %@ on %@, and keep %@ running. Restore opens them again there.",
            MMPlural((NSInteger)urls.count, @"localhost tab"), self.finding.facts[@"name"], PortWords(self.finding.facts[@"ports"]), self.finding.facts[@"name"]];
}
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMFinding *f = self.finding;
    NSString *bid = f.facts[@"bundleID"];
    MMProcKey k = self.key;
    NSArray<NSString *> *planned = f.facts[@"urls"] ?: @[];
    if (!MMProcAlive(k)) { [MMUndo.shared note:record payload:@{@"tabs": @[], @"note": @"the browser quit, so no tab was closed"}]; return YES; }
    id<MMMinMacsTabBridge> bridge = MMMinMacsTabBridgeNow();
    NSString *err = nil;
    NSArray<MMMinMacsTab *> *tabs = [bridge tabsOf:k.pid bundleID:bid error:&err];
    // What cannot be read is kept: the tabs stay open, and the rest of the Wrap Up goes on.
    if (!tabs) { [MMUndo.shared note:record payload:@{@"tabs": @[], @"note": [@"no tab was closed: " stringByAppendingString:err ?: @"its tabs cannot be read"]}]; return YES; }
    NSMutableSet *left = [self.plannedTabs mutableCopy];
    NSMutableArray<MMMinMacsTab *> *targets = [NSMutableArray new];
    for (MMMinMacsTab *t in LocalTabs(tabs, [NSSet setWithArray:f.facts[@"ports"] ?: @[]])) {
        NSArray *key = TabKey(t);
        if (![left containsObject:key]) continue;   // opened or moved there since the plan read the tabs
        [left removeObject:key];
        [targets addObject:t];
    }
    NSArray<MMMinMacsTab *> *closed = targets.count && MMProcAlive(k) ? [bridge close:targets pid:k.pid bundleID:bid] : @[];
    NSMutableArray *rows = [NSMutableArray new], *urls = [NSMutableArray new];
    NSMutableOrderedSet *ports = [NSMutableOrderedSet new];
    for (MMMinMacsTab *t in closed) {
        [rows addObject:@{@"url": t.url ?: @"", @"host": t.host ?: @"", @"title": t.title ?: @""}];
        NSInteger port = MMMinMacsPortOf(t.url);
        if (port) { [urls addObject:t.url]; [ports addObject:@(port)]; }
    }
    NSMutableDictionary *more = [@{@"tabs": rows, @"kept": @(planned.count - MIN(planned.count, closed.count)),
                                    @"browser": bid ?: @"", @"pid": f.instanceKey ?: @""} mutableCopy];
    if (urls.count) {
        more[@"reopen"] = @{@"bundleID": bid ?: @"", @"appPath": f.facts[@"bundlePath"] ?: @"", @"urls": urls, @"ports": ports.array};
        more[@"restoreLast"] = @YES;
    }
    [MMUndo.shared note:record payload:more];
    return YES;
}
@end

#pragma mark - Restore

static NSTimeInterval PortTimeLeft(NSTimeInterval deadline) { return deadline - NSProcessInfo.processInfo.systemUptime; }

/// YES once something listens on 127.0.0.1 or ::1 at port.
static BOOL Listening(uint16_t port, NSTimeInterval deadline) {
    for (int family = 0; family < 2; family++) {
        if (PortTimeLeft(deadline) <= 0) return NO;
        int fd = socket(family ? AF_INET6 : AF_INET, SOCK_STREAM, 0);
        if (fd < 0) continue;
        if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0) { close(fd); continue; }
        struct sockaddr_storage ss; memset(&ss, 0, sizeof ss);
        socklen_t len;
        if (family) {
            struct sockaddr_in6 *a = (struct sockaddr_in6 *)&ss;
            a->sin6_len = sizeof *a; a->sin6_family = AF_INET6; a->sin6_port = htons(port); a->sin6_addr = in6addr_loopback; len = sizeof *a;
        } else {
            struct sockaddr_in *a = (struct sockaddr_in *)&ss;
            a->sin_len = sizeof *a; a->sin_family = AF_INET; a->sin_port = htons(port); a->sin_addr.s_addr = htonl(INADDR_LOOPBACK); len = sizeof *a;
        }
        BOOL ok = connect(fd, (struct sockaddr *)&ss, len) == 0;
        if (!ok && errno == EINPROGRESS) {
            struct pollfd p = { fd, POLLOUT, 0 };
            int err = 0; socklen_t el = sizeof err;
            int wait = (int)(MAX(0, MIN(0.2, PortTimeLeft(deadline))) * 1000);
            ok = poll(&p, 1, wait) == 1 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el) == 0 && err == 0;
        }
        if (ok) ok = MMTCPStillConnected(fd, deadline);
        close(fd);
        if (ok) return YES;
    }
    return NO;
}

#ifdef MM_TESTS
BOOL MMMinMacsPortListeningForTest(uint16_t port) {
    return Listening(port, NSProcessInfo.processInfo.systemUptime + 1);
}
#endif

void MMMinMacsRegisterTabRestore(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        MMUndoRestoreKey(@"reopen", ^NSString *(id value) {
            NSDictionary *r = [value isKindOfClass:NSDictionary.class] ? value : nil;
            NSArray *urls = [r[@"urls"] isKindOfClass:NSArray.class] ? r[@"urls"] : nil;
            if (!urls.count) return @"its tabs cannot be read";
            for (id url in urls) if (!MMMinMacsPortOf(url)) return @"its tabs cannot be read";
            NSArray *ports = r[@"ports"] ?: @[];
            if (![ports isKindOfClass:NSArray.class]) return @"its tabs cannot be read";
            NSMutableOrderedSet<NSNumber *> *valid = [NSMutableOrderedSet new];
            for (id p in ports) {
                if (![p isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)p) == CFBooleanGetTypeID())
                    return @"its tabs cannot be read";
                NSInteger port = [p integerValue];
                if (port < 1 || port > UINT16_MAX || ![p isEqualToNumber:@(port)]) return @"its tabs cannot be read";
                [valid addObject:@(port)];
            }
            // The server parts came back first. All ports share one deadline.
            NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + kPortWait;
            for (NSNumber *port in valid) {
                if (PortTimeLeft(deadline) <= 0) break;
                while (!Listening(port.unsignedShortValue, deadline)) {
                    NSTimeInterval left = PortTimeLeft(deadline);
                    if (left <= 0) break;
                    [NSThread sleepForTimeInterval:MIN(0.2, left)];
                }
            }
            return MMMinMacsReopenTabs(r[@"bundleID"], r[@"appPath"], urls);
        });
    });
}

#pragma mark - The parts

@implementation MMMinMacsExpert (MMWrapUp)

- (NSArray<MMWrapUpPart *> *)wrapUpParts:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    MMSample *sample = s.facts.sample;
    if (!sample) return @[];
    NSSet *agents = AgentPids(s.facts);
    NSMutableArray *parts = [NSMutableArray new];
    NSArray *pids = [sample.procs.allKeys sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray<MMProc *> *helpers = [NSMutableArray new];
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    for (NSNumber *n in pids) {
        MMProc *p = sample.procs[n];
        if (NotAHelper(sample, p, subject.path, agents) && NotAHelper(sample, p, subject.worktree.path, agents)) continue;
        [helpers addObject:p];
        [names addObject:MMMinMacsHelperName(p.name, [sample argsOf:p.pid])];
    }
    NSArray<NSString *> *stable = MMMinMacsHelperKeys(subject.path, names);
    for (NSUInteger i = 0; i < helpers.count; i++) {
        MMProc *p = helpers[i];
        NSString *name = names[i];
        NSMutableArray *keys = [NSMutableArray new];
        for (NSNumber *t in [sample treeOf:p.pid limit:200]) { MMProc *q = [sample proc:t.intValue]; if (q && q.uid == getuid()) [keys addObject:Box(q.key)]; }
        NSString *cwd = [sample cwdOf:p.pid];
        NSString *folder = Within(cwd, subject.path) ? subject.path : subject.worktree.path;
        NSDictionary *facts = @{@"pid": @(p.pid), @"start": @(p.startSec), @"name": p.name ?: @"?", @"cwd": cwd ?: @"",
                                @"args": [sample argsOf:p.pid] ?: @[], @"worktree": folder ?: @""};
        MMFinding *f = [MMFinding expert:kExpert kind:@"helper" stableKey:stable[i] build:^(MMFindingBuilder *b) {
            b.instanceKey = MMProcKeyString(p.key);
            b.title = name;
            b.path = cwd;
            b.cost = (MMCost){ .ramBytes = [sample treeFootprint:p.pid], .cpuPercent = [sample treeCPU:p.pid] };
            b.procs = keys;
            b.facts = facts;
            b.proposal = [MMProposal verb:@"stop" title:@"Stop Helper" reversibility:MMReversibleRestart];
        }];
        MMMMHelperStop *a = [MMMMHelperStop new];
        a.finding = f;
        MMWrapUpPart *part = [MMWrapUpPart step:MMWrapUpHelpers expert:kExpert title:[NSString stringWithFormat:@"Stop %@, left behind", name]
                                         action:a policy:HelperPolicy()];
        if (part) [parts addObject:part];
    }
    return parts;
}


/// A helper's stop on its own, from a row's menu in the window: the first request only, as its Wrap Up part, with its policy.
- (id<MMAction>)helperStop:(MMFinding *)f step:(MMStopStep)step policy:(id<MMExpertPolicy> *)policy {
    if (step != MMStopTerm || ![f.kind isEqualToString:@"helper"]) return nil;
    MMMMHelperStop *a = [MMMMHelperStop new];
    a.finding = f;
    if (policy) *policy = HelperPolicy();
    return a;
}

- (NSArray<MMWrapUpPart *> *)wrapUpPartsAfter:(NSArray<MMWrapUpPart *> *)earlier subject:(MMWrapUpSubject *)subject snapshot:(MMSnapshot *)s {
    NSArray<NSNumber *> *ports = subject.serverPorts;
    if (!ports.count) return @[];
    NSSet *portSet = [NSSet setWithArray:ports];
    BOOL wait = MayWaitHere();
    NSMutableArray *parts = [NSMutableArray new];
    for (MMFinding *app in [s findingsFor:kExpert]) {
        if (![app.kind isEqualToString:@"app"] || ![app.facts[@"browser"] boolValue]) continue;
        NSString *bid = app.facts[@"bundleID"], *name = app.facts[@"name"] ?: app.title ?: bid;
        if (!MMMinMacsHasStableTabIDs(bid) || BrowserKept(name, app.facts[@"verdict"], app.facts[@"agent"])) continue;
        MMProcKey k = MMMinMacsProcKey(app.instanceKey);
        if (k.pid <= 0) continue;
        NSArray<MMMinMacsTab *> *local = LocalTabs(TabsOf(k, bid, wait).tabs, portSet);
        if (!local.count) continue;
        NSMutableArray *urls = [NSMutableArray new];
        NSMutableSet *planned = [NSMutableSet new];
        NSMutableOrderedSet *on = [NSMutableOrderedSet new];
        for (MMMinMacsTab *t in local) {
            NSArray *key = TabKey(t);
            if ([planned containsObject:key]) continue;
            [planned addObject:key];
            [urls addObject:t.url];
            [on addObject:@(MMMinMacsPortOf(t.url))];
        }
        NSMutableDictionary *facts = [@{@"bundleID": bid, @"name": name, @"pid": @(k.pid), @"start": @(k.startSec),
                                        @"urls": urls, @"ports": on.array, @"worktree": subject.path ?: @""} mutableCopy];
        if ([app.facts[@"bundlePath"] length]) facts[@"bundlePath"] = app.facts[@"bundlePath"];
        MMFinding *f = [MMFinding expert:kExpert kind:@"tabs" stableKey:[NSString stringWithFormat:@"%@#%@", subject.path, bid]
                                   build:^(MMFindingBuilder *b) {
            b.instanceKey = app.instanceKey;
            b.title = name;
            b.facts = facts;
            b.proposal = [MMProposal verb:@"close-tabs" title:@"Close Tabs" reversibility:MMReversibleRelaunch];
        }];
        MMMMTabsClose *a = [MMMMTabsClose new];
        a.finding = f;
        a.plannedTabs = planned;
        MMWrapUpPart *part = [MMWrapUpPart step:MMWrapUpTabs expert:kExpert title:TabsTitle(urls.count, name) action:a policy:TabsPolicy()];
        if (part) [parts addObject:part];
    }
    return parts;
}

@end
