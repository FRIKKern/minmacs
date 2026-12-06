// `minmacs device` and `minmacs quiet`, D9 parts 2 and 3: what this Mac can take on now, for a remote orchestrator
// such as BarkBot that picks a Mac for a task, and peace for a task that asks for it.
// device reads only what Core already holds: the last Senses pass and the graph's snapshot in the app, or one sample
// when no app runs. A few one-off reads on the verb itself, each microseconds to a few ms: sysctl for the hardware,
// the displays from CoreGraphics, the display-sleep setting from IOKit, host_statistics for memory, vm.swapusage and
// one proc_pid_rusage of MinMacs. It runs one process, `sudo -n -l` for the lid rule in provision, which never prompts,
// never pmset, ps or lsof, and adds nothing to any tick.
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <sys/sysctl.h>
#import <objc/message.h>
#import <UserNotifications/UserNotifications.h>
#import <stdlib.h>
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "UI/MMFormat.h"

// From MMSelfCLI.m.
// IOKit exports it and pmset reads the same: the active power settings, by power source. No header declares it.
extern CFDictionaryRef IOPMCopyActivePMPreferences(void);

static id Or(id v) { return v ?: NSNull.null; }

static NSString *SysString(const char *name) {
    char buf[256]; size_t len = sizeof buf;
    return sysctlbyname(name, buf, &len, NULL, 0) == 0 && len > 0 ? [NSString stringWithUTF8String:buf] : nil;
}
static NSNumber *SysInt(const char *name) {
    int64_t v = 0; size_t len = sizeof v;
    if (sysctlbyname(name, &v, &len, NULL, 0) != 0) return nil;
    if (len == sizeof(int32_t)) return @((int32_t)v);
    return @(v);
}

static NSString *ThermalWord(NSProcessInfoThermalState t) {
    switch (t) {
        case NSProcessInfoThermalStateNominal: return @"nominal";
        case NSProcessInfoThermalStateFair: return @"fair";
        case NSProcessInfoThermalStateSerious: return @"serious";
        case NSProcessInfoThermalStateCritical: return @"critical";
    }
    return @"unknown";
}
/// A number with two decimals that JSON prints as written, 2.32 and not 2.3199999999999998.
static NSNumber *Two(double v) { return [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.2f", v]]; }
static NSString *PressureWord(NSInteger p) { return p >= 4 ? @"critical" : p >= 2 ? @"warn" : @"normal"; }

#pragma mark - The parts

static NSDictionary *Identity(void) {
    NSString *computer = CFBridgingRelease(SCDynamicStoreCopyComputerName(NULL, NULL));
    NSString *local = CFBridgingRelease(SCDynamicStoreCopyLocalHostName(NULL));
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return @{@"computerName": Or(computer), @"localHostName": Or(local), @"model": Or(SysString("hw.model")),
             @"chip": Or(SysString("machdep.cpu.brand_string")),
             @"cores": @{@"physical": Or(SysInt("hw.physicalcpu")), @"logical": Or(SysInt("hw.logicalcpu")),
                         @"performance": Or(SysInt("hw.perflevel0.physicalcpu")), @"efficiency": Or(SysInt("hw.perflevel1.physicalcpu"))},
             @"memoryBytes": Or(SysInt("hw.memsize")),
             @"macOS": @{@"version": [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion],
                         @"build": Or(SysString("kern.osversion"))},
             @"minmacs": @{@"version": @MM_VERSION, @"build": Or(info[@"CFBundleVersion"])}};
}

/// The display-sleep setting of the power source in use, in minutes, 0 for never. nil when it cannot be read.
static NSNumber *DisplaySleepMinutes(BOOL onAC) {
    NSDictionary *all = CFBridgingRelease(IOPMCopyActivePMPreferences());
    if (![all isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *mine = all[onAC ? @"AC Power" : @"Battery Power"] ?: all[@"AC Power"];
    id n = [mine isKindOfClass:NSDictionary.class] ? mine[@"Display Sleep Timer"] : nil;
    return [n isKindOfClass:NSNumber.class] ? n : nil;
}

/// The listening TCP ports of a process tree, ascending.
static NSArray<NSNumber *> *ListenPorts(MMSample *s, pid_t pid) {
    NSMutableSet<NSNumber *> *ports = [NSMutableSet new];
    for (NSNumber *p in [s treeOf:pid limit:500])
        for (NSValue *v in [s socketsOf:p.intValue]) {
            MMSocket k; [v getValue:&k size:sizeof k];
            if (k.state == MMSocketListen && k.localPort) [ports addObject:@(k.localPort)];
        }
    return [ports.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

static NSString *AgentStateWord(MMAgentState st) {
    switch (st) {
        case MMAgentWorking: return @"working";
        case MMAgentWaiting: return @"waiting";
        case MMAgentIdle: return @"idle";
        default: return @"unknown";
    }
}

/// What holds the Mac awake now. In the app, MMAwake's pairs as Insomnia's last pass took them; with no app, nothing
/// of MinMacs's holds it, and Keep Mac Awake says only what the app would do. Other processes' assertions come from
/// the last Senses pass.
static NSDictionary *Awake(BOOL inApp, MMSnapshot *snap, MMPower *p, MMSample *s, NSArray<MMQuietHolder *> *quiet) {
    NSMutableArray *agents = [NSMutableArray new], *holds = [NSMutableArray new];
    BOOL manualHeld = NO;
    if (inApp) {
        NSDictionary *held = MMAwake.held, *asked = snap.awakeHolds ?: @{};
        for (NSString *k in [held.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            pid_t pid = (pid_t)[[k componentsSeparatedByString:@":"].firstObject intValue];
            if (pid == getpid()) { manualHeld = YES; continue; }
            NSDictionary *x = @{@"pid": @(pid), @"reason": held[k] ?: @""};
            if (asked[k]) [holds addObject:x]; else [agents addObject:x];
        }
    }
    NSMutableArray *quietOut = [NSMutableArray new];
    for (MMQuietHolder *h in quiet) [quietOut addObject:@{@"pid": @(h.key.pid), @"reason": h.reason ?: @"", @"awake": @(h.awake)}];
    // Every other process that asks the Mac or its display to stay up, as IOKit lists it.
    static NSSet *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ kinds = [NSSet setWithArray:@[@"PreventUserIdleSystemSleep", @"PreventSystemSleep", @"PreventUserIdleDisplaySleep",
                                                          @"NoIdleSleepAssertion", @"NoDisplaySleepAssertion"]]; });
    NSMutableArray *others = [NSMutableArray new];
    for (NSNumber *pid in [p.assertionsByPid.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if (pid.intValue == getpid()) continue;
        for (NSDictionary *x in p.assertionsByPid[pid]) {
            if (![x isKindOfClass:NSDictionary.class] || ![kinds containsObject:x[@"AssertType"] ?: @""]) continue;
            if (others.count >= 20) break;
            NSString *name = [s proc:pid.intValue].name ?: ([x[@"Process Name"] isKindOfClass:NSString.class] ? x[@"Process Name"] : nil);
            [others addObject:@{@"pid": pid, @"process": Or(name), @"type": x[@"AssertType"],
                                @"name": [x[@"AssertName"] isKindOfClass:NSString.class] ? x[@"AssertName"] : @""}];
        }
    }
    BOOL quietAwake = NO;
    for (MMQuietHolder *h in quiet) quietAwake = quietAwake || h.awake;
    BOOL manual = MMPrefBool(@"insomnia.awake", NO);
    return @{@"held": @((BOOL)(manualHeld || agents.count || holds.count || quietAwake)),
             @"manual": @(manual), @"manualHeld": @(manualHeld), @"agentsMode": @(MMPrefBool(@"insomnia.agents", YES)), @"serverMode": @(MMPrefBool(@"insomnia.server", NO)),
             @"agents": agents, @"holds": holds, @"quiet": quietOut, @"others": others,
             @"displaySleepMinutes": Or(DisplaySleepMinutes(p ? p.onAC : YES))};
}

static NSDictionary *Load(MMSnapshot *snap, MMPower *p) {
    MMHostLoad l = MMReadHostLoad();
    double avg[3] = {0, 0, 0};
    int n = getloadavg(avg, 3);
    // The whole Mac's CPU, the mean of this minute's graph builds, or the minute before. Only the app has it.
    id cpu = NSNull.null;
    MMHistoryRing *mac = snap.history.mac;
    for (NSUInteger i = 59; mac && i >= 58; i--) {
        MMHistoryMinute m = [mac minuteAt:i];
        if (m.passes > 0 && m.cpuPercent >= 0) { cpu = Two(m.cpuPercent); break; }
    }
    return @{@"memoryPressure": PressureWord(p ? p.memoryPressure : 1), @"memoryUsedBytes": @(l.memoryUsed),
             @"memoryTotalBytes": Or(SysInt("hw.memsize")), @"swapUsedBytes": @(MMClutterSwapUsed()),
             @"cpuPercent": cpu, @"loadAverage": n == 3 ? @[Two(avg[0]), Two(avg[1]), Two(avg[2])] : NSNull.null,
             @"diskFreeBytes": @(p.diskFree), @"diskTotalBytes": @(p.diskTotal)};
}

static NSDictionary *Agents(NSArray<MMAgent *> *all, MMSample *s) {
    NSMutableArray *list = [NSMutableArray new], *names = [NSMutableArray new];
    NSInteger working = 0;
    for (MMAgent *a in all) {
        BOOL w = a.state == MMAgentWorking;
        if (w) { working++; if (a.row.name.length && ![names containsObject:a.row.name]) [names addObject:a.row.name]; }
        [list addObject:@{@"pid": @(a.key.pid), @"name": a.row.name ?: a.harnessID ?: @"", @"harness": a.harnessID ?: @"",
                          @"state": AgentStateWord(a.state), @"working": @(w), @"ports": ListenPorts(s, a.key.pid)}];
    }
    return @{@"working": @(working), @"total": @(all.count), @"workingNames": names, @"list": list};
}

/// Runs work on a utility queue and waits at most seconds for it, for a read that must not run on main.
static void OffMainWait(NSTimeInterval seconds, dispatch_block_t work) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ work(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)));
}

/// The login item's state from SMAppService, read by name so a build without ServiceManagement still links, as
/// MMMigrate.m reads it. nil when the class is not loaded or the bundle is no app.
static NSString *LoginItemWord(void) {
    Class c = NSClassFromString(@"SMAppService");
    SEL main = NSSelectorFromString(@"mainAppService"), status = NSSelectorFromString(@"status");
    if (!c || ![c respondsToSelector:main] || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return nil;
    id svc = ((id (*)(id, SEL))objc_msgSend)(c, main);
    if (![svc respondsToSelector:status]) return nil;
    NSInteger st = ((NSInteger (*)(id, SEL))objc_msgSend)(svc, status);
    return @[@"notRegistered", @"enabled", @"requiresApproval", @"notFound"][st >= 0 && st <= 3 ? (NSUInteger)st : 3];
}

/// D3: what a fleet Mac still needs a person for once, read without asking anything. The lid rule from sudo -n -l,
/// the notification permission from UNUserNotificationCenter's settings, which only an app process can read, and the
/// login item from SMAppService. A value that cannot be read is null. needsPerson lists what is missing.
static NSDictionary *Provision(BOOL inApp) {
    __block BOOL lidRule = NO;
    OffMainWait(15, ^{ lidRule = [MMLidOverride ruleInstalled]; });
    __block id notifications = NSNull.null;
    if (inApp && NSBundle.mainBundle.bundleIdentifier.length && !NSThread.isMainThread) {
        dispatch_semaphore_t got = dispatch_semaphore_create(0);
        [UNUserNotificationCenter.currentNotificationCenter getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st) {
            notifications = @(st.authorizationStatus == UNAuthorizationStatusAuthorized || st.authorizationStatus == UNAuthorizationStatusProvisional);
            dispatch_semaphore_signal(got);
        }];
        dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)));
    }
    NSString *login = LoginItemWord();
    NSMutableArray *needs = [NSMutableArray new];
    if (!lidRule) [needs addObject:@"lidRule"];
    if ([notifications isEqual:@NO]) [needs addObject:@"notifications"];
    if ([login isEqualToString:@"requiresApproval"]) [needs addObject:@"loginItem"];
    return @{@"unattended": @(MMUnattended()), @"lidRuleInstalled": @(lidRule), @"notificationsAuthorized": notifications,
             @"loginItem": Or(login), @"loginItemApproved": login ? @([login isEqualToString:@"enabled"]) : NSNull.null,
             @"needsPerson": needs};
}

/// The whole report. Pure but for the one-off reads named at the top of the file.
NSDictionary *MMDeviceReport(BOOL inApp) {
    MMSnapshot *snap = inApp ? MMGraph.shared.latest : nil;
    MMSample *s = snap.facts.sample;
    NSArray<MMAgent *> *agents = snap.facts.agents;
    if (!s) {
        // No graph to read, as in a CLI with no app: one sample, and the registry's agents in it.
        s = [MMSenses.shared sampleNow];
        agents = [MMRegistry.shared agentsIn:s power:MMSenses.shared.power] ?: @[];
    }
    MMPower *p = MMSenses.shared.power ?: snap.facts.power;
    BOOL lidMode = MMPrefBool(@"insomnia.lid", NO), screenOff = MMPrefBool(@"insomnia.lid.screenOff", YES);
    NSArray<MMDisplay *> *displays = MMDisplaysNow();
    MMDisplayState ds = MMDisplayStateFrom(displays, p.lidClosed, p.lidOverride, screenOff);
    NSMutableArray *dj = [NSMutableArray new];
    for (MMDisplay *d in displays) [dj addObject:d.json];
    NSArray<MMQuietHolder *> *quiet = MMQuietHolders();
    NSMutableArray *qj = [NSMutableArray new];
    for (MMQuietHolder *h in quiet) [qj addObject:h.json];
    // MinMacs's own cost: this process in the app, or the app's pid from its answer on core.sock.
    pid_t app = inApp ? getpid() : (pid_t)[[MMCoreSocket ask:@{@"verb": @"ping"} timeout:0.3][@"pid"] intValue];
    NSDictionary *cost = app > 0 ? MMSelfSinceLaunch(app) : nil;
    return @{
        @"schema": @1, @"at": @(round(NSDate.date.timeIntervalSince1970)), @"inApp": @(inApp),
        @"identity": Identity(),
        @"power": @{@"onAC": @((BOOL)(p ? p.onAC : YES)), @"batteryPercent": p && p.batteryPercent >= 0 ? @(p.batteryPercent) : NSNull.null,
                    @"lowPowerMode": @(p.lowPowerMode), @"thermal": ThermalWord(p ? p.thermal : NSProcessInfoThermalStateNominal),
                    @"online": @(p.online)},
        @"lid": @{@"closed": @(p.lidClosed), @"insomniaLidMode": @(lidMode), @"insomniaLidLive": @(p.lidOverride),
                  @"screenOff": @(screenOff), @"keepsScreenLit": @((BOOL)(lidMode && !screenOff))},
        @"display": @{@"active": MMDisplayActiveWord(ds), @"canCaptureScreen": @(ds.canCapture), @"known": @(ds.known),
                      @"builtinLit": @(ds.builtinLit), @"externalAwake": @(ds.externalAwake), @"displays": dj},
        @"awake": Awake(inApp, snap, p, s, quiet),
        @"load": Load(snap, p),
        @"agents": Agents(agents, s),
        @"quiet": @{@"active": @((BOOL)(quiet.count > 0)), @"holders": qj},
        @"minmacs": Or(cost),
        @"provision": Provision(inApp),
    };
}

NSString *MMChipWords(NSString *chip) {
    NSMutableArray *parts = [NSMutableArray array];
    NSScanner *sc = [NSScanner scannerWithString:chip ?: @""];
    sc.charactersToBeSkipped = nil;
    NSCharacterSet *marks = [NSCharacterSet characterSetWithCharactersInString:@"()"], *ws = NSCharacterSet.whitespaceCharacterSet;
    while (!sc.atEnd) {
        NSString *run = nil;
        [sc scanUpToCharactersFromSet:marks intoString:&run];
        run = [run stringByTrimmingCharactersInSet:ws];
        if (run.length) [parts addObject:parts.count ? run.lowercaseString : run];
        [sc scanCharactersFromSet:marks intoString:NULL];
    }
    return [parts componentsJoinedByString:@", "];
}

static int Device(MMArgs *a) {
    if ([[a word:0] isEqualToString:@"ready"]) return MMDeviceReady(a);
    if (a.words.count) return [a usageError];
    NSDictionary *j = MMDeviceReport(a.inApp);
    if (a.json) { [a printJSON:j]; return MMExitOK; }
    NSDictionary *idn = j[@"identity"], *pw = j[@"power"], *lid = j[@"lid"], *disp = j[@"display"], *load = j[@"load"], *ag = j[@"agents"], *q = j[@"quiet"];
    NSMutableArray *first = [NSMutableArray arrayWithObject:idn[@"computerName"] != NSNull.null ? idn[@"computerName"] : @"This Mac"];
    NSMutableArray *hw = [NSMutableArray array];
    if (idn[@"model"] != NSNull.null) [hw addObject:idn[@"model"]];
    NSString *chip = idn[@"chip"] != NSNull.null ? MMChipWords(idn[@"chip"]) : @"";
    if (chip.length) [hw addObject:chip];
    if (hw.count) [first addObject:[hw componentsJoinedByString:@" "]];
    [first addObject:[@"macOS " stringByAppendingString:idn[@"macOS"][@"version"]]];
    [first addObject:[@"MinMacs " stringByAppendingString:idn[@"minmacs"][@"version"]]];
    if (idn[@"minmacs"][@"build"] != NSNull.null) [first addObject:[NSString stringWithFormat:@"build %@", idn[@"minmacs"][@"build"]]];
    [a print:@"%@", [first componentsJoinedByString:@", "]];
    [a print:@"Power:   %@%@, thermal %@%@", [pw[@"onAC"] boolValue] ? @"on AC" : @"on battery",
             pw[@"batteryPercent"] != NSNull.null ? [NSString stringWithFormat:@", battery %@%%", pw[@"batteryPercent"]] : @"", pw[@"thermal"],
             [pw[@"lowPowerMode"] boolValue] ? @", Low Power Mode" : @""];
    [a print:@"Lid:     %@%@", [lid[@"closed"] boolValue] ? @"closed" : @"open",
             [lid[@"insomniaLidMode"] boolValue] ? ([lid[@"insomniaLidLive"] boolValue] ? @", kept running by lid mode" : @", lid mode on, not live") : @""];
    [a print:@"Display: %@, %@", disp[@"active"], [disp[@"canCaptureScreen"] boolValue] ? @"a screen task can run" : @"no screen to capture"];
    [a print:@"Awake:   %@", [j[@"awake"][@"held"] boolValue] ? @"held awake by MinMacs" : @"MinMacs holds nothing"];
    [a print:@"Load:    memory %@, %@ used, %@ swap, %@ free on disk", load[@"memoryPressure"], MMBytes([load[@"memoryUsedBytes"] unsignedLongLongValue]),
             MMBytes([load[@"swapUsedBytes"] unsignedLongLongValue]), MMBytes([load[@"diskFreeBytes"] unsignedLongLongValue])];
    [a print:@"Agents:  %@ working of %@%@", ag[@"working"], ag[@"total"],
             [ag[@"workingNames"] count] ? [@": " stringByAppendingString:[ag[@"workingNames"] componentsJoinedByString:@", "]] : @""];
    [a print:@"Quiet:   %@", [q[@"active"] boolValue] ? MMQuietWhy() ?: @"active" : @"no hold"];
    NSDictionary *needWords = @{@"lidRule": @"the lid rule", @"notifications": @"notifications", @"loginItem": @"the login item"};
    NSMutableArray *needs = [NSMutableArray array];
    for (NSString *k in j[@"provision"][@"needsPerson"]) [needs addObject:needWords[k] ?: k];
    NSString *needList = needs.count > 1
        ? [NSString stringWithFormat:@"%@ and %@", [[needs subarrayWithRange:NSMakeRange(0, needs.count - 1)] componentsJoinedByString:@", "], needs.lastObject]
        : needs.firstObject;
    [a print:@"Setup:   %@", needs.count ? [@"a person is still needed once for " stringByAppendingString:needList] : @"nothing waits for a person"];
    return MMExitOK;
}

#pragma mark - quiet

static void PrintHolders(MMArgs *a) {
    NSArray<MMQuietHolder *> *hs = MMQuietHolders();
    if (a.json) {
        NSMutableArray *j = [NSMutableArray new];
        for (MMQuietHolder *h in hs) [j addObject:h.json];
        [a printJSON:@{@"active": @((BOOL)(hs.count > 0)), @"holders": j, @"kept": a.inApp ? MMQuietKept() : NSNull.null}];
        return;
    }
    if (!hs.count) { [a print:@"No quiet hold. Every expert acts as its mode says."]; return; }
    for (MMQuietHolder *h in hs) {
        long left = h.until ? (long)ceil(h.until.timeIntervalSinceNow / 60) : 0;
        NSString *most = h.until ? [NSString stringWithFormat:@", for at most %ld more minute%@", left, left == 1 ? @"" : @"s"] : @"";
        [a print:@"Quiet for %@, pid %d, since %@%@%@", h.reason, h.key.pid, MMAgo(h.since), most,
                 h.awake ? @", the Mac and display held awake" : @", nothing holds the Mac awake: MinMacs is not running"];
    }
}

static int Quiet(MMArgs *a) {
    NSString *cmd = [a word:0];
    if (!cmd) { PrintHolders(a); return MMExitOK; }
    if (!([cmd isEqualToString:@"hold"] || [cmd isEqualToString:@"release"]) || a.words.count != 2) return [a usageError];
    NSString *w = [a word:1];
    pid_t pid = (pid_t)w.intValue;
    if (pid <= 0 || ![[NSString stringWithFormat:@"%d", pid] isEqualToString:w]) { [a error:@"%@ takes a pid", cmd]; return [a usageError]; }
    if ([cmd isEqualToString:@"release"]) {
        if (a.dryRun) {
            NSUInteger held = 0;
            for (MMQuietHolder *h in MMQuietHolders()) if (h.key.pid == pid) held++;
            NSString *would = held ? [NSString stringWithFormat:@"would end the quiet holds of pid %d", pid]
                                   : [NSString stringWithFormat:@"No quiet hold for pid %d.", pid];
            if (a.json) [a printJSON:@{@"pid": @(pid), @"dryRun": @YES, @"released": @(held), @"would": would}];
            else [a print:@"%@", would];
            return held ? MMExitOK : MMExitFailed;
        }
        NSString *why = nil;
        NSUInteger n = MMQuietRelease(pid, @"cli", &why);
        if (why) { [a error:@"quiet: pid %d still held: %@", pid, why]; return MMExitFailed; }
        if (a.json) [a printJSON:@{@"released": @(n), @"pid": @(pid)}];
        else [a print:n ? @"Quiet for pid %d ended." : @"No quiet hold for pid %d.", pid];
        return n ? MMExitOK : MMExitFailed;
    }
    NSString *reason = [a option:@"--reason"];
    if ([a has:@"--reason"] && !reason.length) { [a error:@"--reason takes a text"]; return [a usageError]; }
    // --for: whole minutes, so a forgotten long-running process cannot keep every expert still for days.
    NSString *forWord = [a option:@"--for"];
    NSInteger minutes = forWord.integerValue;
    if ([a has:@"--for"] && (minutes < 1 || minutes > 10080 || ![[NSString stringWithFormat:@"%ld", (long)minutes] isEqualToString:forWord])) {
        [a error:@"--for takes whole minutes, from 1 to 10080"]; return [a usageError];
    }
    NSString *orTime = minutes ? [NSString stringWithFormat:@" or for %ld minutes, whichever comes first", (long)minutes] : @"";
    if (pid == 1 || pid == getpid()) { [a error:@"quiet: pid %d is never held", pid]; return MMExitFailed; }
    if (a.dryRun) {
        // The same check MMQuietHold makes: a pid that runs no process, or a zombie, is refused.
        struct kinfo_proc kp; size_t len = sizeof kp;
        int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
        if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len != sizeof kp || kp.kp_proc.p_stat == SZOMB) {
            [a error:@"quiet: no process with pid %d", pid]; return MMExitFailed;
        }
        NSString *would = [NSString stringWithFormat:@"would keep quiet, and the Mac and display awake, until pid %d exits%@: %@", pid, orTime, reason ?: @"a task"];
        if (a.json) [a printJSON:@{@"pid": @(pid), @"reason": reason ?: @"a task", @"dryRun": @YES, @"would": would,
                                   @"forMinutes": minutes ? @(minutes) : NSNull.null}];
        else [a print:@"%@", would];
        return MMExitOK;
    }
    // The assertions live in the process that takes them, so the hold runs in the app.
    int need = [a needsApp];
    if (need) return need;
    NSDate *until = minutes ? [NSDate dateWithTimeIntervalSinceNow:minutes * 60.0] : nil;
    NSString *rid = nil, *problem = MMQuietHold(pid, reason, until, @"cli", &rid);
    if (problem) { [a error:@"quiet: %@", problem]; return MMExitFailed; }
    if (a.json) [a printJSON:@{@"held": @(pid), @"reason": reason ?: @"a task", @"rid": Or(rid),
                               @"until": until ? @(round(until.timeIntervalSince1970)) : NSNull.null}];
    else [a print:@"Quiet until pid %d exits%@: no expert acts on its own, and the Mac and display stay awake.", pid, orTime];
    return MMExitOK;
}

NSArray<MMVerbSpec *> *MMDeviceVerbs(void);
NSArray<MMVerbSpec *> *MMDeviceVerbs(void) {
    MMVerbSpec *device = [MMVerbSpec verb:@"device"
                                    usage:@"device [--json] | device ready screen|work [--json]   what this Mac can take on now, for a remote orchestrator: identity, power, lid and display, what keeps it awake, load, agents, quiet holds and MinMacs's own cost; ready answers by its exit code whether it can take a screen or work task now"
                                  mutates:NO run:^int(MMArgs *a) { return Device(a); }];
    device.reads = MMVerbReadsNoWorktrees;
    MMVerbSpec *quiet = [MMVerbSpec verb:@"quiet"
                                   usage:@"quiet [--json] | quiet hold <pid> [--reason <text>] [--for <minutes>] [--dry-run] [--json] | quiet release <pid> [--dry-run] [--json]   peace for a task such as a screen recording: while that process runs no expert acts on its own, and the Mac and display stay awake, for at most --for minutes when given"
                                 mutates:NO run:^int(MMArgs *a) { return Quiet(a); }];
    quiet.reads = MMVerbReadsNoWorktrees;
    quiet.mutatingForms = @[@"hold", @"release"];
    return @[device, quiet];
}
