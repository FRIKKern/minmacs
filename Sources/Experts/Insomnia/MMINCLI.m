// Insomnia's verbs. `awake` shows what keeps the Mac awake and why, and `insomnia` changes a switch or a guard.
// The commands follow Insomnia's URL scheme: on, off, toggle, agents-on and the rest, as words.
#import "Experts/Insomnia/MMInsomnia.h"
#import "CLI/MMArgs.h"
#import "UI/MMFormat.h"

static NSString *const kUsage =
    @"insomnia on [--for <time>]|off|toggle | agents on|off | server on|off | lid on|off | screen on|off | heat on|off"
     " | set battery <percent> | set unplugged|offline <minutes|never> | set quiet <minutes> | hold <pid> [reason] [--json] [--dry-run]"
     "   turn keeping the Mac awake on or off, for a time such as 2h or 90m, and set its guards";

/// The state the verb reads: the app's last pass, or the decision on the snapshot when no app runs.
static MMINState *StateFor(MMArgs *a) {
    MMInsomniaExpert *e = MMInsomniaExpert.shared;
    if (a.inApp && e.state) return e.state;
    MMSnapshot *s = a.snapshot;
    MMINInput *in = e.inputFrom ? e.inputFrom(s.facts) : MMINInputFrom(s.facts);
    in.lidRule = [MMLidOverride ruleFileExists];
    MMINClocks *c = [MMINClocks new];
    id u = MMPref(@"insomnia.unpluggedAt"), o = MMPref(@"insomnia.offlineAt");
    if ([u isKindOfClass:NSNumber.class]) c.unpluggedAt = [NSDate dateWithTimeIntervalSince1970:[u doubleValue]];
    if ([o isKindOfClass:NSNumber.class]) c.offlineAt = [NSDate dateWithTimeIntervalSince1970:[o doubleValue]];
    c.thermalHold = MMPrefBool(@"insomnia.thermalHold", NO);
    NSDate *now = e.clock ? e.clock() : NSDate.date;
    MMINPrefs *prefs = [MMINPrefs current];
    return MMINDecide(in, s.facts.power, prefs, MMINAdvance(c, s.facts.power, prefs, now), nil, nil, s.awakeHolds, s, now);
}

/// The other processes that keep the Mac or its display up, from the last Senses pass, as device lists them.
static NSArray<NSDictionary *> *OthersFor(MMArgs *a) {
    MMSnapshot *s = a.snapshot;
    return MMAwakeOthers(MMSenses.shared.power ?: s.facts.power, s.facts.sample, 50);
}

/// One line for each other process: "Also kept awake by zoom.us (pid 812): the display, Zoom meeting".
static void PrintOthers(MMArgs *a, NSArray<NSDictionary *> *others) {
    NSMutableArray<NSNumber *> *pids = [NSMutableArray new];
    for (NSDictionary *x in others) if (![pids containsObject:x[@"pid"]]) [pids addObject:x[@"pid"]];
    for (NSNumber *pid in pids) {
        NSString *process = nil;
        BOOL mac = NO, display = NO;
        NSMutableArray<NSString *> *names = [NSMutableArray new];
        for (NSDictionary *x in others) {
            if (![x[@"pid"] isEqual:pid]) continue;
            if ([x[@"process"] isKindOfClass:NSString.class]) process = x[@"process"];
            if ([x[@"type"] rangeOfString:@"Display"].location != NSNotFound) display = YES; else mac = YES;
            NSString *n = x[@"name"];
            if (n.length && ![names containsObject:n]) [names addObject:n];
        }
        NSMutableArray<NSString *> *what = [NSMutableArray new];
        if (mac) [what addObject:@"the Mac"];
        if (display) [what addObject:@"the display"];
        [what addObjectsFromArray:names];
        [a print:@"Also kept awake by %@ (pid %d): %@", process.length ? process : @"a process", pid.intValue, [what componentsJoinedByString:@", "]];
    }
}

static void PrintState(MMArgs *a, MMINState *st, NSArray<NSDictionary *> *others) {
    [a print:@"Keep Awake: %@", MMINAccessibilityState(st)];
    for (MMINHolder *h in st.holders)
        [a print:@"  %@  %@  %@  pid %d", h.name, h.project.length ? h.project : @"-",
         [h.kind isEqualToString:@"hold"] ? @"until it exits" : h.working ? @"working" : [@"idle " stringByAppendingString:MMShortDuration(h.idleFor)], h.pid];
    PrintOthers(a, others);
    if (st.prefs.server)
        [a print:@"  Server Mode  %@%@", st.serverPause ? [@"paused, " stringByAppendingString:st.serverPause] : @"always awake",
         st.serverLive && st.lidLive ? @", lid can close" : st.serverLive && !st.lidRule && st.laptop ? @", the lid needs a one-time setup" : @""];
    for (MMINServer *v in st.servers)
        [a print:@"  Reachable through %@  %@", v.name, v.attached ? [MMPlural(v.attached, @"session") stringByAppendingString:@" open"] : v.available ? @"available" : @"not reachable"];
    NSString *nudge = MMINServerNudge(st);
    if (nudge) [a print:@"%@", nudge];
    [a print:@"%@", MMINHeadline(st)];
    if (st.prefs.lid && st.pauseReason) [a print:@"Lid override paused, %@", st.pauseReason];
    if (st.prefs.lid && st.lidProblem) [a print:@"Lid override problem: %@", st.lidProblem];
}

/// A guard number: minutes or a percent, or never for 0 where the guard allows it.
static NSNumber *Number(NSString *what, NSString *word) {
    if (!word.length) return nil;
    BOOL never = [word.lowercaseString isEqualToString:@"never"];
    NSInteger n = never ? 0 : word.integerValue;
    if (!never && (n <= 0 || ![[NSString stringWithFormat:@"%ld", (long)n] isEqualToString:word])) return nil;
    if ([what isEqualToString:@"battery"]) return !never && n >= 5 && n <= 95 ? @(n) : nil;
    if ([what isEqualToString:@"quiet"]) return !never && n <= 240 ? @(n) : nil;
    if ([what isEqualToString:@"unplugged"] || [what isEqualToString:@"offline"]) return n <= 24 * 60 ? @(n) : nil;
    return nil;
}

/// A time for --for: 2h, 90m or 1h30m, from 1 minute to 24 hours. 0 for anything else.
static NSInteger ForMinutes(NSString *word) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^(?:([0-9]{1,2})h)?(?:([0-9]{1,4})m)?$" options:0 error:nil];
    NSTextCheckingResult *m = word.length ? [re firstMatchInString:word options:0 range:NSMakeRange(0, word.length)] : nil;
    if (!m) return 0;
    NSRange h = [m rangeAtIndex:1], mi = [m rangeAtIndex:2];
    NSInteger n = (h.location != NSNotFound ? [word substringWithRange:h].integerValue * 60 : 0)
                + (mi.location != NSNotFound ? [word substringWithRange:mi].integerValue : 0);
    return n >= 1 && n <= 24 * 60 ? n : 0;
}

/// What a bad set value is told: each guard's own range, or the guards there are for a name that is none.
static NSString *Range(NSString *what, NSString *name) {
    NSDictionary<NSString *, NSString *> *r = @{@"battery": @"a percent from 5 to 95", @"quiet": @"1 to 240 minutes",
                                                @"unplugged": @"1 to 1440 minutes, or never", @"offline": @"1 to 1440 minutes, or never"};
    if (!r[what]) return [NSString stringWithFormat:@"no guard named %@; the guards are battery, unplugged, offline and quiet", name];
    return [NSString stringWithFormat:@"%@ takes %@", name, r[what]];
}

/// A switch's name as the log and Settings say it: Server Mode, not server.
static NSString *Title(NSString *what) {
    return @{@"manual": @"Keep Awake", @"lid": @"Keep working with the lid closed", @"agents": @"Keep the Mac awake while agents work",
             @"server": @"Server Mode", @"screen": @"Sleep the screen with the lid closed", @"heat": @"Pause when hot"}[what];
}

/// A guard's name as the log says it, and its number as its Settings choice says it: "20 %", "2 hours", "never".
static NSString *Guard(NSString *what) {
    return @{@"battery": @"Low battery", @"unplugged": @"Unplugged", @"offline": @"Offline", @"quiet": @"Quiet period"}[what] ?: what;
}
static NSString *GuardWord(NSString *what, NSInteger n) {
    if ([what isEqualToString:@"battery"]) return [NSString stringWithFormat:@"%ld %%", (long)n];
    return n == 0 ? @"never" : n % 60 ? MMPlural(n, @"minute") : MMPlural(n / 60, @"hour");
}

/// Parse without reading preferences, the clock or a process snapshot. A toggle
/// and a timed hold are resolved only when the verb actually runs.
static BOOL ValidChange(MMArgs *a) {
    NSArray<NSString *> *w = a.words;
    NSString *cmd = w.firstObject.lowercaseString;
    if ([a has:@"--for"] && (![cmd isEqual:@"on"] || !ForMinutes([a option:@"--for"]))) {
        [a error:@"--for goes with on, and takes a time from 1m to 24h, such as 2h or 90m"];
        return NO;
    }
    if ([@[@"on", @"off", @"toggle"] containsObject:cmd ?: @""]) return w.count == 1;
    if ([@[@"agents", @"server", @"lid", @"screen", @"heat"] containsObject:cmd ?: @""])
        return w.count == 2 && [@[@"on", @"off"] containsObject:w[1]];
    if ([cmd isEqual:@"set"] && w.count == 3) {
        if (Number(w[1].lowercaseString, w[2])) return YES;
        [a error:@"%@", Range(w[1].lowercaseString, w[1])];
    } else if ([cmd isEqual:@"hold"] && w.count >= 2) {
        pid_t pid = (pid_t)w[1].intValue;
        if (pid > 0 && [[NSString stringWithFormat:@"%d", pid] isEqual:w[1]]) return YES;
        [a error:@"hold takes a pid"];
    }
    return NO;
}

static int Change(MMArgs *a) {
    if (!ValidChange(a)) return [a usageError];
    NSArray<NSString *> *w = a.words;
    NSString *cmd = w.firstObject.lowercaseString;
    MMInsomniaExpert *e = MMInsomniaExpert.shared;
    if ([cmd isEqual:@"hold"]) {
        pid_t pid = (pid_t)w[1].intValue;
        MMProc *p = pid > 1 ? [a.snapshot.facts.sample proc:pid] : nil;
        if (!p) { [a error:@"no process with pid %@", w[1]]; return MMExitFailed; }
        NSString *why = w.count > 2 ? [[w subarrayWithRange:NSMakeRange(2, w.count - 2)] componentsJoinedByString:@" "] : @"held by request";
        if (a.dryRun) {
            if (a.json) [a printJSON:@{@"pid": @(pid), @"reason": why, @"dryRun": @YES}];
            else [a print:@"would keep the Mac awake until pid %d exits: %@", pid, why];
            return MMExitOK;
        }
        int need = [a needsApp];
        if (need) return need;
        NSString *rid = nil, *problem = [e hold:p.key reason:why by:@"cli" rid:&rid];
        if (problem) { [a error:@"minmacs: %@", problem]; return MMExitFailed; }
        if (a.json) [a printJSON:@{@"held": MMProcKeyString(p.key), @"reason": why, @"rid": rid ?: @""}];
        else [a print:@"Keeps the Mac awake until pid %d exits.", pid];
        return MMExitOK;
    }
    NSString *what = cmd;
    NSNumber *value;
    NSDate *until = nil;
    if ([a has:@"--for"]) until = [(e.clock ? e.clock() : NSDate.date) dateByAddingTimeInterval:ForMinutes([a option:@"--for"]) * 60];
    if ([cmd isEqual:@"set"]) {
        what = w[1].lowercaseString;
        value = Number(what, w[2]);
    } else if (w.count == 1) {
        what = @"manual";
        BOOL on = [cmd isEqual:@"toggle"] ? ![MMINPrefs current].manual : [cmd isEqual:@"on"];
        value = @(on);
    } else value = @([w[1] isEqual:@"on"]);
    if (a.dryRun) {
        if (a.json) [a printJSON:@{@"setting": what, @"value": value, @"until": until ? @(round(until.timeIntervalSince1970)) : NSNull.null, @"dryRun": @YES}];
        else if (until) [a print:@"would turn %@ on for %@", Title(what), [a option:@"--for"]];
        else if (Title(what)) [a print:@"would turn %@ %@", Title(what), [value boolValue] ? @"on" : @"off"];
        else [a print:@"would set %@ to %@", Guard(what), GuardWord(what, [value integerValue])];
        return MMExitOK;
    }
    int need = [a needsApp];
    if (need) return need;
    NSString *problem = [e set:what value:value until:until by:@"cli"];
    if (problem) { [a error:@"minmacs: %@", problem]; return MMExitFailed; }
    MMINState *st = e.state ?: StateFor(a);
    if (a.json) [a printJSON:MMINStateJSON(st)];
    else PrintState(a, st, nil);
    return MMExitOK;
}

NSArray<MMVerbSpec *> *MMINVerbs(void) {
    MMVerbSpec *awake = [MMVerbSpec verb:@"awake" usage:@"awake [--json]   what keeps the Mac awake now, and why" mutates:NO run:^int(MMArgs *a) {
        MMINState *st = StateFor(a);
        NSArray<NSDictionary *> *others = OthersFor(a);
        if (a.json) {
            NSMutableDictionary *j = [MMINStateJSON(st) mutableCopy];
            j[@"inApp"] = @(a.inApp);
            if (a.inApp) j[@"held"] = MMAwake.held;
            j[@"others"] = others;
            [a printJSON:j];
        } else PrintState(a, st, others);
        return MMExitOK;
    }];
    // Change checks its words and ranges first and asks for the app itself, so a bad value says why even with no app.
    MMVerbSpec *change = [MMVerbSpec verb:@"insomnia" usage:kUsage mutates:NO run:^int(MMArgs *a) { return Change(a); }];
    change.validate = ^BOOL(MMArgs *a) { return ValidChange(a); };
    change.mutatingForms = @[@"!--dry-run"];
    return @[awake, change];
}
