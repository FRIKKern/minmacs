// The migration's test tool, issue #37. Built by test/migrate.sh with Core, the kit and the CLI under -DMM_TESTS.
// Every path it reads or writes is inside $MINMACS_HOME. The old home it reads is a copy the test made there.
// Usage:
//   tool plan <home>                       prints MMLegacyPlan(home) as JSON
//   tool import <home>                     prints MMImportLegacy(home) as JSON
//   tool followup <home> <yes|no> [log]    runs MMMigrateFollowUp with a fake confirm that answers yes or no, prints
//                                          its report, and appends each confirm's title and body to log
//   tool followup-unasked <home>          runs MMMigrateFollowUpUnasked, which answers yes asking nobody, D3
//   tool record <rid>                      prints the undo record as JSON with canRestore
//   tool restore <rid>                     -[MMUndo restore:], prints ok or the problem
//   tool readable <path>                   yes when this process may read the file, for the sandbox check
//   tool wanted                            prints MMMigrateWanted for a few environments
//   tool route <url>                       prints the expert a URL goes to
//   tool import-serve <home> <rounds>      MMImportLegacy(home) while another thread serves and stops core.sock rounds
//                                          times, as the app's start does, and makes folders in the support folder
//                                          meanwhile; then serves once more and prints the socket's mode and a ping
//   tool repair                            the repair of Core's start twice, as two starts would run it, with a folder
//                                          named "others" seen as another user's; prints what each set and the notices
//   tool trash-start <umask> <file> [repair]  issue #179: a process that inherited umask <umask> (octal) asks whether
//                                          the Trash list can be written and moves <file> to the test home's Trash;
//                                          with repair it first tries the move, then runs the repair of Core's start
//                                          and tries again. Then serves core.sock once. Prints all of it as JSON
//   tool put-back <umask> <dir> <file>     issue #179: under umask <umask> moves <dir>/<file> to the test home's Trash,
//                                          removes the fixture folders <dir> and <file> sat in, now empty, up to <dir>,
//                                          and restores the record; prints what restore said and the text read back
// The follow-up's power facts come from a fake power source that reads $MINMACS_HOME/migrate-fake/lid, which
// test/migrate/fakecmd.sh writes in place of pmset. Noo-Noo's agent status is MIGRATE_AGENT_STATUS, and the running
// apps are the bundle ids in MIGRATE_RUNNING, so the person's own running apps never count.
#import <Cocoa/Cocoa.h>
#import "Core/MMCore.h"
#import "Core/Store/MMMigrate.h"
#import "CLI/MMRouter.h"
#include <sys/stat.h>

static void PrintJSON(id j) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String : "null");
}

/// Dates cannot go into JSON, so they print as seconds since 1970.
static id Printable(id v) {
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *o = [NSMutableDictionary new];
        for (id k in v) o[[k description]] = Printable(v[k]);
        return o;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *o = [NSMutableArray new];
        for (id x in v) [o addObject:Printable(x)];
        return o;
    }
    if ([v isKindOfClass:NSDate.class]) return @([v timeIntervalSince1970]);
    return v;
}

static NSString *FakeDir(void) {
    return [NSProcessInfo.processInfo.environment[@"MINMACS_HOME"] stringByAppendingPathComponent:@"migrate-fake"];
}

/// The lid override as the fake pmset left it.
@interface MGPower : NSObject <MMPowerSource>
@end
@implementation MGPower
- (MMPower *)read {
    NSString *lid = [NSString stringWithContentsOfFile:[FakeDir() stringByAppendingPathComponent:@"lid"] encoding:NSUTF8StringEncoding error:nil];
    BOOL on = [[lid stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqualToString:@"1"];
    return MMPowerFrom(@{@"lidOverride": @(on), @"onAC": @YES, @"batteryPercent": @80});
}
@end

/// A running app the test names by bundle id, from MIGRATE_RUNNING. The person's own running apps never count.
@interface MGApp : MMApp
@property (copy) NSString *bid;
@end
@implementation MGApp
- (NSString *)bundleID { return self.bid; }
- (NSString *)bundlePath { return nil; }
@end

/// Fresh facts for MMRunAction: the fake power facts, read again on each call, and no sample.
@interface MGSource : NSObject <MMFactSource>
@end
@implementation MGSource
- (MMFacts *)factsFor:(uint64_t)generation { return nil; }
- (MMFacts *)freshFactsFor:(MMFinding *)finding {
    return [MMFacts generation:0 sample:nil power:[[MGPower new] read] agents:@[] sessions:@[] worktrees:@[] clutter:@[] git:@{}];
}
@end

static id OffMain(id (^work)(void)) {
    __block id out = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ out = work(); dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return out;
}

static NSString *StateName(MMUndoState s) {
    switch (s) { case MMUndoPending: return @"pending"; case MMUndoDone: return @"done"; case MMUndoFailed: return @"failed"; case MMUndoRestored: return @"restored"; }
    return @"?";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (!NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length) { fprintf(stderr, "MINMACS_HOME must be set\n"); return 2; }
        NSString *verb = argc > 1 ? @(argv[1]) : @"";
        NSString *arg = argc > 2 ? @(argv[2]) : @"";
        if ([verb isEqualToString:@"plan"]) { PrintJSON(Printable(MMLegacyPlan(arg))); return 0; }
        if ([verb isEqualToString:@"import"]) { PrintJSON(Printable(MMImportLegacy(arg))); return 0; }
        if ([verb isEqualToString:@"repair"]) {
            MMUseFolderOwner(^uid_t(NSString *path, uid_t owner) { return [path.lastPathComponent isEqualToString:@"others"] ? owner + 1 : owner; });
            NSArray *(^start)(void) = ^NSArray *{ NSArray *f = MMRepairOwnFolders(); MMRepairedOwnFolders(f); return f; };
            NSArray *first = OffMain(start), *second = OffMain(start);
            NSMutableArray *notices = [NSMutableArray new];
            for (MMLogEntry *e in [MMLog.shared rows:@[MMLogNoticeTable] before:0 limit:50])
                [notices addObject:[NSString stringWithFormat:@"%@ %@", e.body[@"title"], e.body[@"text"]]];
            PrintJSON(@{@"first": first, @"second": second, @"notices": notices});
            return 0;
        }
        if ([verb isEqualToString:@"trash-start"] && argc > 3) {
            // The umask is the whole process's: set here once, before any queue runs, as a parent would pass it on.
            umask((mode_t)strtol(argv[2], NULL, 8));
            NSString *item = @(argv[3]);
            BOOL repair = argc > 4 && !strcmp(argv[4], "repair");
            NSDictionary *r = OffMain(^id{
                NSMutableDictionary *o = [NSMutableDictionary new];
                NSString *(^move)(void) = ^NSString *{
                    MMUndoRecord *rec = [MMUndo.shared begin:@"core" kind:@"trash" finding:@"core:umask" subject:@"umask"
                                                         why:@"test" by:@"manual" parent:nil payload:nil];
                    if (!rec) return @"no record";
                    NSError *e = nil;
                    NSURL *to = [MMUndo.shared trash:[NSURL fileURLWithPath:item] record:rec error:&e];
                    [MMUndo.shared finish:rec ok:to != nil freed:0 error:e.localizedDescription];
                    BOOL unread = NO;
                    NSUInteger listed = [MMRemovalTrashListItems(rec.rid, &unread) count];
                    return to ? [NSString stringWithFormat:@"moved %@ listed %lu", to.path.lastPathComponent, (unsigned long)listed]
                              : (e.localizedDescription ?: @"refused");
                };
                o[@"before"] = MMRemovalTrashListCannot() ?: @"";
                if (repair) {
                    o[@"first"] = move();
                    o[@"fixed"] = MMRepairOwnFolders();
                    o[@"after"] = MMRemovalTrashListCannot() ?: @"";
                }
                o[@"move"] = move();
                NSString *why = nil;
                MMCoreSocket *s = [MMCoreSocket serve:^NSDictionary *(NSDictionary *q) { return @{@"ok": @YES}; } error:&why];
                o[@"socket"] = [[MMCoreSocket ask:@{@"verb": @"ping"} timeout:3][@"ok"] boolValue] ? @"answers" : [@"silent: " stringByAppendingString:why ?: @"?"];
                [s stop];
                return o;
            });
            PrintJSON(r);
            return 0;
        }
        if ([verb isEqualToString:@"put-back"] && argc > 4) {
            umask((mode_t)strtol(argv[2], NULL, 8));
            NSString *top = @(argv[3]), *item = [top stringByAppendingPathComponent:@(argv[4])];
            NSDictionary *r = OffMain(^id{
                MMUndoRecord *rec = [MMUndo.shared begin:@"core" kind:@"trash" finding:@"core:put-back" subject:@"put-back"
                                                     why:@"test" by:@"manual" parent:nil payload:nil];
                NSError *e = nil;
                NSURL *to = rec ? [MMUndo.shared trash:[NSURL fileURLWithPath:item] record:rec error:&e] : nil;
                [MMUndo.shared finish:rec ok:to != nil freed:0 error:e.localizedDescription];
                if (!to) return @{@"trash": e.localizedDescription ?: @"no record"};
                // The folders the item sat in are gone when it comes back: only the fixture's own, empty now.
                for (NSString *d = item.stringByDeletingLastPathComponent; d.length > top.length; d = d.stringByDeletingLastPathComponent)
                    rmdir(d.fileSystemRepresentation);
                NSString *why = [MMUndo.shared restore:rec.rid];
                return @{@"trash": @"moved", @"restore": why ?: @"", @"text": [NSString stringWithContentsOfFile:item encoding:NSUTF8StringEncoding error:nil] ?: @"unreadable"};
            });
            PrintJSON(r);
            return 0;
        }
        if ([verb isEqualToString:@"import-serve"] && argc > 3) {
            int rounds = atoi(argv[3]);
            dispatch_group_t g = dispatch_group_create();
            dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (int i = 0; i < rounds; i++) @autoreleasepool {
                    MMCoreSocket *s = [MMCoreSocket serve:^NSDictionary *(NSDictionary *r) { return @{@"ok": @YES}; } error:nil];
                    [s stop];
                }
            });
            // What other queues do at the app's start: each makes the folder it needs on first use.
            dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (int i = 0; i < rounds * 4; i++) @autoreleasepool { MMExpertDir([NSString stringWithFormat:@"race/f%d", i]); }
            });
            (void)MMImportLegacy(arg);
            dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
            MMCoreSocket *s = [MMCoreSocket serve:^NSDictionary *(NSDictionary *r) { return @{@"ok": @YES}; } error:nil];
            struct stat st;
            int mode = lstat(MMCoreSocketPath().fileSystemRepresentation, &st) == 0 ? (int)(st.st_mode & 07777) : -1;
            NSDictionary *pong = [MMCoreSocket ask:@{@"verb": @"ping"} timeout:3];
            printf("socket %o %s\n", mode, [pong[@"ok"] boolValue] ? "answers" : "silent");
            [s stop];
            return 0;
        }
        if ([verb isEqualToString:@"followup-unasked"]) {
            // D3: the follow-up as the app runs it, asking nobody. The same fakes as followup.
            MMUsePowerSource([MGPower new]);
            MMGraph.shared.source = [MGSource new];
            NSString *status = NSProcessInfo.processInfo.environment[@"MIGRATE_AGENT_STATUS"];
            MMUseNooNooAgentStatus(^NSInteger(NSURL *plist) { return status.length ? status.integerValue : 3; });
            MMUseLegacyRunningApps(^NSArray<MMApp *> *{ return @[]; });
            PrintJSON(Printable(OffMain(^id{ return MMMigrateFollowUpUnasked(arg); })));
            return 0;
        }
        if ([verb isEqualToString:@"followup"] && argc > 3) {
            BOOL yes = !strcmp(argv[3], "yes");
            NSString *log = argc > 4 ? @(argv[4]) : nil;
            MMUsePowerSource([MGPower new]);
            MMGraph.shared.source = [MGSource new];
            NSString *status = NSProcessInfo.processInfo.environment[@"MIGRATE_AGENT_STATUS"];
            MMUseNooNooAgentStatus(^NSInteger(NSURL *plist) { return status.length ? status.integerValue : 3; });
            NSMutableArray *running = [NSMutableArray new];
            for (NSString *b in [NSProcessInfo.processInfo.environment[@"MIGRATE_RUNNING"] componentsSeparatedByString:@","]) {
                if (!b.length) continue;
                MGApp *a = [MGApp new]; a.bid = b; [running addObject:a];
            }
            MMUseLegacyRunningApps(^NSArray<MMApp *> *{ return running; });
            NSDictionary *r = OffMain(^id{
                return MMMigrateFollowUp(arg, ^BOOL(NSString *title, NSString *body, NSString *y, NSString *n) {
                    if (log) {
                        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:log];
                        if (!h) { [NSData.data writeToFile:log atomically:YES]; h = [NSFileHandle fileHandleForWritingAtPath:log]; }
                        [h seekToEndOfFile];
                        [h writeData:[[NSString stringWithFormat:@"%@\t%@\t%@\t%@\n", title, body, y, n] dataUsingEncoding:NSUTF8StringEncoding]];
                        [h closeFile];
                    }
                    return yes;
                });
            });
            PrintJSON(Printable(r));
            return 0;
        }
        if ([verb isEqualToString:@"record"]) {
            MMUndoRecord *r = [MMUndo.shared record:arg];
            if (!r) { PrintJSON(@{}); return 0; }
            PrintJSON(Printable(@{@"kind": r.kind ?: @"", @"expert": r.expert ?: @"", @"state": StateName(r.state), @"by": r.by ?: @"",
                                  @"canRestore": @(r.canRestore), @"payload": r.payload ?: @{}, @"subject": r.subject ?: @""}));
            return 0;
        }
        if ([verb isEqualToString:@"restore"]) {
            NSString *p = OffMain(^id{ return [MMUndo.shared restore:arg]; });
            printf("%s\n", p ? p.UTF8String : "ok");
            return 0;
        }
        if ([verb isEqualToString:@"readable"]) {
            printf("%s\n", [NSData dataWithContentsOfFile:arg] ? "yes" : "no");
            return 0;
        }
        if ([verb isEqualToString:@"wanted"]) {
            printf("%s %s %s\n", MMMigrateWanted(@{}) ? "yes" : "no", MMMigrateWanted(@{@"MINMACS_HOME": @"/x"}) ? "yes" : "no",
                   MMMigrateWanted(@{@"MM_TESTS": @"1"}) ? "yes" : "no");
            return 0;
        }
        if ([verb isEqualToString:@"route"]) {
            MMRoute *r = MMRouteURL([NSURL URLWithString:arg], nil);
            printf("%s %s\n", r.kind == MMRouteExpert ? "expert" : "other", r.expert.UTF8String ?: "-");
            return 0;
        }
        fprintf(stderr, "unknown verb\n");
        return 2;
    }
}
