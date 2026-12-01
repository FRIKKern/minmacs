// `minmacs keep <port|path|cache name> [--days <n>]`: the keep a row's own menu gives, MMKeep by the expert's stable
// key, for a server, a worktree or a cache, so Ask MinMacs can name one verb for every keep it offers. A keep changes
// what the modes may stop or remove, so it runs through the app, as remove and restore do. --days 0 ends a keep.
// With no name it lists every keep and the time it has left, and that form only reads, so it runs with no app.
#import "Shell/MMAsk.h"
#import "Shell/MMWindowFeed.h"
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }

MMFinding *MMKeepFind(MMSnapshot *s, NSString *arg) {
    NSString *a = [arg hasPrefix:@":"] ? [arg substringFromIndex:1] : arg;
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    BOOL port = a.length && [a rangeOfCharacterFromSet:digits.invertedSet].location == NSNotFound;
    BOOL path = [arg hasPrefix:@"/"] || [arg hasPrefix:@"~"] || [arg hasPrefix:@"."];
    NSString *full = path ? [arg.stringByExpandingTildeInPath stringByStandardizingPath] : nil;
    for (MMFinding *f in s.findings) {
        if (!MMAskTargetOf(f)) continue;
        if (port) { if ([f.expert isEqualToString:@"locohost"] && [f.facts[@"port"] isKindOfClass:NSNumber.class] && [f.facts[@"port"] integerValue] == a.integerValue) return f; continue; }
        if (path) { if (f.path.length && [f.path.stringByStandardizingPath isEqualToString:full]) return f; continue; }
        // A cache by the name the window shows, as its tool names it, in any case.
        if ([f.expert isEqualToString:@"noonoo"] && ([MMWindowNameOf(f) caseInsensitiveCompare:arg] == NSOrderedSame || [Str(f.title) caseInsensitiveCompare:arg] == NSOrderedSame)) return f;
    }
    return nil;
}

/// `minmacs keep` with no word: every keep that has not passed and the time it has left. It reads only, with no app.
static int KeepList(MMArgs *a) {
    NSArray<NSDictionary *> *keeps = [MMKeep activeKeeps];
    if (a.json) { [a printJSON:keeps]; return 0; }
    if (!keeps.count) { [a print:@"Nothing is kept."]; return 0; }
    NSDictionary *plain = @{@"minmacs": @"Apps", @"locohost": @"Servers", @"workforest": @"Worktrees", @"noonoo": @"Disk"};
    NSUInteger w = 0;
    for (NSDictionary *k in keeps) w = MAX(w, [k[@"name"] length]);
    for (NSDictionary *k in keeps) {
        NSString *left = MMWindowSpan([k[@"until"] doubleValue] - NSDate.date.timeIntervalSince1970) ?: @"under 10 s";
        NSString *part = plain[k[@"expert"]] ?: k[@"expert"];
        [a print:@"%@  %@  %@ left  %@", [k[@"name"] stringByPaddingToLength:w withString:@" " startingAtIndex:0],
                 [part stringByPaddingToLength:9 withString:@" " startingAtIndex:0], left, k[@"by"]];
    }
    return 0;
}

static int KeepVerb(MMArgs *a) {
    if (!a.words.count && ![a has:@"--days"]) return KeepList(a);
    if (a.words.count != 1) return [a usageError];
    NSString *daysOpt = [a option:@"--days"];
    // doubleValue reads 'x' as 0 and '3x' as 3, and 0 ends a keep, so a typo would quietly end one.
    double days = 0;
    if ([a has:@"--days"]) {
        NSScanner *sc = daysOpt.length ? [NSScanner scannerWithString:daysOpt] : nil;
        if (!sc || ![sc scanDouble:&days] || !sc.isAtEnd || !(days >= 0)) { [a error:@"--days takes a number from 0"]; return [a usageError]; }
    }
    // Its words are checked first, so a bad --days is named even with no app; only then is the app needed.
    if (!a.dryRun) { int needs = [a needsApp]; if (needs) return needs; }
    MMFinding *f = MMKeepFind(a.snapshot, a.words.firstObject);
    MMAskTarget *t = MMAskTargetOf(f);
    if (!t) { [a error:@"no server, worktree or cache is %@", a.words.firstObject]; return MMExitFailed; }
    NSTimeInterval span = daysOpt ? days * 86400 : MMAskKeepFor(t.expert);
    NSDate *until = span > 0 ? [NSDate dateWithTimeIntervalSinceNow:span] : nil;
    NSDictionary *j = @{@"expert": t.expert, @"key": t.stableKey, @"name": t.name, @"until": until ? @(until.timeIntervalSince1970) : NSNull.null, @"dryRun": @(a.dryRun)};
    if (!a.dryRun) {
        [MMKeep keep:t.stableKey expert:t.expert until:until by:@"cli" name:t.name];
        [MMGraph.shared rebuild:@"cli keep"];
    }
    if (a.json) { [a printJSON:j]; return 0; }
    // A span can be a part of a day, so the count reads with %g, and only exactly 1 reads as one.
    double n = span < 86400 ? span / 3600 : span / 86400;
    NSString *unit = span < 86400 ? (n == 1 ? @"hour" : @"hours") : (n == 1 ? @"day" : @"days");
    NSString *how = until ? [NSString stringWithFormat:@"no rule acts on %@ for %g %@", t.name, n, unit]
                          : [NSString stringWithFormat:@"%@ is no longer kept", t.name];
    if (a.dryRun && !until) [a print:@"would end the keep of %@", t.name];
    else [a print:@"%@%@", a.dryRun ? @"would keep: " : @"", how];
    return 0;
}

MMVerbSpec *MMKeepVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"keep" usage:@"keep [<port|path|cache name> [--days <n>]] [--json] [--dry-run]   keep a server, worktree or cache from every rule for a while: 4 hours for a server and 7 days for the rest unless --days says, 0 ends it. With no name, list every keep and the time it has left"
                             mutates:NO run:^int(MMArgs *a) { return KeepVerb(a); }];
    v.reads = MMVerbReadsCachedGit;
    v.mutatingForms = @[@"!--dry-run"];
    return v;
}
