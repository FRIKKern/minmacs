// Insomnia's verbs. `awake` shows what keeps the Mac awake and why, and `insomnia` changes a switch or a guard.
// The commands follow Insomnia's URL scheme: on, off, toggle, agents-on and the rest, as words.
#import "Experts/Insomnia/MMInsomnia.h"
#import "CLI/MMArgs.h"
#import "UI/MMFormat.h"

static NSString *const kUsage =
    @"insomnia on [--for <time>] | off | toggle | agents on|off | server on|off | lid on|off | screen on|off | heat on|off"
     " | set battery <percent> | set unplugged|offline <minutes|never> | set quiet <minutes> | hold <pid> [reason] [--json] [--dry-run]"
     "   turn keeping the Mac awake on or off, for a time such as 90m or 2h, and set its guards";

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

static void PrintState(MMArgs *a, MMINState *st) {
    [a print:@"Keep Awake: %@", MMINAccessibilityState(st)];
    for (MMINHolder *h in st.holders)
        [a print:@"  %@  %@  %@  pid %d", h.name, h.project.length ? h.project : @"-",
         [h.kind isEqualToString:@"hold"] ? @"until it exits" : h.working ? @"working" : [@"idle " stringByAppendingString:MMShortDuration(h.idleFor)], h.pid];
    if (st.prefs.server)
        [a print:@"  Server Mode  %@%@", st.serverPause ? [@"paused, " stringByAppendingString:st.serverPause] : @"always awake",
         st.serverLive && st.lidLive ? @", lid can close" : st.serverLive && !st.lidRule && st.laptop ? @", the lid needs a one-time setup" : @""];
    for (MMINServer *v in st.servers)
        [a print:@"  Reachable through %@  %@", v.name, v.attached ? [MMPlural(v.attached, @"session") stringByAppendingString:@" open"] : v.available ? @"available" : @"not reachable"];
    NSString *nudge = MMINServerNudge(st);
    if (nudge) [a print:@"%@", nudge];
    [a print:@"%@", MMINHeadline(st)];
    if (st.prefs.manual && st.prefs.manualUntil)
        [a print:@"Keep Awake ends in %@", MMDuration(MAX(60, [st.prefs.manualUntil timeIntervalSinceDate:st.at ?: NSDate.date]))];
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

/// --for's time in seconds: "90m", "2h" or "1h30m", from 1 minute to 24 hours. 0 for anything else.
static NSTimeInterval ForTime(NSString *word) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^(?:([0-9]{1,2})h)?(?:([0-9]{1,4})m)?$" options:0 error:nil];
    NSTextCheckingResult *m = word.length ? [re firstMatchInString:word options:0 range:NSMakeRange(0, word.length)] : nil;
    if (!m) return 0;
    NSRange h = [m rangeAtIndex:1], mi = [m rangeAtIndex:2];
    NSInteger minutes = (h.location != NSNotFound ? [word substringWithRange:h].integerValue * 60 : 0)
                      + (mi.location != NSNotFound ? [word substringWithRange:mi].integerValue : 0);
    return minutes >= 1 && minutes <= 24 * 60 ? minutes * 60.0 : 0;
}

static int Change(MMArgs *a) {
    NSArray<NSString *> *w = a.words;
    NSString *cmd = w.firstObject.lowercaseString;
    NSString *what = nil; id value = nil;
    MMInsomniaExpert *e = MMInsomniaExpert.shared;
    if ([@[@"on", @"off"] containsObject:cmd ?: @""]) { what = @"manual"; value = @([cmd isEqualToString:@"on"]); }
    else if ([cmd isEqualToString:@"toggle"]) { what = @"manual"; value = @(![MMINPrefs current].manual); }
    else if ([@[@"agents", @"server", @"lid", @"screen", @"heat"] containsObject:cmd ?: @""] && w.count == 2 && [@[@"on", @"off"] containsObject:w[1]]) {
        what = cmd; value = @([w[1] isEqualToString:@"on"]);
    } else if ([cmd isEqualToString:@"set"] && w.count == 3) {
        what = w[1].lowercaseString; value = Number(what, w[2]);
        if (!value) { [a error:@"%@", Range(what, w[1])]; return MMExitUsage; }
    } else if ([cmd isEqualToString:@"hold"] && w.count >= 2) {
        pid_t pid = (pid_t)w[1].intValue;
        if (pid <= 0 || ![[NSString stringWithFormat:@"%d", pid] isEqualToString:w[1]]) { [a error:@"hold takes a pid"]; return MMExitUsage; }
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
    if (!what) return [a usageError];
    // Keep Awake for a time: it lets the Mac sleep again on its own once the time passed.
    NSString *forWord = [a option:@"--for"];
    NSDate *until = nil;
    if (forWord || [a has:@"--for"]) {
        if (![cmd isEqualToString:@"on"]) { [a error:@"--for goes with on, as in insomnia on --for 2h"]; return MMExitUsage; }
        NSTimeInterval t = ForTime(forWord.lowercaseString);
        if (t <= 0) { [a error:@"--for takes a time from 1m to 24h, such as 90m or 2h"]; return MMExitUsage; }
        until = [NSDate dateWithTimeIntervalSinceNow:t];
    }
    if (a.dryRun) {
        if (a.json && until) [a printJSON:@{@"setting": what, @"value": value, @"until": @(round(until.timeIntervalSince1970)), @"dryRun": @YES}];
        else if (until) [a print:@"would turn Keep Awake on for %@", MMDuration([until timeIntervalSinceNow] + 0.5)];
        else if (a.json) [a printJSON:@{@"setting": what, @"value": value, @"dryRun": @YES}];
        else if (Title(what)) [a print:@"would turn %@ %@", Title(what), [value boolValue] ? @"on" : @"off"];
        else [a print:@"would set %@ to %@", Guard(what), GuardWord(what, [value integerValue])];
        return MMExitOK;
    }
    int need = [a needsApp];
    if (need) return need;
    NSString *problem = until ? [e awakeUntil:until by:@"cli"] : [e set:what value:value by:@"cli"];
    if (problem) { [a error:@"minmacs: %@", problem]; return MMExitFailed; }
    MMINState *st = e.state ?: StateFor(a);
    if (a.json) [a printJSON:MMINStateJSON(st)];
    else PrintState(a, st);
    return MMExitOK;
}

NSArray<MMVerbSpec *> *MMINVerbs(void) {
    MMVerbSpec *awake = [MMVerbSpec verb:@"awake" usage:@"awake [--json]   what keeps the Mac awake now, and why" mutates:NO run:^int(MMArgs *a) {
        MMINState *st = StateFor(a);
        if (a.json) {
            NSMutableDictionary *j = [MMINStateJSON(st) mutableCopy];
            j[@"inApp"] = @(a.inApp);
            if (a.inApp) j[@"held"] = MMAwake.held;
            [a printJSON:j];
        } else PrintState(a, st);
        return MMExitOK;
    }];
    // Change checks its words and ranges first and asks for the app itself, so a bad value says why even with no app.
    MMVerbSpec *change = [MMVerbSpec verb:@"insomnia" usage:kUsage mutates:NO run:^int(MMArgs *a) { return Change(a); }];
    change.mutatingForms = @[@"!--dry-run"];
    return @[awake, change];
}
