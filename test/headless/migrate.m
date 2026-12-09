#import <Foundation/Foundation.h>
#import "Core/Act/MMAct.h"
#import "Core/Act/MMNotice.h"
#import "Core/Know/MMGit.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMStore.h"
#import "Experts/WorkForest/MMWorkForest.h"
#include <fcntl.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <unistd.h>

static int passed, failed;

static void MMCheck(BOOL ok, const char *name) {
    if (ok) passed++;
    else { failed++; fprintf(stderr, "FAIL %s\n", name); }
}

// Abort if the fixture reaches a migration action or a live system probe.
MMUndoRecord *MMRunAction(id<MMAction> action, id<MMExpertPolicy> policy, MMReview *review, NSString *by, NSString *why, NSString **error) { abort(); }
NSArray<NSValue *> *MMQuitApps(NSArray<NSValue *> *keys, MMStopStep step, NSTimeInterval grace) { abort(); }
NSArray<MMApp *> *MMRunningApps(void) { abort(); }
BOOL MMProcAlive(MMProcKey key) { abort(); }
void MMNotice(NSString *expert, NSString *title, NSString *text) { abort(); }
MMRunResult MMRun(NSString *path, NSArray<NSString *> *args, NSData *input, NSDictionary<NSString *, NSString *> *env,
                  NSString *cwd, NSTimeInterval limit, NSData **out, NSData **err) { abort(); }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation MMUndo
+ (instancetype)shared { abort(); }
@end
@implementation MMLidOverride
+ (BOOL)set:(BOOL)on error:(NSString **)error { abort(); }
+ (NSString *)unavailableReason { abort(); }
@end
#pragma clang diagnostic pop

static void MMLegacyFixtureWrite(NSString *path, NSData *data) {
    if (!data || ![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                         withIntermediateDirectories:YES attributes:nil error:NULL] ||
        ![data writeToFile:path atomically:YES]) abort();
}

static void MMWriteJSON(NSString *path, id json) {
    MMLegacyFixtureWrite(path, [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL]);
}

static void MMWritePlist(NSString *path, NSDictionary *plist) {
    MMLegacyFixtureWrite(path, [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL]);
}

static void MMWriteText(NSString *path, NSString *text) { MMLegacyFixtureWrite(path, [text dataUsingEncoding:NSUTF8StringEncoding]); }

static void MMSQL(NSString *path, const char *sql) {
    sqlite3 *db = NULL;
    if (sqlite3_open(path.fileSystemRepresentation, &db) != SQLITE_OK || sqlite3_exec(db, sql, NULL, NULL, NULL) != SQLITE_OK) {
        fprintf(stderr, "fixture SQL: %s\n", sqlite3_errmsg(db));
        abort();
    }
    sqlite3_close(db);
}

static void MMStoreFixture(NSString *path) {
    if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:NULL]) abort();
    MMSQL(path, "CREATE TABLE actions(id INTEGER PRIMARY KEY, ts TEXT, module TEXT, op TEXT, target TEXT, size_bytes INTEGER,"
                " evidence_json TEXT, outcome TEXT);"
                "INSERT INTO actions VALUES (101,'2026-05-02 03:00:00+00:00','dev','clean','fixture',5,'{}','done');"
                "INSERT INTO actions VALUES (102,'bad time','dev','clean',CAST(X'FF' AS TEXT),5,'{}','done');");
}

static NSDictionary *MMRow(NSDictionary *plan, NSString *rid) {
    for (NSDictionary *row in plan[@"rows"]) if ([row[@"rid"] isEqual:rid]) return row;
    return nil;
}

static void MMCheckRecords(NSString *home) {
    NSString *loco = [home stringByAppendingPathComponent:@"Library/Application Support/LocoHost"];
    NSString *forest = [home stringByAppendingPathComponent:@"Library/Application Support/WorkForest"];
    NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences/no.guerrilla.locohost.plist"];
    MMWritePlist(prefs, @{@"locohost.mode": @"eager", @"NSStatusItem Visible Item-0": @NO});
    MMWriteJSON([loco stringByAppendingPathComponent:@"closed.json"], @[
        NSNull.null, @[], @{@"at": @{}, @"port": @1234}, @{@"at": @"33.25", @"port": @1235, @"restart": @"fixture"},
    ]);
    MMWriteJSON([loco stringByAppendingPathComponent:@"review.json"], @{@"at": NSNull.null});
    NSString *removed = [forest stringByAppendingPathComponent:@"removed.json"];
    NSArray *records = @[
        NSNull.null, @42, @{@"id": @"../outside", @"path": @"/fixture", @"repo": @"/repo"},
        @{@"id": @"fixture-id", @"path": @"/fixture", @"repo": @"/repo", @"at": @[], @"branchDeleted": NSNull.null,
          @"diskBytes": @9007199254740993LL, @"saved": @[@".env"]},
    ];
    MMWriteJSON(removed, records);
    MMWriteJSON([forest stringByAppendingPathComponent:@"review.json"], @{@"at": @21, @"payload": NSNull.null});
    NSDictionary *plan = MMLegacyPlan(home);
    MMCheck([plan[@"names"] isEqual:@[@"locohost", @"workforest"]] && [plan[@"prefs"][@"locohost.mode"] isEqual:@"eager"] &&
            [plan[@"prefs"][MMIconVisibleKey(@"locohost")] isEqual:@NO], "legacy plist and names");
    MMCheck([plan[@"rows"] count] == 5 && MMRow(plan, @"legacy.workforest.../outside") == nil, "bad worktree records are skipped");
    MMCheck([MMRow(plan, @"legacy.locohost.0.1234")[@"body"][@"at"] isEqual:@0] &&
            [MMRow(plan, @"legacy.locohost.review.0")[@"body"][@"at"] isEqual:NSNull.null], "invalid old timestamps cannot stop planning");
    MMCheck([MMRow(plan, @"legacy.locohost.33.1235")[@"body"][@"payload"][@"restart"][@"command"] isEqual:@"fixture"],
            "valid legacy restart command remains available");
    NSString *rid = @"legacy.workforest.fixture-id";
    NSDictionary *forestRow = MMRow(plan, rid)[@"body"];
    MMCheck([forestRow[@"payload"][@"recovery"][@"dir"] hasSuffix:@"/removed/fixture-id/files"] &&
            [forestRow[@"payload"][@"removed"][@"diskBytes"] isEqual:@9007199254740993LL] &&
            [forestRow[@"payload"][@"branchDeleted"] isEqual:@NO], "worktree recovery payload and integer sizes");

    NSString *db = [MMSupportDir() stringByAppendingPathComponent:@"minmacs.sqlite"];
    MMLog *log = MMLog.shared;
    MMStateFile *map = [MMStateFile fileNamed:@"legacy-removed" expert:@"workforest"];
    NSString *pendingID = @"older-pending-id";
    NSMutableDictionary *pending = [forestRow mutableCopy];
    pending[@"rid"] = pendingID;
    pending[@"state"] = @"pending";
    [log append:@"undo" rid:pendingID expert:@"workforest" subject:@"fixture" state:@"pending" body:pending];
    MMSQL(db, "CREATE TRIGGER fixture_fail BEFORE INSERT ON rows WHEN NEW.tbl = 'undo' AND NEW.expert = 'workforest' "
              "BEGIN SELECT RAISE(ABORT, 'fixture rejects worktree row'); END;");
    if (setenv("WORKFOREST_HOME", forest.fileSystemRepresentation, 1)) abort();
    MMCheck([MMWFLegacyHome() isEqual:forest] && MMWFImportLegacy() == 0 && ![map read][@"fixture-id"] &&
            [log latest:@"undo" expert:@"workforest" subject:nil since:nil limit:10].count == 1,
            "failed WorkForest expert append publishes no map entry");
    MMImportLegacy(home);
    MMCheck(![map read][@"fixture-id"] && !MMPref(MMMigratedKey)[@"workforest"] &&
            ![log history:rid].count, "failed undo append leaves no map or marker");
    MMCheck(MMPref(MMMigratedKey)[@"locohost"] != nil && [log history:@"legacy.workforest.review.21"].count == 1,
            "other sources and valid rows persist after an append error");
    [map update:^id(id disk) { return @{@"fixture-id": pendingID}; }];
    MMCheck(MMRow(MMLegacyPlan(home), rid) != nil, "the planner retries a mapped record whose undo row is pending");
    MMImportLegacy(home);
    MMCheck(!MMPref(MMMigratedKey)[@"workforest"], "a mapped pending undo row leaves WorkForest retryable");
    MMSQL(db, "DROP TRIGGER fixture_fail;");
    MMImportLegacy(home);
    MMCheck([[map read][@"fixture-id"] isEqual:rid] &&
            MMPref(MMMigratedKey)[@"workforest"] != nil && [[log history:rid].lastObject.state isEqual:@"done"],
            "retry publishes WorkForest map after the undo row");
    MMCheck([log history:@"legacy.workforest.review.21"].count == 1 &&
            [MMImportLegacy(home)[@"names"] count] == 0, "retry skips rows and sources already stored");

    MMWriteJSON(removed, [records arrayByAddingObjectsFromArray:@[
        @{@"id": @"expert-id", @"path": @"/expert", @"repo": @"/repo"},
        @{@"id": @"unmapped-id", @"path": @"/unmapped", @"repo": @"/repo"},
        @{@"id": @"stale-id", @"path": @"/stale", @"repo": @"/repo"},
        @{@"id": @"previous-id", @"path": @"/previous", @"repo": @"/repo"},
    ]]);
    NSDictionary *generated = @{@"unmapped-id": @"abcdef123456", @"stale-id": @"abcdef123457", @"previous-id": @"abcdef123458"};
    plan = MMLegacyPlan(home);
    for (NSString *legacyID in generated) {
        NSString *oldRID = generated[legacyID];
        NSString *plannedRID = [@"legacy.workforest." stringByAppendingString:legacyID];
        NSMutableDictionary *body = [MMRow(plan, plannedRID)[@"body"] mutableCopy];
        body[@"rid"] = oldRID;
        [log append:@"undo" rid:oldRID expert:@"workforest" subject:body[@"subject"] state:@"done" body:body];
        if ([legacyID isEqualToString:@"previous-id"]) {
            body[@"state"] = @"restored";
            [log append:@"undo" rid:oldRID expert:@"workforest" subject:body[@"subject"] state:@"restored" body:body];
        }
    }
    [map update:^id(id disk) {
        disk[@"expert-id"] = @"missing-undo-id";
        disk[@"stale-id"] = generated[@"unmapped-id"];
        disk[@"previous-id"] = generated[@"previous-id"];
        return disk;
    }];
    NSInteger imported = MMWFImportLegacy();
    NSString *expertRID = [map read][@"expert-id"];
    plan = MMLegacyPlan(home);
    MMCheck(imported == 1 && [[log history:expertRID].lastObject.state isEqual:@"done"] &&
            !MMRow(plan, @"legacy.workforest.expert-id"), "the WorkForest expert repairs a dangling mapping with a completed undo row");
    MMCheck([[map read][@"unmapped-id"] isEqual:generated[@"unmapped-id"]] && ![log history:@"legacy.workforest.unmapped-id"].count,
            "WorkForest finds a completed generated ID when the mapping is missing");
    MMCheck([[map read][@"stale-id"] isEqual:generated[@"stale-id"]] && ![log history:@"legacy.workforest.stale-id"].count,
            "WorkForest replaces a mapping to a completed undo row for a different legacy ID");
    MMCheck([[map read][@"previous-id"] isEqual:generated[@"previous-id"]] && !MMRow(plan, @"legacy.workforest.previous-id"),
            "a restored WorkForest record keeps its previously imported ID");

    [map update:^id(id disk) { disk[@"previous-id"] = @"missing-undo-id"; return disk; }];
    NSMutableDictionary *marks = [MMPref(MMMigratedKey) mutableCopy];
    [marks removeObjectForKey:@"workforest"];
    MMSetPref(MMMigratedKey, marks);
    MMImportLegacy(home);
    NSArray<MMLogEntry *> *restoredHistory = [log history:generated[@"previous-id"]];
    MMCheck([[map read][@"previous-id"] isEqual:generated[@"previous-id"]] && MMPref(MMMigratedKey)[@"workforest"] &&
            restoredHistory.count == 2 && [restoredHistory.lastObject.state isEqual:@"restored"] &&
            ![log history:@"legacy.workforest.previous-id"].count, "startup migration repairs a stale mapping to a restored record");
    MMCheck(MMWFImportLegacy() == 0 && [log history:expertRID].count == 1 && [log history:rid].count == 1,
            "the two WorkForest importers keep one completed undo row per legacy record");
}

static void MMCheckStore(NSString *home, NSString *outside, NSString *override) {
    NSString *path = [home stringByAppendingPathComponent:@"Library/Application Support/noo-noo/store.db"];
    NSString *config = [home stringByAppendingPathComponent:@".config/noo-noo/config.toml"];
    MMStateFile *archive = [MMStateFile fileNamed:@"legacy-config" expert:@"noonoo"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                 withIntermediateDirectories:YES attributes:nil error:NULL] || mkdir(archive.path.fileSystemRepresentation, 0700)) abort();
    MMWriteText(config, @"[auto_clean]\nenabled = { wrong = true }\nrisk_acknowledged_at = '2026-05-02'\n"
                        "[scan]\nroots = ['~/code', '~/code']\n");
    if (mkfifo(path.fileSystemRepresentation, 0600)) abort();
    NSDictionary *plan = MMLegacyPlan(home);
    MMCheck([plan[@"errors"][path] isEqual:@"unreadable"] && [plan[@"rows"] count] == 0, "FIFO reported unreadable with no writer");
    MMCheck([plan[@"prefs"][@"noonoo.mode"] isEqual:@"idle"] && [plan[@"files"][@"core/rules.json"][@"roots"] isEqual:@[@"~/code"]],
            "malformed auto-clean value stays idle, roots deduplicate");
    MMCheck([MMImportLegacy(home)[@"errors"][path] isEqual:@"unreadable"] && !MMPref(MMMigratedKey)[@"noonoo"],
            "FIFO does not mark Noo-Noo complete");
    if (unlink(path.fileSystemRepresentation)) abort();

    MMWriteText(path, @"This is not SQLite.");
    MMCheck([MMLegacyPlan(home)[@"errors"][path] isEqual:@"unreadable"], "corrupt database is reported");
    MMImportLegacy(home);
    MMCheck(!MMPref(MMMigratedKey)[@"noonoo"], "deferred read error leaves Noo-Noo retryable");
    if (unlink(path.fileSystemRepresentation)) abort();

    NSString *escaped = [outside stringByAppendingPathComponent:@"outside.db"];
    MMStoreFixture(escaped);
    NSString *link = [home stringByAppendingPathComponent:@"linked"];
    if (symlink(outside.fileSystemRepresentation, link.fileSystemRepresentation) != 0) abort();
    MMWriteText(config, @"[daemon]\nstore_path = '~/db/../linked/outside.db'\n");
    NSString *linked = [link stringByAppendingPathComponent:@"outside.db"];
    plan = MMLegacyPlan(home);
    MMCheck([plan[@"errors"][linked] isEqual:@"unreadable"] && [plan[@"rows"] count] == 0,
            "normalized custom store cannot follow a parent symlink");
    if (symlink(escaped.fileSystemRepresentation, path.fileSystemRepresentation) != 0) abort();
    MMWriteText(config, @"[daemon]\nstore_path = '~/../outside/outside.db'\n");
    plan = MMLegacyPlan(home);
    MMCheck([plan[@"errors"][path] isEqual:@"unreadable"] && [plan[@"rows"] count] == 0, "traversal and final-component links are refused");
    if (unlink(path.fileSystemRepresentation)) abort();

    NSString *custom = [home stringByAppendingPathComponent:@"custom-store.db"];
    MMStoreFixture(custom);
    MMWriteText(config, @"[daemon]\nstore_path = '~/custom-store.db'\n");
    MMSQL(custom, "CREATE TABLE auto_clean_events(id INTEGER PRIMARY KEY, started_at_unix INTEGER, ended_at_unix INTEGER,"
                  " trigger TEXT, outcome TEXT, skip_reason TEXT, target_path TEXT, module TEXT, target_size_bytes INTEGER,"
                  " freed_bytes INTEGER, idle_days_at_decision REAL, error_msg TEXT);"
                  "INSERT INTO auto_clean_events (id, started_at_unix, target_path, outcome) VALUES (201, 42, 'auto fixture', 'done');");
    MMCheck([MMRow(MMLegacyPlan(home), @"legacy.noonoo.autoclean.201")[@"subject"] isEqual:@"auto fixture"],
            "valid auto-clean events are read");

    MMSQL(custom, "ALTER TABLE actions RENAME COLUMN evidence_json TO old_evidence;");
    plan = MMLegacyPlan(home);
    MMImportLegacy(home);
    MMCheck([plan[@"errors"][custom] isEqual:@"unreadable"] && ![plan[@"rows"] count] &&
            !MMPref(MMMigratedKey)[@"noonoo"] && ![MMLog.shared history:@"legacy.noonoo.autoclean.201"].count,
            "failed actions query blocks import even when auto-clean is readable");

    MMSQL(custom, "ALTER TABLE actions RENAME COLUMN old_evidence TO evidence_json;"
                  "ALTER TABLE auto_clean_events RENAME COLUMN error_msg TO old_error;");
    plan = MMLegacyPlan(home);
    MMImportLegacy(home);
    MMCheck([plan[@"errors"][custom] isEqual:@"unreadable"] && ![plan[@"rows"] count] &&
            !MMPref(MMMigratedKey)[@"noonoo"] && ![MMLog.shared history:@"legacy.noonoo.action.101"].count,
            "malformed auto-clean schema blocks import even when actions are readable");

    MMSQL(custom, "DROP TABLE auto_clean_events;");
    NSData *before = [NSData dataWithContentsOfFile:custom];
    MMWriteText(config, [NSString stringWithFormat:@"[daemon]\nstore_path = '%@'\n", override]);
    plan = MMLegacyPlan(home);
    MMCheck(![NSFileManager.defaultManager fileExistsAtPath:path] && [plan[@"sources"] containsObject:custom] &&
            [MMRow(plan, @"legacy.noonoo.action.101")[@"subject"] isEqual:@"fixture"] &&
            [MMRow(plan, @"legacy.noonoo.action.101")[@"body"][@"at"] doubleValue] > 0,
            "the normalized override supplies history when the default store is absent");
    MMCheck([MMRow(plan, @"legacy.noonoo.action.102")[@"subject"] isEqual:@""] &&
            [MMRow(plan, @"legacy.noonoo.action.102")[@"body"][@"at"] isEqual:@0], "invalid SQLite text and date");
    MMImportLegacy(home);
    MMCheck(!MMPref(MMMigratedKey)[@"noonoo"] && ![archive read] &&
            [MMLog.shared history:@"legacy.noonoo.action.101"].count == 1, "failed config archive write leaves Noo-Noo retryable after its log saves");
    if (rmdir(archive.path.fileSystemRepresentation)) abort();
    MMImportLegacy(home);
    MMCheck(MMPref(MMMigratedKey)[@"noonoo"] != nil &&
            [[archive read] isEqual:plan[@"files"][@"noonoo/legacy-config.json"]] &&
            [MMLog.shared history:@"legacy.noonoo.action.101"].count == 1, "repair saves the config archive and marks Noo-Noo without duplicating log rows");
    MMCheck([before isEqual:[NSData dataWithContentsOfFile:custom]] &&
            ![NSFileManager.defaultManager fileExistsAtPath:[custom stringByAppendingString:@"-wal"]] &&
            ![NSFileManager.defaultManager fileExistsAtPath:[custom stringByAppendingString:@"-shm"]] &&
            ![NSFileManager.defaultManager fileExistsAtPath:[custom stringByAppendingString:@"-journal"]], "store and sidecars stay untouched");

    NSString *aliasHome = [home stringByAppendingPathComponent:@"."];
    if ([home hasPrefix:@"/private/var/"] || [home hasPrefix:@"/private/tmp/"])
        aliasHome = [home substringFromIndex:@"/private".length];
    MMCheck([MMLegacyPlan(aliasHome)[@"sources"] containsObject:custom], "a noncanonical home path still works");
    MMWriteText(config, [NSString stringWithFormat:@"[daemon]\nstore_path = '%@/db/../custom-store.db'\n", aliasHome]);
    MMCheck([MMLegacyPlan(aliasHome)[@"sources"] containsObject:custom], "an absolute override can use the supplied home path");
    int fd = open(custom.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
    if (fd < 0 || unlink(custom.fileSystemRepresentation) || mkfifo(custom.fileSystemRepresentation, 0600)) abort();
    NSDictionary *first = MMNooNooStoreRows(fd).firstObject;
    close(fd);
    MMCheck([first[@"rid"] isEqual:@"legacy.noonoo.action.101"], "SQLite reads the checked file after its path becomes a FIFO");
}

static void MMCheckTOML(NSString *home) {
    NSString *config = [home stringByAppendingPathComponent:@".config/noo-noo/config.toml"];
    MMWriteText(config, @"[scan]\r\nroots = ['~/one', '~/has trailing space ']\r\nextra.title = 'fixture'\n"
                        "[scan.extra.flags]\nenabled = true\n[worktrees]\nroots = []\n"
                        "[tools.child]\nname = 'child'\n"
                        "[tools]\ninline = { info.count = 1_000, info.name = 'fixture' }\n"
                        "numbers = [-9223372036854775808, +42, 0xCA_FE, 0o755, 0b10_10, -2.5e+2]\n"
                        "escaped = \"\\b\\t\\n\\f\\r\\\"\\\\\\u00E5\\U0001F332🌲\"\n"
                        "literal = '~/\\u0063ode'\n"
                        "multiline = \"\"\"~/\\  \r\n  \\u0063ode\"\"\"\n"
                        "multiline_literal = '''first\r\nsecond\nthird'''\n"
                        "[metadata]\nlast_checked = 2026-05-02 # local date\n"
                        "observed = [2026-05-02 17:45:00.123456789012-07:30, 2026-05-02t17:45:00z, 2026-05-02T17:45+05:30]\n"
                        "local = { start = 2000-02-29 17:45:00, end = 2026-05-02T18:30:00, clock = 18:30:00.250, short = 18:30 }\n");
    NSDictionary *plan = MMLegacyPlan(home);
    NSDictionary *parsed = plan[@"files"][@"noonoo/legacy-config.json"];
    MMCheck([plan[@"files"][@"core/rules.json"][@"roots"] isEqual:@[@"~/one", @"~/has trailing space "]], "valid scan roots retain path whitespace");
    MMCheck([parsed[@"scan"][@"extra"] isEqual:@{@"title": @"fixture", @"flags": @{@"enabled": @YES}}], "a header can add a child to a dotted table");
    MMCheck([parsed[@"tools"][@"child"][@"name"] isEqual:@"child"], "implicit parent table can be declared later");
    MMCheck([parsed[@"tools"][@"inline"] isEqual:@{@"info": @{@"count": @1000, @"name": @"fixture"}}], "valid inline TOML dotted keys");
    MMCheck([parsed[@"tools"][@"numbers"] isEqual:@[@(LLONG_MIN), @42, @0xCAFE, @0755, @10, @(-250.0)]], "valid TOML numbers");
    MMCheck([parsed[@"tools"][@"escaped"] isEqual:@"\b\t\n\f\r\"\\å🌲🌲"], "basic strings decode escapes and preserve Unicode");
    MMCheck([parsed[@"tools"][@"literal"] isEqual:@"~/\\u0063ode"], "literal strings preserve backslashes");
    MMCheck([parsed[@"tools"][@"multiline"] isEqual:@"~/code"], "multiline basic strings decode escapes and continuations");
    MMCheck([parsed[@"tools"][@"multiline_literal"] isEqual:@"first\r\nsecond\nthird"], "multiline strings preserve LF and CRLF");
    NSDictionary *metadata = @{
        @"last_checked": @"2026-05-02",
        @"observed": @[@"2026-05-02 17:45:00.123456789012-07:30", @"2026-05-02t17:45:00z", @"2026-05-02T17:45+05:30"],
        @"local": @{@"start": @"2000-02-29 17:45:00", @"end": @"2026-05-02T18:30:00", @"clock": @"18:30:00.250", @"short": @"18:30"},
    };
    MMStateFile *archive = [MMStateFile fileNamed:@"legacy-config" expert:@"noonoo"];
    MMStateFile *rules = [MMStateFile fileNamed:@"rules" expert:@"core"];
    // The store fixture already imported an archive. Start this import with no archive on disk.
    if (unlink(archive.path.fileSystemRepresentation)) abort();
    MMSetPref(MMMigratedKey, nil);
    MMImportLegacy(home);
    MMCheck([[archive read][@"metadata"] isEqual:metadata], "the Noo-Noo archive preserves TOML date and time literals as strings");
    MMCheck(MMPref(MMMigratedKey)[@"noonoo"] &&
            [[rules read][@"roots"] isEqual:@[@"~/code", @"~/one", @"~/has trailing space "]],
            "dates in metadata allow scan roots to import and Noo-Noo to be marked complete");

    if (unlink(archive.path.fileSystemRepresentation)) abort();
    MMSetPref(MMMigratedKey, nil);
    MMWriteText(config, @"scan.roots = ['~/metadata-root', '2026-05-02']\n"
                        "[[metadata]]\nname = 'first'\n\"café\" = 'note'\n[metadata.details]\n\"\" = 'note'\nchecked = 2026-05-02\n"
                        "[[metadata]]\nname = 'second'\n[metadata.details]\n'' = 'other note'\nchecked = 18:30:00\n");
    plan = MMImportLegacy(home);
    NSArray *entries = @[
        @{@"name": @"first", @"café": @"note", @"details": @{@"": @"note", @"checked": @"2026-05-02"}},
        @{@"name": @"second", @"details": @{@"": @"other note", @"checked": @"18:30:00"}},
    ];
    MMCheck([[archive read][@"metadata"] isEqual:entries], "metadata array entries with quoted Unicode and empty keys are archived");
    MMCheck(![plan[@"errors"] count] && MMPref(MMMigratedKey)[@"noonoo"] &&
            [[rules read][@"roots"] isEqual:@[@"~/code", @"~/one", @"~/has trailing space ", @"~/metadata-root", @"2026-05-02"]],
            "metadata arrays with quoted Unicode and empty keys allow scan roots, including a quoted date, to import");

    if (unlink(archive.path.fileSystemRepresentation)) abort();
    MMSetPref(MMMigratedKey, nil);
    MMWriteText(config, @"scan.roots = ['~/special-root', 'inf', 'nan']\n"
                        "[[metadata]]\nratio = inf\nminimum = -inf\ndelta = nan\n"
                        "signed = { values = [+inf, +nan, -nan] }\n");
    plan = MMImportLegacy(home);
    NSArray *special = @[@{@"ratio": @"inf", @"minimum": @"-inf", @"delta": @"nan",
                           @"signed": @{@"values": @[@"+inf", @"+nan", @"-nan"]}}];
    MMCheck([[archive read][@"metadata"] isEqual:special], "nonfinite TOML floats retain their spelling in the JSON archive");
    MMCheck(![plan[@"errors"] count] && MMPref(MMMigratedKey)[@"noonoo"] &&
            [[rules read][@"roots"] isEqual:@[@"~/code", @"~/one", @"~/has trailing space ", @"~/metadata-root", @"2026-05-02",
                                             @"~/special-root", @"inf", @"nan"]],
            "nonfinite metadata allows scan roots, including quoted inf and nan, to import");

    NSString *nest = [@"" stringByPaddingToLength:4000 withString:@"[" startingAtIndex:0];
    MMWriteText(config, [@"nested = " stringByAppendingString:nest]);
    plan = MMLegacyPlan(home);
    MMCheck([plan[@"errors"][config] isEqual:@"unreadable"] && !plan[@"files"][@"noonoo/legacy-config.json"], "deeply nested TOML is bounded");

    // A readable prefs file makes Noo-Noo eligible for marking even when its config contributes no roots.
    MMWritePlist([home stringByAppendingPathComponent:@"Library/Preferences/io.noo-noo.app.plist"], @{});
    unsigned char invalid[] = {0xff, 0xfe, 0xfd};
    NSDictionary<NSString *, NSData *> *broken = @{
        @"invalid UTF-8": [NSData dataWithBytes:invalid length:sizeof invalid],
        @"unclosed scan header": [@"[scan\nroots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"scan array of tables": [@"[[scan]]\nroots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"scan roots array of tables": [@"[[scan.roots]]\npath = '~/scan'\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"worktrees array of tables": [@"[[worktrees]]\nroots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"unclosed array-of-tables header": [@"scan.roots = ['~/scan']\n[[metadata]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"array of tables replaces a literal array": [@"scan.roots = ['~/scan']\nmetadata = []\n[[metadata]]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"table replaces an array of tables": [@"scan.roots = ['~/scan']\n[[metadata]]\n[metadata]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"duplicate empty quoted key": [@"scan.roots = ['~/scan']\n[[metadata]]\n\"\" = 1\n'' = 2\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare Unicode key": [@"scan.roots = ['~/scan']\n[[metadata]]\ncafé = 'note'\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"duplicate scan table": [@"[scan]\nroots = ['~/scan']\n[\"sc\\u0061n\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"duplicate worktrees table": [@"[worktrees]\nroots = ['~/scan']\n[worktrees]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"duplicate roots key": [@"[scan]\nroots = ['~/scan']\nroots = []\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"dotted key replaces a scalar": [@"scan.roots = ['~/scan']\nscan.roots.extra = []\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"dotted key redefines a header table": [@"[scan.extra]\n[scan]\nextra.name = 'fixture'\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"header redefines a dotted table": [@"scan.roots = ['~/scan']\n[scan]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"header replaces a scalar": [@"scan = true\n[scan]\nroots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"header extends an inline table": [@"scan = {}\n[scan.extra]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"duplicate inline key": [@"scan = { roots = ['~/scan'], roots = [] }\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"invalid dotted key": [@"[scan]\nroots. = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"unclosed roots array": [@"[scan]\nroots = ['~/scan'\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"unclosed root string": [@"[scan]\nroots = ['~/scan\n]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"missing array separator": [@"[scan]\nroots = ['~/existing' '~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare scan root": [@"[scan]\nroots = ~/scan\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare array item": [@"[scan]\nroots = [~/scan]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"scalar scan roots": [@"[scan]\nroots = \"~/scan\"\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"scalar worktree roots": [@"[worktrees]\nroots = \"~/scan\"\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"non-string root in array": [@"[scan]\nroots = ['~/partial', 42]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare inf in scan roots": [@"scan.roots = ['~/partial', inf]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare nan in scan roots": [@"scan.roots = ['~/partial', nan]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare date in scan roots": [@"[scan]\nroots = ['~/partial', 2026-05-02]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare time in scan roots": [@"[scan]\nroots = ['~/partial', 18:30:00]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare local date-time in scan roots": [@"scan.roots = ['~/partial', 2026-05-02 18:30:00]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare offset date-time in scan roots": [@"scan.roots = ['~/partial', 2026-05-02T18:30:00Z]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"empty root": [@"[scan]\nroots = [\"\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"whitespace-only root": [@"[worktrees]\nroots = [\"~/partial\", \" \\t\\n\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"root containing a NUL": [@"[scan]\nroots = [\"~/scan\\u0000extra\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw U+0001 in a basic root": [@"scan.roots = [\"~/scan\001extra\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw U+0001 in a literal root": [@"scan.roots = ['~/scan\001extra']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw DEL in a multiline root": [@"scan.roots = ['''~/scan\177extra''']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"six closing quotes in a multiline basic string": [@"scan.roots = [\"\"\"~/scan\"\"\"\"\"\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"six closing quotes in a multiline literal string": [@"scan.roots = ['''~/scan'''''']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare carriage return in a multiline root": [@"scan.roots = [\"\"\"~/scan\rextra\"\"\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw control in a quoted key": [@"scan.roots = ['~/scan']\n\"extra.\001key\" = true\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw newline in a quoted key": [@"scan.roots = ['~/scan']\n'''extra\nkey''' = true\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw control in a leading comment": [@"# extra \001 text\r\nscan.roots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw control in a trailing comment": [@"scan.roots = ['~/scan'] # extra \001 text\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"raw control in an array comment": [@"scan.roots = [# extra \001 text\n'~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"bare carriage return in a comment": [@"# extra\rtext\nscan.roots = ['~/scan']\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"unknown string escape": [@"[scan]\nroots = [\"~/\\z\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"unsupported two-digit hex escape": [@"scan.roots = [\"~/project\\x1B\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"short Unicode escape": [@"[scan]\nroots = [\"~/\\u063\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"non-hex Unicode escape": [@"[scan]\nroots = [\"~/\\u00g3\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"surrogate Unicode escape": [@"[scan]\nroots = [\"~/\\uD800\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"out-of-range Unicode escape": [@"[scan]\nroots = [\"~/\\U00110000\"]\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"non-table scan section": [@"scan = true\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"trailing garbage after a bare value": [@"[tools]\ncount = 1 junk\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"trailing garbage after an array": [@"[scan]\nroots = ['~/scan'] junk\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"trailing garbage after a bare carriage return": [@"[scan]\nroots = ['~/scan']\rjunk\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"consecutive digit separators": [@"[tools]\ncount = 1__000\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"leading zero": [@"[tools]\ncount = 042\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"missing fraction digits": [@"[tools]\ncount = 1.\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"integer overflow": [@"[tools]\ncount = 9223372036854775808\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"February 29 in a non-leap century": [@"scan.roots = ['~/scan']\n[metadata]\ndate = 1900-02-29\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"day beyond the end of the month": [@"scan.roots = ['~/scan']\n[metadata]\ndate = 2026-04-31\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"out-of-range local hour": [@"scan.roots = ['~/scan']\n[metadata]\ndate = 2026-05-02 24:00:00\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"out-of-range offset minute": [@"scan.roots = ['~/scan']\n[metadata]\ndate = 2026-05-02T18:30:00+01:60\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"missing fractional second digits": [@"scan.roots = ['~/scan']\n[metadata]\nclock = 18:30:00.\n" dataUsingEncoding:NSUTF8StringEncoding],
        @"trailing garbage after a date": [@"scan.roots = ['~/scan']\n[metadata]\ndate = 2026-05-02x\n" dataUsingEncoding:NSUTF8StringEncoding],
    };
    for (NSString *reason in broken) {
        MMSetPref(MMMigratedKey, nil);
        [rules update:^id(id disk) { return @{@"roots": @[@"~/existing"]}; }];
        MMLegacyFixtureWrite(config, broken[reason]);
        plan = MMImportLegacy(home);
        MMCheck([plan[@"errors"][config] isEqual:@"unreadable"] && !plan[@"files"][@"noonoo/legacy-config.json"] &&
                !MMPref(MMMigratedKey)[@"noonoo"] &&
                [[rules read][@"roots"] isEqual:@[@"~/existing"]],
                [[reason stringByAppendingString:@" leaves Noo-Noo retryable"] UTF8String]);
        MMWriteText(config, @"[scan]\nroots = [\"~/\\u0063ode\"]\n");
        plan = MMImportLegacy(home);
        MMCheck(![plan[@"errors"] count] && MMPref(MMMigratedKey)[@"noonoo"] &&
                [[rules read][@"roots"] isEqual:@[@"~/existing", @"~/code"]],
                [[@"repair imports the decoded root and marks Noo-Noo after " stringByAppendingString:reason] UTF8String]);
    }

    MMSetPref(MMMigratedKey, nil);
    MMSetPref(@"noonoo.mode", nil);
    MMWriteText(config, @"# legacy\tconfig\r\nscan.roots = [\"~/project\\e\", \"~/escaped\\u0001control\", "
                        "'~/raw\ttab', \"~/escaped\\ttab\", \"\"\"~/basic-one\"\"\"\", \"\"\"~/basic-two\"\"\"\"\", "
                        "'''~/literal-one'''', '''~/literal-two'''''] # scan\troots\r\nauto_clean.enabled = false\n");
    plan = MMImportLegacy(home);
    NSArray *roots = @[@"~/project\033", @"~/escaped\001control", @"~/raw\ttab", @"~/escaped\ttab",
                       @"~/basic-one\"", @"~/basic-two\"\"", @"~/literal-one'", @"~/literal-two''"];
    MMCheck(![plan[@"errors"] count] && [plan[@"files"][@"noonoo/legacy-config.json"][@"scan"][@"roots"] isEqual:roots],
            "legacy escapes, raw tabs and trailing multiline quotes decode in roots");
    MMCheck(MMPref(MMMigratedKey)[@"noonoo"] && [MMPref(@"noonoo.mode") isEqual:@"idle"] &&
            [[rules read][@"roots"] isEqual:[@[@"~/existing", @"~/code"] arrayByAddingObjectsFromArray:roots]],
            "legacy escape imports roots and settings before marking Noo-Noo complete");
}

static void MMCheckAppPaths(NSString *home, NSString *outside) {
    NSString *apps = [home stringByAppendingPathComponent:@"Applications"];
    NSString *loco = [apps stringByAppendingPathComponent:@"LocoHost.app/Contents/Info.plist"];
    NSString *forest = [apps stringByAppendingPathComponent:@"WorkForest.app/Contents/Info.plist"];
    NSString *foreign = [outside stringByAppendingPathComponent:@"app-info.plist"];
    MMWritePlist(loco, @{@"CFBundleIdentifier": @"no.guerrilla.locohost"});
    MMWritePlist(foreign, @{@"CFBundleIdentifier": @"no.guerrilla.workforest"});
    if (![NSFileManager.defaultManager createDirectoryAtPath:forest.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                                                 attributes:nil error:NULL] || symlink(foreign.fileSystemRepresentation, forest.fileSystemRepresentation)) abort();
    NSString *otherApps = [outside stringByAppendingPathComponent:@"Applications"];
    MMWritePlist([otherApps stringByAppendingPathComponent:@"Insomnia.app/Contents/Info.plist"],
                 @{@"CFBundleIdentifier": @"no.guerrilla.insomnia"});
    NSString *insomnia = [apps stringByAppendingPathComponent:@"Insomnia.app"];
    if (symlink([otherApps stringByAppendingPathComponent:@"Insomnia.app"].fileSystemRepresentation, insomnia.fileSystemRepresentation)) abort();
    NSArray<MMLegacyApp *> *found = MMLegacyApps(home);
    MMCheck(found.count == 1 && [found.firstObject.name isEqual:@"LocoHost"], "app discovery skips linked bundles and linked metadata");
    NSString *linkedHome = [home stringByAppendingPathComponent:@"linked-home"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:linkedHome withIntermediateDirectories:YES attributes:nil error:NULL] ||
        symlink(otherApps.fileSystemRepresentation, [linkedHome stringByAppendingPathComponent:@"Applications"].fileSystemRepresentation)) abort();
    MMCheck(MMLegacyApps(linkedHome).count == 0, "linked Applications directory is not scanned");

    NSString *prefs = [home stringByAppendingPathComponent:@"Library/Preferences/no.guerrilla.insomnia.plist"];
    MMWritePlist(prefs, @{@"insomnia.lid": @[]});
    MMUseNooNooAgentStatus(^NSInteger(NSURL *url) { return [url.path isEqual:MMNooNooAgentPath(home)] ? 3 : -1; });
    __block NSDictionary *result;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        result = MMMigrateFollowUp(home, ^BOOL(NSString *title, NSString *body, NSString *yes, NSString *no) { return NO; });
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) != 0) abort();
    NSDictionary *app = [result[@"apps"] firstObject];
    MMCheck([result[@"insomnia.lid"][@"state"] isEqual:@"lid mode was off"] && [result[@"noonoo.agent"][@"status"] isEqual:@3] &&
            [app[@"state"] isEqual:@"kept"], "malformed lid pref and fake follow-up remain inert");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSString *root = @(argv[1]);
        if (setenv("MINMACS_HOME", [root stringByAppendingPathComponent:@"support"].fileSystemRepresentation, 1)) return 2;
        NSString *outside = [root stringByAppendingPathComponent:@"outside"];
        MMCheckRecords([root stringByAppendingPathComponent:@"records"]);
        MMCheckStore([root stringByAppendingPathComponent:@"store"], outside, @(argv[2]));
        MMCheckTOML([root stringByAppendingPathComponent:@"config"]);
        MMCheckAppPaths([root stringByAppendingPathComponent:@"apps"], outside);
        printf("Migration: %d passed / %d failed\n", passed, failed);
        return failed != 0;
    }
}
