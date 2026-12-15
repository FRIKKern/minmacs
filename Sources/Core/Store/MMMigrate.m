// The migration of PLAN.md section 8, issue #37. See MMMigrate.h. The old files and prefs are read and never written.
// The shapes come from the old code: LocoHost's Rules.m, Ports.m SaveActivity, main.m KeepList and RememberClosed;
// MinMacs 1.2's Rules.m and its minmacs.closedBundleIDs and minmacs.closedTabs prefs in main.m; WorkForest's
// Rules.m, Review.m and Forest.m WFRemove; Insomnia's main.m prefs; Noo-Noo's internal/config, internal/store
// schema.sql and internal/cli/install_cmd.go.
#import "Core/MMStabilization.h"
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Act/MMAct.h"
#import "Core/Act/MMNotice.h"
#import "Core/Know/MMGit.h"
#import <objc/message.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

NSString *const MMMigratedKey = @"core.migrated";
NSString *const MMNooNooAgentLabel = @"io.noo-noo.d";
// The old apps made their status item with no autosaveName, so AppKit saved its state under the first item's name.
static NSString *const kOldVisibleKey = @"NSStatusItem Visible Item-0";
static NSString *const kInsomniaDomain = @"no.guerrilla.insomnia";
static NSString *const kAlreadyOff = @"it is already off";
static NSString *const kLidModeOwns = @"MinMacs's own lid mode sets it now";

static NSDictionary *Dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSArray *List(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }
static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }

static double MMTimeValue(id value) {
    double time;
    if ([value isKindOfClass:NSNumber.class]) time = [value doubleValue];
    else {
        NSString *string = Str(value);
        if (!string.length) return 0;
        NSScanner *scanner = [NSScanner scannerWithString:string];
        if (![scanner scanDouble:&time] || !scanner.isAtEnd) return 0;
    }
    return isfinite(time) ? time : 0;
}

BOOL MMLegacyPathComponent(NSString *component) {
    return component.length && ![component containsString:@"/"] && ![component isEqualToString:@"."] &&
           ![component isEqualToString:@".."] &&
           [component rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0, 1)]].location == NSNotFound;
}

static NSString *MMResolvedLegacyHome(NSString *home) {
    char resolved[PATH_MAX];
    if (!realpath(home.fileSystemRepresentation, resolved)) return home;
    return [NSFileManager.defaultManager stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
}

static int MMOpenLegacyFile(NSString *path) {
    if ([path rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0, 1)]].location != NSNotFound) {
        errno = EINVAL;
        return -1;
    }
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) < 0) return -1;
    if (!S_ISREG(st.st_mode)) { errno = EINVAL; return -1; }
    int fd;
    do {
        fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC);
    } while (fd < 0 && errno == EINTR);
    if (fd < 0) return -1;
    int error = fstat(fd, &st) < 0 ? errno : S_ISREG(st.st_mode) ? 0 : EINVAL;
    if (!error) return fd;
    close(fd);
    errno = error;
    return -1;
}

static id ReadJSON(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    return d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
}

static BOOL IsOwnHome(NSString *home) {
    return [home.stringByStandardizingPath isEqualToString:NSHomeDirectory().stringByStandardizingPath];
}

/// An old prefs domain. The person's own home goes through CFPreferences, which only reads here.
/// Any other home is a copy, read from its plist file.
static NSDictionary *ReadDomain(NSString *home, NSString *domain, NSMutableArray *sources) {
    NSString *plist = [home stringByAppendingFormat:@"/Library/Preferences/%@.plist", domain];
    if (IsOwnHome(home)) {
        CFStringRef d = (__bridge CFStringRef)domain;
        NSArray *keys = CFBridgingRelease(CFPreferencesCopyKeyList(d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
        if (!keys.count) return @{};
        [sources addObject:domain];
        return CFBridgingRelease(CFPreferencesCopyMultiple((__bridge CFArrayRef)keys, d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)) ?: @{};
    }
    NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:plist];
    if (p) [sources addObject:plist];
    return p ?: @{};
}

/// Old nested lists such as {"protect": {"names": [...]}} become 2.0's flat named lists, "protect.names".
static void Flatten(id node, NSString *prefix, NSMutableDictionary *out) {
    if ([node isKindOfClass:NSArray.class]) { out[prefix] = node; return; }
    if (![node isKindOfClass:NSDictionary.class]) return;
    for (NSString *k in node) {
        if ([k hasPrefix:@"_"] || [k isEqualToString:@"version"]) continue;   // comments and the old file version
        Flatten(node[k], prefix.length ? [NSString stringWithFormat:@"%@.%@", prefix, k] : k, out);
    }
}

static NSDictionary *Rules(NSString *path, NSMutableArray *sources) {
    id j = ReadJSON(path);
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    [sources addObject:path];
    NSMutableDictionary *out = [NSMutableDictionary new];
    Flatten(j, @"", out);
    return out;
}

/// Copies prefix keys the 2.0 prefs do not hold yet. rename maps an old key to a new one.
static void CopyPrefs(NSDictionary *old, NSString *prefix, NSDictionary *rename, NSSet *skip, NSMutableDictionary *out) {
    for (NSString *k in old) {
        NSString *to = rename[k] ?: ([k hasPrefix:prefix] ? k : nil);
        if (!to || [skip containsObject:k] || MMPref(to) != nil) continue;
        out[to] = old[k];
    }
}

static NSMutableDictionary *EmptyPlan(void) {
    return [@{@"prefs": [NSMutableDictionary new], @"files": [NSMutableDictionary new], @"merge": [NSMutableDictionary new],
              @"rows": [NSMutableArray new], @"sources": [NSMutableArray new]} mutableCopy];
}

/// Adds roots to the core rules file the repo index reads, PLAN.md section 8: WorkForest's and Noo-Noo's roots
/// become the one list.
static void AddRoots(NSMutableDictionary *plan, NSArray *roots) {
    NSMutableArray *have = [List(plan[@"files"][@"core/rules.json"][@"roots"]) mutableCopy] ?: [NSMutableArray new];
    for (id r in roots) if ([r isKindOfClass:NSString.class] && [r length] && ![have containsObject:r]) [have addObject:r];
    if (have.count) plan[@"files"][@"core/rules.json"] = @{@"roots": have};
}

#pragma mark - LocoHost and MinMacs 1.2

static NSDictionary *LocoHostPlan(NSString *home) {
    NSMutableDictionary *plan = EmptyPlan();
    NSMutableArray *sources = plan[@"sources"];
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Application Support/LocoHost"];

    NSDictionary *prefs = ReadDomain(home, @"no.guerrilla.locohost", sources);
    CopyPrefs(prefs, @"locohost.", @{@"locohost.model": MMReviewModelKey, kOldVisibleKey: MMIconVisibleKey(@"locohost")}, nil, plan[@"prefs"]);

    NSDictionary *rules = Rules([dir stringByAppendingPathComponent:@"rules.json"], sources);
    if (rules) plan[@"files"][@"locohost/rules.json"] = rules;
    for (NSArray *pair in @[@[@"activity.json", @"locohost/activity.json"], @[@"keep.json", @"locohost/kept.json"]]) {
        NSString *p = [dir stringByAppendingPathComponent:pair[0]];
        id j = ReadJSON(p);
        if ([j isKindOfClass:NSDictionary.class]) { plan[@"files"][pair[1]] = j; [sources addObject:p]; }
    }

    // closed.json, newest first: what LocoHost stopped, with the command that starts it again.
    // Each record becomes an undo row in state done, so Recently Stopped and its restart keep working.
    // The body has the shape MMUndoRecord reads in Act: rid, state, kind, by, at and payload.restart.command.
    NSString *closedPath = [dir stringByAppendingPathComponent:@"closed.json"];
    id closed = ReadJSON(closedPath);
    if ([closed isKindOfClass:NSArray.class]) {
        [sources addObject:closedPath];
        // Oldest first, so the log's write order matches the order they were stopped.
        for (NSDictionary *c in [closed reverseObjectEnumerator]) {
            if (![c isKindOfClass:NSDictionary.class]) continue;
            NSString *subject = [[NSString stringWithFormat:@":%@ %@", c[@"port"] ?: @"", c[@"project"] ?: @""]
                                 stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            double at = MMTimeValue(c[@"at"]);
            NSString *rid = [NSString stringWithFormat:@"legacy.locohost.%.0f.%@", at, c[@"port"] ?: @""];
            NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObject:c forKey:@"legacy"];
            if ([c[@"restart"] isKindOfClass:NSString.class] && [c[@"restart"] length]) payload[@"restart"] = @{@"command": c[@"restart"]};
            // LocoHost wrote "you" for a stop the person asked for, and the mode's name for the rest.
            NSString *by = [c[@"by"] isKindOfClass:NSString.class] ? [c[@"by"] lowercaseString] : @"";
            if (![@[@"proactive", @"eager", @"cli"] containsObject:by]) by = @"manual";
            NSDictionary *body = @{@"rid": rid, @"state": @"done", @"kind": @"stop", @"expert": @"locohost", @"subject": subject,
                                   @"findingID": [@"locohost:host:" stringByAppendingString:[c[@"port"] description] ?: @""],
                                   @"why": [c[@"why"] isKindOfClass:NSString.class] ? c[@"why"] : @"", @"by": by,
                                   @"at": @(at), @"payload": payload, @"from": @"LocoHost closed.json"};
            [plan[@"rows"] addObject:@{@"table": @"undo", @"rid": rid, @"expert": @"locohost",
                                       @"subject": subject, @"state": @"done", @"body": body}];
        }
    }
    // review.json is the last review. It goes into the review history as one row.
    NSString *reviewPath = [dir stringByAppendingPathComponent:@"review.json"];
    id review = ReadJSON(reviewPath);
    if ([review isKindOfClass:NSDictionary.class]) {
        [sources addObject:reviewPath];
        NSMutableDictionary *body = [review mutableCopy]; body[@"from"] = @"LocoHost review.json";
        [plan[@"rows"] addObject:@{@"table": @"review", @"rid": [NSString stringWithFormat:@"legacy.locohost.review.%.0f", MMTimeValue(review[@"at"])],
                                   @"expert": @"locohost", @"subject": @"localhosts", @"state": @"done", @"body": body}];
    }
    return plan;
}

static NSDictionary *MinMacs12Plan(NSString *home) {
    NSMutableDictionary *plan = EmptyPlan();
    NSMutableArray *sources = plan[@"sources"];
    // 1.2 used the same domain as 2.0. For the person's own home its keys are already in place, and CopyPrefs skips them.
    NSDictionary *prefs = ReadDomain(home, MMPrefsDomain, sources);
    NSSet *restore = [NSSet setWithArray:@[@"minmacs.closedBundleIDs", @"minmacs.closedTabs"]];
    CopyPrefs(prefs, @"minmacs.", @{kOldVisibleKey: MMIconVisibleKey(@"minmacs")}, restore, plan[@"prefs"]);

    // 1.2 kept its rules at the top of the support folder. 2.0 keeps them per expert, in minmacs/rules.json.
    NSDictionary *rules = Rules([home stringByAppendingPathComponent:@"Library/Application Support/MinMacs/rules.json"], sources);
    if (rules) plan[@"files"][@"minmacs/rules.json"] = rules;

    // What the last run quit, for Restore: the apps to relaunch and the tabs to reopen, one undo row per app.
    NSArray *ids = List(prefs[@"minmacs.closedBundleIDs"]) ?: @[];
    NSArray *tabs = List(prefs[@"minmacs.closedTabs"]) ?: @[];
    NSMutableArray *apps = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableArray *> *urls = [NSMutableDictionary new];
    for (id b in ids) if ([b isKindOfClass:NSString.class] && ![apps containsObject:b]) [apps addObject:b];
    for (NSDictionary *t in tabs) {
        if (![t isKindOfClass:NSDictionary.class] || !Str(t[@"bundleID"]) || !Str(t[@"url"])) continue;
        if (![apps containsObject:t[@"bundleID"]]) [apps addObject:t[@"bundleID"]];
        // Safari's saved tabs could have come from private windows. Keep those URLs out of the undo log.
        if ([t[@"bundleID"] isEqual:@"com.apple.Safari"]) continue;
        if (!urls[t[@"bundleID"]]) urls[t[@"bundleID"]] = [NSMutableArray new];
        [urls[t[@"bundleID"]] addObject:t[@"url"]];
    }
    // Act reopens the saved tabs, or relaunches by bundle ID when there are none.
    for (NSString *b in apps) {
        NSString *rid = [@"legacy.minmacs." stringByAppendingString:b];
        [plan[@"rows"] addObject:@{@"table": @"undo", @"rid": rid, @"expert": @"minmacs", @"subject": b, @"state": @"done",
                                   @"body": @{@"rid": rid, @"state": @"done", @"kind": @"quit", @"expert": @"minmacs", @"subject": b,
                                              @"by": @"manual", @"why": @"", @"from": @"MinMacs 1.2 prefs",
                                              @"at": @(NSDate.date.timeIntervalSince1970),   // 1.2 kept no time
                                              @"payload": @{@"relaunch": @{@"bundleID": b, @"tabs": urls[b] ?: @[]}}}}];
    }
    return plan;
}

#pragma mark - WorkForest 0.1

/// WorkForest 0.1 wrote "you" or the mode's label as who removed it. 2.0 says manual or the mode's name.
static NSString *WorkForestBy(NSString *by) {
    NSString *b = by.lowercaseString;
    return [@[@"idle", @"proactive", @"eager"] containsObject:b ?: @""] ? b : @"manual";
}

static NSString *MMCompletedWorkForestLegacyID(MMLogEntry *row) {
    NSDictionary *body = row.body;
    if (![row.table isEqualToString:@"undo"] || ![row.expert isEqualToString:@"workforest"] ||
        ![row.state isEqualToString:@"done"] || !row.rid.length || ![body[@"rid"] isEqual:row.rid] ||
        ![body[@"state"] isEqual:@"done"] || ![body[@"expert"] isEqual:@"workforest"] ||
        ![body[@"kind"] isEqual:@"remove"]) return nil;
    return Str(Dict(body[@"payload"])[@"legacyID"]);
}

static BOOL MMHasCompletedWorkForestUndo(MMLog *log, id value, NSString *legacyID) {
    NSString *rid = Str(value);
    if (!rid.length) return NO;
    // A later restore leaves the completed row in the history.
    for (MMLogEntry *row in [log history:rid])
        if ([MMCompletedWorkForestLegacyID(row) isEqualToString:legacyID]) return YES;
    return NO;
}

static void MMPlanWorkForestRemoved(NSMutableDictionary *plan, NSString *dir, BOOL checkImported) {
    // removed.json, newest first: each removal with its repo, head and the files WFRemove saved. Each becomes an undo
    // row that -[MMUndo restore:] takes back: the worktree is made again at its commit, and the saved files are copied
    // back from where 0.1 put them, which stay as they are. workforest/legacy-removed.json maps 0.1's id to the rid,
    // the same map the expert's own import keeps, so a record is imported once whichever ran first.
    NSString *removedPath = [dir stringByAppendingPathComponent:@"removed.json"];
    NSArray *removed = List(ReadJSON(removedPath));
    if (removed) {
        [plan[@"sources"] addObject:removedPath];
        // Startup checks the undo rows on the import queue.
        NSDictionary *seen = checkImported ? Dict([[MMStateFile fileNamed:@"legacy-removed" expert:@"workforest"] read]) : nil;
        NSMutableDictionary *map = [NSMutableDictionary new];
        for (id item in removed.reverseObjectEnumerator) {
            NSDictionary *r = Dict(item);
            NSString *lid = Str(r[@"id"]), *path = Str(r[@"path"]), *repo = Str(r[@"repo"]);
            if (!MMLegacyPathComponent(lid) || !path.length || !repo.length || map[lid]) continue;
            if (Str(seen[lid]).length && MMHasCompletedWorkForestUndo(MMLog.shared, seen[lid], lid)) continue;
            NSString *rid = [@"legacy.workforest." stringByAppendingString:lid];
            NSString *branch = Str(r[@"branch"]) ?: @"", *head = Str(r[@"head"]) ?: @"";
            NSMutableDictionary *payload = [NSMutableDictionary new];
            payload[@"legacyID"] = lid;
            payload[@"worktree"] = @{@"repo": repo, @"worktree": path, @"head": head, @"branch": branch};
            payload[@"removed"] = @{@"path": path, @"repo": repo, @"branch": branch, @"head": head, @"merged": Str(r[@"merged"]) ?: @"",
                                    @"diskBytes": [r[@"diskBytes"] isKindOfClass:NSNumber.class] ? r[@"diskBytes"] : @(MMTimeValue(r[@"diskBytes"])),
                                    @"at": @(MMTimeValue(r[@"at"]))};
            id branchDeleted = r[@"branchDeleted"];
            payload[@"branchDeleted"] = @([branchDeleted respondsToSelector:@selector(boolValue)] && [branchDeleted boolValue]);
            payload[@"legacy"] = r;
            NSArray *saved = List(r[@"saved"]) ?: @[];
            if (saved.count) payload[@"recovery"] = @{@"dir": [[[dir stringByAppendingPathComponent:@"removed"] stringByAppendingPathComponent:lid]
                                                                 stringByAppendingPathComponent:@"files"],
                                                       @"root": path, @"saved": saved, @"skipped": List(r[@"skipped"]) ?: @[]};
            NSString *subject = path.stringByAbbreviatingWithTildeInPath;
            NSDictionary *body = @{@"rid": rid, @"state": @"done", @"kind": @"remove", @"expert": @"workforest", @"subject": subject,
                                   @"findingID": [@"workforest:worktree:" stringByAppendingString:path],
                                   @"why": Str(r[@"why"]) ?: @"removed by WorkForest 0.1", @"by": WorkForestBy(Str(r[@"by"])),
                                   @"at": @(MMTimeValue(r[@"at"])), @"payload": payload, @"freedBytes": @0, @"from": @"WorkForest removed.json"};
            [plan[@"rows"] addObject:@{@"table": @"undo", @"rid": rid, @"expert": @"workforest", @"subject": subject,
                                       @"state": @"done", @"body": body}];
            map[lid] = rid;
        }
        if (map.count) plan[@"merge"][@"workforest/legacy-removed.json"] = map;
    }
}

static NSDictionary *WorkForestPlan(NSString *home, BOOL checkImported) {
    NSMutableDictionary *plan = EmptyPlan();
    NSMutableArray *sources = plan[@"sources"];
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Application Support/WorkForest"];

    // fetch, checkPRs and the CLI paths are gone in 2.0: MinMacs never fetches, and the review broker finds the CLIs.
    NSDictionary *prefs = ReadDomain(home, @"no.guerrilla.workforest", sources);
    NSSet *gone = [NSSet setWithArray:@[@"workforest.fetch", @"workforest.checkPRs", @"workforest.claudePath", @"workforest.codexPath"]];
    CopyPrefs(prefs, @"workforest.", @{@"workforest.model": MMReviewModelKey, kOldVisibleKey: MMIconVisibleKey(@"workforest")}, gone, plan[@"prefs"]);

    // rules.json: protect.paths is 2.0's protect list and ignore.paths its ignore list. The roots join the core rules.
    NSDictionary *flat = Rules([dir stringByAppendingPathComponent:@"rules.json"], sources);
    if (flat) {
        NSMutableDictionary *rules = [NSMutableDictionary new];
        NSDictionary *rename = @{@"protect.paths": @"protect", @"ignore.paths": @"ignore"};
        for (NSString *k in flat) {
            if ([k isEqualToString:@"roots"]) continue;
            rules[rename[k] ?: k] = flat[k];
        }
        plan[@"files"][@"workforest/rules.json"] = rules;
        AddRoots(plan, List(flat[@"roots"]));
    }

    NSString *reviewPath = [dir stringByAppendingPathComponent:@"review.json"];
    id review = ReadJSON(reviewPath);
    if ([review isKindOfClass:NSDictionary.class]) {
        [sources addObject:reviewPath];
        NSMutableDictionary *body = [review mutableCopy]; body[@"from"] = @"WorkForest review.json";
        [plan[@"rows"] addObject:@{@"table": @"review", @"rid": [NSString stringWithFormat:@"legacy.workforest.review.%.0f", MMTimeValue(review[@"at"])],
                                   @"expert": @"workforest", @"subject": @"worktrees", @"state": @"done", @"body": body}];
    }

    MMPlanWorkForestRemoved(plan, dir, checkImported);
    return plan;
}

#pragma mark - Insomnia

static NSDictionary *InsomniaPlan(NSString *home) {
    NSMutableDictionary *plan = EmptyPlan();
    NSDictionary *prefs = ReadDomain(home, kInsomniaDomain, plan[@"sources"]);
    // The settings carry over. The guard clocks, the update check and the debug prefs do not: a clock from the last
    // run would trip a guard at once, and 2.0 has no debug prefs.
    NSMutableSet *skip = [NSMutableSet setWithArray:@[@"insomnia.unpluggedAt", @"insomnia.offlineAt", @"insomnia.agents.workingAt",
                                                      @"insomnia.autoUpdateCheck", @"insomnia.availableVersion", @"insomnia.updateCheckedAt"]];
    // Built from two parts, so the release binary holds no debug pref name, as test/insomnia.sh checks.
    NSString *debug = [@"insomnia." stringByAppendingString:@"debug."];
    for (NSString *k in prefs) if ([k hasPrefix:debug]) [skip addObject:k];
    CopyPrefs(prefs, @"insomnia.", @{kOldVisibleKey: MMIconVisibleKey(@"insomnia")}, skip, plan[@"prefs"]);
    return plan;
}

#pragma mark - Noo-Noo 0.7

@interface MMTOMLArchiveLiteral : NSObject
@property (nonatomic, copy, readonly) NSString *literal;
- (instancetype)initWithLiteral:(NSString *)literal;
@end

@implementation MMTOMLArchiveLiteral
- (instancetype)initWithLiteral:(NSString *)literal {
    if ((self = [super init])) _literal = [literal copy];
    return self;
}
@end

/// Match from the start of a bare value so a date and time can share a single space.
static NSString *MMTOMLDateTimeLiteral(NSString *text, NSUInteger start) {
    static NSRegularExpression *dateTime;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *hour = @"(?:[01][0-9]|2[0-3])";
        NSString *clock = [hour stringByAppendingString:@":[0-5][0-9](?::[0-5][0-9](?:\\.[0-9]+)?)?"];
        NSString *pattern = [NSString stringWithFormat:
            @"(?:([0-9]{4})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])"
             "(?:[Tt ]%@(?:[Zz]|[+-]%@:[0-5][0-9])?)?|%@)(?=[ \\t\\r\\n,}\\]#]|\\z)", clock, hour, clock];
        dateTime = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    });
    NSTextCheckingResult *match = [dateTime firstMatchInString:text options:NSMatchingAnchored
                                                         range:NSMakeRange(start, text.length - start)];
    if (!match) return nil;
    if ([match rangeAtIndex:1].location != NSNotFound) {
        NSInteger year = [text substringWithRange:[match rangeAtIndex:1]].integerValue;
        NSInteger month = [text substringWithRange:[match rangeAtIndex:2]].integerValue;
        NSInteger day = [text substringWithRange:[match rangeAtIndex:3]].integerValue;
        static const NSInteger daysPerMonth[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
        BOOL leapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        if (day > daysPerMonth[month - 1] + (month == 2 && leapYear)) return nil;
    }
    return [text substringWithRange:match.range];
}

/// Keep nonfinite literals typed until archiving and validate finite numbers before conversion.
static id MMTOMLNumber(NSString *token) {
    if ([@[@"inf", @"+inf", @"-inf", @"nan", @"+nan", @"-nan"] containsObject:token])
        return [[MMTOMLArchiveLiteral alloc] initWithLiteral:token];

    static NSRegularExpression *number;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        number = [NSRegularExpression regularExpressionWithPattern:
            @"\\A(?:[+-]?(?:0|[1-9](?:_?[0-9])*)"
             "(\\.[0-9](?:_?[0-9])*(?:[eE][+-]?[0-9](?:_?[0-9])*)?|[eE][+-]?[0-9](?:_?[0-9])*)?"
             "|0x[0-9A-Fa-f](?:_?[0-9A-Fa-f])*|0o[0-7](?:_?[0-7])*|0b[01](?:_?[01])*)\\z"
            options:0 error:nil];
    });
    NSTextCheckingResult *match = [number firstMatchInString:token options:0 range:NSMakeRange(0, token.length)];
    if (!match) return nil;

    NSString *digits = [token stringByReplacingOccurrencesOfString:@"_" withString:@""];
    if ([match rangeAtIndex:1].location != NSNotFound) {
        NSScanner *scanner = [NSScanner scannerWithString:digits];
        double value;
        return [scanner scanDouble:&value] && scanner.isAtEnd && isfinite(value) ? @(value) : nil;
    }
    int base = [digits hasPrefix:@"0x"] ? 16 : [digits hasPrefix:@"0o"] ? 8 : [digits hasPrefix:@"0b"] ? 2 : 10;
    if (base != 10) digits = [digits substringFromIndex:2];
    errno = 0;
    long long value = strtoll(digits.UTF8String, NULL, base);
    return errno == ERANGE ? nil : @(value);
}

static BOOL MMTOMLControlNeedsEscape(unichar c) {
    return (c < 0x20 && c != '\t') || c == 0x7f;
}

/// A small TOML reader for Noo-Noo's config.toml: tables, arrays of tables, dotted keys, strings, numbers,
/// dates and times, booleans, arrays and inline tables.
@interface MMTOMLReader : NSObject
- (instancetype)initWithString:(NSString *)s;
/// Returns nil if any part of the config could not be parsed.
- (NSDictionary *)parse;
@end

typedef NS_ENUM(NSUInteger, MMTOMLTableKind) {
    MMTOMLTableValue,      // A literal value, including an inline table or array, has no entry in the map.
    MMTOMLTableImplicit,   // A parent created by a child header can still have its own header.
    MMTOMLTableHeader,
    MMTOMLTableDottedKey,
    MMTOMLArrayOfTables,
};

@implementation MMTOMLReader {
    NSString *_s;
    NSUInteger _i;
    NSMapTable<id, NSNumber *> *_tableKinds;
}

- (instancetype)initWithString:(NSString *)s {
    if ((self = [super init])) {
        _s = s ?: @"";
        _tableKinds = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsObjectPointerPersonality
                                           valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}
- (unichar)peek { return _i < _s.length ? [_s characterAtIndex:_i] : 0; }
- (void)skipSpace { while ([self peek] == ' ' || [self peek] == '\t') _i++; }
- (BOOL)atNewline {
    unichar c = [self peek];
    return c == '\n' || (c == '\r' && _i + 1 < _s.length && [_s characterAtIndex:_i + 1] == '\n');
}
- (BOOL)consumeNewline {
    if (![self atNewline]) return NO;
    _i += [self peek] == '\r' ? 2 : 1;
    return YES;
}
- (BOOL)skipComment {
    while (_i < _s.length) {
        if (MMTOMLControlNeedsEscape([self peek])) return [self atNewline];
        _i++;
    }
    return YES;
}
- (BOOL)endStatement {
    [self skipSpace];
    if ([self peek] == '#') return [self skipComment];
    return _i == _s.length || [self atNewline];
}
/// Spaces, newlines and comments, as between array items.
- (BOOL)skipBlank {
    for (;;) {
        [self skipSpace];
        if ([self consumeNewline]) continue;
        if ([self peek] != '#') return YES;
        if (![self skipComment]) return NO;
    }
}

- (NSString *)unicodeEscape:(NSUInteger)length {
    if (_s.length - _i < length) return nil;
    uint32_t scalar = 0;
    for (NSUInteger j = 0; j < length; j++) {
        unichar c = [_s characterAtIndex:_i++];
        uint32_t digit;
        if (c >= '0' && c <= '9') digit = c - '0';
        else if (c >= 'a' && c <= 'f') digit = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') digit = c - 'A' + 10;
        else return nil;
        scalar = (scalar << 4) | digit;
    }
    if (scalar > 0x10ffff || (scalar >= 0xd800 && scalar <= 0xdfff)) return nil;
    unichar chars[2] = {(unichar)scalar};
    NSUInteger count = CFStringGetSurrogatePairForLongCharacter(scalar, chars) ? 2 : 1;
    return [NSString stringWithCharacters:chars length:count];
}

- (NSString *)escapeInMultiline:(BOOL)multi {
    if (_i == _s.length) return nil;
    switch ([_s characterAtIndex:_i++]) {
        case 'b': return @"\b";
        case 'e': return @"\x1b";  // Accepted by Noo-Noo's go-toml v2.3.1.
        case 't': return @"\t";
        case 'n': return @"\n";
        case 'f': return @"\f";
        case 'r': return @"\r";
        case '"': return @"\"";
        case '\\': return @"\\";
        case 'u': return [self unicodeEscape:4];
        case 'U': return [self unicodeEscape:8];
        default: break;
    }
    if (!multi) return nil;
    // A multiline continuation consumes optional spaces, a newline, then whitespace up to the next character.
    _i--;
    [self skipSpace];
    if (![self consumeNewline]) return nil;
    do { [self skipSpace]; } while ([self consumeNewline]);
    return @"";
}

- (NSString *)quoted:(unichar)q allowMultiline:(BOOL)allowMultiline {
    _i++;
    BOOL multi = allowMultiline && _i + 1 < _s.length && [_s characterAtIndex:_i] == q && [_s characterAtIndex:_i + 1] == q;
    if (multi) { _i += 2; [self consumeNewline]; }
    NSMutableString *out = [NSMutableString new];
    NSUInteger start = _i;
    while (_i < _s.length) {
        unichar c = [_s characterAtIndex:_i];
        if (c == q && (!multi || (_i + 2 < _s.length && [_s characterAtIndex:_i + 1] == q && [_s characterAtIndex:_i + 2] == q))) {
            NSUInteger end = _i;
            _i += multi ? 3 : 1;
            if (multi) {
                for (NSUInteger extra = 0; extra < 2 && [self peek] == q; extra++) { _i++; end++; }
                if ([self peek] == q) return nil;
            }
            [out appendString:[_s substringWithRange:NSMakeRange(start, end - start)]];
            return out;
        }
        if (MMTOMLControlNeedsEscape(c)) {
            if (!multi || ![self consumeNewline]) return nil;
            continue;
        }
        _i++;
        if (c == '\\' && q == '"') {
            [out appendString:[_s substringWithRange:NSMakeRange(start, _i - start - 1)]];
            NSString *escaped = [self escapeInMultiline:multi];
            if (!escaped) return nil;
            [out appendString:escaped];
            start = _i;
        }
    }
    return nil;
}

- (NSString *)key {
    [self skipSpace];
    unichar c = [self peek];
    if (c == '"' || c == '\'') return [self quoted:c allowMultiline:NO];
    NSUInteger start = _i;
    while (_i < _s.length) {
        c = [self peek];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-') _i++;
        else break;
    }
    return _i == start ? nil : [_s substringWithRange:NSMakeRange(start, _i - start)];
}

/// A dotted key such as heuristics.leaks, up to the stop character.
- (NSArray<NSString *> *)keyPath {
    NSMutableArray *parts = [NSMutableArray new];
    for (;;) {
        NSString *k = [self key];
        if (!k) return nil;
        [parts addObject:k];
        [self skipSpace];
        if ([self peek] != '.') return parts;
        if (parts.count == 64) return nil;
        _i++;
    }
}

- (id)value:(NSUInteger)depth {
    if (depth == 64) return nil;
    [self skipSpace];
    unichar c = [self peek];
    if (c == '"' || c == '\'') return [self quoted:c allowMultiline:YES];
    if (c == '[') {
        _i++;
        NSMutableArray *a = [NSMutableArray new];
        if (![self skipBlank]) return nil;
        while ([self peek] != ']') {
            id v = [self value:depth + 1];
            if (!v) return nil;
            [a addObject:v];
            if (![self skipBlank]) return nil;
            if ([self peek] != ',') break;
            _i++;
            if (![self skipBlank]) return nil;
        }
        if ([self peek] != ']') return nil;
        _i++;
        return a;
    }
    if (c == '{') {
        _i++;
        NSMutableDictionary *t = [NSMutableDictionary new];
        if (![self skipBlank]) return nil;
        while ([self peek] != '}') {
            NSArray *path = [self keyPath];
            if (!path.count || [self peek] != '=') return nil;
            _i++;
            id v = [self value:depth + 1];
            if (!v || ![self set:v path:path in:t]) return nil;
            if (![self skipBlank]) return nil;
            if ([self peek] != ',') break;
            _i++;
            if (![self skipBlank]) return nil;
        }
        if ([self peek] != '}') return nil;
        _i++;
        return t;
    }
    NSString *dateTime = MMTOMLDateTimeLiteral(_s, _i);
    if (dateTime) {
        _i += dateTime.length;
        return [[MMTOMLArchiveLiteral alloc] initWithLiteral:dateTime];
    }
    NSUInteger start = _i;
    while (_i < _s.length) {
        c = [self peek];
        if (c == ',' || c == ']' || c == '}' || c == '#' || c == '\n' || c == '\r' || c == ' ' || c == '\t') break;
        _i++;
    }
    NSString *tok = [_s substringWithRange:NSMakeRange(start, _i - start)];
    if ([tok isEqualToString:@"true"]) return @YES;
    if ([tok isEqualToString:@"false"]) return @NO;
    return MMTOMLNumber(tok);
}

- (NSMutableDictionary *)parentForPath:(NSArray<NSString *> *)path in:(NSMutableDictionary *)table dottedKey:(BOOL)dottedKey {
    for (NSUInteger k = 0; k + 1 < path.count; k++) {
        id child = table[path[k]];
        if (child) {
            MMTOMLTableKind kind = [_tableKinds objectForKey:child].unsignedIntegerValue;
            if (kind == MMTOMLTableValue || (dottedKey && (kind == MMTOMLTableHeader || kind == MMTOMLArrayOfTables))) return nil;
            if (dottedKey && kind == MMTOMLTableImplicit) [_tableKinds setObject:@(MMTOMLTableDottedKey) forKey:child];
            // A child header belongs to the most recent entry in an array of tables.
            if (kind == MMTOMLArrayOfTables) child = [child lastObject];
        } else {
            child = [NSMutableDictionary new];
            table[path[k]] = child;
            [_tableKinds setObject:@(dottedKey ? MMTOMLTableDottedKey : MMTOMLTableImplicit) forKey:child];
        }
        table = child;
    }
    return table;
}

- (BOOL)set:(id)value path:(NSArray<NSString *> *)path in:(NSMutableDictionary *)root {
    NSMutableDictionary *parent = [self parentForPath:path in:root dottedKey:YES];
    if (!parent || parent[path.lastObject]) return NO;
    parent[path.lastObject] = value;
    return YES;
}

- (NSMutableDictionary *)tableForHeaderIn:(NSMutableDictionary *)root {
    _i++;
    BOOL arrayOfTables = [self peek] == '[';
    if (arrayOfTables) _i++;
    NSArray<NSString *> *path = [self keyPath];
    if (!path.count || [self peek] != ']') return nil;
    _i++;
    if (arrayOfTables) {
        if ([self peek] != ']') return nil;
        _i++;
    }
    if (![self endStatement]) return nil;

    NSMutableDictionary *parent = [self parentForPath:path in:root dottedKey:NO];
    if (!parent) return nil;
    NSString *key = path.lastObject;
    id existing = parent[key];
    MMTOMLTableKind kind = existing ? [_tableKinds objectForKey:existing].unsignedIntegerValue : MMTOMLTableValue;
    if (arrayOfTables) {
        if (existing && kind != MMTOMLArrayOfTables) return nil;
        NSMutableArray *entries = existing;
        if (!entries) {
            entries = [NSMutableArray new];
            parent[key] = entries;
            [_tableKinds setObject:@(MMTOMLArrayOfTables) forKey:entries];
        }
        NSMutableDictionary *entry = [NSMutableDictionary new];
        [entries addObject:entry];
        return entry;
    }
    if (existing && kind != MMTOMLTableImplicit) return nil;
    NSMutableDictionary *table = existing ?: [NSMutableDictionary new];
    parent[key] = table;
    [_tableKinds setObject:@(MMTOMLTableHeader) forKey:table];
    return table;
}

- (NSDictionary *)parse {
    NSMutableDictionary *root = [NSMutableDictionary new];
    NSMutableDictionary *current = root;
    while (_i < _s.length) {
        if (![self skipBlank]) return nil;
        if (_i >= _s.length) break;
        if ([self peek] == '[') {
            current = [self tableForHeaderIn:root];
            if (!current) return nil;
            continue;
        }
        NSArray *path = [self keyPath];
        if (!path.count || [self peek] != '=') return nil;
        _i++;
        id v = [self value:0];
        if (!v || ![self endStatement] || ![self set:v path:path in:current]) return nil;
    }
    return root;
}

@end

/// Keep the spelling of dates, times and nonfinite floats in the JSON archive.
static id MMTOMLArchiveValue(id value) {
    if ([value isKindOfClass:MMTOMLArchiveLiteral.class]) return [(MMTOMLArchiveLiteral *)value literal];
    NSArray *items = List(value);
    if (items) {
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:items.count];
        for (id item in items) [out addObject:MMTOMLArchiveValue(item)];
        return out;
    }
    NSDictionary *table = Dict(value);
    if (table) {
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:table.count];
        for (NSString *key in table) out[key] = MMTOMLArchiveValue(table[key]);
        return out;
    }
    return value;
}

/// Rows of one query on Noo-Noo's store.db, or nil if it could not be read in full.
static NSArray<NSDictionary *> *StoreRows(sqlite3 *db, NSString *sql) {
    NSMutableArray *out = [NSMutableArray new];
    sqlite3_stmt *st = NULL;
    int rc = sqlite3_prepare_v2(db, sql.UTF8String, -1, &st, NULL);
    if (rc != SQLITE_OK) return nil;
    while ((rc = sqlite3_step(st)) == SQLITE_ROW) {
        NSMutableDictionary *row = [NSMutableDictionary new];
        for (int c = 0; c < sqlite3_column_count(st); c++) {
            NSString *name = @(sqlite3_column_name(st, c));
            switch (sqlite3_column_type(st, c)) {
                case SQLITE_INTEGER: row[name] = @(sqlite3_column_int64(st, c)); break;
                case SQLITE_FLOAT: {
                    double v = sqlite3_column_double(st, c);
                    if (isfinite(v)) row[name] = @(v);
                    break;
                }
                case SQLITE_TEXT: {
                    const unsigned char *bytes = sqlite3_column_text(st, c);
                    int length = sqlite3_column_bytes(st, c);
                    row[name] = bytes ? [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding] ?: @"" : @"";
                    break;
                }
                default: break;
            }
        }
        [out addObject:row];
    }
    sqlite3_finalize(st);
    return rc == SQLITE_DONE ? out : nil;
}

static NSArray<NSDictionary *> *MMAutoCleanStoreRows(sqlite3 *db) {
    // Older stores have no auto_clean_events. A schema entry still requires a successful read.
    NSArray *schema = StoreRows(db, @"SELECT name FROM main.sqlite_schema WHERE type IN ('table', 'view') "
                                    "AND name = 'auto_clean_events' COLLATE NOCASE");
    if (!schema) return nil;
    if (!schema.count) return @[];
    return StoreRows(db, @"SELECT id, started_at_unix, ended_at_unix, trigger, outcome, skip_reason, target_path, module, "
                         "target_size_bytes, freed_bytes, idle_days_at_decision, error_msg FROM auto_clean_events ORDER BY id DESC LIMIT 500");
}

/// Noo-Noo's DATETIME text, such as "2026-05-02 03:00:00+00:00", as seconds since 1970. 0 when unreadable.
static double StoreTime(id v) {
    if ([v isKindOfClass:NSNumber.class]) return [v doubleValue];
    NSString *s = Str(v);
    if (!s.length) return 0;
    for (NSString *fmt in @[@"yyyy-MM-dd HH:mm:ss.SSSSSSSSSZZZZZ", @"yyyy-MM-dd HH:mm:ssZZZZZ", @"yyyy-MM-dd'T'HH:mm:ssZZZZZ",
                            @"yyyy-MM-dd HH:mm:ss"]) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        f.dateFormat = fmt;
        NSDate *d = [f dateFromString:s];
        if (d) return d.timeIntervalSince1970;
    }
    return 0;
}

/// store.db's rows as log rows, history in table "legacy". Its cleans removed files for good, so there is nothing to
/// restore, and never undo rows, so Undo Last Clean never picks one.
#ifndef MM_TESTS
static
#endif
NSArray<NSDictionary *> *MMNooNooStoreRows(int fd) {
    // Darwin's /dev/fd/ duplicates the open descriptor. SQLite cannot reopen a replacement at storePath.
    NSString *uri = [NSString stringWithFormat:@"file:/dev/fd/%d?immutable=1", fd];
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, NULL);
    NSArray *actions = nil, *autos = nil;
    if (rc == SQLITE_OK) {
        actions = StoreRows(db, @"SELECT id, ts, module, op, target, size_bytes, evidence_json, outcome FROM actions ORDER BY id DESC LIMIT 500");
        if (actions) autos = MMAutoCleanStoreRows(db);
    }
    sqlite3_close(db);
    if (!actions || !autos) return nil;
    NSMutableArray *rows = [NSMutableArray new];
    for (NSDictionary *a in actions.reverseObjectEnumerator) {
        NSString *rid = [NSString stringWithFormat:@"legacy.noonoo.action.%@", a[@"id"]];
        NSMutableDictionary *body = [a mutableCopy];
        body[@"at"] = @(StoreTime(a[@"ts"])); body[@"from"] = @"Noo-Noo store.db actions";
        [rows addObject:@{@"table": @"legacy", @"rid": rid, @"expert": @"noonoo", @"subject": Str(a[@"target"]) ?: @"",
                          @"state": Str(a[@"outcome"]) ?: @"", @"body": body}];
    }
    for (NSDictionary *a in autos.reverseObjectEnumerator) {
        NSString *rid = [NSString stringWithFormat:@"legacy.noonoo.autoclean.%@", a[@"id"]];
        NSMutableDictionary *body = [a mutableCopy];
        body[@"at"] = a[@"started_at_unix"] ?: @0; body[@"from"] = @"Noo-Noo store.db auto_clean_events";
        [rows addObject:@{@"table": @"legacy", @"rid": rid, @"expert": @"noonoo", @"subject": Str(a[@"target_path"]) ?: @"",
                          @"state": Str(a[@"outcome"]) ?: @"", @"body": body}];
    }
    return rows;
}

// Noo-Noo joins paths lexically. Leave symlink checks to MMOpenLegacyFile.
static NSString *MMLexicalAbsolutePath(NSString *path) {
    if (![path hasPrefix:@"/"]) return nil;
    NSMutableArray<NSString *> *components = [NSMutableArray new];
    for (NSString *component in [path componentsSeparatedByString:@"/"]) {
        if (!component.length || [component isEqualToString:@"."]) continue;
        if ([component isEqualToString:@".."]) [components removeLastObject];
        else [components addObject:component];
    }
    return [@"/" stringByAppendingString:[components componentsJoinedByString:@"/"]];
}

static NSString *MMConfiguredStorePath(NSString *path, NSString *home, NSString *resolvedHome) {
    if ([path hasPrefix:@"~/"]) path = [resolvedHome stringByAppendingString:[path substringFromIndex:1]];
    path = MMLexicalAbsolutePath(path);
    NSString *resolvedPrefix = [resolvedHome isEqualToString:@"/"] ? @"/" : [resolvedHome stringByAppendingString:@"/"];
    if (path.length > resolvedPrefix.length && [path hasPrefix:resolvedPrefix]) return path;

    // An absolute path can use the supplied home's spelling, such as /var instead of /private/var.
    NSString *homePrefix = [MMLexicalAbsolutePath(home) stringByAppendingString:@"/"];
    if (homePrefix && [path hasPrefix:homePrefix])
        return [resolvedPrefix stringByAppendingString:[path substringFromIndex:homePrefix.length]];
    return nil;
}

static void MMMigrationReadError(NSMutableDictionary *plan, NSString *path) {
    if (!plan[@"errors"]) plan[@"errors"] = [NSMutableDictionary new];
    plan[@"errors"][path] = @"unreadable";
}

static NSArray *MMNooNooRoots(NSDictionary *cfg) {
    NSMutableArray *roots = [NSMutableArray new];
    for (NSString *key in @[@"scan", @"worktrees"]) {
        NSDictionary *section = Dict(cfg[key]);
        if (cfg[key] && !section) return nil;
        id value = section[@"roots"];
        if (!value) continue;
        NSArray *paths = List(value);
        if (!paths) return nil;
        for (id path in paths) {
            NSString *root = Str(path);
            if (![root stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ||
                [root rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0, 1)]].location != NSNotFound) return nil;
        }
        [roots addObjectsFromArray:paths];
    }
    return roots;
}

/// readStore NO leaves store.db's rows out and names the file in plan["store"], so the import reads it off main.
static NSDictionary *NooNooPlan(NSString *home, BOOL readStore) {
    NSMutableDictionary *plan = EmptyPlan();
    NSMutableArray *sources = plan[@"sources"];
    // Noo-Noo's app kept only its status item's state in its own domain.
    NSDictionary *prefs = ReadDomain(home, @"io.noo-noo.app", sources);
    CopyPrefs(prefs, @"noonoo.", @{kOldVisibleKey: MMIconVisibleKey(@"noonoo")}, nil, plan[@"prefs"]);

    NSString *resolvedHome = MMResolvedLegacyHome(home);
    NSString *storePath = [resolvedHome stringByAppendingPathComponent:@"Library/Application Support/noo-noo/store.db"];
    NSString *cfgPath = [home stringByAppendingPathComponent:@".config/noo-noo/config.toml"];
    NSError *configError = nil;
    NSString *toml = [NSString stringWithContentsOfFile:cfgPath encoding:NSUTF8StringEncoding error:&configError];
    NSDictionary *cfg = toml ? [[MMTOMLReader alloc] initWithString:toml].parse : nil;
    NSArray *roots = cfg ? MMNooNooRoots(cfg) : nil;
    if (!roots && configError.code != NSFileReadNoSuchFileError && configError.code != NSFileNoSuchFileError)
        MMMigrationReadError(plan, cfgPath);
    if (roots) {
        [sources addObject:cfgPath];
        // The whole file is kept, so nothing the person set is lost, and the parts 2.0 has a place for move there.
        plan[@"files"][@"noonoo/legacy-config.json"] = MMTOMLArchiveValue(cfg);
        NSDictionary *auto_ = Dict(cfg[@"auto_clean"]);
        // Noo-Noo cleaned on its own only with auto_clean on and the risk acknowledged. Off, it only reported.
        id enabled = auto_[@"enabled"];
        if (enabled && !MMPref(@"noonoo.mode")) {
            NSString *ack = [Str(auto_[@"risk_acknowledged_at"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            BOOL on = enabled == (__bridge id)kCFBooleanTrue && ack.length;
            plan[@"prefs"][@"noonoo.mode"] = on ? @"proactive" : @"idle";
        }
        AddRoots(plan, roots);
        // A store path in the file counts only inside this home, so a copy never reads the person's own store.
        storePath = MMConfiguredStorePath(Str(Dict(cfg[@"daemon"])[@"store_path"]), home, resolvedHome) ?: storePath;
    }

    // store.db: what Noo-Noo did, as history rows. In the import it is read with the other rows, off main.
    int fd = MMOpenLegacyFile(storePath);
    if (fd < 0) {
        if (errno != ENOENT) MMMigrationReadError(plan, storePath);
    } else {
        NSArray *rows = readStore ? MMNooNooStoreRows(fd) : @[];
        close(fd);
        if (!rows) MMMigrationReadError(plan, storePath);
        else {
            [sources addObject:storePath];
            [plan[@"rows"] addObjectsFromArray:rows];
            if (!readStore) plan[@"store"] = storePath;
        }
    }
    return plan;
}

#pragma mark - The plan and the import

static NSArray<NSString *> *SourceNames(void) { return @[@"insomnia", @"locohost", @"minmacs-1.2", @"noonoo", @"workforest"]; }

static NSDictionary *PlanFor(NSString *name, NSString *home, BOOL readHistory) {
    if ([name isEqualToString:@"locohost"]) return LocoHostPlan(home);
    if ([name isEqualToString:@"minmacs-1.2"]) return MinMacs12Plan(home);
    if ([name isEqualToString:@"workforest"]) return WorkForestPlan(home, readHistory);
    if ([name isEqualToString:@"insomnia"]) return InsomniaPlan(home);
    if ([name isEqualToString:@"noonoo"]) return NooNooPlan(home, readHistory);
    return EmptyPlan();
}

/// One file's JSON from two sources: named lists are joined, anything else the first source keeps.
static id MergeJSON(id a, id b) {
    if (![a isKindOfClass:NSDictionary.class] || ![b isKindOfClass:NSDictionary.class]) return a ?: b;
    NSMutableDictionary *out = [a mutableCopy];
    for (NSString *k in b) {
        if (!out[k]) { out[k] = b[k]; continue; }
        if (List(out[k]) && List(b[k])) {
            NSMutableArray *l = [out[k] mutableCopy];
            for (id v in b[k]) if (![l containsObject:v]) [l addObject:v];
            out[k] = l;
        }
    }
    return out;
}

static NSDictionary *Merge(NSDictionary *plans, NSArray *names) {
    NSMutableDictionary *all = EmptyPlan();
    all[@"names"] = [NSMutableArray new];
    for (NSString *n in names) {
        NSDictionary *p = plans[n];
        if (!p) continue;
        if ([p[@"sources"] count]) [all[@"names"] addObject:n];
        [all[@"prefs"] addEntriesFromDictionary:p[@"prefs"]];
        for (NSString *path in p[@"files"]) all[@"files"][path] = MergeJSON(all[@"files"][path], p[@"files"][path]);
        for (NSString *path in p[@"merge"]) all[@"merge"][path] = MergeJSON(all[@"merge"][path], p[@"merge"][path]);
        [all[@"rows"] addObjectsFromArray:p[@"rows"]];
        [all[@"sources"] addObjectsFromArray:p[@"sources"]];
        for (NSString *path in p[@"errors"]) MMMigrationReadError(all, path);
    }
    return all;
}

static NSObject *MarkLock(void) { static NSObject *o; static dispatch_once_t once; dispatch_once(&once, ^{ o = [NSObject new]; }); return o; }
static NSDictionary *Marks(void) { return Dict(MMPref(MMMigratedKey)) ?: @{}; }
/// Records parts as done, merged with what is in the pref now, so the import and the follow-up never undo each other.
static void Mark(NSArray<NSString *> *parts) {
    if (!parts.count) return;
    @synchronized (MarkLock()) {
        NSMutableDictionary *m = [Marks() mutableCopy];
        for (NSString *p in parts) m[p] = NSDate.date;
        MMSetPref(MMMigratedKey, m);
    }
}

NSDictionary *MMLegacyPlan(NSString *home) {
    home = home.length ? home : NSHomeDirectory();
    NSMutableDictionary *plans = [NSMutableDictionary new];
    for (NSString *n in SourceNames()) plans[n] = PlanFor(n, home, YES);
    return Merge(plans, SourceNames());
}

static MMLogEntry *MMWriteLegacyRow(MMLog *log, NSDictionary *row) {
    return [log append:row[@"table"] rid:row[@"rid"] expert:row[@"expert"] subject:row[@"subject"] state:row[@"state"] body:row[@"body"]];
}

static BOOL MMAppendLegacyRow(MMLog *log, NSDictionary *row) {
    return [log history:row[@"rid"]].count || MMWriteLegacyRow(log, row);
}

static NSDictionary<NSString *, NSString *> *MMCompletedWorkForestRecoveryIDs(MMLog *log) {
    NSMutableDictionary *rids = [NSMutableDictionary new];
    // Read the history in pages so restored records still have their original completion checked.
    int64_t before = 0;
    for (;;) {
        NSArray<MMLogEntry *> *rows = [log rows:@[@"undo"] before:before limit:256];
        if (!rows.count) return rids;
        for (MMLogEntry *row in rows) {
            NSString *legacyID = MMCompletedWorkForestLegacyID(row);
            if (legacyID.length && !rids[legacyID]) rids[legacyID] = row.rid;
        }
        before = rows.lastObject.row;
    }
}

static NSInteger MMImportWorkForestRows(MMLog *log, NSDictionary *plan, BOOL *complete) {
    NSDictionary *ids = plan[@"merge"][@"workforest/legacy-removed.json"];
    if (!ids.count) return 0;
    MMStateFile *file = [MMStateFile fileNamed:@"legacy-removed" expert:@"workforest"];
    __block NSInteger added = 0;
    [file update:^id(id disk) {
        NSMutableDictionary *map = [Dict(disk) mutableCopy] ?: [NSMutableDictionary new];
        NSDictionary *previous = nil;
        BOOL changed = NO;
        for (NSDictionary *row in plan[@"rows"]) {
            if (![row[@"table"] isEqual:@"undo"]) continue;
            NSString *legacyID = row[@"body"][@"payload"][@"legacyID"];
            if (MMHasCompletedWorkForestUndo(log, map[legacyID], legacyID)) continue;
            NSString *rid = row[@"rid"];
            if (!MMHasCompletedWorkForestUndo(log, rid, legacyID)) {
                // The older importer generated its recovery ID before writing the mapping.
                if (!previous) previous = MMCompletedWorkForestRecoveryIDs(log);
                NSString *previousRID = previous[legacyID];
                if (previousRID) rid = previousRID;
                else {
                    // Read the committed row back. The return value alone does not verify the commit.
                    MMWriteLegacyRow(log, row);
                    if (!MMHasCompletedWorkForestUndo(log, rid, legacyID)) continue;
                    added++;
                }
            }
            map[legacyID] = rid;
            changed = YES;
        }
        return changed ? map : nil;
    }];
    if (complete) {
        NSDictionary *saved = Dict([file read]);
        for (NSString *legacyID in ids) {
            if (!MMHasCompletedWorkForestUndo(log, saved[legacyID], legacyID)) { *complete = NO; break; }
        }
    }
    return added;
}

NSInteger MMImportLegacyWorkForestRemoved(NSString *dir) {
    if (!MMLegacyEffectsAllowed()) return 0;
    NSMutableDictionary *plan = EmptyPlan();
    MMPlanWorkForestRemoved(plan, dir, NO);
    return [plan[@"rows"] count] ? MMImportWorkForestRows(MMLog.shared, plan, NULL) : 0;
}

static BOOL MMImportSourceRows(MMLog *log, NSDictionary *plan) {
    BOOL complete = YES;
    BOOL workForestRows = [plan[@"merge"][@"workforest/legacy-removed.json"] count] != 0;
    if (workForestRows) MMImportWorkForestRows(log, plan, &complete);
    for (NSDictionary *row in plan[@"rows"]) {
        if (workForestRows && [row[@"table"] isEqual:@"undo"]) continue;
        if (!MMAppendLegacyRow(log, row)) complete = NO;
    }

    NSString *store = plan[@"store"];
    if (store) {
        int fd = MMOpenLegacyFile(store);
        if (fd < 0) return NO;
        NSArray *rows = MMNooNooStoreRows(fd);
        close(fd);
        if (!rows) return NO;
        for (NSDictionary *row in rows) if (!MMAppendLegacyRow(log, row)) complete = NO;
    }
    return complete && ![plan[@"errors"] count];
}

NSDictionary *MMImportLegacy(NSString *home) {
    if (!MMLegacyEffectsAllowed()) return @{};
    home = home.length ? home : NSHomeDirectory();
    NSDictionary *done = Marks();
    NSMutableDictionary *plans = [NSMutableDictionary new];
    NSMutableArray *todo = [NSMutableArray new];
    // A source marked before is not read again. A source with nothing to read is not marked, so it is looked at
    // again when it appears.
    for (NSString *n in SourceNames()) {
        if (done[n]) continue;
        plans[n] = PlanFor(n, home, NO);
        if ([plans[n][@"sources"] count]) [todo addObject:n];
    }
    NSDictionary *plan = Merge(plans, SourceNames());

    // A mode or the review's model the old apps had is a setting the person did not set here, so each such change is
    // a row of the log's setting table, by the migration. A mode with no pref is Proactive, and the model auto.
    [plan[@"prefs"] enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
        BOOL mode = [k hasSuffix:@".mode"], model = [k isEqualToString:MMReviewModelKey];
        if (MMPref(k)) return;
        id old = mode ? @"proactive" : model ? @"auto" : nil;
        MMSetPref(k, v);
        if (mode || model) MMLogSetting(k, old, v, @"migration");
    }];
    NSDictionary *nooNooRules = plans[@"noonoo"][@"files"][@"core/rules.json"];
    __block BOOL nooNooRootsSaved = YES, nooNooArchiveSaved = YES;
    [plan[@"files"] enumerateKeysAndObjectsUsingBlock:^(NSString *path, id json, BOOL *stop) {
        MMStateFile *f = [MMStateFile fileNamed:path.lastPathComponent.stringByDeletingPathExtension expert:path.stringByDeletingLastPathComponent];
        BOOL mergeRoots = nooNooRules && [path isEqualToString:@"core/rules.json"];
        [f update:^id(id disk) {
            if (!disk) return json;
            if (!mergeRoots) return nil;
            id merged = MergeJSON(disk, nooNooRules);
            return [merged isEqual:disk] ? nil : merged;
        }];
        if (mergeRoots) {
            // A failed rules write must leave Noo-Noo eligible for another import.
            NSArray *saved = List(Dict([f read])[@"roots"]) ?: @[];
            nooNooRootsSaved = [[NSSet setWithArray:nooNooRules[@"roots"]] isSubsetOfSet:[NSSet setWithArray:saved]];
        }
        if ([path isEqualToString:@"noonoo/legacy-config.json"]) nooNooArchiveSaved = [f read] != nil;
    }];
    // The rows go to the log off main in the app, and the marker is set after them, so a launch that ends first
    // imports again. A row imported before is skipped by its rid.
    // store.db is read there too, since the app calls the import on main.
    if (todo.count) MMLogWhenOpen(^(MMLog *log) {
        @synchronized (MarkLock()) {
            NSDictionary *marked = Marks();
            NSMutableArray *completed = [NSMutableArray new];
            for (NSString *name in todo) {
                if (marked[name] || !MMImportSourceRows(log, plans[name])) continue;
                if ([name isEqualToString:@"noonoo"] && (!nooNooRootsSaved || !nooNooArchiveSaved)) continue;
                [completed addObject:name];
            }
            Mark(completed);
        }
    });
    return plan;
}

BOOL MMMigrateWanted(NSDictionary<NSString *, NSString *> *env) {
    return !env[@"MINMACS_HOME"].length && !env[@"MM_TESTS"].length;
}

#pragma mark - What the follow-up finds

NSString *MMNooNooAgentPath(NSString *home) {
    home = home.length ? home : NSHomeDirectory();
    return [home stringByAppendingFormat:@"/Library/LaunchAgents/%@.plist", MMNooNooAgentLabel];
}

#ifdef MM_TESTS
static NSInteger (^gAgentStatus)(NSURL *);
void MMUseNooNooAgentStatus(NSInteger (^status)(NSURL *plist)) { gAgentStatus = [status copy]; }
#endif

NSInteger MMNooNooAgentStatus(NSString *home) {
    NSURL *url = [NSURL fileURLWithPath:MMNooNooAgentPath(home)];
#ifdef MM_TESTS
    if (gAgentStatus) return gAgentStatus(url);
#endif
    if (NSThread.isMainThread) return -1;
    // Looked up by name, so a binary without ServiceManagement, such as a test tool, still links.
    Class c = NSClassFromString(@"SMAppService");
    SEL sel = NSSelectorFromString(@"statusForLegacyURL:");
    if (![c respondsToSelector:sel]) return -1;
    NSInteger (*status)(id, SEL, NSURL *) = (NSInteger (*)(id, SEL, NSURL *))objc_msgSend;
    return status(c, sel, url);
}

@interface MMLegacyApp ()
@property (readwrite, copy) NSString *name, *bundleID, *path, *expert;
@end
@implementation MMLegacyApp
@end

/// The four old apps 2.0 replaces, by name, bundle id and expert. MinMacs 1.x has 2.0's own bundle id.
static NSArray<NSArray<NSString *> *> *OldApps(void) {
    return @[@[@"LocoHost", @"no.guerrilla.locohost", @"locohost"], @[@"WorkForest", @"no.guerrilla.workforest", @"workforest"],
             @[@"Insomnia", kInsomniaDomain, @"insomnia"], @[@"Noo-Noo", @"io.noo-noo.app", @"noonoo"]];
}

static NSData *MMReadLegacyInfoPlist(int fd) {
    const NSUInteger limit = 1024 * 1024;
    NSMutableData *data = [NSMutableData new];
    unsigned char buffer[4096];
    for (;;) {
        NSUInteger remaining = limit - data.length;
        ssize_t n = read(fd, buffer, MIN(sizeof buffer, remaining + 1));
        if (n == 0) return data;
        if (n < 0) {
            if (errno == EINTR) continue;
            return nil;
        }
        if ((NSUInteger)n > remaining) return nil;
        [data appendBytes:buffer length:(NSUInteger)n];
    }
}

static NSString *BundleIDAt(NSString *app) {
    int fd = MMOpenLegacyFile([app stringByAppendingPathComponent:@"Contents/Info.plist"]);
    if (fd < 0) return nil;
    NSData *data = MMReadLegacyInfoPlist(fd);
    close(fd);
    NSDictionary *info = data ? Dict([NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil]) : nil;
    return Str(info[@"CFBundleIdentifier"]);
}

NSArray<MMLegacyApp *> *MMLegacyApps(NSString *home) {
    home = home.length ? home : NSHomeDirectory();
    NSMutableArray *dirs = [NSMutableArray arrayWithObject:[MMResolvedLegacyHome(home) stringByAppendingPathComponent:@"Applications"]];
    if (IsOwnHome(home)) [dirs addObject:@"/Applications"];
    NSString *me = NSBundle.mainBundle.bundlePath.stringByStandardizingPath;
    NSMutableArray *out = [NSMutableArray new];
    for (NSArray *a in OldApps()) {
        for (NSString *dir in dirs) {
            NSString *path = [dir stringByAppendingPathComponent:[a[0] stringByAppendingPathExtension:@"app"]];
            NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
            if (![attrs.fileType isEqualToString:NSFileTypeDirectory]) continue;   // a symlink or a file is left alone
            if (![BundleIDAt(path) isEqualToString:a[1]] || [path.stringByStandardizingPath isEqualToString:me]) continue;
            MMLegacyApp *x = [MMLegacyApp new];
            x.name = a[0]; x.bundleID = a[1]; x.expert = a[2]; x.path = path;
            [out addObject:x];
        }
    }
    return out;
}

#ifdef MM_TESTS
static NSArray<MMApp *> *(^gRunning)(void);
void MMUseLegacyRunningApps(NSArray<MMApp *> *(^running)(void)) { gRunning = [running copy]; }
#endif

static MMApp *RunningAt(NSString *path, NSString *bundleID) {
#ifdef MM_TESTS
    NSArray<MMApp *> *apps = gRunning ? gRunning() : MMRunningApps();
#else
    NSArray<MMApp *> *apps = MMRunningApps();
#endif
    for (MMApp *a in apps) {
        if (path && [a.bundlePath.stringByStandardizingPath isEqualToString:path.stringByStandardizingPath]) return a;
        if (!path && [a.bundleID isEqualToString:bundleID]) return a;
    }
    return nil;
}

#pragma mark - The follow-up's actions

/// Turns the lid override off, once, after the old Insomnia. The finding wants it off.
@interface MMMigrateLidOff : NSObject <MMAction>
@property (strong) MMFinding *finding;
@end
@implementation MMMigrateLidOff
- (NSString *)kind { return @"lid"; }
- (NSString *)recheck { return [MMLidOverride unavailableReason]; }
- (NSString *)dryRun { return @"sudo -n /usr/bin/pmset -a disablesleep 0"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    [MMUndo.shared note:record payload:@{@"lid": @NO, @"command": [self dryRun], @"from": @"Insomnia.app"}];
    return [MMLidOverride set:NO error:error];
}
@end

/// launchctl, or with MINMACS_HOME set only the fake MINMACS_LAUNCHCTL_CMD with the whole command line.
static BOOL Launchctl(NSArray<NSString *> *args, NSString **error) {
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    NSString *home = env[@"MINMACS_HOME"], *fake = home.length ? env[@"MINMACS_LAUNCHCTL_CMD"] : nil;
    if (home.length && !fake.length) { if (error) *error = @"a test home never runs launchctl"; return NO; }
    NSString *path = fake.length ? fake : @"/bin/launchctl";
    NSArray *argv = fake.length ? [@[@"/bin/launchctl"] arrayByAddingObjectsFromArray:args] : args;
    NSData *err = nil;
    MMRunResult r = MMRun(path, argv, nil, fake.length ? @{@"MINMACS_HOME": home} : nil, nil, 10, NULL, &err);
    if (r.didRun && !r.timedOut && r.status == 0) return YES;
    if (error) {
        NSString *said = [[[NSString alloc] initWithData:err ?: NSData.data encoding:NSUTF8StringEncoding]
                          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        *error = !r.didRun ? @"launchctl did not start" : r.timedOut ? @"launchctl did not answer in time"
               : said.length ? said : [NSString stringWithFormat:@"launchctl exited with status %d", r.status];
    }
    return NO;
}

/// Stops Noo-Noo's LaunchAgent and moves its plist to the Trash. Undo moves the plist back; it loads at the next login.
@interface MMMigrateAgentAction : NSObject <MMAction>
@property (strong) MMFinding *finding;
@end
@implementation MMMigrateAgentAction
- (NSString *)kind { return @"trash"; }
- (NSString *)recheck {
    NSString *path = self.finding.path;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (![attrs.fileType isEqualToString:NSFileTypeRegular]) return @"the agent's file is gone";
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![Str(plist[@"Label"]) isEqualToString:MMNooNooAgentLabel]) return @"the file is not Noo-Noo's agent";
    return nil;
}
- (NSString *)dryRun {
    return [NSString stringWithFormat:@"launchctl bootout gui/%u %@, then the file goes to the Trash", getuid(), self.finding.path];
}
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    NSString *why = nil;
    // Noo-Noo's own uninstall stops the agent the same way and goes on when it was not loaded.
    BOOL stopped = Launchctl(@[@"bootout", [NSString stringWithFormat:@"gui/%u", getuid()], self.finding.path], &why);
    [MMUndo.shared note:record payload:@{@"label": MMNooNooAgentLabel, @"bootout": stopped ? @"stopped" : (why ?: @"failed")}];
    NSError *e = nil;
    if ([MMUndo.shared trash:[NSURL fileURLWithPath:self.finding.path] record:record error:&e]) return YES;
    if (error) *error = e.localizedDescription ?: @"the file did not go to the Trash";
    return NO;
}
@end

static MMProcKey KeyOf(pid_t pid) {
    MMProcKey k = { pid, 0 };
    struct kinfo_proc kp; size_t len = sizeof kp;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    if (sysctl(mib, 4, &kp, &len, NULL, 0) == 0 && len == sizeof kp) k.startSec = (uint64_t)kp.kp_proc.p_starttime.tv_sec;
    return k;
}

/// Quits an old app when it runs, then moves it to the Trash. Undo moves it back.
@interface MMMigrateAppAction : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSString *bundleID;
@end
@implementation MMMigrateAppAction
- (NSString *)kind { return @"trash"; }
- (NSString *)recheck {
    NSString *path = self.finding.path;
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (![attrs.fileType isEqualToString:NSFileTypeDirectory]) return @"the app is gone";
    if (![BundleIDAt(path) isEqualToString:self.bundleID]) return @"the app there is another one now";
    return nil;
}
- (NSString *)dryRun { return [NSString stringWithFormat:@"quits %@ when it runs, then moves it to the Trash", self.finding.path.lastPathComponent]; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error {
    MMApp *running = RunningAt(self.finding.path, nil);
    if (running) {
        NSArray *left = MMQuitApps(@[[NSValue valueWithBytes:(MMProcKey[]){KeyOf(running.pid)} objCType:@encode(MMProcKey)]], MMStopTerm, 10);
        [MMUndo.shared note:record payload:@{@"quit": left.count ? @"still runs" : @"quit"}];
        if (left.count) { if (error) *error = @"it did not quit"; return NO; }
    }
    NSError *e = nil;
    if ([MMUndo.shared trash:[NSURL fileURLWithPath:self.finding.path] record:record error:&e]) return YES;
    if (error) *error = e.localizedDescription ?: @"it did not go to the Trash";
    return NO;
}
@end

/// The keep checks of the follow-up. The person said yes to the agent and the apps, so only the lid has work keeps.
@interface MMMigratePolicy : NSObject <MMExpertPolicy>
@end
@implementation MMMigratePolicy
- (NSString *)workKeeps:(MMFinding *)f facts:(MMFacts *)facts {
    if (![f.kind isEqualToString:@"lid"]) return nil;
    if (RunningAt(nil, kInsomniaDomain)) return @"Insomnia.app runs and sets it";
    if (!facts.power) return @"cannot verify the power facts";
    if (!facts.power.lidOverride) return kAlreadyOff;
    // The Insomnia expert writes the override while its lid mode is on, and clears it when nothing wants it. It may
    // want it on now, with the lid shut and an agent at work, so the follow-up leaves it to the expert.
    return MMPrefBool(@"insomnia.lid", NO) ? kLidModeOwns : nil;
}
- (NSString *)reviewKeeps:(MMFinding *)f review:(MMReview *)r { return nil; }
@end

static MMFinding *Subject(NSString *expert, NSString *kind, NSString *key, NSString *title, NSString *path, MMReversibility rev) {
    return [MMFinding expert:expert kind:kind stableKey:key build:^(MMFindingBuilder *b) {
        b.title = title; b.path = path;
        b.proposal = [MMProposal verb:kind title:title reversibility:rev];
    }];
}

static NSString *Names(NSArray<NSString *> *names) {
    if (names.count <= 1) return names.firstObject ?: @"";
    return [NSString stringWithFormat:@"%@ and %@", [[names subarrayWithRange:NSMakeRange(0, names.count - 1)] componentsJoinedByString:@", "], names.lastObject];
}

static NSDictionary *LidPart(NSString *home) {
    NSDictionary *prefs = ReadDomain(home, kInsomniaDomain, nil);
    // Only an override the old Insomnia's lid mode set is turned off. One another tool set stays.
    id lid = prefs[@"insomnia.lid"];
    if (![lid respondsToSelector:@selector(boolValue)] || ![lid boolValue]) {
        Mark(@[@"insomnia.lid"]);
        return @{@"state": @"lid mode was off"};
    }
    MMMigrateLidOff *a = [MMMigrateLidOff new];
    a.finding = Subject(@"insomnia", @"lid", @"migrate", @"Lid override off", nil, MMReversibleNotNeeded);
    NSString *err = nil;
    MMUndoRecord *r = MMRunAction(a, [MMMigratePolicy new], nil, @"guard", @"MinMacs takes over from Insomnia.app", &err);
    if (r.state == MMUndoDone) { Mark(@[@"insomnia.lid"]); return @{@"state": @"off", @"rid": r.rid}; }
    if ([err hasSuffix:kAlreadyOff]) { Mark(@[@"insomnia.lid"]); return @{@"state": @"already off"}; }
    if ([err hasSuffix:kLidModeOwns]) { Mark(@[@"insomnia.lid"]); return @{@"state": @"lid mode owns it"}; }
    // Insomnia.app runs, or the write failed: the next launch tries again.
    return @{@"state": @"waits", @"why": err ?: r.error ?: @"the write failed"};
}

NSDictionary *MMMigrateFollowUp(NSString *home, MMMigrateAsk ask) {
    if (!MMLegacyEffectsAllowed()) return @{};
    if (NSThread.isMainThread) return @{@"error": @"the follow-up never runs on the main thread"};
    home = home.length ? home : NSHomeDirectory();
    NSMutableDictionary *out = [NSMutableDictionary new];
    NSMutableArray *asked = [NSMutableArray new];
    out[@"asked"] = asked;
    MMMigrateAsk confirm = ^BOOL(NSString *title, NSString *body, NSString *yes, NSString *no) {
        [asked addObject:title];
        return ask ? ask(title, body, yes, no) : NO;
    };

    if (!Marks()[@"insomnia.lid"]) out[@"insomnia.lid"] = LidPart(home);

    if (!Marks()[@"noonoo.agent"]) {
        NSString *path = MMNooNooAgentPath(home);
        NSInteger status = MMNooNooAgentStatus(home);
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
            Mark(@[@"noonoo.agent"]);
            out[@"noonoo.agent"] = @{@"state": @"none", @"status": @(status)};
        } else {
            BOOL yes = confirm(@"Remove Noo-Noo's Background Agent?",
                               @"Noo-Noo's agent still starts at login. MinMacs does its work now. "
                               "MinMacs stops the agent and moves its file to the Trash. You can put it back with minmacs restore.",
                               @"Remove Agent", @"Keep It");
            NSMutableDictionary *r = [@{@"status": @(status), @"state": yes ? @"removed" : @"kept"} mutableCopy];
            if (yes) {
                MMMigrateAgentAction *a = [MMMigrateAgentAction new];
                a.finding = Subject(@"core", @"agent", MMNooNooAgentLabel, @"Noo-Noo's agent", path, MMReversibleTrash);
                NSString *err = nil;
                MMUndoRecord *rec = MMRunAction(a, [MMMigratePolicy new], nil, @"migration", @"replaced by MinMacs", &err);
                if (rec.state == MMUndoDone) r[@"rid"] = rec.rid;
                else { r[@"state"] = @"failed"; r[@"why"] = err ?: rec.error ?: @"it failed"; }
            }
            Mark(@[@"noonoo.agent"]);
            out[@"noonoo.agent"] = r;
        }
    }

    if (!Marks()[@"apps"]) {
        NSArray<MMLegacyApp *> *apps = MMLegacyApps(home);
        NSMutableArray *results = [NSMutableArray new];
        if (apps.count) {
            NSMutableArray *names = [NSMutableArray new];
            for (MMLegacyApp *a in apps) if (![names containsObject:a.name]) [names addObject:a.name];
            NSString *body = [NSString stringWithFormat:@"MinMacs now does the work of %@, and their settings, rules and undo history "
                              "carried over. MinMacs quits the ones that run and moves them to the Trash. "
                              "You can put them back from the Trash or with minmacs restore.", Names(names)];
            BOOL yes = confirm(names.count == 1 ? [NSString stringWithFormat:@"Move %@ to the Trash?", names[0]] : @"Move the Old Apps to the Trash?",
                               body, @"Move to Trash", @"Keep Them");
            for (MMLegacyApp *a in apps) {
                NSMutableDictionary *r = [@{@"name": a.name, @"path": a.path, @"state": yes ? @"trashed" : @"kept"} mutableCopy];
                if (yes) {
                    MMMigrateAppAction *act = [MMMigrateAppAction new];
                    act.bundleID = a.bundleID;
                    act.finding = Subject(@"core", @"app", a.path, a.name, a.path, MMReversibleTrash);
                    NSString *err = nil;
                    MMUndoRecord *rec = MMRunAction(act, [MMMigratePolicy new], nil, @"migration", @"replaced by MinMacs", &err);
                    if (rec.state == MMUndoDone) r[@"rid"] = rec.rid;
                    else { r[@"state"] = @"failed"; r[@"why"] = err ?: rec.error ?: @"it failed"; }
                }
                [results addObject:r];
            }
        }
        Mark(@[@"apps"]);
        out[@"apps"] = results;
        // Insomnia.app may have held the override until it quit just now.
        BOOL quit = NO;
        for (NSDictionary *r in results) if ([r[@"state"] isEqual:@"trashed"] && [r[@"name"] isEqual:@"Insomnia"]) quit = YES;
        if (quit && !Marks()[@"insomnia.lid"]) out[@"insomnia.lid"] = LidPart(home);
    }
    return out;
}

NSDictionary *MMMigrateFollowUpUnasked(NSString *home) {
    if (!MMLegacyEffectsAllowed()) return @{};
    // D3: nobody is asked. Each part keeps a way back, the Trash and an undo record, so the answer is yes.
    NSDictionary *done = MMMigrateFollowUp(home, ^BOOL(NSString *title, NSString *body, NSString *yes, NSString *no) { return YES; });
    NSMutableArray *failed = [NSMutableArray new];
    NSDictionary *agent = [done[@"noonoo.agent"] isKindOfClass:NSDictionary.class] ? done[@"noonoo.agent"] : nil;
    if ([agent[@"state"] isEqual:@"failed"]) [failed addObject:[NSString stringWithFormat:@"The old cleaner's background agent: %@.", agent[@"why"]]];
    for (NSDictionary *app in [done[@"apps"] isKindOfClass:NSArray.class] ? done[@"apps"] : @[])
        if ([app[@"state"] isEqual:@"failed"]) [failed addObject:[NSString stringWithFormat:@"%@: %@.", app[@"name"], app[@"why"]]];
    if (failed.count) MMNotice(@"core", @"Some Old Apps Stayed", [failed componentsJoinedByString:@"\n"]);
    return done;
}
