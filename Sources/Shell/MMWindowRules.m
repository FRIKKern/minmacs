// Settings of the menu window, MMWindowFeed.h: one rule per expert that has modes, and the two switches.
//
// A mode is per expert, the pref <expert>.mode, and Core has three: Idle, Proactive and Eager. The window shows them
// as "Off", "Careful" and "Eager". Proactive is not "Ask": it acts on its own on clear cases, so a title that
// promised a question first would be false. Each explain line below says what that expert's -modeKeeps: does today
// for that mode. test/window.sh checks the lines against the experts' sources, so a changed rule fails there.
// No mode acts in the first day of watching, MMWatchedLongEnough, and the badge of the cleanup card says so while that
// holds, once for every rule: the day is one for every expert.
#import "Core/MMStabilization.h"
#import "Shell/MMWindowFeed.h"
#import "UI/MMFormat.h"
#import "UI/MMSettings.h"
#import "UI/Window/MMPermsModel.h"
#import "Core/MMCore.h"
#import "Core/Know/MMClutter.h"
#import "Core/Senses/MMPermissions.h"

BOOL MMWindowSetElevatedSwitch(NSString *switchID, BOOL on, NSString *by) {
    if (!MMLegacyEffectsAllowed()) return NO;
    MMElevatedScope scope;
    if ([switchID isEqualToString:MMSettingsMeasureTrash]) scope = MMElevatedTrashMeasurement;
    else if ([switchID isEqualToString:MMSettingsTempCleanup]) scope = MMElevatedTempCleanup;
    else if ([switchID isEqualToString:MMSettingsPurgeOwnTrash]) {
        // Only the person's press turns it on, and the log keeps who did. The next pace tick reads it.
        MMSetSetting(MMElevatedPrefKey(MMElevatedPurgeOwnTrash), @(on), by);
        return YES;
    }
    else return NO;
    // The window and Settings can write on different queues. Finish invalidating before a new opt-in can publish.
    @synchronized (MMClutterCatalog.class) {
        MMSetSetting(MMElevatedPrefKey(scope), @(on), by);
        if (scope == MMElevatedTrashMeasurement && !on) {
            [MMClutterCatalog.shared invalidateTrashMeasurement];
            return YES;
        }
    }
    dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY), ^{
        if (scope == MMElevatedTrashMeasurement) [MMClutterCatalog.shared refreshTrashMeasurement];
        else [MMClutterCatalog.shared refreshTempCleanup];
    });
    return YES;
}

NSString *MMWindowRuleExpert(NSString *ruleID) {
    return @{@"servers": @"locohost", @"apps": @"minmacs", @"worktrees": @"workforest", @"caches": @"noonoo"}[ruleID ?: @""];
}

/// What each mode does today, for Idle, Proactive and Eager. Every claim is the expert's own rule:
/// servers: MMLHModeKeeps in MMLocoHost.m, with Proactive's wait of MMLHProactiveQuiet, 6 hours.
/// apps: MMMinMacsPolicy in MMMinMacsExpert.m. Proactive never quits an app.
/// worktrees: MMWFKeeps in MMWorkForest.m, with Proactive's wait of MMWFProactiveQuiet, 7 days.
/// caches: MMNNPolicyObject in MMNooNooExpert.m.
/// The sentences themselves are MMWindowRuleExplains in UI/Window/MMWindowModel.m, where the render's fixtures read them too.

/// Whether a rule in this mode ever acts on its own. Proactive quits no app, so for apps only Eager does.
static BOOL RuleActs(NSString *ruleID, MMMode mode) {
    return mode == MMModeEager || (mode == MMModeProactive && ![ruleID isEqualToString:@"apps"]);
}

/// A rule shows only for an expert that runs in this binary and has a mode rule of its own.
static BOOL RuleShows(NSString *ruleID) {
    id<MMExpert> e = MMExpertNamed(MMWindowRuleExpert(ruleID));
    return e && [[e policy] respondsToSelector:@selector(modeKeeps:mode:review:)];
}

/// The fix kinds an expert's own press would run, for the note of a rule that is off.
static NSInteger Ready(MMPerformance *p, NSString *expert) {
    NSInteger n = 0;
    for (MMPerformanceFix *f in p.fixes) if (!f.wrapUp && !f.needsYou && [f.expert isEqualToString:expert]) n += (NSInteger)f.actions.count;
    return n;
}

/// A rule's note says only what waits for a press while the rule does not act on its own. That it still only watches
/// is the card's badge, MMWindowSettingsFrom.
static MMWindowRule *Rule(NSString *ruleID, MMPerformance *p) {
    NSString *expert = MMWindowRuleExpert(ruleID);
    MMMode mode = MMModeFor(expert);
    NSInteger ready = Ready(p, expert);
    NSString *note = !RuleActs(ruleID, mode) && ready > 0 ? MMWindowReadyNote(ready) : nil;
    return MMWindowRuleCard(ruleID, (NSInteger)mode, note);
}

MMWindowSettings *MMWindowSettingsFrom(MMPerformance *p, MMWindowExtras *extras) {
    MMWindowSettings *st = [MMWindowSettings new];
    NSMutableArray *rules = [NSMutableArray new];
    NSTimeInterval left = 0;
    for (NSString *rid in MMWindowRuleIDs()) {
        if (!RuleShows(rid)) continue;
        [rules addObject:Rule(rid, p)];
        NSString *expert = MMWindowRuleExpert(rid);
        if (RuleActs(rid, MMModeFor(expert))) left = MAX(left, MMWatchingLeft(expert));
    }
    st.rules = rules;
    st.startsIn = MMWindowStartsNote(left);
    // Keep this Mac awake comes first: Keep awake now, While agents work, then the lid. Then This Mac.
    NSMutableArray *switches = [NSMutableArray new];
    if (extras.awakeShown) {
        [switches addObject:MMWindowAwakeSwitch(extras.awakeOn, MMWindowAwakeNote(extras.awakeOn, extras.awakeUntil, NSDate.date))];
        MMWindowSwitch *agents = MMWindowAgentsSwitch(extras.agentsOn, MMWindowAgentsNote(extras.agentsOn, extras.agentsHolding));
        agents.help = MMWindowAgentsHelp(extras.quietMinutes);
        [switches addObject:agents];
        [switches addObject:MMWindowServerSwitch(extras.serverOn, extras.serverNote)];
    }
    [switches addObject:MMWindowLidSwitch(extras.lidOn, extras.lidInert, extras.lidNote)];
    [switches addObject:MMWindowLoginSwitch(extras.loginOn, extras.loginNote)];
    [switches addObject:MMWindowPullsSwitch(extras.pullsOn)];
    [switches addObject:MMWindowAskClaudeSwitch(extras.askClaudeOn)];
    st.permissions = YES;
    MMPermsLook look = extras.fullDiskLook;
    st.fullDiskNote = MMPermsSettingsNote(look);
    [switches addObjectsFromArray:MMSettingsElevatedSwitches(MMElevatedEnabled(MMElevatedTrashMeasurement),
                                                           MMElevatedEnabled(MMElevatedTempCleanup), MMElevatedEnabled(MMElevatedPurgeOwnTrash), look)];
    st.switches = switches;
    return st;
}

#pragma mark - The welcome

NSString *const MMWindowWelcomedKey = @"core.welcomed";

NSString *const MMWindowLoginNotAskedKey = @"core.loginNotAsked";

NSString *const MMWindowLoginKey = @"core.login";

/// "servers and worktrees", "servers, worktrees and leftovers".
static NSString *Listed(NSArray<NSString *> *words) {
    if (words.count < 2) return words.firstObject ?: @"";
    NSArray *head = [words subarrayWithRange:NSMakeRange(0, words.count - 1)];
    return [NSString stringWithFormat:@"%@ and %@", [head componentsJoinedByString:@", "], words.lastObject];
}

/// Each fact is true of the code named beside it, and is left out or said another way when it would not be.
MMWindowWelcome *MMWindowWelcomeNow(BOOL loginNow) {
    if (!MMLegacyEffectsAllowed()) return nil;
    // D3: on a Mac that runs unattended nobody would press Start. The shell applies its defaults instead.
    if (MMPrefBool(MMWindowWelcomedKey, NO) || MMUnattended()) return nil;
    NSMutableArray<MMWindowFact *> *facts = [NSMutableArray new];
    // MMPlan and MMRunAction in Core/Act/MMAct.m: no mode acts before MMWatchedLongEnough, a day after the first launch.
    // The day is one for every expert. Before the first launch nothing is written, and the whole day is left.
    NSTimeInterval left = MMWatchingLeft(@"minmacs");
    BOOL careful = YES;
    NSMutableArray<NSString *> *may = [NSMutableArray new];
    for (NSString *rid in MMWindowRuleIDs()) {
        if (!RuleShows(rid)) continue;
        MMMode mode = MMModeFor(MMWindowRuleExpert(rid));
        if (mode != MMModeProactive) careful = NO;
        // What each rule does on its own in the mode it is in, Explains above: Careful cleans up no cache.
        if (RuleActs(rid, mode)) [may addObject:@{@"servers": @"stop servers", @"apps": @"quit apps", @"worktrees": @"remove worktrees",
                                                  @"caches": mode == MMModeEager ? @"clean up caches" : @"clean up leftovers"}[rid]];
    }
    if (left > 0) [facts addObject:[MMWindowFact label:@"It waits a day" value:@"For its first day MinMacs stops, quits and removes nothing on its own."]];
    else if (may.count) [facts addObject:[MMWindowFact label:@"It has watched a day" value:[NSString stringWithFormat:@"MinMacs may now %@ on its own.", Listed(may)]]];
    else [facts addObject:[MMWindowFact label:@"It has watched a day" value:@"As the rules stand, MinMacs stops, quits and removes nothing on its own."]];
    // MMModeFor: a mode with no value is Proactive, which the window calls Careful. Rules brought over from the old
    // apps may stand elsewhere, and then the welcome does not say where they start. Careful shows as an on switch in
    // Settings, but for apps, where Careful quits nothing and the switch is off, MMWindowRuleIsOn.
    [facts addObject:[MMWindowFact label:@"You set every rule" value:careful ? @"Each rule is a switch in Settings, Clean up on its own. All but apps start on."
                                                                           : @"Each rule is a switch in Settings, Clean up on its own. Look there to see where each stands."]];
    // AGENTS.md invariant 6: no permission is asked for at launch; the notifier asks at its first notice. PLAN.md
    // decision 4: awake while an agent works starts on, the pref insomnia.agents of MMINPrefs in Experts/Insomnia.
    // With that pref off, or no keep-awake expert in this binary, the welcome does not say it.
    BOOL awake = MMExpertNamed(@"insomnia") != nil && MMPrefBool(@"insomnia.agents", YES);
    [facts addObject:[MMWindowFact label:@"It starts quietly" value:awake ? @"No permission is asked at launch. The Mac stays awake while agents work."
                                                                          : @"No permission is asked at launch."]];
    MMWindowWelcome *w = [MMWindowWelcome welcomeWithFacts:facts];
    // New to MinMacs: never launched, or a first launch that left the login item for this welcome to ask about.
    // Anyone else launched it before, so the login item as it is now is their answer, whatever was watched.
    BOOL fresh = !MMPrefBool(@"core.launched", NO) || MMPrefBool(MMWindowLoginNotAskedKey, NO);
    w.loginOn = fresh || loginNow;
    return w;
}

void MMWindowWelcomeDone(void) {
    MMSetPref(MMWindowWelcomedKey, @YES);
    MMSetPref(MMWindowLoginNotAskedKey, nil);
}

#pragma mark - The switches

@implementation MMWindowExtras

/// The keep-awake expert is read through its published state by key, so the shell names no expert class and links
/// without Sources/Experts, as test/shell.sh builds it. The keys are MMINState's in MMInsomnia.h.
+ (instancetype)readWithLogin:(BOOL)loginOn {
    MMWindowExtras *x = [MMWindowExtras new];
    NSInteger disk = MMCoreRunning() ? MMPermFullDiskQuick() : -1;
    x.fullDiskLook = disk > 0 ? MMPermsLookGranted : disk == 0 ? MMPermsLookNotAdded : MMPermsLookUnknown;
    x.loginOn = loginOn;
    x.pullsOn = [MMPulls enabled];
    x.askClaudeOn = MMPrefBool(MMAskClaudeKey, YES);
    x.purgeOwnTrashOn = MMElevatedEnabled(MMElevatedPurgeOwnTrash);
    MMRepoIndex *index = MMRepoIndex.shared;
    x.worktreesLooked = !index.roots.count ? MMWindowLookedNowhere : index.walked ? MMWindowLookedDone : MMWindowLookedNotYet;
    x.cachesLooked = !MMClutterRoot() ? MMWindowLookedNowhere : MMClutterCatalog.shared.lastScan ? MMWindowLookedDone : MMWindowLookedNotYet;
    id<MMExpert> e = MMExpertNamed(@"insomnia");
    id st = nil;
    @try { st = [(id)e respondsToSelector:NSSelectorFromString(@"state")] ? [(id)e valueForKey:@"state"] : nil; }
    @catch (NSException *ex) { st = nil; }
    x.awakeShown = e != nil;
    x.quietMinutes = 10;
    x.serverOn = MMPrefBool(@"insomnia.server", NO);
    if (!st) {
        // Before the first pass, and in a cold CLI, the prefs are all there is. Their defaults are MMINPrefs's.
        x.lidOn = MMPrefBool(@"insomnia.lid", NO);
        x.awakeOn = MMPrefBool(@"insomnia.awake", NO);
        id until = MMPref(@"insomnia.awakeUntil");
        if ([until isKindOfClass:NSNumber.class]) x.awakeUntil = [NSDate dateWithTimeIntervalSince1970:[until doubleValue]];
        x.agentsOn = MMPrefBool(@"insomnia.agents", YES);
        return x;
    }
    @try {
        x.awakeOn = [[st valueForKeyPath:@"prefs.manual"] boolValue];
        id until = [st valueForKeyPath:@"prefs.manualUntil"];
        x.awakeUntil = [until isKindOfClass:NSDate.class] ? until : nil;
        x.agentsOn = [[st valueForKeyPath:@"prefs.agents"] boolValue];
        x.quietMinutes = [[st valueForKeyPath:@"prefs.quietMinutes"] integerValue];
        x.serverOn = [[st valueForKeyPath:@"prefs.server"] boolValue];
        NSString *available = nil;
        NSArray *servers = [st valueForKey:@"servers"];
        if ([servers isKindOfClass:NSArray.class])
            for (id v in servers) if ([[v valueForKey:@"available"] boolValue]) { available = [v valueForKey:@"name"]; break; }
        x.serverNote = MMWindowServerNote(x.serverOn, [st valueForKey:@"serverPause"], [[st valueForKey:@"lidLive"] boolValue] && [[st valueForKey:@"serverLid"] boolValue], available);
        // Agents and agent sessions, not a hold a script asked for: the line says "agents".
        NSArray *holders = [st valueForKey:@"holders"];
        if ([holders isKindOfClass:NSArray.class])
            for (id h in holders) if (![[h valueForKey:@"kind"] isEqual:@"hold"]) x.agentsHolding++;
    } @catch (NSException *ex) { x.awakeOn = NO; x.agentsOn = YES; }
    @try {
        x.lidOn = [[st valueForKeyPath:@"prefs.lid"] boolValue];
        NSString *paused = [st valueForKey:@"pauseReason"], *problem = [st valueForKey:@"lidProblem"];
        BOOL live = [[st valueForKey:@"lidLive"] boolValue], other = [[st valueForKey:@"otherApp"] boolValue];
        BOOL laptop = [[st valueForKey:@"laptop"] boolValue];
        x.lidInert = !laptop;
        if (!laptop) x.lidNote = MMWindowNoLidNote;
        else if (!x.lidOn) x.lidNote = nil;
        else if (other) x.lidNote = @"Another app sets it now.";
        else if (live) x.lidNote = @"Working with the lid shut now.";
        else if (paused.length) x.lidNote = [NSString stringWithFormat:@"Paused, %@.", paused];
        else if (problem.length) x.lidNote = [NSString stringWithFormat:@"Off, %@.", problem];
        else x.lidNote = @"Off until something keeps the Mac awake.";
    } @catch (NSException *ex) { x.lidNote = nil; }
    return x;
}

@end
