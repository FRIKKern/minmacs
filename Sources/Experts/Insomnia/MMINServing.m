// Server Mode's menu, cards and words, and the remote hosts it shows. Pure: it reads the state alone, so
// tools/render.m links it beside MMINMenu.m. MMINDecideServer and MMINServerPause in MMINGuards.m decide.
//
// Server Mode, the pref insomnia.server, off by default, is the person's own switch: while it is on the Mac is always
// awake, by one hold named "Server Mode", and the lid can close, with lid mode on or off, once the lid rule is there.
// It breaks on the usual guards: offline past the offline guard, the battery at or below the battery guard with the
// lid closed, hot with the lid closed, unplugged past the unplugged guard. The hold and the override pause, the reason
// shows, and it resumes on its own once the condition clears. The setting stays on.
//
// The remote hosts, Rex Server, Remote Login and the rest from MMRemoteHosts, are information: which are available and
// which have a session attached. While one is available and Server Mode is off, one quiet suggestion says so. A host
// never turns Server Mode on, and never keeps the Mac awake by itself.
#import "Experts/Insomnia/MMInsomnia.h"
#import "UI/MMFormat.h"

NSString *const MMINServerFindingID = @"insomnia:server:mode";

#pragma mark - Words

NSString *MMINHostWords(MMINState *st) {
    NSMutableArray *parts = [NSMutableArray new];
    for (MMINServer *v in st.servers) {
        if (v.attached) [parts addObject:[NSString stringWithFormat:@"%@ over %@", MMPlural(v.attached, @"session"), v.name]];
        else if (v.available) [parts addObject:[v.name stringByAppendingString:@" available"]];
    }
    return parts.count ? [parts componentsJoinedByString:@", "] : nil;
}

static MMINServer *FirstAvailable(MMINState *st) {
    for (MMINServer *v in st.servers) if (v.available) return v;
    return nil;
}

NSString *MMINServerNudge(MMINState *st) {
    if (st.prefs.server) return nil;
    MMINServer *v = FirstAvailable(st);
    if (!v) return nil;
    return [NSString stringWithFormat:@"%@ is serving. Turn on Server Mode so it stays reachable with the lid closed.", v.name];
}

/// The lid for Server Mode, short for a row or long for the card. nil without a lid.
static NSString *Lid(MMINState *st, BOOL lng) {
    if (!st.laptop) return nil;
    if (st.otherApp) return lng ? @"is left to Insomnia.app" : @"left to Insomnia.app";
    if (!st.lidRule) return lng ? @"sleeps the Mac until the lid rule is set up once: minmacs insomnia server on, with a person present" : @"needs a one-time setup";
    if (st.serverPause) return lng ? @"sleeps the Mac while Server Mode is paused" : @"sleeps while paused";
    if (st.lidLive) return lng ? @"can close, and the Mac stays awake" : @"can close";
    if (st.lidProblem) return lng ? [@"cannot close yet: " stringByAppendingString:st.lidProblem] : @"override off";
    return lng ? @"can close once the override is set" : @"can close";
}

NSString *MMINServerSummary(MMINState *st) {
    NSMutableArray *s = [NSMutableArray new];
    NSString *hosts = MMINHostWords(st);
    if (st.prefs.server && st.serverPause) {
        [s addObject:[NSString stringWithFormat:@"Server Mode is paused: %@.", st.serverPause]];
        [s addObject:@"It resumes on its own once that clears."];
    } else if (st.prefs.server) {
        [s addObject:@"Server Mode is on, so the Mac stays awake."];
        NSString *lid = Lid(st, YES);
        if (lid) [s addObject:[NSString stringWithFormat:@"The lid %@.", lid]];
        if (hosts) [s addObject:[NSString stringWithFormat:@"Reachable now: %@.", hosts]];
    } else {
        NSString *nudge = MMINServerNudge(st);
        if (nudge) [s addObject:nudge];
    }
    return s.count ? [s componentsJoinedByString:@" "] : nil;
}

#pragma mark - Menu and cards

NSArray<MMSectionSpec *> *MMINServerSections(MMINState *st) {
    NSMutableArray *out = [NSMutableArray new];
    if (st.prefs.server) {
        MMRowSpec *r = [MMRowSpec new];
        r.name = @"Server Mode";
        NSString *lid = Lid(st, NO);
        NSString *state = st.serverPause ? [@"paused, " stringByAppendingString:st.serverPause] : @"always awake";
        r.facts = lid && !st.serverPause ? @[state, [@"lid " stringByAppendingString:lid]] : @[state];
        r.mark = st.serverPause ? MMRowMarkQuiet : MMRowMarkWorking;
        r.findingID = MMINServerFindingID;
        MMSectionSpec *sec = [MMSectionSpec new];
        sec.title = @"Server Mode";
        sec.rows = @[r];
        [out addObject:sec];
    }
    NSMutableArray *rows = [NSMutableArray new];
    for (MMINServer *v in st.servers) {
        MMRowSpec *r = [MMRowSpec new];
        r.name = v.name;
        r.facts = @[v.attached ? [MMPlural(v.attached, @"session") stringByAppendingString:@" open"] : v.available ? @"available" : @"not reachable now"];
        r.mark = v.attached ? MMRowMarkWorking : v.available ? MMRowMarkRecent : MMRowMarkQuiet;
        r.findingID = v.findingID;
        [rows addObject:r];
    }
    if (rows.count) {
        MMSectionSpec *sec = [MMSectionSpec new];
        sec.title = @"Reachable through";
        sec.rows = rows;
        [out addObject:sec];
    }
    return out;
}

static MMActionSpec *Toggle(MMINView *v) {
    return MMINAct(v, v.state.prefs.server ? @"Turn Off Server Mode" : @"Turn On Server Mode…", @"server", nil);
}

static NSString *Guards(MMINPrefs *p) {
    NSMutableArray *g = [NSMutableArray new];
    if (p.offlineMinutes > 0) [g addObject:[MMShortDuration(p.offlineMinutes * 60) stringByAppendingString:@" offline"]];
    [g addObject:[NSString stringWithFormat:@"%ld%% shut", (long)p.minBattery]];
    if (p.thermalGuard) [g addObject:@"heat"];
    if (p.graceMinutes > 0) [g addObject:[MMShortDuration(p.graceMinutes * 60) stringByAppendingString:@" unplugged"]];
    return [g componentsJoinedByString:@" · "];
}

static MMCardSpec *ModeCard(MMINView *v) {
    MMINState *st = v.state;
    MMCardSpec *c = [MMCardSpec new];
    c.title = @"Server Mode";
    if (!st.prefs.server) {
        c.statusWord = @"Off."; c.mark = MMRowMarkQuiet;
        c.statusText = MMINServerNudge(st) ?: @"The Mac sleeps as usual. Server Mode keeps it awake, also with the lid closed.";
    } else if (st.serverPause) {
        c.statusWord = @"Paused."; c.mark = MMRowMarkQuiet;
        c.statusText = [NSString stringWithFormat:@"%@. It resumes on its own once that clears.", MMCapitalized(st.serverPause)];
    } else {
        c.statusWord = @"On."; c.mark = MMRowMarkWorking;
        c.statusText = @"The Mac stays awake. The guards below pause it, and it resumes on its own.";
    }
    NSMutableArray *facts = [NSMutableArray new];
    NSString *lid = Lid(st, NO);
    if (lid && st.prefs.server) [facts addObject:[MMCardFact label:@"Lid" value:lid]];
    [facts addObject:[MMCardFact label:@"Hosts" value:MMINHostWords(st) ?: @"none found"]];
    [facts addObject:[MMCardFact label:@"Guards" value:Guards(st.prefs)]];
    c.facts = facts;
    c.actions = @[Toggle(v)];
    return c;
}

static MMCardSpec *HostCard(MMINView *v, MMINServer *s) {
    MMINState *st = v.state;
    MMCardSpec *c = [MMCardSpec new];
    c.title = s.name;
    NSString *text;
    if (s.attached) {
        c.statusWord = @"Attached."; c.mark = MMRowMarkWorking;
        text = [NSString stringWithFormat:@"%@ open through it now.", MMCapitalized(MMPlural(s.attached, @"session"))];
    } else if (s.available) {
        c.statusWord = @"Available."; c.mark = MMRowMarkRecent;
        text = @"A client could reach this Mac through it now.";
    } else {
        c.statusWord = @"Not reachable."; c.mark = MMRowMarkQuiet;
        text = @"It runs, but no client could reach the Mac through it now.";
    }
    if (st.prefs.server) text = [text stringByAppendingString:st.serverPause ? @" Server Mode is paused." : @" Server Mode keeps the Mac awake."];
    else if (s.available) text = [text stringByAppendingString:@" Turn on Server Mode so it stays reachable with the lid closed."];
    c.statusText = text;
    NSString *sessions = !s.attached ? @"none" : s.sessionWhat.length ? [NSString stringWithFormat:@"%ld, %@ in the first", (long)s.attached, s.sessionWhat] : @(s.attached).stringValue;
    c.facts = @[[MMCardFact label:@"Reached" value:s.how ?: @"running"],
                [MMCardFact label:@"Sessions" value:sessions],
                [MMCardFact label:@"Process" value:s.pid > 1 ? [NSString stringWithFormat:@"pid %d", s.pid] : @"launchd listens for it"]];
    c.actions = @[Toggle(v)];
    return c;
}

MMCardSpec *MMINServerCard(MMINView *v, NSString *findingID) {
    if ([findingID isEqualToString:MMINServerFindingID]) return ModeCard(v);
    for (MMINServer *x in v.state.servers) if ([x.findingID isEqualToString:findingID]) return HostCard(v, x);
    return nil;
}
