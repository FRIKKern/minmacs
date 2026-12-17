// `minmacs keep <port|path|cache name> [--days <n>]`: the keep a row's own menu gives, MMKeep by the expert's stable
// key, for a server, a worktree or a cache, so Ask MinMacs can name one verb for every keep it offers. A keep changes
// what the modes may stop or remove, so it runs through the app, as remove and restore do. --days 0 ends a keep.
// `minmacs keep` with no word lists every keep with the time it has left. It only reads, so it needs no app.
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
        NSString *title = Str(f.title);
        if ([f.expert isEqualToString:@"noonoo"] && ([MMWindowNameOf(f) caseInsensitiveCompare:arg] == NSOrderedSame ||
            (title && [title caseInsensitiveCompare:arg] == NSOrderedSame))) return f;
    }
    return nil;
}

/// The time a keep has left, to the minute and in at most two units: "3 h 12 min", "2 d", "1 d 4 h", "5 min".
static NSString *Left(NSTimeInterval s) {
    long m = (long)ceil(MAX(s, 0.0) / 60);
    if (m < 60) return [NSString stringWithFormat:@"%ld min", MAX(m, 1L)];
    if (m < 1440) return m % 60 ? [NSString stringWithFormat:@"%ld h %ld min", m / 60, m % 60] : [NSString stringWithFormat:@"%ld h", m / 60];
    return m % 1440 / 60 ? [NSString stringWithFormat:@"%ld d %ld h", m / 1440, m % 1440 / 60] : [NSString stringWithFormat:@"%ld d", m / 1440];
}

static NSString *PadTo(NSString *s, NSUInteger n) { return [s stringByPaddingToLength:MAX(n, s.length) withString:@" " startingAtIndex:0]; }

/// Every keep that has not passed, soonest end first: its name, its part, the time left and who gave it.
static int KeepList(MMArgs *a) {
    NSArray<NSDictionary *> *keeps = [MMKeep active];
    if (a.json) { [a printJSON:keeps]; return 0; }
    if (!keeps.count) { [a print:@"Nothing is kept."]; return 0; }
    NSUInteger nameW = 0, partW = 0;
    for (NSDictionary *k in keeps) {
        nameW = MAX(nameW, [k[@"name"] length]);
        partW = MAX(partW, MMExpertPlainName(k[@"expert"]).length);
    }
    double now = NSDate.date.timeIntervalSince1970;
    for (NSDictionary *k in keeps)
        [a print:@"%@  %@  %@ left  %@", PadTo(k[@"name"], nameW), PadTo(MMExpertPlainName(k[@"expert"]), partW),
                 Left([k[@"until"] doubleValue] - now), k[@"by"]];
    return 0;
}

static BOOL KeepValid(MMArgs *a, double *daysOut) {
    // No word, and no flag of the keep itself: the list, which reads only.
    if (!a.words.count && ![a has:@"--days"] && !a.dryRun) return YES;
    if (a.words.count != 1) return NO;
    NSString *daysOpt = [a option:@"--days"];
    // doubleValue reads 'x' as 0 and '3x' as 3, and 0 ends a keep, so a typo would quietly end one.
    double days = 0;
    if ([a has:@"--days"]) {
        NSScanner *sc = daysOpt.length ? [NSScanner scannerWithString:daysOpt] : nil;
        if (!sc || ![sc scanDouble:&days] || !sc.isAtEnd || !(days >= 0) || days * 86400 >= (double)INT64_MAX) {
            [a error:@"--days takes a number from 0"]; return NO;
        }
    }
    if (daysOut) *daysOut = days;
    return YES;
}

static int KeepVerb(MMArgs *a) {
    double days = 0;
    if (!KeepValid(a, &days)) return [a usageError];
    if (!a.words.count) return KeepList(a);
    NSString *daysOpt = [a option:@"--days"];
    // Its words are checked first, so a bad --days is named even with no app; only then is the app needed.
    if (!a.dryRun) { int needs = [a needsApp]; if (needs) return needs; }
    NSString *arg = a.words.firstObject;
    if ([arg hasPrefix:@"."]) arg = [a.cwd stringByAppendingPathComponent:arg];
    MMFinding *f = MMKeepFind(a.snapshot, arg);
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
    MMVerbSpec *v = [MMVerbSpec verb:@"keep" usage:@"keep [<port|path|cache name>] [--days <n>] [--json] [--dry-run]   keep a server, worktree or cache from every rule for a while: 4 hours for a server and 7 days for the rest unless --days says, 0 ends it; with no word, list every keep and the time it has left"
                             mutates:NO run:^int(MMArgs *a) { return KeepVerb(a); }];
    v.reads = MMVerbReadsCachedGit;
    v.validate = ^BOOL(MMArgs *a) { return KeepValid(a, NULL); };
    v.mutatingForms = @[@"!--dry-run"];
    return v;
}
