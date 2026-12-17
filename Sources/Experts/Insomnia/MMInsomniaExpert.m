// Insomnia on the shared core. See MMInsomnia.h.
// Ported from Insomnia's main.m: -apply:, -reconcile, -syncLid, -acquireAssertions, -enableLid: and the URL commands.
// The assertions are Core's MMAwake, one pair per working agent's pid, which ends on that pid's exit.
// The lid override is written through MMLidOverride inside MMRunAction, off main with a time limit.
// One pass runs on no.guerrilla.minmacs.insomnia.power, so main never waits on a process or the prefs.
#import "Core/MMStabilization.h"
#import <AppKit/AppKit.h>
#import "Experts/Insomnia/MMInsomnia.h"
#import "UI/MMFormat.h"
#import "UI/MMConfirm.h"
#import "Experts/Insomnia/MMINActions.h"
#include <sys/sysctl.h>

static NSString *const kExpert = @"insomnia";
static NSString *const kUnverifiedPower = @"cannot verify the power facts";
static const NSTimeInterval kWriteMemory = 15;      // a written lid value counts until a sample shows it
static const NSTimeInterval kRetryAfter = 300;      // a failed lid write waits this long before the same write again

typedef struct {
    NSDate *at;
    NSString *reason;
} MMINLidFailure;

static dispatch_queue_t PowerQueue(void) { return MMQueue(kExpert, @"power", QOS_CLASS_UTILITY); }
static dispatch_queue_t ActQueue(void) { return MMQueue(kExpert, @"act", QOS_CLASS_USER_INITIATED); }

static MMFinding *Subject(NSString *kind, NSString *key, NSString *title, NSDictionary *facts) {
    return [MMFinding expert:kExpert kind:kind stableKey:key build:^(MMFindingBuilder *b) {
        b.title = title; b.facts = facts;
        b.proposal = [MMProposal verb:kind title:title reversibility:MMReversibleNotNeeded];
    }];
}

#pragma mark - Actions

// The lid write, the hold and the setting are in MMINActions.m.

/// The keep checks. Both lid writes need fresh readback. Turning the override on also checks the guards.
@interface MMINPolicy : NSObject <MMExpertPolicy>
@property (weak) MMInsomniaExpert *expert;
@end

#pragma mark - The expert

@interface MMInsomniaExpert ()
@property (readwrite, strong) MMINState *state;      // atomic; written on the power queue
- (MMINClocks *)clocksNow;                           // power queue
- (MMINInput *)inputFor:(MMFacts *)facts;
@end

@implementation MMINPolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    if ([f.kind isEqualToString:@"hold"]) {
        // The pid must still be the same process, by its start time, in a sample taken now.
        if (!facts.sample) return @"cannot verify the process";
        MMProc *p = [facts.sample proc:(pid_t)[f.facts[@"pid"] intValue]];
        return p && [MMProcKeyString(p.key) isEqualToString:f.facts[@"process"]] ? nil : @"that process has exited";
    }
    if (![f.kind isEqualToString:@"lid"]) return nil;
    MMPower *p = facts.power;
    if (!p.lidOverrideKnown) return kUnverifiedPower;
    MMInsomniaExpert *e = self.expert;
    // The standalone app may have started since the pass. It owns the override then, both ways.
    if (facts.sample && [e inputFor:facts].otherApp) return @"Insomnia.app runs and sets it";
    if (![f.facts[@"want"] boolValue]) return nil;
    MMINPrefs *prefs = [MMINPrefs current];
    NSDate *now = e.clock ? e.clock() : NSDate.date;
    MMINClocks *c = MMINAdvance([e clocksNow], p, prefs, now);
    // Server Mode's own guards decide its override; lid mode's decide lid mode's.
    // The write may run when Server Mode is on and unbroken, or when lid mode's guards let it.
    NSString *pause = MMINPauseReason(p, prefs, c, now);
    if (prefs.server) {
        NSString *serverPause = MMINServerPause(p, prefs, c, now);
        pause = !serverPause ? nil : prefs.lid ? pause : serverPause;
    }
    if (pause) return [@"a guard pauses it: " stringByAppendingString:pause];
    if (p.lidOverride) return @"it is already on";
    return nil;
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

@implementation MMInsomniaExpert {
    // Power queue only.
    MMINClocks *_clocks;
    NSMutableDictionary<NSString *, NSDate *> *_last;    // a worker's key to when it last worked
    NSMutableSet<NSString *> *_skipped;                  // keys the person let sleep, until each exits
    NSNumber *_written; NSDate *_writtenAt;              // the last lid value written
    MMINLidFailure _lidFailures[2];                       // one backoff for clear and one for set
    NSDate *_lidAttemptFinishedAt;                       // compared with the Senses sample's time
    BOOL _ours, _darkened, _loaded;
    NSString *_label;
    MMSnapshot *_seen;                                   // the snapshot of the last pass
    BOOL _hooked;                                        // graph queue
    // Main only.
    BOOL _started;
    dispatch_source_t _tick;
    MMINPolicy *_policy;
}

+ (instancetype)shared {
    static MMInsomniaExpert *e; static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MMInsomniaExpert new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) {
        _last = [NSMutableDictionary new];
        _skipped = [NSMutableSet new];
        _policy = [MMINPolicy new];
        _policy.expert = self;
    }
    return self;
}

- (NSString *)expertID { return kExpert; }
- (NSString *)name { return @"Insomnia"; }
- (NSString *)symbol { return @"cup.and.saucer"; }
- (NSString *)legacyName { return @"insomnia"; }
- (MMVerdictWords *)words { return [MMVerdictWords keep:@"awake" go:@"sleep" unsure:@"unsure"]; }
- (NSDate *)now { return self.clock ? self.clock() : NSDate.date; }

- (MMINInput *)inputFor:(MMFacts *)facts { return self.inputFrom ? self.inputFrom(facts) : MMINInputFrom(facts); }

#pragma mark Findings

/// Issue #52. What findingsFrom: reads: each worker's kind, process, names, folder, why and whether it works. The
/// standalone app is read by the pass and by the policy on their own facts, never by a finding. So a process that
/// comes and goes elsewhere leaves the digest, and the graph hands back the last findings.
static uint64_t INMix(uint64_t x) {
    x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33;
    return x;
}
static uint64_t INStr(NSString *s, uint64_t salt) { return INMix((s ? s.hash ^ ((uint64_t)s.length << 40) : 0x5bd1e995ull) ^ INMix(salt)); }

- (uint64_t)inputDigestFrom:(MMFacts *)facts {
    NSArray<MMINWorker *> *workers = [self inputFor:facts].workers;
    uint64_t h = INMix(workers.count + 1);
    NSUInteger i = 0;
    for (MMINWorker *w in workers)   // in order, since the findings keep it
        h = INMix(h + ++i) ^ INMix(((uint64_t)(uint32_t)w.key.pid << 32) ^ w.key.startSec) ^ INStr(w.kind, 2) ^ INStr(w.name, 3) ^
            INStr(w.harness, 4) ^ INStr(w.sessionID, 5) ^ INStr(w.cwd, 6) ^ INStr(w.why, 7) ^ INStr(w.stableKey, 8) ^ INMix((uint64_t)w.working + 9);
    // The remote hosts: which serve, through what, and how many sessions. A host that stays put leaves it alone.
    for (MMRemoteHost *r in [self inputFor:facts].hosts)
        h = INMix(h + ++i) ^ INMix(((uint64_t)(uint32_t)r.key.pid << 32) ^ r.key.startSec) ^ INStr(r.hostID, 10) ^ INStr(r.how, 11) ^
            INStr(r.sessionWhat, 12) ^ INMix((uint64_t)r.available + 13) ^ INMix((uint64_t)r.attached + 14);
    return h;
}

- (NSArray<MMFinding *> *)findingsFrom:(MMFacts *)facts {
    NSMutableArray *out = [NSMutableArray new];
    for (MMINWorker *w in [self inputFor:facts].workers) {
        MMProcKey k = w.key;
        NSString *project = w.cwd.lastPathComponent;
        [out addObject:[MMFinding expert:kExpert kind:w.kind stableKey:w.stableKey build:^(MMFindingBuilder *b) {
            b.title = project.length ? [NSString stringWithFormat:@"%@ in %@", w.name, project] : w.name;
            b.instanceKey = MMProcKeyString(k);
            b.path = w.cwd;
            b.procs = @[[NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]];
            b.fingerprint = [NSString stringWithFormat:@"%@|%d", MMProcKeyString(k), w.working];
            b.facts = @{@"name": w.name ?: @"", @"harness": w.harness ?: @"", @"sessionID": w.sessionID ?: @"", @"cwd": w.cwd ?: @"",
                        @"pid": @(k.pid), @"start": @(k.startSec), @"working": @(w.working), @"why": w.why ?: @""};
        }]];
    }
    for (MMRemoteHost *r in [self inputFor:facts].hosts) {
        MMProcKey k = r.key;
        [out addObject:[MMFinding expert:kExpert kind:@"serving" stableKey:r.hostID build:^(MMFindingBuilder *b) {
            b.title = [r.name stringByAppendingString:@" serving"];
            if (k.pid > 1) { b.instanceKey = MMProcKeyString(k); b.procs = @[[NSValue valueWithBytes:&k objCType:@encode(MMProcKey)]]; }
            b.fingerprint = [NSString stringWithFormat:@"%d|%ld", r.available, (long)r.attached];
            b.facts = @{@"name": r.name ?: @"", @"how": r.how ?: @"", @"available": @(r.available), @"attached": @(r.attached), @"pid": @(k.pid)};
        }]];
    }
    [out addObject:[MMFinding expert:kExpert kind:@"lid" stableKey:@"override" build:^(MMFindingBuilder *b) { b.title = @"Lid override"; }]];
    if (!_hooked) {
        _hooked = YES;
        // The app has a delegate. The CLI, the render tool and the tests have none, so they never start the engine.
        dispatch_async(dispatch_get_main_queue(), ^{ if (NSApp.delegate) [self start]; });
    }
    return out;
}

- (id<MMExpertPolicy>)policy { return _policy; }
- (id<MMAction>)actionFor:(MMFinding *)f step:(MMStopStep)step { return nil; }
- (NSDictionary *)reviewFactsFor:(MMFinding *)f { return @{}; }
- (NSArray<id<MMRule>> *)rules { return @[]; }
/// Insomnia decides by rules alone and asks no model.
- (MMReviewRequest *)reviewRequest:(NSString *)trigger snapshot:(MMSnapshot *)s { return nil; }

#pragma mark The pass

- (MMINClocks *)clocksNow {
    if (!_loaded) {
        _loaded = YES;
        _clocks = [MMINClocks new];
        id u = MMPref(@"insomnia.unpluggedAt"), o = MMPref(@"insomnia.offlineAt");
        _clocks.unpluggedAt = [u isKindOfClass:NSDate.class] ? u : [u isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[u doubleValue]] : nil;
        _clocks.offlineAt = [o isKindOfClass:NSDate.class] ? o : [o isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[o doubleValue]] : nil;
        _clocks.thermalHold = MMPrefBool(@"insomnia.thermalHold", NO);
        _ours = MMPrefBool(@"insomnia.lid.ours", NO);
    }
    return _clocks;
}

static void SaveDate(NSString *key, NSDate *old, NSDate *now) {
    if (old == now || [old isEqualToDate:now]) return;
    MMSetPref(key, now ? @(now.timeIntervalSince1970) : nil);
}

- (void)saveClocks:(MMINClocks *)c {
    MMINClocks *old = [self clocksNow];
    SaveDate(@"insomnia.unpluggedAt", old.unpluggedAt, c.unpluggedAt);
    SaveDate(@"insomnia.offlineAt", old.offlineAt, c.offlineAt);
    if (old.thermalHold != c.thermalHold) MMSetPref(@"insomnia.thermalHold", c.thermalHold ? @YES : nil);
    _clocks = c;
}

/// The newer of the snapshot's power facts and Senses' own, which a pushed signal refreshes between samples.
static MMPower *PowerFor(MMSnapshot *s) {
    MMPower *a = s.facts.power, *b = MMSenses.shared.power;
    if (!a) return b;
    if (!b) return a;
    return [b.at compare:a.at] == NSOrderedDescending ? b : a;
}

- (MMINState *)reconcile:(MMSnapshot *)s {
    if (NSThread.isMainThread) return nil;
    __block MMINState *st = nil;
    dispatch_sync(PowerQueue(), ^{ st = [self pass:s]; });
    return st;
}

/// One pass. Power queue only.
- (MMINState *)pass:(MMSnapshot *)s {
    // A pass without a new snapshot, after a change of setting, reads the one it saw last.
    if (!s || (_seen && [_seen.builtAt compare:s.builtAt] == NSOrderedDescending)) s = _seen;
    if (!s) return self.state;
    _seen = s;
    NSDate *now = [self now];
    MMINPrefs *prefs = [MMINPrefs current];
    MMPower *power = PowerFor(s);
    MMINInput *input = [self inputFor:s.facts];
    input.lidRule = [MMLidOverride ruleFileExists];
    MMINClocks *clocks = MMINAdvance([self clocksNow], power, prefs, now);
    [self saveClocks:clocks];

    // The quiet period: when each worker last worked. A worker that left the snapshot has exited, and its entry goes.
    NSMutableSet *present = [NSMutableSet new];
    for (MMINWorker *w in input.workers) {
        NSString *ks = MMProcKeyString(w.key);
        [present addObject:ks];
        if (w.working && prefs.agents) _last[ks] = now;
    }
    if (!prefs.agents) [_last removeAllObjects];
    for (NSString *k in _last.allKeys) if (![present containsObject:k]) [_last removeObjectForKey:k];
    for (NSString *k in _skipped.allObjects) if (![present containsObject:k] && !s.awakeHolds[k]) [_skipped removeObject:k];

    MMINState *st = MMINDecide(input, power, prefs, clocks, _last, _skipped, s.awakeHolds, s, now);
    // Keep Mac Awake for a set time ran out: it turns off, with one setting row that says the timer did it.
    if (prefs.manual && !st.prefs.manual) {
        MMSetPref(@"insomnia.awakeUntil", nil);
        MMSetSetting(@"insomnia.awake", @NO, @"timer");
        prefs = st.prefs;
    }

    // Holds: one pair for Keep Mac Awake, else one pair per holder's pid. MMAwake drops a pair when its pid exits.
    NSMutableDictionary<NSString *, NSString *> *want = [NSMutableDictionary new];
    if (prefs.manual) want[MMProcKeyString(MMINSelfKey())] = @"Keep Mac Awake is on";
    else {
        for (MMINHolder *h in st.holders) if (h.held)
            want[h.keyString] = [h.kind isEqualToString:@"hold"] ? h.why : [NSString stringWithFormat:@"%@ works", h.name];
        // Server Mode: one pair of MinMacs's own, named for it, while no guard pauses it.
        if (st.serverLive) want[MMProcKeyString(MMINSelfKey())] = @"Server Mode";
    }
    NSDictionary *held = MMAwake.held;
    for (NSString *k in held) if (!want[k]) [MMAwake release:MMINKeyFrom(k)];
    for (NSString *k in want) if (![held[k] isEqualToString:want[k]]) [MMAwake holdFor:MMINKeyFrom(k) reason:want[k]];
    st.asserted = MMAwake.held.count;

    // The lid override. IOKit says what is set; a value written in the last seconds counts until a sample shows it.
    BOOL known = power.lidOverrideKnown;
    BOOL readback = known && power.lidOverride;
    BOOL confirmed = known && power.at && _lidAttemptFinishedAt &&
                     [power.at compare:_lidAttemptFinishedAt] == NSOrderedDescending;
    BOOL have = readback;
    if (_written) {
        if ((confirmed && readback == _written.boolValue) || [now timeIntervalSinceDate:_writtenAt] >= kWriteMemory) _written = nil;
        else have = _written.boolValue;
    }
    BOOL wantLid = st.lidWanted;
    if (confirmed) _lidFailures[readback] = (MMINLidFailure){0};
    // Clear only an override this expert set or one its lid mode owns, never one another tool set.
    BOOL mayWrite = !input.otherApp && (wantLid || _ours || prefs.lid);
    MMINLidFailure *failure = &_lidFailures[wantLid];
    BOOL retry = !failure->at || [now timeIntervalSinceDate:failure->at] >= kRetryAfter;
    if (known && wantLid != have && mayWrite && retry) {
        NSString *err = nil;
        MMFinding *f = Subject(@"lid", @"override", wantLid ? @"Lid override on" : @"Lid override off", @{@"want": @(wantLid)});
        MMINLidAction *a = [MMINLidAction new];
        a.finding = f; a.want = wantLid;
        MMUndoRecord *r = MMRunAction(a, _policy, nil, @"guard", st.pauseReason ?: (wantLid ? @"something keeps the Mac awake" : @"nothing keeps the Mac awake"), &err);
        // If the fresh check lost readback, leave the last attempt and its backoff alone.
        if (r || ![err isEqualToString:[@"kept: " stringByAppendingString:kUnverifiedPower]]) {
            _lidAttemptFinishedAt = NSDate.date;
            if ((r && r.state == MMUndoDone) || [err hasSuffix:@"it is already on"]) {
                have = wantLid; _written = @(wantLid); _writtenAt = now;
                *failure = (MMINLidFailure){0};
                if (_ours != wantLid) { _ours = wantLid; MMSetPref(@"insomnia.lid.ours", wantLid ? @YES : nil); }
            } else {
                *failure = (MMINLidFailure){ .at = now, .reason = err ?: r.error ?: @"the write failed" };
            }
        }
    }
    // Keep showing the last state until readback returns.
    st.lidLive = (known || _written) ? have : self.state.lidLive;
    if (!st.lidProblem && wantLid != st.lidLive) st.lidProblem = failure->reason;

    // Shut and kept awake: the panel would stay lit until the display-sleep timer, so it sleeps now. An open lid wakes it.
    if (!power.lidClosed) _darkened = NO;
    else if (have && prefs.screenOff && !_darkened && !input.otherApp) { [MMLidOverride sleepDisplay]; _darkened = YES; }

    self.state = st;
    // The status item's label follows the state. A rebuild only when it changed, so a pass never starts another.
    NSString *label = MMINAccessibilityState(st);
    if (_started && ![label isEqualToString:_label]) [MMGraph.shared rebuild:@"insomnia state"];
    _label = label;
    return st;
}

- (void)skip:(NSString *)keyString {
    if (!keyString.length) return;
    dispatch_async(PowerQueue(), ^{ [self->_skipped addObject:keyString]; [self pass:MMGraph.shared.latest]; });
}

#pragma mark Settings

/// D3: why lid mode cannot turn on without the sudoers rule while nobody is at this Mac to answer macOS's prompt. It is
/// the problem, and the notice after MMPromptWhyNot's reason.
static NSString *const kLidSetup = @"Lid mode needs a one-time setup: run minmacs insomnia lid on with a person present, "
                                   @"or install /etc/sudoers.d/insomnia. On a Mac that runs unattended, turn that off first with minmacs unattended off.";

/// The notice of a lid turn refused before macOS's prompt, with why nobody would answer it.
static void LidSetupNotice(NSString *whyNot) {
    MMNotice(kExpert, @"Lid Mode Needs a One-Time Setup", [NSString stringWithFormat:@"%@ %@", MMSentence(whyNot), kLidSetup]);
}

static NSString *PrefKey(NSString *what) {
    return @{@"manual": @"insomnia.awake", @"agents": @"insomnia.agents", @"server": @"insomnia.server", @"lid": @"insomnia.lid", @"screen": @"insomnia.lid.screenOff",
             @"heat": @"insomnia.lid.thermalGuard", @"battery": @"insomnia.lid.minBattery", @"unplugged": @"insomnia.lid.graceMinutes",
             @"offline": @"insomnia.lid.offlineMinutes", @"quiet": @"insomnia.agents.quietMinutes"}[what];
}

/// A setting's name as Settings and the log say it, for its undo record: Pause when hot, not heat.
static NSString *SettingName(NSString *what) {
    return @{@"manual": @"Keep Awake", @"lid": @"Keep working with the lid closed", @"agents": @"Keep the Mac awake while agents work",
             @"server": @"Server Mode", @"screen": @"Sleep the screen with the lid closed", @"heat": @"Pause when hot",
             @"battery": @"Low battery", @"unplugged": @"Unplugged", @"offline": @"Offline", @"quiet": @"Quiet period"}[what] ?: what;
}

/// What the record says the change did: "Pause when hot turned off", "Low battery set to 20 %", "Offline set to never".
static NSString *SettingWhy(NSString *what, id value) {
    NSString *name = SettingName(what);
    if ([@[@"manual", @"lid", @"agents", @"server", @"screen", @"heat"] containsObject:what])
        return [NSString stringWithFormat:@"%@ turned %@", name, [value boolValue] ? @"on" : @"off"];
    NSInteger n = [value integerValue];
    if ([what isEqualToString:@"battery"]) return [NSString stringWithFormat:@"%@ set to %ld %%", name, (long)n];
    return [NSString stringWithFormat:@"%@ set to %@", name, n == 0 ? @"never" : n % 60 ? MMPlural(n, @"minute") : MMPlural(n / 60, @"hour")];
}

- (NSString *)set:(NSString *)what value:(id)value by:(NSString *)by { return [self set:what value:value until:nil by:by]; }

- (NSString *)set:(NSString *)what value:(id)value until:(NSDate *)until by:(NSString *)by {
    return [self set:what value:value until:until by:by pressed:NO];
}

/// pressed: a person made this press in the window or a menu, MMPersonPresses at the press. Only it, or a key press or
/// pointer move at this Mac in the last minute, lets macOS's administrator prompt show, MMPromptWhyNot.
- (NSString *)set:(NSString *)what value:(id)value until:(NSDate *)until by:(NSString *)by pressed:(BOOL)pressed {
    if (!MMLegacyEffectsAllowed()) return MMM0ReadOnlyReason;
    if (NSThread.isMainThread) return @"it never runs on the main thread";
    NSString *key = PrefKey(what);
    if (!key || !value) return [NSString stringWithFormat:@"no setting named %@", what];
    // Lid mode needs the sudoers rule. The first time, macOS asks for the person's password once. D3: on a Mac that
    // runs unattended, or with nobody at it, as when an agent or a script over ssh turns it on, nobody could type it,
    // so the turn is refused at once rather than waiting up to two minutes on the prompt.
    if ([what isEqualToString:@"lid"] && [value boolValue] && ![MMLidOverride ruleInstalled]) {
        NSString *whyNot = MMPromptWhyNotNow(pressed);
        if (whyNot) {
            LidSetupNotice(whyNot);
            return kLidSetup;
        }
        NSString *err = nil;
        if (![MMLidOverride installRule:&err]) return [@"the sudoers rule is not in place: " stringByAppendingString:err ?: @"no answer"];
    }
    // Server Mode keeps the Mac awake with or without the rule, and needs it only for the lid. On a Mac with a lid and
    // no rule, the same one-time setup: one prompt for an explicit turn on with a person here, and while unattended
    // the notice at once, never a prompt. Either way Server Mode turns on, and its card says the lid needs the setup.
    if ([what isEqualToString:@"server"] && [value boolValue] && (self.state ? self.state.laptop : MMSenses.shared.power.batteryPercent >= 0)
        && ![MMLidOverride ruleFileExists] && ![MMLidOverride ruleInstalled]) {
        NSString *err = nil, *whyNot = MMPromptWhyNotNow(pressed);
        if (whyNot) LidSetupNotice(whyNot);
        else if (![MMLidOverride installRule:&err])
            MMNotice(kExpert, @"Server Mode Cannot Keep the Lid Closed", MMSentence([@"The lid rule is not in place: " stringByAppendingString:err ?: @"no answer"]));
    }
    __block NSString *problem = nil;
    dispatch_sync(PowerQueue(), ^{
        MMINSetting *a = [MMINSetting new];
        a.key = key; a.value = value; a.old = MMPref(key);
        a.finding = Subject(@"setting", what, SettingName(what), @{@"key": key});
        NSString *err = nil;
        MMUndoRecord *r = MMRunAction(a, self->_policy, nil, by, SettingWhy(what, value), &err);
        if (!r || r.state != MMUndoDone) problem = err ?: r.error ?: @"it did not change";
        else if ([what isEqualToString:@"manual"])
            MMSetPref(@"insomnia.awakeUntil", [value boolValue] && until ? @(until.timeIntervalSince1970) : nil);
        if ([what isEqualToString:@"agents"] && ![value boolValue]) [self->_last removeAllObjects];
        [self pass:MMGraph.shared.latest];
    });
    return problem;
}

- (NSString *)hold:(MMProcKey)key reason:(NSString *)why by:(NSString *)by rid:(NSString **)rid {
    if (rid) *rid = nil;
    if (NSThread.isMainThread) return @"it never runs on the main thread";
    NSString *ks = MMProcKeyString(key);
    MMINHoldAction *a = [MMINHoldAction new];
    a.key = key; a.why = why.length ? why : @"held by request";
    a.finding = Subject(@"hold", ks, [NSString stringWithFormat:@"Awake until pid %d exits", key.pid], @{@"pid": @(key.pid), @"process": ks});
    NSString *err = nil;
    MMUndoRecord *r = MMRunAction(a, _policy, nil, by, a.why, &err);
    if (!r || r.state != MMUndoDone) return err ?: r.error ?: @"it did not hold";
    if (rid) *rid = r.rid;
    return nil;
}

#pragma mark The app

- (void)start {
    if (!MMLegacyEffectsAllowed()) return;
    if (_started || !NSThread.isMainThread) return;
    _started = YES;
    [MMGraph.shared observe:^(MMSnapshot *s) { dispatch_async(PowerQueue(), ^{ [self pass:s]; }); }];
    [MMSenses.shared observe:MMSignalPower | MMSignalLid | MMSignalThermal block:^(MMSignal changed, id detail) {
        dispatch_async(PowerQueue(), ^{ [self pass:MMGraph.shared.latest]; });
    }];
    // The guard clocks and the quiet period run out between samples, so a minute tick checks them.
    _tick = MMTimer(PowerQueue(), 60, 10, ^{ [self pass:MMGraph.shared.latest]; });
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) {
        // Never leave the override behind when no MinMacs runs to own it. The write is started and not waited for.
        MMINState *st = self.state;
        if (st.lidLive && MMPrefBool(@"insomnia.lid.ours", NO)) [MMLidOverride clearWithoutWaiting];
        [MMAwake releaseAll];
    }];
}

#pragma mark Menu

/// Before the first pass: what it would decide, with nothing applied. Made on the graph queue once per snapshot.
- (id)prepareFor:(MMSnapshot *)s { return self.state ? nil : [self firstLook:s]; }

- (MMINState *)firstLook:(MMSnapshot *)s {
    return MMINDecide([self inputFor:s.facts], s.facts.power, [MMINPrefs defaults], [MMINClocks new], nil, nil, s.awakeHolds, s, NSDate.date);
}

- (MMINState *)stateFor:(MMSnapshot *)s {
    MMINState *st = self.state;
    if (st) return st;
    MMINState *p = NSThread.isMainThread ? [s preparedFor:kExpert] : nil;
    return [p isKindOfClass:MMINState.class] ? p : [self firstLook:s];
}

- (MMINView *)viewFor:(MMSnapshot *)s {
    MMINView *v = [MMINView new];
    v.state = [self stateFor:s];
    __weak MMInsomniaExpert *weak = self;
    v.act = ^(NSString *what, NSString *key) { [weak act:what key:key]; };
    return v;
}

- (MMMenuSpec *)menuFor:(MMSnapshot *)s { return MMINMenu([self viewFor:s]); }
- (MMCardSpec *)cardFor:(MMFinding *)f snapshot:(MMSnapshot *)s { return MMINCard([self viewFor:s], f.findingID); }
- (NSString *)badgeFor:(MMSnapshot *)s { return nil; }
- (NSString *)accessibilityStateFor:(MMSnapshot *)s { return MMINAccessibilityState([self stateFor:s]); }

- (BOOL)fieldEmptyIn:(MMSnapshot *)s {
    MMINState *st = [self stateFor:s];
    return st.watched == 0 && !st.holding && !st.prefs.lid && !st.servers.count;
}

- (NSArray<MMVerbSpec *> *)verbs { return MMINVerbs(); }

/// D3: what failed goes to the log as a notice, with at most one notification. No alert waits for a person.
static void Notice(NSString *title, NSString *text) { MMNotice(kExpert, title, text); }

/// From the menu, on main: whether a person is plainly there is read now, at the press.
- (void)act:(NSString *)what key:(NSString *)key { [self act:what key:key present:MMPersonPresses()]; }

/// On main. The change runs on the act queue. present: a person made this press and is there to answer the lid
/// confirm. With nobody there, as from a link or while unattended, the lid is set as `insomnia lid on` sets it.
/// Either way only this explicit turn to on can bring macOS's one administrator prompt, -set:value:by:.
- (void)act:(NSString *)what key:(NSString *)key present:(BOOL)present {
    if ([what isEqualToString:@"skip"]) {
        for (MMINHolder *h in self.state.holders) if ([h.findingID isEqualToString:key]) [self skip:h.keyString];
        return;
    }
    MMINPrefs *p = self.state.prefs ?: [MMINPrefs defaults];
    NSDictionary *now = @{@"manual": @(p.manual), @"agents": @(p.agents), @"server": @(p.server), @"lid": @(p.lid), @"screen": @(p.screenOff), @"heat": @(p.thermalGuard)};
    if (!now[what]) return;
    BOOL to = ![now[what] boolValue];
    if ([what isEqualToString:@"server"] && to && present) {
        NSString *text = @"The Mac stays awake, also with the lid shut, so another machine can reach it.\n\n"
                             "MinMacs pauses it when the network has been gone for a while, when the battery gets low with the "
                             "lid shut, when the Mac runs hot with the lid shut, or when the charger has been out for a while, and "
                             "resumes it once that clears. The first time, macOS may ask for your password to allow the lid change.";
        if (!MMAskPerson(@"Turn on Server Mode?", text, @"Turn On", nil)) return;
    }
    if ([what isEqualToString:@"lid"] && to && present) {
        NSString *text = @"It keeps running with the lid shut, also inside a bag, and can get warm.\n\n"
                             "On battery, MinMacs pauses this when the battery gets low, the charger has been out for a while, "
                             "the network has been gone for a while, or the Mac runs hot with the lid shut. "
                             "It clears when nothing keeps the Mac awake and when MinMacs quits. "
                             "The first time, macOS asks for your password to allow the change.";
        if (!MMAskPerson(@"Keep the Mac awake with the lid closed?", text, @"Keep Awake", nil)) return;
    }
    dispatch_async(ActQueue(), ^{
        NSString *problem = [self set:what value:@(to) until:nil by:@"manual" pressed:present];
        if (problem && ![problem isEqualToString:kLidSetup]) Notice(@"Could Not Change Keep Awake", MMSentence(problem));
    });
}

/// The Settings pane, from the last pass's prefs, so main never reads the prefs itself.
- (NSArray<MMPrefSpec *> *)prefSpecs { return MMINPrefSpecs(self.state.prefs ?: [MMINPrefs defaults]); }

/// A change from the Settings pane, on main. It runs on the act queue through -set:value:by:, so it has a record.
- (void)setPref:(NSString *)key value:(NSNumber *)value {
    if (![@[@"battery", @"unplugged", @"offline", @"heat", @"quiet", @"server"] containsObject:key ?: @""] || !value) return;
    BOOL pressed = MMPersonPresses();   // D3: read at the press, on main
    dispatch_async(ActQueue(), ^{
        NSString *problem = [self set:key value:value until:nil by:@"manual" pressed:pressed];
        if (problem && ![problem isEqualToString:kLidSetup]) Notice(@"Could Not Change Keep Awake", MMSentence(problem));
    });
}

/// minmacs://insomnia/<command>, and insomnia://<command> once the scheme is registered. Insomnia's own commands.
- (BOOL)openURL:(NSURL *)url {
    if (!MMLegacyEffectsAllowed()) return NO;
    NSString *c = url.host.lowercaseString ?: @"";
    NSDictionary *map = @{@"on": @[@"manual", @YES], @"off": @[@"manual", @NO], @"agents-on": @[@"agents", @YES],
                          @"agents-off": @[@"agents", @NO], @"server-on": @[@"server", @YES], @"server-off": @[@"server", @NO], @"lid-on": @[@"lid", @YES], @"lid-off": @[@"lid", @NO]};
    NSArray *m = map[c];
    if ([c isEqualToString:@"toggle"]) m = @[@"manual", @(!self.state.prefs.manual)];
    if ([c isEqualToString:@"server-toggle"]) m = @[@"server", @(!(self.state.prefs ?: [MMINPrefs current]).server)];
    if (!m) return NO;
    dispatch_async(ActQueue(), ^{ (void)[self set:m[0] value:m[1] by:@"url"]; });
    return YES;
}

@end
