// The MinMacs expert on the shared core. Issue #21.
// Findings come from MMFacts only: the sample's processes and sockets, the registry's agents and the sessions.
// The app list is the one AppKit keeps in NSWorkspace, as Core's MMOwningApp reads it. Nothing here samples or scans.
// Quit, force quit and trim run through MMRunAction, which checks fresh, applies MustKeep and writes the undo record first.
// Ported from main.m, Scanner.m and Agents.m on branch legacy: MakePlan, ServingReason, QuitApps, ForceQuitApps,
// RestoreAll, IsBucket and workingAgentOwning:.
#import <AppKit/AppKit.h>
#import <sys/socket.h>
#import "Experts/MinMacs/MMMinMacs.h"
#import "Experts/MinMacs/MMMinMacsSpecs.h"
#import "UI/MMFormat.h"
#import "CLI/MMArgs.h"

static NSString *const kExpert = @"minmacs";

@implementation MMMinMacsApp
@end
@implementation MMMinMacsAgent
@end
@implementation MMMinMacsInput
@end

#pragma mark - Words

static NSString *Pct(double v) { return [NSString stringWithFormat:@"%.0f%%", MAX(0, v)]; }
static NSString *Uses(uint64_t mem, double cpu) { return [NSString stringWithFormat:@"%@ · %@ CPU", MMBytes(mem), Pct(cpu)]; }
static NSString *KeyString(pid_t pid, uint64_t start) { return [NSString stringWithFormat:@"%d:%llu", pid, start]; }
static NSValue *KeyValue(MMProcKey k) { return [NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]; }
static NSString *Joined(NSArray<NSString *> *names) {
    if (names.count <= 1) return names.firstObject ?: @"";
    if (names.count == 2) return [NSString stringWithFormat:@"%@ and %@", names[0], names[1]];
    return [NSString stringWithFormat:@"%@ and %@", [[names subarrayWithRange:NSMakeRange(0, names.count - 1)] componentsJoinedByString:@", "], names.lastObject];
}
static NSString *StateWord(MMAgentState s) {
    switch (s) {
        case MMAgentWorking: return @"working";
        case MMAgentWaiting: return @"waits on you";
        case MMAgentIdle: return @"idle";
        case MMAgentUnknown: return @"not known";
    }
    return @"not known";
}
static MMRowMark AgentMark(MMAgentState s) {
    switch (s) {
        case MMAgentWorking: return MMRowMarkWorking;
        case MMAgentWaiting: return MMRowMarkBlocked;
        case MMAgentIdle: return MMRowMarkQuiet;
        case MMAgentUnknown: return MMRowMarkUnknown;
    }
    return MMRowMarkUnknown;
}

#pragma mark - Reading the facts

/// 1.2's IsBucket: regular apps, plus menu bar apps that are not Apple's own. Helpers roll up into their app.
static BOOL IsBucket(MMApp *ra) {
    NSString *bid = ra.bundleID;
    if (!bid) return NO;
    if ([bid containsString:@".helper"] || [bid containsString:@".Helper"] || [bid containsString:@".framework."] ||
        [bid hasPrefix:@"com.apple.WebKit"]) return NO;
    if (ra.policy == NSApplicationActivationPolicyRegular) return ![bid isEqualToString:@"com.apple.loginwindow"];
    if (ra.policy == NSApplicationActivationPolicyAccessory) return ![bid hasPrefix:@"com.apple."];
    return NO;
}

static BOOL Loopback(const MMSocket *s) {
    if (s->family == AF_INET) return s->localAddr[0] == 127;
    if (s->family == AF_INET6) {
        static const uint8_t one[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
        if (!memcmp(s->localAddr, one, 16)) return YES;
        static const uint8_t mapped[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff};
        return !memcmp(s->localAddr, mapped, 12) && s->localAddr[12] == 127;
    }
    return NO;
}

/// 1.2's ServingReason, on the sample's arguments and sockets. nil when nothing serves an agent.
static NSString *DebuggingIn(NSArray<NSString *> *args) {
    for (NSString *a in args) {
        if ([a isEqualToString:@"--remote-debugging-port"] || [a hasPrefix:@"--remote-debugging-port="]) {
            NSRange eq = [a rangeOfString:@"="];
            return eq.location == NSNotFound ? @"remote debugging is on" : [@"remote debugging on port " stringByAppendingString:[a substringFromIndex:eq.location + 1]];
        }
        if ([a isEqualToString:@"--remote-debugging-pipe"]) return @"an automation tool drives it";
    }
    return nil;
}

@interface MMMinMacsExpert ()
@property (strong) id<MMExpertPolicy> policyObject;
/// The records Restore can bring back, read on the graph queue on every rebuild, so the menu never reads the log on main.
@property (atomic, copy) NSArray<MMUndoRecord *> *restorableRecords;
@end

static NSArray<MMUndoRecord *> *Restorable(void);

/// The keep checks Act asks before every plan and every action.
@interface MMMinMacsPolicy : NSObject <MMExpertPolicy>
@property (weak) MMMinMacsExpert *expert;
@end

/// Quit and force quit of one app instance, through MMQuitApps.
@interface MMMinMacsQuit : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property MMStopStep step;
@property (weak) MMMinMacsExpert *expert;
@end

/// Closing a browser's noise tabs through the tab bridge.
@interface MMMinMacsTrim : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSString *onlyHost;
@end

/// Decides from the rules file, before any model: close list goes, keep list and spared apps stay.
@interface MMMinMacsListRule : NSObject <MMRule>
@end

/// One process's app, as rollUp found it: kept while the start time and parent hold. owner 0 is no app.
typedef struct { uint64_t start; pid_t ppid; pid_t owner; } MMMinMacsOwnerMemo;

@implementation MMMinMacsExpert {
    MMVerdictWords *_words;
    NSArray *_ownerApps;                 // the app list _ownerOf was made against
    NSDictionary<NSNumber *, NSValue *> *_ownerOf;
    NSString *_logStamp;                 // the log's stamp when _quitAsked and restorableRecords were read
    NSSet<NSString *> *_quitAsked;
    __weak MMFacts *_digestFacts;        // the facts inputDigestFrom: last read, and the input it made of them
    MMMinMacsInput *_digestInput;
}

+ (instancetype)shared {
    static MMMinMacsExpert *e;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MMMinMacsExpert new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) {
        _words = [MMVerdictWords keep:@"keep" go:@"quit" unsure:@"unsorted"];
        MMMinMacsPolicy *p = [MMMinMacsPolicy new];
        p.expert = self;
        _policyObject = p;
        MMMinMacsRegisterTabRestore();
    }
    return self;
}

- (NSString *)expertID { return kExpert; }
- (NSString *)name { return @"MinMacs"; }
- (NSString *)symbol { return @"gauge.with.dots.needle.33percent"; }
- (NSString *)legacyName { return @"minmacs"; }
- (MMVerdictWords *)words { return _words; }
- (id<MMExpertPolicy>)policy { return self.policyObject; }
- (NSTimeInterval)grace {
    id pref = MMPref(@"minmacs.grace");
    double seconds = 8;
    if ([pref isKindOfClass:NSNumber.class]) seconds = [pref doubleValue];
    if ([pref isKindOfClass:NSString.class]) {
        NSScanner *scan = [NSScanner scannerWithString:pref];
        if (![scan scanDouble:&seconds] || !scan.isAtEnd) return 8;
    }
    return isfinite(seconds) && seconds >= 0 ? MIN(seconds, 60) : 8;
}

#pragma mark Input

- (MMMinMacsInput *)inputFrom:(MMFacts *)facts {
    MMMinMacsInput *(^custom)(MMFacts *) = self.inputFrom;
    return custom ? custom(facts) : [self rollUp:facts];
}

/// Apps with their helpers, from one sample. A process belongs to the app macOS holds responsible for it,
/// else to the nearest app above it, at most 12 hops up, as 1.2's MMScanner did.
- (MMMinMacsInput *)rollUp:(MMFacts *)facts {
    MMSample *s = facts.sample;
    MMMinMacsInput *in = [MMMinMacsInput new];
    in.memoryPressure = facts.power.memoryPressure ?: 1;
    in.thermal = facts.power ? facts.power.thermal : NSProcessInfoThermalStateNominal;
    NSMutableDictionary<NSNumber *, MMMinMacsApp *> *byPid = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, NSMutableArray *> *pidsOf = [NSMutableDictionary new];
    pid_t me = getpid();
    // The app list is Core's, read once per app launch or quit, so a rebuild asks LaunchServices nothing.
    NSArray *appList = MMRunningApps();
    for (MMApp *ra in appList) {
        pid_t pid = ra.pid;
        if (pid <= 1 || pid == me || !IsBucket(ra)) continue;
        MMProc *p = [s proc:pid];
        if (!p) continue;                                  // not in this sample, so nothing to say about it
        MMMinMacsApp *a = [MMMinMacsApp new];
        a.pid = pid; a.startSec = p.startSec; a.bundleID = ra.bundleID;
        a.name = ra.name.length ? ra.name : ra.bundleID;
        a.bundlePath = ra.bundlePath;
        byPid[@(pid)] = a;
        pidsOf[@(pid)] = [NSMutableArray new];
    }
    double total = 0;
    // Which app each process rolls up into, kept per process while the app list holds, issue #52.
    // A process's responsible app does not change, and its parents change only when one exits.
    NSDictionary<NSNumber *, NSValue *> *ownerOf;
    @synchronized (self) {
        if (_ownerApps != appList) { _ownerApps = appList; _ownerOf = @{}; }
        ownerOf = _ownerOf;
    }
    NSMutableDictionary<NSNumber *, NSValue *> *ownerNow = [NSMutableDictionary dictionaryWithCapacity:s.procs.count];
    for (MMProc *p in s.procs.objectEnumerator) {
        if (p.cpuPercent > 0) total += p.cpuPercent;
        if (p.pid == me) continue;
        MMMinMacsOwnerMemo m = {0, 0, 0};
        NSValue *v = ownerOf[@(p.pid)];   // a memo is replaced whole, never changed, so it is read without the lock
        if (v) [v getValue:&m size:sizeof m];
        MMMinMacsApp *owner = nil;
        if (v && m.start == p.startSec && m.ppid == p.ppid) {
            owner = m.owner > 0 ? byPid[@(m.owner)] : nil;
        } else {
            owner = byPid[@(MMResponsiblePidIn(s, p.pid))];
            pid_t cur = p.pid;
            for (int hops = 0; !owner && hops < 12 && cur > 1; hops++) {
                if ((owner = byPid[@(cur)])) break;
                MMProc *parent = [s proc:cur];
                if (!parent) break;
                cur = parent.ppid;
            }
        }
        MMMinMacsOwnerMemo now = { p.startSec, p.ppid, owner ? owner.pid : 0 };
        // The last memo again when it says the same, so a pass makes no new value for a process that did not change.
        ownerNow[@(p.pid)] = v && m.start == now.start && m.ppid == now.ppid && m.owner == now.owner ? v
                           : [NSValue valueWithBytes:&now objCType:@encode(MMMinMacsOwnerMemo)];
        if (!owner) continue;
        owner.cpuPercent += MAX(0, p.cpuPercent);
        owner.memory += p.footprint;
        owner.energyRank = MAX(owner.energyRank, p.energyRank);
        owner.processCount++;
        [pidsOf[@(owner.pid)] addObject:@(p.pid)];
    }
    in.totalCPU = total;
    @synchronized (self) { if (_ownerApps == appList) _ownerOf = [ownerNow copy]; }   // processes that are gone leave

    // Loopback listeners, from the sample's socket table.
    // Every listener too, for an agent that serves a port of its own, as LocoHost lists it.
    NSMutableDictionary<NSNumber *, NSMutableOrderedSet *> *ports = [NSMutableDictionary new], *listens = [NSMutableDictionary new];
    NSUInteger n = 0;
    const MMSocket *socks = [s sockets:&n];
    for (NSUInteger i = 0; socks && i < n; i++) {
        if (socks[i].state != MMSocketListen) continue;
        [listens[@(socks[i].pid)] ?: (listens[@(socks[i].pid)] = [NSMutableOrderedSet new]) addObject:@(socks[i].localPort)];
        if (!Loopback(&socks[i])) continue;
        NSMutableOrderedSet *set = ports[@(socks[i].pid)] ?: (ports[@(socks[i].pid)] = [NSMutableOrderedSet new]);
        [set addObject:@(socks[i].localPort)];
    }

    // Agent-aware sparing, from the registry's agents and the sessions. 1.2's workingAgentOwning:
    // an app is spared when a working agent has it in its process tree. Waiting on the person counts as working.
    NSMutableArray<MMMinMacsAgent *> *agents = [NSMutableArray new];
    NSMutableDictionary<NSNumber *, NSArray *> *workerOf = [NSMutableDictionary new];   // pid -> [name, folder]
    NSMutableDictionary<NSString *, NSString *> *rowName = [NSMutableDictionary new];
    for (MMAgent *a in facts.agents) {
        NSString *name = a.row.name.length ? a.row.name : a.harnessID;
        if (a.harnessID) rowName[a.harnessID] = name;
        MMMinMacsAgent *m = [MMMinMacsAgent new];
        m.name = name; m.harnessID = a.harnessID; m.sessionID = a.sessionID; m.project = a.cwd; m.why = a.why;
        m.state = a.state; m.key = a.key; m.cpuPercent = a.treeCPU; m.memory = a.treeFootprint;
        m.ports = [listens[@(a.key.pid)].array sortedArrayUsingSelector:@selector(compare:)];
        [agents addObject:m];
        NSMutableArray<MMAgent *> *working = [NSMutableArray new];
        if (a.state == MMAgentWorking || a.state == MMAgentWaiting) [working addObject:a];
        for (MMAgent *h in a.hosted) if (h.state == MMAgentWorking || h.state == MMAgentWaiting) [working addObject:h];
        for (MMAgent *w in working)
            for (NSNumber *pid in [s treeOf:w.key.pid limit:500])
                if (!workerOf[pid]) workerOf[pid] = @[w.row.name.length ? w.row.name : (w.harnessID ?: @"An agent"), w.cwd ?: @""];
    }
    for (MMSession *ss in facts.sessions) {
        if (ss.pid <= 1 || !ss.stillWorking) continue;
        NSString *name = rowName[ss.agent ?: @""] ?: ss.agent ?: @"An agent";
        for (NSNumber *pid in [s treeOf:ss.pid limit:500]) if (!workerOf[pid]) workerOf[pid] = @[name, ss.cwd ?: @""];
    }
    in.agents = agents;

    NSMutableArray *apps = [NSMutableArray new];
    for (MMMinMacsApp *a in byPid.allValues) {
        a.pids = pidsOf[@(a.pid)];
        NSMutableOrderedSet *ps = [NSMutableOrderedSet new];
        for (NSNumber *pid in a.pids) if (ports[pid]) [ps unionOrderedSet:ports[pid]];
        a.loopbackPorts = ps.array;
        a.debugging = DebuggingIn([s argsOf:a.pid]);
        NSArray *w = workerOf[@(a.pid)];
        if (w) { a.agentName = w[0]; a.agentPath = [w[1] length] ? w[1] : nil; }
        [apps addObject:a];
    }
    in.apps = apps;
    return in;
}

#pragma mark Findings

typedef NS_ENUM(NSInteger, MMMinMacsGroup) { MMGroupQuit, MMGroupTrim, MMGroupSpared, MMGroupKept, MMGroupUnsorted };
static NSString *GroupName(MMMinMacsGroup g) {
    return @[@"quit", @"trim", @"spared", @"kept", @"unsorted"][g];
}
static MMMinMacsGroup GroupOf(MMFinding *f) {
    NSUInteger i = [@[@"quit", @"trim", @"spared", @"kept", @"unsorted"] indexOfObject:f.facts[@"group"] ?: @""];
    return i == NSNotFound ? MMGroupUnsorted : (MMMinMacsGroup)i;
}

/// "findingID|pid:start" of every app instance MinMacs asked to quit, from one read of the undo log.
static NSSet<NSString *> *QuitAsked(void) {
    NSMutableSet *out = [NSMutableSet new];
    for (MMUndoRecord *r in [MMUndo.shared recent:kExpert limit:200]) {
        NSDictionary *rl = r.payload[@"relaunch"];
        if ([r.kind isEqualToString:@"quit"] && [rl isKindOfClass:NSDictionary.class] && [rl[@"pid"] isKindOfClass:NSString.class])
            [out addObject:[NSString stringWithFormat:@"%@|%@", r.findingID, rl[@"pid"]]];
    }
    return out;
}
static BOOL AskedIn(NSSet *asked, MMFinding *f) {
    return f.instanceKey.length && [asked containsObject:[NSString stringWithFormat:@"%@|%@", f.findingID, f.instanceKey]];
}

static BOOL QuitBrowsers(void) { return MMPrefBool(@"minmacs.quitBrowsers", NO); }

/// The reason a close-list app is spared, as 1.2's MakePlan gives it: serving first, then a working agent.
static NSString *SpareReason(MMMinMacsApp *a, MMMinMacsRules *rules) {
    if (![rules ignoresServing:a.bundleID]) {
        if (a.debugging) return a.debugging;
        if (a.loopbackPorts.count)
            return [@"serving on 127.0.0.1:" stringByAppendingString:[[a.loopbackPorts valueForKey:@"stringValue"] componentsJoinedByString:@", :"]];
    }
    if (a.agentName) return [a.agentName stringByAppendingString:@" started it and is working"];
    return nil;
}

/// Issue #52. What findingsFrom: reads, so the graph hands back the last findings when none of it moved: each app's
/// pid, start, bundle, name and path, its loopback ports, whether remote debugging is on and the working agent that
/// started it; each agent's process, names, folder, state, why and ports; the pressure and the thermal state; the
/// rules, the quit-browsers pref, and the quit requests and restorable records of the log. Not an app's or an agent's
/// CPU, memory, energy rank or process count: an agent's tools roll up into the terminal that runs it, so on a Mac at
/// work they move at every pass, by hundreds of MB and across every CPU band, and no group, reason or proposal reads
/// them. With the window closed they and the order by memory move at the heartbeat build, at most 30 seconds later, or
/// with any other input; while it is open, MMSomeoneLooks, they are in the digest, D11.
/// findingsFrom: of the same facts takes the input made here rather than rolling up again.
static uint64_t MMMix(uint64_t x) {
    x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33;
    return x;
}
static uint64_t MMStr(NSString *s, uint64_t salt) { return MMMix((s ? s.hash ^ ((uint64_t)s.length << 40) : 0x5bd1e995ull) ^ MMMix(salt)); }
static uint64_t MMBand(double cpu) { return cpu < 0 ? 7 : cpu < 1 ? 0 : cpu < 5 ? 1 : cpu < 15 ? 2 : cpu < 40 ? 3 : cpu < 100 ? 4 : 5; }
static uint64_t MMPorts(NSArray<NSNumber *> *ports, uint64_t salt) {
    uint64_t h = MMMix(ports.count + salt);
    for (NSNumber *p in ports) h = MMMix(h ^ p.unsignedLongLongValue);   // in order: the row lists them in this order
    return h;
}

/// The quit requests in the undo log, with the records Restore can bring back. The log is read here on the graph queue,
/// so the menu and cards never read it on main, and read again only when it moved, issue #52.
- (NSSet<NSString *> *)quitAskedNow {
    NSString *stamp = MMLogTableStamp(@"undo");   // only the undo table: other writes keep it, issue #52
    @synchronized (self) {
        if (_logStamp && [_logStamp isEqualToString:stamp]) return _quitAsked;
    }
    NSSet *asked = QuitAsked();
    self.restorableRecords = Restorable();
    @synchronized (self) { _quitAsked = asked; _logStamp = stamp; }
    return asked;
}

- (uint64_t)inputDigestFrom:(MMFacts *)facts {
    MMMinMacsInput *in = [self inputFrom:facts];
    @synchronized (self) { _digestFacts = facts; _digestInput = in; }
    uint64_t h = MMMix(in.apps.count + 1) ^ MMMix((uint64_t)in.memoryPressure + 2) ^ MMMix((uint64_t)in.thermal + 3);
    // D11: while someone looks, the numbers each row shows and the order by memory follow every pass, at the precision
    // of the facts digest: CPU in its bands, memory in 16 MB steps, and the process count.
    BOOL live = MMSomeoneLooks();
    for (MMMinMacsApp *a in in.apps)
        h += MMMix(((uint64_t)(uint32_t)a.pid << 32) ^ a.startSec) ^ MMStr(a.bundleID, 4) ^ MMStr(a.name, 5) ^ MMStr(a.bundlePath, 6) ^
             (live ? MMMix(MMBand(a.cpuPercent) << 8 | (a.memory >> 24) << 16 | (uint64_t)a.processCount << 48 | 26) : 0) ^
             MMPorts(a.loopbackPorts, 7) ^ MMStr(a.debugging, 8) ^
             MMStr(a.agentName, 9) ^ MMStr(a.agentPath, 10);
    h += MMMix(in.agents.count + 11);
    for (MMMinMacsAgent *m in in.agents)
        h += MMMix(((uint64_t)(uint32_t)m.key.pid << 32) ^ m.key.startSec ^ 12) ^ MMStr(m.name, 13) ^ MMStr(m.harnessID, 14) ^
             MMStr(m.sessionID, 15) ^ MMStr(m.project, 16) ^ MMStr(m.why, 17) ^ MMMix((uint64_t)m.state + 18) ^ MMPorts(m.ports, 20) ^
             (live ? MMMix(MMBand(m.cpuPercent) << 8 | (m.memory >> 24) << 16 | 27) : 0);
    h ^= MMMix((uint64_t)(uintptr_t)(__bridge void *)[MMMinMacsRules.shared current] + 21);
    h ^= MMMix((uint64_t)QuitBrowsers() + 22);
    // The log moves with every record any expert writes. What the findings and the menu read of it are the quit
    // requests and the records Restore can bring back, read again only when the log moved.
    for (NSString *k in [self quitAskedNow]) h += MMStr(k, 23);
    for (MMUndoRecord *r in self.restorableRecords) h += MMStr(r.rid, 24) ^ MMMix((uint64_t)r.state + 25);
    return h;
}

- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts {
    MMMinMacsInput *in = nil;
    @synchronized (self) {
        if (facts && _digestFacts == facts) in = _digestInput;
        _digestFacts = nil; _digestInput = nil;
    }
    if (!in) in = [self inputFrom:facts];
    MMMinMacsRules *rules = MMMinMacsRules.shared;
    BOOL quitBrowsers = QuitBrowsers();
    NSSet *asked = [self quitAskedNow];
    NSArray *apps = [in.apps sortedArrayUsingComparator:^NSComparisonResult(MMMinMacsApp *x, MMMinMacsApp *y) {
        if (x.memory != y.memory) return x.memory > y.memory ? NSOrderedAscending : NSOrderedDescending;
        return [x.bundleID compare:y.bundleID];
    }];
    NSMutableArray *out = [NSMutableArray new];
    for (MMMinMacsApp *a in apps) {
        if (!a.bundleID.length) continue;
        MMMinMacsVerdict v = [rules verdictFor:a.bundleID];
        MMMinMacsGroup g; NSString *reason = nil; MMProposal *proposal = nil;
        if (v == MMMinMacsKeep) { g = MMGroupKept; reason = @"it is on the keep list"; }
        else if (v == MMMinMacsUnsorted) g = MMGroupUnsorted;
        else if ((reason = SpareReason(a, rules))) g = MMGroupSpared;
        else if (!quitBrowsers && MMMinMacsIsBrowser(a.bundleID)) {
            g = MMGroupTrim;
            if (MMMinMacsCanTrim(a.bundleID)) proposal = [MMProposal verb:@"trim" title:@"Trim Tabs" reversibility:MMReversibleRelaunch];
            else reason = @"MinMacs cannot read this browser's tabs";
        } else {
            g = MMGroupQuit;
            proposal = [MMProposal verb:@"quit" title:@"Quit" reversibility:MMReversibleRelaunch];
        }
        NSString *instance = KeyString(a.pid, a.startSec);
        NSMutableDictionary *fx = [@{@"bundleID": a.bundleID, @"name": a.name ?: a.bundleID, @"pid": @(a.pid),
                                     @"group": GroupName(g), @"verdict": MMMinMacsVerdictName(v),
                                     @"memoryBytes": @(a.memory), @"cpu": @(round(a.cpuPercent)), @"processes": @(a.processCount),
                                     @"browser": @(MMMinMacsIsBrowser(a.bundleID)), @"canTrim": @(MMMinMacsCanTrim(a.bundleID)),
                                     @"pressure": @(in.memoryPressure), @"thermal": @(in.thermal)} mutableCopy];
        if (reason) fx[@"reason"] = reason;
        if (a.bundlePath) fx[@"bundlePath"] = a.bundlePath;
        if (a.agentName) fx[@"agent"] = a.agentName;
        if (a.loopbackPorts.count) fx[@"ports"] = a.loopbackPorts;
        if ([asked containsObject:[NSString stringWithFormat:@"%@:app:%@|%@", kExpert, a.bundleID, instance]]) fx[@"quitAsked"] = @YES;
        double energy = a.energyRank;
        [out addObject:[MMFinding expert:kExpert kind:@"app" stableKey:a.bundleID build:^(MMFindingBuilder *b) {
            b.instanceKey = instance;
            b.title = a.name ?: a.bundleID;
            b.ownerPath = g == MMGroupSpared ? a.agentPath : nil;
            b.cost = (MMCost){ .ramBytes = a.memory, .cpuPercent = a.cpuPercent, .energyRank = energy };
            b.evidence = @[[MMEvidence label:@"Uses" value:Uses(a.memory, a.cpuPercent) raw:@(a.memory)]];
            b.keepReasons = g == MMGroupSpared || g == MMGroupKept || (g == MMGroupTrim && reason) ? @[reason] : @[];
            b.proposal = proposal;
            MMProcKey k = { a.pid, a.startSec };
            b.procs = @[KeyValue(k)];
            b.facts = fx;
            // What must change for the review to look again: the group, the rule and a size bucket.
            b.fingerprint = [NSString stringWithFormat:@"%@|%@|%llu", GroupName(g), reason ?: @"", a.memory >> 28];
        }]];
    }
    for (MMMinMacsAgent *m in in.agents) {
        NSString *stable = [NSString stringWithFormat:@"%@:%@", m.harnessID ?: @"agent", m.sessionID.length ? m.sessionID : (m.project ?: @"")];
        [out addObject:[MMFinding expert:kExpert kind:@"agent" stableKey:stable build:^(MMFindingBuilder *b) {
            b.instanceKey = KeyString(m.key.pid, m.key.startSec);
            b.title = m.name;
            b.cost = (MMCost){ .ramBytes = m.memory, .cpuPercent = m.cpuPercent };
            b.procs = @[KeyValue(m.key)];
            NSMutableDictionary *fx = [@{@"harnessID": m.harnessID ?: @"", @"name": m.name ?: @"", @"state": StateWord(m.state),
                        @"project": m.project ?: @"", @"why": m.why ?: @"", @"memoryBytes": @(m.memory), @"cpu": @(round(m.cpuPercent)),
                        @"pid": @(m.key.pid)} mutableCopy];
            // The ports the agent's own process listens on, which LocoHost lists as that agent's server.
            if (m.ports.count) fx[@"ports"] = m.ports;
            // Where it runs on screen is the window's alone, so the window asks Know for it while it is open and its
            // story reads Know's answer, MMWindowAgentFacts. A build here asks nothing for it, issue #52.
            b.facts = fx;
            b.fingerprint = StateWord(m.state);
        }]];
    }
    return out;
}

- (MMFinding *)appMatching:(NSString *)findingID instance:(NSString *)instance in:(MMFacts *)facts otherInstance:(BOOL *)other {
    for (MMFinding *f in [self findingsFrom:facts]) {
        if (![f.findingID isEqualToString:findingID]) continue;
        if ([f.instanceKey isEqualToString:instance]) return f;
        if (other) *other = YES;
    }
    return nil;
}

- (BOOL)quitAskedFor:(MMFinding *)f { return AskedIn(QuitAsked(), f); }

#pragma mark Actions

- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step {
    if (![f.expert isEqualToString:kExpert] || ![f.kind isEqualToString:@"app"]) return nil;
    if ([f.proposal.verb isEqualToString:@"trim"] && step == MMStopTerm) {
        MMMinMacsTrim *t = [MMMinMacsTrim new];
        t.finding = f;
        return t;
    }
    MMMinMacsQuit *q = [MMMinMacsQuit new];
    q.finding = f; q.step = step; q.expert = self;
    return q;
}

/// Quit from a row's menu in the window: always a quit, never Trim Tabs, under the expert's own policy, as the card's
/// Quit. Force Quit comes only after Quit, which the action checks again. Stop on a helper is its Wrap Up part's stop.
- (id<MMAction>)pressAction:(NSString *)what finding:(MMFinding *)f step:(MMStopStep)step policy:(id<MMExpertPolicy> *)policy {
    if (![f.expert isEqualToString:kExpert]) return nil;
    if ([what isEqualToString:@"stop"] && [f.kind isEqualToString:@"helper"]) return [self helperStop:f step:step policy:policy];
    if (![what isEqualToString:@"quit"] || ![f.kind isEqualToString:@"app"]) return nil;
    MMMinMacsQuit *q = [MMMinMacsQuit new];
    q.finding = f; q.step = step; q.expert = self;
    if (policy) *policy = self.policy;
    return q;
}

/// Runs block off main and waits. On main the run loop keeps turning, so AppKit callbacks still arrive.
static void RunOffMain(dispatch_block_t block) {
    if (!NSThread.isMainThread) { block(); return; }
    dispatch_group_t g = dispatch_group_create();
    dispatch_group_async(g, MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED), block);
    while (dispatch_group_wait(g, DISPATCH_TIME_NOW) != 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}

/// One action the person asked for, by menu or CLI. Returns the finished record, or nil with *error.
- (MMUndoRecord *)run:(id<MMAction>)action by:(NSString *)by error:(NSString **)error {
    __block MMUndoRecord *r = nil;
    __block NSString *err = nil;
    RunOffMain(^{ r = MMRunAction(action, self.policy, nil, by, by, &err); });
    if (error) *error = err ?: r.error;
    return r;
}

/// Menu actions: run off main, then rebuild the graph. A failure goes to the log as a notice.
- (void)menuRun:(NSArray<id<MMAction>> *)actions {
    dispatch_async(MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED), ^{
        NSMutableArray *problems = [NSMutableArray new];
        for (id<MMAction> a in actions) {
            NSString *err = nil;
            MMUndoRecord *r = MMRunAction(a, self.policy, nil, @"manual", @"asked from the menu", &err);
            if (!r || r.state == MMUndoFailed) [problems addObject:@[a.finding.title ?: @"", err ?: r.error ?: @"it failed"]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [MMGraph.shared rebuild:@"minmacs.action"];
        });
        // D3: a failure is a notice in the log, with at most one notification. No alert waits for a person.
        if (problems.count)
            MMNotice(kExpert, problems.count == 1 ? @"MinMacs Could Not Do It" : [NSString stringWithFormat:@"MinMacs Could Not Do %ld Things", (long)problems.count],
                     MMNoticeLines(problems));
    });
}

#pragma mark Review

- (NSDictionary *)reviewFactsFor:(MMFinding *)f {
    NSMutableDictionary *d = [NSMutableDictionary new];
    for (NSString *k in @[@"group", @"verdict", @"processes", @"browser", @"state", @"pressure"]) if (f.facts[k]) d[k] = f.facts[k];
    d[@"memoryMB"] = @(f.cost.ramBytes >> 20);
    d[@"cpu"] = @(round(MAX(0, f.cost.cpuPercent)));
    if (f.facts[@"reason"]) d[@"reason"] = MMClip(f.facts[@"reason"], 120);
    return d;
}

- (NSArray<id<MMRule>> *)rules { return @[[MMMinMacsListRule new]]; }

- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s {
    NSMutableArray *fs = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) if (f.proposal) [fs addObject:f];
    if (!fs.count) return nil;
    MMReviewRequest *r = [MMReviewRequest new];
    r.expert = kExpert; r.trigger = trigger; r.model = MMPrefString(MMReviewModelKey, @"auto");
    r.findings = fs; r.facts = s.facts; r.words = self.words; r.mode = MMModeFor(kExpert);
    r.system = @"You review running Mac apps for a developer. Each item is one app with its group from the person's rules, "
               @"its memory and CPU. Say quit only for an app nothing uses now. Say keep when anything suggests it is in use.";
    __weak MMMinMacsExpert *me = self;
    r.factsFor = ^NSDictionary *(MMFinding *f) { return [me reviewFactsFor:f]; };
    return r;
}

#pragma mark Snapshots

- (MMSnapshot *)snapshotNow {
    MMSnapshot *s = MMGraph.shared.latest;
    if (s) return s;
    id<MMFactSource> source = MMGraph.shared.source;
    MMFacts *facts = [source factsFor:0];
    return facts ? [MMSnapshot snapshotFrom:facts experts:@[self] reviews:nil holds:nil] : nil;
}

static NSArray<MMFinding *> *AppsIn(MMSnapshot *s, MMMinMacsGroup g) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) if ([f.kind isEqualToString:@"app"] && GroupOf(f) == g) [out addObject:f];
    return out;
}
static NSArray<MMFinding *> *AgentsIn(MMSnapshot *s) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) if ([f.kind isEqualToString:@"agent"]) [out addObject:f];
    return out;
}
static uint64_t MemOf(NSArray<MMFinding *> *fs) { uint64_t m = 0; for (MMFinding *f in fs) m += f.cost.ramBytes; return m; }
static double CPUOf(NSArray<MMFinding *> *fs) { double c = 0; for (MMFinding *f in fs) c += MAX(0, f.cost.cpuPercent); return c; }
static NSArray<MMFinding *> *AllApps(MMSnapshot *s) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in [s findingsFor:kExpert]) if ([f.kind isEqualToString:@"app"]) [out addObject:f];
    return out;
}

/// The MinMacs records that Restore can bring back: done quits and trims, newest first.
static NSArray<MMUndoRecord *> *Restorable(void) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMUndoRecord *r in [MMUndo.shared recent:kExpert limit:200])
        if (r.state == MMUndoDone && r.canRestore && ([r.kind isEqualToString:@"quit"] || [r.kind isEqualToString:@"trim"])) [out addObject:r];
    return out;
}

#pragma mark Menu

- (NSString *)noiseExample {
    for (NSString *h in MMMinMacsRules.shared.noiseHosts) return h;
    return @"youtube.com";
}

/// What the menu reads from the prefs and the support folder, read on the graph queue once per snapshot:
/// the mode and whether the day of watching is over.
- (id)prepareFor:(MMSnapshot *)s {
    return @{@"mode": @(MMModeFor(kExpert)), @"watched": @(MMWatchedLongEnough(kExpert))};
}

- (MMMenuSpec *)menuFor:(MMSnapshot *)s {
    NSDictionary *prepared = NSThread.isMainThread ? [s preparedFor:kExpert] : nil;
    if (![prepared isKindOfClass:NSDictionary.class]) prepared = [self prepareFor:s];
    MMMode menuMode = (MMMode)[prepared[@"mode"] integerValue];
    BOOL watched = [prepared[@"watched"] boolValue];
    NSArray *quit = AppsIn(s, MMGroupQuit), *trim = AppsIn(s, MMGroupTrim), *spared = AppsIn(s, MMGroupSpared);
    NSArray *unsorted = AppsIn(s, MMGroupUnsorted), *agents = AgentsIn(s), *apps = AllApps(s);
    NSInteger working = 0;
    for (MMFinding *a in agents) if ([a.facts[@"state"] isEqual:@"working"] || [a.facts[@"state"] isEqual:@"waits on you"]) working++;
    MMPower *power = s.facts.power;

    MMMenuSpec *m = MMMinMacsMenu();
    m.headerBig = MMBytes(MemOf(apps));
    m.headerUnit = @"in apps";
    NSMutableArray *line = [NSMutableArray arrayWithObjects:MMPlural((NSInteger)apps.count, @"app"), [Pct(CPUOf(apps)) stringByAppendingString:@" CPU"], nil];
    if (working) [line addObject:[MMPlural(working, @"agent") stringByAppendingString:@" working"]];
    [line addObject:MMCapitalized(MMModeName(menuMode))];
    m.headerLine = [line componentsJoinedByString:@" · "];

    // The summary explains. The header and the action tails already give the counts and sizes.
    NSMutableArray<NSString *> *say = [NSMutableArray new];
    if (!watched) [say addObject:[NSString stringWithFormat:@"Watching %@. Quits nothing on its own.", MMPlural((NSInteger)apps.count, @"app")]];
    if (power.memoryPressure >= 2) [say addObject:@"Memory pressure is high, so quitting apps helps now."];
    if (power.thermal >= NSProcessInfoThermalStateSerious) [say addObject:@"The Mac runs hot."];
    if (quit.count) {
        NSArray *names = [[quit subarrayWithRange:NSMakeRange(0, MIN(2, quit.count))] valueForKey:@"title"];
        [say addObject:quit.count == 1 ? [NSString stringWithFormat:@"%@ is on the close list, and nothing uses it.", names[0]]
                     : quit.count == 2 ? [NSString stringWithFormat:@"%@ are on the close list, and nothing uses them.", Joined(names)]
                                       : [NSString stringWithFormat:@"%@ lead the close list, and nothing uses them.", Joined(names)]];
    }
    if (spared.count) {
        MMFinding *f = spared.firstObject;
        NSString *why = f.facts[@"agent"] ? [NSString stringWithFormat:@"%@ started it and is working", f.facts[@"agent"]] : @"an agent or tool may use it";
        [say addObject:[NSString stringWithFormat:@"%@ stays, because %@.", f.title, why]];
    }
    if (trim.count) {
        MMFinding *f = trim.firstObject;
        [say addObject:[f.facts[@"canTrim"] boolValue]
            ? [NSString stringWithFormat:@"%@ keeps running, and Trim Tabs closes only noise tabs such as %@.", f.title, [self noiseExample]]
            : [NSString stringWithFormat:@"%@ keeps running, since MinMacs cannot read its tabs.", f.title]];
    }
    if (!say.count) [say addObject:@"Nothing on the close list is open."];
    m.summary = [say componentsJoinedByString:@" "];

    __weak MMMinMacsExpert *me = self;
    NSMutableArray *actions = [NSMutableArray new];
    if (quit.count) {
        NSArray *targets = quit;
        [actions addObject:MMMinMacsAction(@"Quit Apps", [NSString stringWithFormat:@"%@, %@", MMPlural((NSInteger)quit.count, @"app"), MMBytes(MemOf(quit))], nil, ^(BOOL option) {
            NSMutableArray *acts = [NSMutableArray new];
            for (MMFinding *f in targets) [acts addObject:[me actionFor:f step:MMStopTerm]];
            [me menuRun:acts];
        })];
    }
    NSMutableArray *trimmable = [NSMutableArray new];
    for (MMFinding *f in trim) if (f.proposal) [trimmable addObject:f];
    if (trimmable.count) {
        [actions addObject:MMMinMacsAction(@"Trim Tabs", MMPlural((NSInteger)trimmable.count, @"browser"), nil, ^(BOOL option) {
            NSMutableArray *acts = [NSMutableArray new];
            for (MMFinding *f in trimmable) [acts addObject:[me actionFor:f step:MMStopTerm]];
            [me menuRun:acts];
        })];
    }
    m.actions = actions;

    NSMutableArray *sections = [NSMutableArray new];
    NSMutableArray *rows = [NSMutableArray new];
    for (MMFinding *f in quit) {
        BOOL stuck = [f.facts[@"quitAsked"] boolValue];
        [rows addObject:MMMinMacsRow(f.title, @[MMBytes(f.cost.ramBytes), [Pct(f.cost.cpuPercent) stringByAppendingString:@" CPU"], stuck ? @"did not quit" : @""],
                                     stuck ? MMRowMarkBlocked : MMRowMarkGoes, f.findingID)];
    }
    if (rows.count) [sections addObject:MMMinMacsSection(@"Will quit", rows)];
    rows = [NSMutableArray new];
    for (MMFinding *f in trim)
        [rows addObject:MMMinMacsRow(f.title, @[MMBytes(f.cost.ramBytes), [Pct(f.cost.cpuPercent) stringByAppendingString:@" CPU"],
                                               [f.facts[@"canTrim"] boolValue] ? @"trims noise tabs" : @"tabs cannot be read"], MMRowMarkQuiet, f.findingID)];
    if (rows.count) [sections addObject:MMMinMacsSection(@"Browsers", rows)];
    rows = [NSMutableArray new];
    for (MMFinding *f in spared) {
        NSArray *ports = f.facts[@"ports"];
        NSString *why = f.facts[@"agent"] ? [f.facts[@"agent"] stringByAppendingString:@" works"]
                      : ports.count ? [@"serving :" stringByAppendingString:[ports.firstObject stringValue]] : @"remote debugging";
        [rows addObject:MMMinMacsRow(f.title, @[MMBytes(f.cost.ramBytes), [Pct(f.cost.cpuPercent) stringByAppendingString:@" CPU"], why], MMRowMarkWorking, f.findingID)];
    }
    if (rows.count) [sections addObject:MMMinMacsSection(@"Spared", rows)];
    rows = [NSMutableArray new];
    for (MMFinding *f in agents) {
        NSString *project = [f.facts[@"project"] lastPathComponent];
        MMAgentState st = MMAgentUnknown;
        for (MMAgentState x = MMAgentUnknown; x <= MMAgentIdle; x++) if ([StateWord(x) isEqual:f.facts[@"state"]]) st = x;
        [rows addObject:MMMinMacsRow(f.title, @[project ?: @"", MMBytes(f.cost.ramBytes), StateWord(st)], AgentMark(st), f.findingID)];
    }
    if (rows.count) [sections addObject:MMMinMacsSection(@"Agents", rows)];
    rows = [NSMutableArray new];
    for (MMFinding *f in unsorted)
        [rows addObject:MMMinMacsRow(f.title, @[MMBytes(f.cost.ramBytes), [Pct(f.cost.cpuPercent) stringByAppendingString:@" CPU"]], MMRowMarkQuiet, f.findingID)];
    if (rows.count) [sections addObject:MMMinMacsSection(@"Unsorted", rows)];
    m.sections = [sections subarrayWithRange:NSMakeRange(0, MIN(4, sections.count))];

    NSMutableArray *more = [NSMutableArray new];
    NSArray<MMUndoRecord *> *back = NSThread.isMainThread ? self.restorableRecords ?: @[] : Restorable();
    if (back.count) {
        [more addObject:MMMinMacsAction([NSString stringWithFormat:@"Restore %@", MMPlural((NSInteger)back.count, @"Closed Item")],
                                        MMAgo(back.firstObject.at), nil, ^(BOOL option) {
            dispatch_async(MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED), ^{
                [me restore:nil dryRun:NO];
                dispatch_async(dispatch_get_main_queue(), ^{ [MMGraph.shared rebuild:@"minmacs.restore"]; });
            });
        })];
    }
    [more addObject:MMMinMacsAction(@"Edit Rules…", nil, nil, ^(BOOL option) {
        [MMMinMacsRules.shared reload];
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:MMMinMacsRules.shared.path]];
    })];
    m.more = more;
    return m;
}

#pragma mark Cards

/// The id of WorkForest's finding for the checkout an owner names. The owner holds the path as the index kept it, and
/// the finding is named by the resolved one, which differs under /tmp or a root that is a link. Issue #101.
static NSString *WorktreeLinkID(NSString *path, MMSnapshot *s) {
    MMWorktree *w = nil;
    for (MMWorktree *x in s.facts.worktrees) if (MMWorktreeIsAt(x, path)) { w = x; break; }
    return [@"workforest:worktree:" stringByAppendingString:(w.realPath ?: path) ?: @""];
}

/// "uses the most energy" for the app with the highest rank, a softer word for the next two, nil for the rest.
static NSString *EnergyWords(MMFinding *f, MMSnapshot *s) {
    if (f.cost.energyRank <= 0) return nil;
    NSArray *apps = [AllApps(s) sortedArrayUsingComparator:^NSComparisonResult(MMFinding *x, MMFinding *y) {
        return x.cost.energyRank > y.cost.energyRank ? NSOrderedAscending : x.cost.energyRank < y.cost.energyRank ? NSOrderedDescending : NSOrderedSame;
    }];
    NSUInteger i = [apps indexOfObject:f];
    if (i == 0) return @"uses the most energy";
    if (i != NSNotFound && i < 3) return @"in the top three";
    return nil;
}

- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s {
    if ([f.kind isEqualToString:@"agent"]) return [self agentCard:f snapshot:s];
    MMCardSpec *c = MMMinMacsCard();
    MMMinMacsGroup g = GroupOf(f);
    NSString *bid = f.facts[@"bundleID"];
    // From the finding, so the card reads no undo log on main. The Force Quit action checks the log again.
    BOOL stuck = g == MMGroupQuit && [f.facts[@"quitAsked"] boolValue];
    c.title = f.title;
    switch (g) {
        case MMGroupQuit:
            c.mark = stuck ? MMRowMarkBlocked : MMRowMarkGoes;
            c.statusWord = stuck ? @"Did not quit." : @"Goes on Quit Apps.";
            c.statusText = stuck ? @"It may be asking to save. Force Quit closes it now, and unsaved changes are lost."
                                 : @"It is on the close list, and nothing uses it. Restore opens it again.";
            break;
        case MMGroupTrim:
            c.mark = MMRowMarkQuiet; c.statusWord = @"Stays.";
            c.statusText = [f.facts[@"canTrim"] boolValue]
                ? [NSString stringWithFormat:@"Browsers are trimmed, not quit. Trim Tabs closes noise tabs such as %@.", [self noiseExample]]
                : @"MinMacs cannot read this browser's tabs, so it leaves it running.";
            break;
        case MMGroupSpared:
            c.mark = MMRowMarkWorking; c.statusWord = @"Stays.";
            c.statusText = f.facts[@"agent"] ? [NSString stringWithFormat:@"%@ started it and is working. MinMacs looks again once the agent is idle.", f.facts[@"agent"]]
                                             : [f.facts[@"ports"] count]
                ? [NSString stringWithFormat:@"It serves on 127.0.0.1:%@, so an agent or tool may use it.", [[f.facts[@"ports"] valueForKey:@"stringValue"] componentsJoinedByString:@", :"]]
                : @"Remote debugging is on, so an automation tool may drive it.";
            break;
        case MMGroupKept:
            c.mark = MMRowMarkQuiet; c.statusWord = @"Stays.";
            c.statusText = @"It is on the keep list, so MinMacs never quits it.";
            break;
        case MMGroupUnsorted:
            c.mark = MMRowMarkQuiet; c.statusWord = @"Stays.";
            c.statusText = @"It is on no list, so MinMacs only lists it. Quit on MinMacs puts it on the close list.";
            break;
    }
    NSMutableArray *facts = [NSMutableArray new];
    [facts addObject:MMMinMacsFact(@"Uses", Uses(f.cost.ramBytes, f.cost.cpuPercent))];
    NSString *energy = EnergyWords(f, s);
    if (energy) [facts addObject:MMMinMacsFact(@"Energy", energy)];
    [facts addObject:MMMinMacsFact(@"Processes", [f.facts[@"processes"] stringValue])];
    NSString *list = @{@"keep": @"keep list", @"close": @"close list", @"unsorted": @"none"}[f.facts[@"verdict"]];
    [facts addObject:MMMinMacsFact(@"List", list)];
    if (f.owner.kind == MMOwnerWorkstream || f.owner.kind == MMOwnerWorktree) {
        NSString *path = f.owner.kind == MMOwnerWorkstream ? f.owner.key : f.owner.path;
        MMCardFact *link = MMMinMacsFact(@"Worktree", f.owner.name);
        link.linkExpert = @"workforest"; link.linkFindingID = WorktreeLinkID(path, s);
        [facts addObject:link];
    }
    c.facts = [facts subarrayWithRange:NSMakeRange(0, MIN(5, facts.count))];

    __weak MMMinMacsExpert *me = self;
    NSMutableArray *actions = [NSMutableArray new];
    // The status already says why it stays, so the dimmed Quit only names the rule in a few words.
    NSString *keep = g == MMGroupSpared ? @"in use" : g == MMGroupKept ? @"on the keep list" : f.keepReasons.count ? MMCut(f.keepReasons.firstObject, 40) : nil;
    if (stuck) [actions addObject:MMMinMacsAction(@"Force Quit", nil, nil, ^(BOOL o) { [me menuRun:@[[me actionFor:f step:MMStopKill]]]; })];
    else [actions addObject:MMMinMacsAction(@"Quit", nil, keep, ^(BOOL o) { [me menuRun:@[[me actionFor:f step:MMStopTerm]]]; })];
    if (g == MMGroupTrim && f.proposal) [actions addObject:MMMinMacsAction(@"Trim Tabs", nil, nil, ^(BOOL o) { [me menuRun:@[[me actionFor:f step:MMStopTerm]]]; })];
    MMMinMacsVerdict v = (MMMinMacsVerdict)MAX(0, MMMinMacsVerdictFrom(f.facts[@"verdict"]));
    // The rules file is written on the act queue, so main never waits on disk. The rebuild after it shows the change.
    void (^sort)(MMMinMacsVerdict) = ^(MMMinMacsVerdict to) {
        dispatch_async(MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED), ^{
            [MMMinMacsRules.shared setVerdict:to forBundleID:bid];
            [MMGraph.shared rebuild:@"minmacs.rules"];
        });
    };
    if (v != MMMinMacsKeep) [actions addObject:MMMinMacsAction(@"Always Keep", nil, nil, ^(BOOL o) { sort(MMMinMacsKeep); })];
    if (v != MMMinMacsClose) [actions addObject:MMMinMacsAction(@"Quit on MinMacs", nil, nil, ^(BOOL o) { sort(MMMinMacsClose); })];
    if (v != MMMinMacsUnsorted) [actions addObject:MMMinMacsAction(@"Leave Unsorted", nil, nil, ^(BOOL o) { sort(MMMinMacsUnsorted); })];
    BOOL ignores = [MMMinMacsRules.shared ignoresServing:bid];
    if ((g == MMGroupSpared && !f.facts[@"agent"]) || (ignores && [f.facts[@"ports"] count])) {
        [actions addObject:MMMinMacsAction(ignores ? @"Spare When Serving" : @"Close Even When Serving", nil, nil, ^(BOOL o) {
            dispatch_async(MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED), ^{
                [MMMinMacsRules.shared setIgnoresServing:!ignores forBundleID:bid];
                [MMGraph.shared rebuild:@"minmacs.rules"];
            });
        })];
    }
    c.actions = actions;
    return c;
}

- (MMCardSpec *)agentCard:(MMFinding *)f snapshot:(MMSnapshot *)s {
    MMCardSpec *c = MMMinMacsCard();
    NSString *state = f.facts[@"state"];
    MMAgentState st = MMAgentUnknown;
    for (MMAgentState x = MMAgentUnknown; x <= MMAgentIdle; x++) if ([StateWord(x) isEqual:state]) st = x;
    NSString *project = [f.facts[@"project"] length] ? [f.facts[@"project"] stringByAbbreviatingWithTildeInPath] : nil;
    c.title = project ? [NSString stringWithFormat:@"%@ in %@", f.title, [project lastPathComponent]] : f.title;
    c.mark = AgentMark(st);
    c.statusWord = @{@"working": @"Works.", @"waits on you": @"Waits on you.", @"idle": @"Idle."}[state] ?: @"Not known.";
    c.statusText = st == MMAgentWorking || st == MMAgentWaiting ? @"MinMacs spares every app it starts while it works."
                                                               : @"Apps it started are quit like any other app on the close list.";
    NSMutableArray *facts = [NSMutableArray new];
    if (project) [facts addObject:MMMinMacsFact(@"Project", project)];
    [facts addObject:MMMinMacsFact(@"Uses", Uses(f.cost.ramBytes, f.cost.cpuPercent))];
    if ([f.facts[@"why"] length]) [facts addObject:MMMinMacsFact(@"Signal", f.facts[@"why"])];
    if (f.owner.kind == MMOwnerWorkstream || f.owner.kind == MMOwnerWorktree) {
        MMCardFact *link = MMMinMacsFact(@"Worktree", f.owner.name);
        link.linkExpert = @"workforest";
        link.linkFindingID = WorktreeLinkID(f.owner.kind == MMOwnerWorkstream ? f.owner.key : f.owner.path, s);
        [facts addObject:link];
    }
    c.facts = facts;
    c.actions = @[];
    return c;
}

- (NSString *)badgeFor:(MMSnapshot *)s { return nil; }

- (NSString *)accessibilityStateFor:(MMSnapshot *)s {
    NSUInteger quit = AppsIn(s, MMGroupQuit).count;
    return quit ? [MMPlural((NSInteger)quit, @"app") stringByAppendingString:@" to quit"] : MMPlural((NSInteger)AllApps(s).count, @"app");
}

- (BOOL)fieldEmptyIn:(MMSnapshot *)s { return AllApps(s).count == 0; }

#pragma mark Status and restore

- (NSDictionary *)statusJSON:(MMSnapshot *)s {
    NSArray *apps = AllApps(s), *quit = AppsIn(s, MMGroupQuit);
    NSMutableDictionary *agents = [@{@"working": @0, @"waiting": @0, @"idle": @0, @"unknown": @0} mutableCopy];
    for (MMFinding *a in AgentsIn(s)) {
        NSString *k = @{@"working": @"working", @"waits on you": @"waiting", @"idle": @"idle"}[a.facts[@"state"]] ?: @"unknown";
        agents[k] = @([agents[k] integerValue] + 1);
    }
    return @{@"expert": kExpert, @"apps": @(apps.count), @"memoryBytes": @(MemOf(apps)), @"cpu": @(round(CPUOf(apps))),
             @"quit": @(quit.count), @"quitMemoryBytes": @(MemOf(quit)), @"trim": @(AppsIn(s, MMGroupTrim).count),
             @"spared": @(AppsIn(s, MMGroupSpared).count), @"agents": agents, @"restorable": @(Restorable().count),
             @"mode": MMModeName(MMModeFor(kExpert))};
}

- (NSString *)statusLine:(MMSnapshot *)s {
    NSDictionary *j = [self statusJSON:s];
    NSMutableArray *parts = [NSMutableArray arrayWithObjects:MMPlural([j[@"apps"] integerValue], @"app"), MMBytes([j[@"memoryBytes"] unsignedLongLongValue]), nil];
    if ([j[@"quit"] integerValue]) [parts addObject:[NSString stringWithFormat:@"%ld to quit", (long)[j[@"quit"] integerValue]]];
    if ([j[@"spared"] integerValue]) [parts addObject:[NSString stringWithFormat:@"%ld spared", (long)[j[@"spared"] integerValue]]];
    NSInteger working = [j[@"agents"][@"working"] integerValue] + [j[@"agents"][@"waiting"] integerValue];
    if (working) [parts addObject:[MMPlural(working, @"agent") stringByAppendingString:@" working"]];
    if ([j[@"restorable"] integerValue]) [parts addObject:[NSString stringWithFormat:@"%ld to restore", (long)[j[@"restorable"] integerValue]]];
    return [@"MinMacs: " stringByAppendingString:[parts componentsJoinedByString:@", "]];
}

- (NSArray<NSDictionary *> *)restore:(NSString *)rid dryRun:(BOOL)dryRun {
    NSArray<MMUndoRecord *> *records;
    if (rid.length) {
        MMUndoRecord *r = [MMUndo.shared record:rid];
        if (!r || ![r.expert isEqualToString:kExpert]) return @[@{@"rid": rid, @"ok": @NO, @"problem": @"no MinMacs record with that id"}];
        records = @[r];
    } else records = Restorable();
    NSMutableArray *out = [NSMutableArray new];
    for (MMUndoRecord *r in records) {
        NSMutableDictionary *res = [@{@"rid": r.rid, @"subject": r.subject ?: @"", @"kind": r.kind ?: @""} mutableCopy];
        NSArray *tabs = [r.payload[@"tabs"] isKindOfClass:NSArray.class] ? r.payload[@"tabs"] : @[];
        NSDictionary *rl = [r.payload[@"relaunch"] isKindOfClass:NSDictionary.class] ? r.payload[@"relaunch"] : @{};
        if (dryRun) {
            res[@"ok"] = @YES;
            res[@"would"] = [r.kind isEqualToString:@"trim"] ? [NSString stringWithFormat:@"reopen %@ in %@", MMPlural((NSInteger)tabs.count, @"tab"), r.subject]
                                                             : [@"open " stringByAppendingString:r.subject ?: @"the app"];
            [out addObject:res];
            continue;
        }
        NSString *problem = nil;
        if ([r.kind isEqualToString:@"trim"] && !r.payload[@"reopen"]) {
            // Older trim records used relaunch and kept the URLs separately.
            @synchronized (MMMinMacsTrim.class) {
                MMUndoRecord *live = [MMUndo.shared record:r.rid];
                if (live.state == MMUndoDone && live.canRestore && !live.damage) {
                    if (!tabs.count) problem = @"its tabs cannot be read";
                    else {
                        NSMutableArray *urls = [NSMutableArray new];
                        for (id t in tabs) [urls addObject:[t isKindOfClass:NSDictionary.class] ? (t[@"url"] ?: NSNull.null) : NSNull.null];
                        problem = MMMinMacsReopenTabs(rl[@"bundleID"], rl[@"url"], urls);
                    }
                }
                if (!problem) problem = [MMUndo.shared restore:r.rid];
            }
        } else {
            problem = [MMUndo.shared restore:r.rid];
        }
        res[@"ok"] = @(problem == nil);
        if (problem) res[@"problem"] = problem;
        [out addObject:res];
    }
    return out;
}

#pragma mark Verbs

/// The MMArgs of the verb that runs on this thread. In the app a verb runs on core.sock's queue, and its lines must
/// go back through MMArgs to the person's terminal, not to the app's own stdout. With no MMArgs, plain stdout and stderr.
static NSString *const kArgsKey = @"no.guerrilla.minmacs.minmacs.args";
static void Emit(NSString *s, BOOL err) {
    MMArgs *a = NSThread.currentThread.threadDictionary[kArgsKey];
    if ([s hasSuffix:@"\n"]) s = [s substringToIndex:s.length - 1];
    if (a && err) [a error:@"%@", s];
    else if (a) [a print:@"%@", s];
    else fputs([s stringByAppendingString:@"\n"].UTF8String, err ? stderr : stdout);
}
static void Print(NSString *s) { Emit(s ?: @"", NO); }
static void Err(NSString *s) { Emit(s ?: @"", YES); }
/// Runs a verb with its MMArgs on the thread, so Print and Err reach the CLI that asked.
static int WithArgs(MMArgs *a, int (^run)(void)) {
    NSMutableDictionary *td = NSThread.currentThread.threadDictionary;
    id before = td[kArgsKey];
    if (a) td[kArgsKey] = a;
    @try { return run(); }
    @finally { if (before) td[kArgsKey] = before; else [td removeObjectForKey:kArgsKey]; }
}
static void PrintJSON(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    Print([[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"{}");
}
static BOOL BadHostOption(MMArgs *args) {
    if (![args has:@"--only-host"]) return NO;
    NSArray<NSString *> *words = args.all;
    for (NSUInteger i = 0; i < words.count; i++) {
        NSString *word = words[i], *value = nil;
        if ([word isEqualToString:@"--"]) break;
        if ([word isEqualToString:@"--only-host"]) value = i + 1 < words.count ? words[++i] : @"";
        if ([word hasPrefix:@"--only-host="]) value = [word substringFromIndex:@"--only-host=".length];
        if (value && (!value.length || [value hasPrefix:@"--"])) return YES;
    }
    return NO;
}

static NSDictionary *AppJSON(MMFinding *f) {
    NSMutableDictionary *j = [@{@"name": f.title ?: @"", @"bundleID": f.facts[@"bundleID"] ?: @"", @"pid": f.facts[@"pid"] ?: @0,
                                @"cpu": f.facts[@"cpu"] ?: @0, @"memoryBytes": @(f.cost.ramBytes), @"processes": f.facts[@"processes"] ?: @0,
                                @"group": f.facts[@"group"] ?: @"", @"id": f.findingID} mutableCopy];
    if (f.facts[@"reason"]) j[@"reason"] = f.facts[@"reason"];
    return j;
}

static void PrintGroup(NSString *title, NSArray<MMFinding *> *fs, BOOL reasons) {
    if (!fs.count) return;
    Print([NSString stringWithFormat:@"%@: %lu", title, (unsigned long)fs.count]);
    for (MMFinding *f in fs) {
        NSString *row = [NSString stringWithFormat:@"  %5@  %8@  %-28@ %@", Pct(f.cost.cpuPercent), MMBytes(f.cost.ramBytes), MMCut(f.title, 28), f.facts[@"bundleID"]];
        if (reasons && f.facts[@"reason"]) row = [row stringByAppendingFormat:@"  %@", f.facts[@"reason"]];
        Print(row);
    }
}

/// The app findings a target names: a bundle id or a pid, or every app on the close list for --all.
static NSArray<MMFinding *> *Targets(MMSnapshot *s, NSString *target, BOOL all, BOOL trim) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMFinding *f in AllApps(s)) {
        if (all) { if (GroupOf(f) == (trim ? MMGroupTrim : MMGroupQuit) && (!trim || f.proposal)) [out addObject:f]; continue; }
        if ([f.facts[@"bundleID"] isEqual:target] || [[f.facts[@"pid"] stringValue] isEqual:target]) [out addObject:f];
    }
    return out;
}

- (int)apps:(MMArgs *)args {
    if (BadHostOption(args)) {
        Err(@"usage: minmacs apps trim [<bundle-id>] [--only-host <host>]: --only-host takes a host");
        return 2;
    }
    BOOL json = args.json, dry = args.dryRun;
    BOOL force = [args has:@"--force"] && ![args option:@"--force"];
    BOOL all = [args has:@"--all"] && ![args option:@"--all"];
    NSArray *plain = args.words;
    NSString *sub = plain.firstObject ?: @"list", *arg = plain.count > 1 ? plain[1] : nil, *arg2 = plain.count > 2 ? plain[2] : nil;
    MMMinMacsRules *rules = MMMinMacsRules.shared;

    if ([sub isEqualToString:@"rules"]) { if (json) PrintJSON(@{@"path": rules.path ?: @""}); else Print(rules.path); return 0; }
    if ([sub isEqualToString:@"classify"]) {
        if (!arg) { Err(@"usage: minmacs apps classify <url|host>"); return 2; }
        NSString *h = ([NSURL URLWithString:arg].host ?: arg).lowercaseString;
        if ([h hasPrefix:@"www."]) h = [h substringFromIndex:4];
        NSString *verdict = [rules tabVerdictForHost:h];
        if (json) PrintJSON(@{@"host": h, @"verdict": verdict ?: @""}); else Print(verdict);
        return 0;
    }
    NSInteger to = MMMinMacsVerdictFrom(sub);
    if (to >= 0) {
        if (!arg) { Err([NSString stringWithFormat:@"usage: minmacs apps %@ <bundle-id>", sub]); return 2; }
        if (!dry) [rules setVerdict:(MMMinMacsVerdict)to forBundleID:arg];
        NSString *verdict = dry ? sub : MMMinMacsVerdictName([rules verdictFor:arg]);
        if (json) PrintJSON(@{@"bundleID": arg, @"verdict": verdict ?: @"", @"dryRun": @(dry)});
        else if (dry) Print([NSString stringWithFormat:@"would set %@ to %@", arg, sub]);
        else Print([NSString stringWithFormat:@"%@: %@", arg, verdict]);
        return 0;
    }
    if ([sub isEqualToString:@"serving"]) {
        if (!arg2 || !([arg isEqualToString:@"on"] || [arg isEqualToString:@"off"])) { Err(@"usage: minmacs apps serving on|off <bundle-id>"); return 2; }
        if (!dry) [rules setIgnoresServing:[arg isEqualToString:@"off"] forBundleID:arg2];
        BOOL serving = dry ? [arg isEqualToString:@"on"] : ![rules ignoresServing:arg2];
        if (json) PrintJSON(@{@"bundleID": arg2, @"serving": @(serving), @"dryRun": @(dry)});
        else if (dry) Print([NSString stringWithFormat:@"would turn serving %@ for %@", arg, arg2]);
        else Print([NSString stringWithFormat:@"%@: serving %@", arg2, serving ? @"on" : @"off"]);
        return 0;
    }
    if (![@[@"list", @"plan", @"quit", @"trim"] containsObject:sub]) {
        Err(@"usage: minmacs apps [list | plan | quit <bundle-id|pid> [--force] | quit --all | trim [<bundle-id>] [--only-host <host>] |\n"
             "                     keep|close|unsorted <bundle-id> | serving on|off <bundle-id> | classify <url> | rules] [--json] [--dry-run]");
        return 2;
    }
    if ([sub isEqualToString:@"quit"] && force && !dry && args.noPerson && (![args has:@"--yes"] || [args option:@"--yes"])) {
        Err(@"not stopped: --force sends SIGKILL, and nobody is at the terminal to confirm it. Add --yes to send it");
        return 2;
    }
    MMSnapshot *s = [self snapshotNow];
    if (!s) { Err(@"minmacs: Core is not running, so there are no facts to read"); return 1; }

    if ([sub isEqualToString:@"list"] || [sub isEqualToString:@"plan"]) {
        NSArray *quit = AppsIn(s, MMGroupQuit);
        if (json) {
            NSArray *(^enc)(NSArray *) = ^NSArray *(NSArray *fs) { NSMutableArray *o = [NSMutableArray new]; for (MMFinding *f in fs) [o addObject:AppJSON(f)]; return o; };
            NSMutableArray *agents = [NSMutableArray new];
            for (MMFinding *a in AgentsIn(s)) [agents addObject:a.facts];
            PrintJSON(@{@"quit": enc(quit), @"trim": enc(AppsIn(s, MMGroupTrim)), @"spared": enc(AppsIn(s, MMGroupSpared)),
                        @"keep": enc(AppsIn(s, MMGroupKept)), @"unsorted": enc(AppsIn(s, MMGroupUnsorted)), @"agents": agents,
                        @"reclaimableMemoryBytes": @(MemOf(quit)), @"reclaimableCPU": @(round(CPUOf(quit))),
                        @"thermal": @(s.facts.power.thermal), @"memoryPressure": @(s.facts.power.memoryPressure ?: 1)});
            return 0;
        }
        PrintGroup(@"Will quit", quit, NO);
        PrintGroup(@"Browsers, trimmed not quit", AppsIn(s, MMGroupTrim), YES);
        PrintGroup(@"Spared, in use by an agent or tool", AppsIn(s, MMGroupSpared), YES);
        PrintGroup(@"Kept", AppsIn(s, MMGroupKept), NO);
        PrintGroup(@"Unsorted, never touched", AppsIn(s, MMGroupUnsorted), NO);
        for (MMFinding *a in AgentsIn(s))
            Print([NSString stringWithFormat:@"Agent %@: %@, %@", a.title, a.facts[@"state"], [a.facts[@"project"] length] ? [a.facts[@"project"] stringByAbbreviatingWithTildeInPath] : @"no folder"]);
        Print([NSString stringWithFormat:@"Reclaimable by quitting: %@ CPU, %@", Pct(CPUOf(quit)), MMBytes(MemOf(quit))]);
        return 0;
    }

    BOOL trim = [sub isEqualToString:@"trim"];
    NSString *only = [args option:@"--only-host"].lowercaseString;
    if ([only hasSuffix:@"."] && only.length > 1) only = [only substringToIndex:only.length - 1];
    if (!arg && !all && !trim) { Err(@"minmacs: name an app by bundle id or pid, or pass --all"); return 2; }
    NSArray<MMFinding *> *targets = Targets(s, arg, all || (trim && !arg), trim);
    if (!targets.count) {
        if (json) PrintJSON(@{@"results": @[]}); else Print(trim ? @"no browser to trim" : @"nothing to quit");
        return arg && !all ? 1 : 0;
    }
    NSMutableArray *results = [NSMutableArray new];
    int status = 0;
    for (MMFinding *f in targets) {
        id<MMAction> a = [self actionFor:f step:force && !trim ? MMStopKill : MMStopTerm];
        if ([a isKindOfClass:MMMinMacsTrim.class]) ((MMMinMacsTrim *)a).onlyHost = only;
        if (!a || (trim && ![a isKindOfClass:MMMinMacsTrim.class])) {
            [results addObject:@{@"id": f.findingID, @"ok": @NO, @"problem": @"it is not a browser MinMacs can trim"}];
            status = MAX(status, 1);
            continue;
        }
        if (dry) {
            __block NSString *what = nil, *why = nil;
            // The same checks MMRunAction makes before it acts: the recheck, then MustKeep on fresh facts.
            RunOffMain(^{
                NSString *r = [a recheck];
                if (r.length) why = [@"cannot run now: " stringByAppendingString:r];
                else { NSString *keep = MMMustKeep(f, [MMGraph.shared freshFactsFor:f], nil, self.policy); if (keep) why = [@"kept: " stringByAppendingString:keep]; }
                what = why ? nil : [a dryRun];
            });
            [results addObject:@{@"id": f.findingID, @"ok": @(why == nil), @"would": what ?: @"", @"problem": why ?: @""}];
            if (why) status = MAX(status, 1);  // as the real quit exits 1 when MinMacs keeps the app
            continue;
        }
        NSString *err = nil;
        MMUndoRecord *r = [self run:a by:@"cli" error:&err];
        BOOL ok = r && r.state == MMUndoDone;
        NSMutableDictionary *res = [@{@"id": f.findingID, @"ok": @(ok), @"title": f.title ?: @""} mutableCopy];
        if (r) res[@"rid"] = r.rid;
        if (!ok) res[@"problem"] = err ?: r.error ?: @"it failed";
        if ([r.payload[@"closed"] isKindOfClass:NSArray.class]) res[@"closed"] = r.payload[@"closed"];
        [results addObject:res];
        status = MAX(status, ok ? 0 : MMExitFailed);
    }
    if (json) PrintJSON(@{@"results": results});
    else for (NSDictionary *res in results) {
        if (dry) Print([res[@"ok"] boolValue] ? res[@"would"] : [NSString stringWithFormat:@"would not run: %@", res[@"problem"]]);
        else if ([res[@"ok"] boolValue]) Print(trim ? [NSString stringWithFormat:@"trimmed %@: closed %@", res[@"title"], MMPlural((NSInteger)[res[@"closed"] count], @"tab")]
                                                    : [NSString stringWithFormat:@"%@ %@", force ? @"force quit" : @"quit", res[@"title"]]);
        else Print([NSString stringWithFormat:@"%@: %@", res[@"title"] ?: res[@"id"], res[@"problem"]]);
    }
    return status;
}

- (int)status:(MMArgs *)args {
    MMSnapshot *s = [self snapshotNow];
    if (!s) { Err(@"minmacs: Core is not running, so there are no facts to read"); return 1; }
    if (args.json) PrintJSON([self statusJSON:s]); else Print([self statusLine:s]);
    return 0;
}

- (int)restoreVerb:(MMArgs *)args {
    BOOL json = args.json, dry = args.dryRun;
    NSString *rid = args.words.firstObject;
    __block NSArray *results = nil;
    RunOffMain(^{ results = [self restore:rid dryRun:dry]; });
    NSInteger bad = 0;
    for (NSDictionary *r in results) bad += ![r[@"ok"] boolValue];
    if (json) PrintJSON(@{@"expert": kExpert, @"results": results});
    else {
        for (NSDictionary *r in results)
            Print(dry ? [@"would " stringByAppendingString:r[@"would"] ?: @""]
                      : [r[@"ok"] boolValue] ? [@"restored " stringByAppendingString:r[@"subject"]]
                                             : [NSString stringWithFormat:@"%@: %@", [r[@"subject"] length] ? r[@"subject"] : r[@"rid"], r[@"problem"]]);
        if (!dry) Print([NSString stringWithFormat:@"MinMacs restored %ld of %@", (long)(results.count - bad), MMPlural((NSInteger)results.count, @"item")]);
    }
    return bad ? 1 : 0;
}

- (NSArray<MMVerbSpec *> *)verbs {
    __weak MMMinMacsExpert *me = self;
    return @[
        MMMinMacsVerb(@"apps", @"apps [list | plan | quit <bundle-id|pid> [--force] | quit --all | trim [<bundle-id>] [--only-host <host>] | "
                                            "keep|close|unsorted <bundle-id> | serving on|off <bundle-id> | classify <url> | rules] [--json] [--dry-run]"
                                            "   the apps MinMacs would quit or trim, and quits, trims or sorts them",
                      YES, ^int(MMArgs *a) { return WithArgs(a, ^int { return [me apps:a]; }); }),
        MMMinMacsVerb(@"status", @"status [--json]", NO, ^int(MMArgs *a) { return WithArgs(a, ^int { return [me status:a]; }); }),
        MMMinMacsVerb(@"restore", @"restore [rid] [--json] [--dry-run]", YES, ^int(MMArgs *a) { return WithArgs(a, ^int { return [me restoreVerb:a]; }); }),
    ];
}

@end

#pragma mark - Policy

@implementation MMMinMacsPolicy

/// On facts read now: the app must run as the same instance, and its group must still let it go.
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    if ([f.kind isEqualToString:@"agent"]) return @"MinMacs never quits an agent";
    BOOL other = NO;
    MMFinding *now = [self.expert appMatching:f.findingID instance:f.instanceKey in:facts otherInstance:&other];
    if (!now) return other ? @"it quit and opened again since" : @"it is no longer running";
    if (now.keepReasons.count) return now.keepReasons.firstObject;
    if (GroupOf(now) == MMGroupUnsorted) return @"on no list";
    return nil;
}

- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }

/// Proactive never quits an app. Eager quits a close-list app only while memory pressure or heat is high.
/// No mode trims tabs on its own.
- (NSString *)modeKeeps:(MMFinding *)f mode:(MMMode)m review:(MMReview *)r {
    if ([f.proposal.verb isEqualToString:@"trim"]) return @"MinMacs trims tabs only when you ask";
    if (m != MMModeEager) return @"Proactive never quits an app on its own";
    // The load when the finding was made, which is at most one tick old.
    if ([f.facts[@"pressure"] integerValue] < 2 && [f.facts[@"thermal"] integerValue] < NSProcessInfoThermalStateSerious)
        return @"Eager quits apps only while memory pressure or heat is high";
    return nil;
}

@end

#pragma mark - Quit

@implementation MMMinMacsQuit

- (NSString *)kind { return @"quit"; }
- (MMProcKey)key { return MMMinMacsProcKey(self.finding.instanceKey); }

- (NSString *)recheck {
    MMProcKey k = self.key;
    if (k.pid <= 1) return @"cannot verify which process it is";
    if (!MMProcAlive(k)) return @"it has already quit";
    if (self.step == MMStopKill && ![self.expert quitAskedFor:self.finding]) return @"Force Quit comes only after Quit";
    return nil;
}

- (NSString *)dryRun {
    return self.step == MMStopKill ? [NSString stringWithFormat:@"would force quit %@, pid %d. Unsaved changes are lost.", self.finding.title, self.key.pid]
                                   : [NSString stringWithFormat:@"would quit %@, pid %d. Restore opens it again.", self.finding.title, self.key.pid];
}

- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMFinding *f = self.finding;
    NSMutableDictionary *rl = [@{@"bundleID": f.facts[@"bundleID"] ?: @"", @"pid": f.instanceKey ?: @"",
                                 @"step": self.step == MMStopKill ? @"kill" : @"term"} mutableCopy];
    if ([f.facts[@"bundlePath"] length]) rl[@"url"] = f.facts[@"bundlePath"];
    [MMUndo.shared note:record payload:@{@"relaunch": rl}];
    NSTimeInterval grace = self.step == MMStopKill ? MIN(5, self.expert.grace) : self.expert.grace;
    NSArray *left = MMQuitApps(@[KeyValue(self.key)], self.step, grace);
    if (!left.count) return YES;
    if (error) *error = self.step == MMStopKill ? @"it still runs after Force Quit"
                                                : [NSString stringWithFormat:@"it did not quit in %.0f seconds. It may be asking to save. Force Quit is the second request", grace];
    return NO;
}

@end

#pragma mark - Trim

@implementation MMMinMacsTrim

- (NSString *)kind { return @"trim"; }

/// The noise tabs the bridge reads now, or nil with *why.
- (NSArray<MMMinMacsTab *> *)targets:(NSArray<MMMinMacsTab *> **)all why:(NSString **)why {
    MMFinding *f = self.finding;
    MMProcKey key = MMMinMacsProcKey(f.instanceKey);
    if (!MMProcAlive(key)) { if (why) *why = @"it has already quit"; return nil; }
    NSString *err = nil;
    NSArray<MMMinMacsTab *> *tabs = [MMMinMacsTabBridgeNow() tabsOf:key.pid bundleID:f.facts[@"bundleID"] error:&err];
    if (!tabs) { if (why) *why = err ?: @"its tabs cannot be read"; return nil; }
    if (all) *all = tabs;
    MMMinMacsRules *rules = MMMinMacsRules.shared;
    NSMutableArray *noise = [NSMutableArray new];
    for (MMMinMacsTab *t in tabs) {
        if (t.privateWindow || !MMMinMacsPortOf(t.url) || ![[rules tabVerdictForHost:t.host] isEqualToString:@"noise"]) continue;
        if (self.onlyHost.length && !([t.host isEqualToString:self.onlyHost] || [t.host hasSuffix:[@"." stringByAppendingString:self.onlyHost]])) continue;
        [noise addObject:t];
    }
    return noise;
}

- (NSString *)recheck {
    MMProcKey k = MMMinMacsProcKey(self.finding.instanceKey);
    if (k.pid <= 1) return @"cannot verify which process it is";
    if (!MMProcAlive(k)) return @"it has already quit";
    if (!MMMinMacsCanTrim(self.finding.facts[@"bundleID"])) return @"MinMacs cannot read this browser's tabs";
    NSString *why = nil;
    NSArray *noise = [self targets:NULL why:&why];
    if (!noise) return why;
    return noise.count ? nil : @"no noise tabs are open";
}

- (NSString *)dryRun {
    NSArray *all = nil;
    NSArray<MMMinMacsTab *> *noise = [self targets:&all why:NULL];
    NSMutableOrderedSet *hosts = [NSMutableOrderedSet new];
    for (MMMinMacsTab *t in noise) [hosts addObject:t.host];
    return [NSString stringWithFormat:@"would close %lu of %@ in %@: %@", (unsigned long)noise.count, MMPlural((NSInteger)all.count, @"tab"),
            self.finding.title, [hosts.array componentsJoinedByString:@", "]];
}

- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMFinding *f = self.finding;
    NSString *why = nil;
    NSArray<MMMinMacsTab *> *noise = [self targets:NULL why:&why];
    if (!noise.count) { if (error) *error = why ?: @"no noise tabs are open"; return NO; }
    MMProcKey key = MMMinMacsProcKey(f.instanceKey);
    if (!MMProcAlive(key)) { if (error) *error = @"it has already quit"; return NO; }
    NSString *bid = f.facts[@"bundleID"];
    NSArray<MMMinMacsTab *> *closed = [MMMinMacsTabBridgeNow() close:noise pid:key.pid bundleID:bid];
    // Only the tabs that closed go in the record, so Restore never opens a tab twice.
    NSMutableArray *tabs = [NSMutableArray new], *hosts = [NSMutableArray new], *urls = [NSMutableArray new];
    for (MMMinMacsTab *t in closed) {
        [tabs addObject:@{@"url": t.url, @"host": t.host ?: @"", @"title": t.title ?: @""}];
        [hosts addObject:t.host ?: @""];
        [urls addObject:t.url];
    }
    if (closed.count) {
        [MMUndo.shared note:record payload:@{@"tabs": tabs, @"closed": hosts, @"pid": f.instanceKey,
                                           @"reopen": @{@"bundleID": bid, @"appPath": f.facts[@"bundlePath"] ?: @"", @"urls": urls}}];
        return YES;
    }
    if (error) *error = @"no tab closed. Each one had moved on since it was read";
    return NO;
}

@end

#pragma mark - Rule

@implementation MMMinMacsListRule

- (NSString *)ruleID { return @"minmacs.lists"; }

- (MMVerdict *)decide:(MMFinding *)f facts:(MMFacts *)facts {
    MMVerdict *v = [MMVerdict new];
    v.findingID = f.findingID; v.fingerprint = f.fingerprint; v.decidedBy = self.ruleID; v.confidence = 1;
    if ([f.kind isEqualToString:@"agent"]) { v.kind = MMVerdictKeep; v.reason = @"an agent"; }
    else switch (GroupOf(f)) {
        case MMGroupQuit: case MMGroupTrim: v.kind = MMVerdictGo; v.reason = @"on the close list, and nothing uses it"; break;
        case MMGroupSpared: case MMGroupKept: v.kind = MMVerdictKeep; v.reason = f.keepReasons.firstObject ?: @"kept"; break;
        case MMGroupUnsorted: v.kind = MMVerdictUnsure; v.reason = @"on no list"; break;
    }
    v.word = [MMMinMacsExpert.shared.words wordFor:v.kind];
    v.about = f.title;
    return v;
}

@end
