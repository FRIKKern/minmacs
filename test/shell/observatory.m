// Drive the ordinary target/action with a stand-in button. No app launch,
// real status bar, legacy Core, graph, daemon or live home.
#import "Shell/MMShell.h"
#import "Shell/MMFixRunner.h"
#include <CommonCrypto/CommonDigest.h>
#import "Shell/MMObservatoryFeed.h"
#import "UI/MMObservatoryWindow.h"
#include "Core/V2/MMState.h"
#include <arpa/inet.h>
#include <assert.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

@interface MMExpertItem : NSObject
@property (weak) MMShell *shell;
- (void)wireButton:(NSButton *)button;
@end

@interface MMShell (MMObservatoryFixture)
@property (readonly) MMObservatoryFeed *observatoryFeed;
@property (readonly) MMObservatoryWindow *observatoryWindow;
@property (readonly) NSTimer *observatoryTimer;
- (void)prepareObservatory;
- (void)orderObservatory:(id)sender;
- (void)toggleQuiet:(id)sender;
@end

@interface MMOffscreenShell : MMShell
@property (copy) NSString *iconSymbol, *iconLabel;
@end

@implementation MMOffscreenShell
- (void)updateObservatorySymbol:(NSString *)symbol label:(NSString *)label {
    self.iconSymbol = symbol;
    self.iconLabel = label;
}
- (NSString *)observatoryRoot { return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"]; }
- (void)orderObservatory:(id)sender {
    [self.observatoryWindow.window setFrameOrigin:NSMakePoint(-30000, -30000)];
    [super orderObservatory:sender];
}
@end

static void MMWaitForCard(BOOL (^ready)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!ready() && limit.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(ready());
}

static void MMFixtureWrite(NSString *dir, NSString *name, NSData *data) {
    NSString *path = [dir stringByAppendingPathComponent:name];
    assert([data writeToFile:path atomically:YES]);
    assert(chmod(path.fileSystemRepresentation, 0600) == 0);
}

static void MMFixtureJSON(NSString *dir, NSString *name, NSDictionary *doc) {
    MMFixtureWrite(dir, name, [NSJSONSerialization dataWithJSONObject:doc options:0 error:NULL]);
}

static NSMutableDictionary *MMFixtureDocument(NSString *schema, NSString *host, NSNumber *ts) {
    NSString *path = [@"docs/2.0/contracts/valid" stringByAppendingPathComponent:schema];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSMutableDictionary *doc = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL];
    doc[@"host"] = host;
    doc[@"ts"] = ts;
    return doc;
}

// A single local reply, deliberately unavailable until after the first frame.
static int MMFixtureListen(NSString *dir) {
    NSString *path = [dir stringByAppendingPathComponent:@"core.sock"];
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    assert([path getFileSystemRepresentation:addr.sun_path maxLength:sizeof addr.sun_path]);
    addr.sun_len = (uint8_t)SUN_LEN(&addr);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(fd >= 0 && !bind(fd, (struct sockaddr *)&addr, addr.sun_len));
    assert(!chmod(addr.sun_path, 0600) && !listen(fd, 1));
    return fd;
}

static void MMFixtureReply(int listener, NSString *host) {
    int client = accept(listener, NULL, NULL);
    assert(client >= 0);
    uint32_t n;
    assert(recv(client, &n, sizeof n, MSG_WAITALL) == (ssize_t)sizeof n);
    assert(ntohl(n) > 0 && ntohl(n) < 2048);
    NSMutableData *request = [NSMutableData dataWithLength:ntohl(n)];
    assert(recv(client, request.mutableBytes, request.length, MSG_WAITALL) == (ssize_t)request.length);
    NSDictionary *doc = [NSJSONSerialization JSONObjectWithData:request options:0 error:NULL];
    assert([doc[@"verb"] isEqual:@"inspect"] && [doc[@"args"][@"domain"] isEqual:@"trees"]);
    assert([doc[@"execution_host_id"] isEqual:host]);
    NSDictionary *row = @{@"id": @"abcde12345678900abcde12345678900", @"class": @"V", @"rid": @"",
                          @"owner": @"t3-worktrees", @"reason": @"dirty", @"ageSec": @1, @"bytes": @42};
    NSDictionary *reply = @{@"v": @1, @"id": doc[@"id"], @"seq": @8, @"run": @"run_1",
                            @"ok": @YES, @"result": @{@"rows": @[row], @"nextCursor": NSNull.null, @"incomplete": @NO}, @"error": NSNull.null};
    NSData *body = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
    n = htonl((uint32_t)body.length);
    assert(write(client, &n, sizeof n) == (ssize_t)sizeof n);
    assert(write(client, body.bytes, body.length) == (ssize_t)body.length);
    close(client);
    close(listener);
}

// Keep real pulse parsing, clocks, queue hops, review and reconciliation.
// Only the socket responses and the person's decision are synthetic.
static NSString *MMFixtureHash(NSString *prefix, id value) {
    NSMutableData *input = [[prefix dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [input appendData:[NSJSONSerialization dataWithJSONObject:value
        options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL]];
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(input.bytes, (CC_LONG)input.length, bytes);
    NSMutableString *hex = [NSMutableString string];
    for (unsigned i = 0; i < sizeof bytes; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSString *const firstID = @"11111111111111111111111111111111";
static NSString *const secondID = @"22222222222222222222222222222222";
static NSString *const returnID = @"33333333333333333333333333333333";

@interface MMFixtureFeed : MMObservatoryFeed
@property (atomic) unsigned submissions, lookups, returnChecks;
@property (nonatomic, copy) NSArray *newer;
@property (atomic) BOOL changed;
@property (nonatomic, copy) NSDictionary *receipt;
@property (nonatomic) uint64_t expiry;
@end

@implementation MMFixtureFeed
- (NSArray *)treesForState:(MMHUDState *)state {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *key in @[firstID, secondID])
        [rows addObject:@{@"id": key, @"class": @"P", @"reason": @"verified", @"rid": @"",
                          @"bytes": @512, @"ageSec": @1}];
    return rows;
}

- (NSDictionary *)exchange:(NSString *)verb state:(MMHUDState *)state args:(NSDictionary *)args sent:(BOOL *)sent {
    assert(!NSThread.isMainThread);
    if ([verb isEqual:@"inspect"]) {
        NSString *key = args[@"id"];
        NSMutableArray *rows = [NSMutableArray arrayWithArray:self.newer ?: @[]];
        if (self.receipt) [rows addObject:self.receipt];
        if ([args[@"domain"] isEqual:@"returns"]) {
            if (key) {
                self.returnChecks++;
                if (self.changed) {
                    NSMutableDictionary *changed = [self.receipt mutableCopy];
                    changed[@"jobId"] = secondID;
                    rows[0] = changed;
                }
            }
            [rows filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *row, NSDictionary *bindings) {
                (void)bindings;
                return [row[@"canRestore"] boolValue] && (!key || [key isEqual:row[@"rid"]]);
            }]];
        } else if (key) {
            if (![key isEqual:self.receipt[@"rid"]]) {
                assert([key isEqual:self.receipt[@"requestId"]]);
                self.lookups++;
            }
            return @{@"rows": @[self.receipt]};
        }
        NSUInteger offset = [args[@"cursor"] unsignedIntegerValue];
        NSUInteger size = MIN(rows.count - offset, [args[@"limit"] unsignedIntegerValue]);
        return @{@"rows": [rows subarrayWithRange:NSMakeRange(offset, size)],
                 @"nextCursor": offset + size < rows.count ? @(offset + size) : NSNull.null,
                 @"revision": [NSString stringWithFormat:@"%u", self.submissions]};
    }
    if ([verb isEqual:@"propose"]) {
        NSArray *ids = args[@"findingIds"];
        NSArray *excluded = @[@{@"id": @"44444444444444444444444444444444", @"path": @"/fixture/keep",
                                @"bytes": @64, @"reason": @"dirty"}];
        NSMutableArray *preview = [NSMutableArray array], *targets = [NSMutableArray array];
        for (NSString *key in ids) {
            NSDictionary *child = @{@"id": @"55555555555555555555555555555555", @"bytes": @8,
                                    @"fingerprint": MMFixtureHash(@"", @[key]), @"path": @"/fixture/a/target"};
            NSDictionary *item = @{@"id": key, @"bytes": @512, @"class": @"P1",
                                   @"path": [key isEqual:firstID] ? @"/fixture/a" : @"/fixture/b",
                                   @"fingerprint": MMFixtureHash(@"", @[key]),
                                   @"subtargets": [key isEqual:firstID] ? @[child] : @[]};
            [preview addObject:item];
            [targets addObject:@{@"id": key, @"fingerprint": MMFixtureHash(MMFixtureHash(@"", excluded), item)}];
        }
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC) / NSEC_PER_SEC;
        if (!self.expiry) self.expiry = now + 100;
        NSDictionary *bound = @{@"expiresAt": @(self.expiry), @"host": state.host, @"mode": args[@"mode"],
                                @"policyVersion": @1, @"run": state.run, @"targets": targets, @"uid": @(getuid())};
        NSString *hash = MMFixtureHash(@"", bound);
        NSMutableDictionary *plan = [@{@"planHash": hash, @"planId": [hash substringToIndex:32],
            @"mode": args[@"mode"], @"expiresAtMonoMs": @(self.expiry * 1000), @"estimateMiB": @0,
            @"targets": targets, @"preview": preview, @"exclusions": excluded, @"rejected": @[], @"pending": @[]} mutableCopy];
        assert(MMFixPreview(plan, state, args[@"mode"], ids, now));
        assert(!MMFixPreview(plan, state, args[@"mode"], ids, self.expiry));
        plan[@"truncated"] = @YES;
        assert(!MMFixPreview(plan, state, args[@"mode"], ids, now));
        [plan removeObjectForKey:@"truncated"];
        plan[@"exclusions"] = @[];
        assert(!MMFixPreview(plan, state, args[@"mode"], ids, now));
        plan[@"exclusions"] = excluded;
        NSMutableDictionary *altered = [preview[0] mutableCopy];
        altered[@"subtargets"] = @[];
        NSDictionary *original = preview[0];
        preview[0] = altered;
        assert(!MMFixPreview(plan, state, args[@"mode"], ids, now));
        if (!self.changed) preview[0] = original;
        return plan;
    }
    BOOL undo = [verb isEqual:@"undo"];
    assert(sent && (undo || [verb isEqual:@"act"]));
    assert(undo ? (args.count == 2 && [args[@"rid"] isEqual:self.receipt[@"rid"]]) : args.count == 4);
    self.submissions++;
    NSString *mode = undo ? @"undo" : args[@"reclaim"];
    BOOL reversible = [mode isEqual:@"reversible"];
    self.receipt = @{@"requestId": args[@"requestId"], @"mode": mode, @"jobId": returnID, @"rid": undo ? args[@"rid"] : returnID,
                     @"status": undo ? @"restored" : @"done", @"canRestore": @(reversible),
                     @"outcome": reversible ? @"done" : @"deleted", @"beforeBytes": @42, @"afterBytes": @42};
    *sent = YES;
    return nil; // lost acknowledgement
}
@end

static void MMFixtureUndo(NSString *root, BOOL migrated) {
    MMFixtureFeed *feed = [[MMFixtureFeed alloc] initWithRoot:root];
    NSString *rid = migrated ? @"Legacy_1.A-7" : returnID;
    feed.receipt = @{@"rid": rid, @"mode": migrated ? @"migration" : @"reversible",
                     @"jobId": firstID, @"status": @"done", @"canRestore": @YES};
    if (migrated) {
        NSMutableDictionary *invalid = [feed.receipt mutableCopy];
        for (NSString *bad in @[@"", @".", @"..", @"a/b", @"x y", @"ø", [firstID stringByAppendingString:
                                   [secondID stringByAppendingString:@"x"]]]) {
            invalid[@"rid"] = bad;
            assert(!MMFixCanUndo(invalid));
        }
        invalid[@"rid"] = rid;
        invalid[@"mode"] = @"reversible";
        assert(!MMFixCanUndo(invalid));
        invalid[@"mode"] = @"migration";
        invalid[@"canRestore"] = @1;
        assert(!MMFixCanUndo(invalid));
        invalid[@"canRestore"] = @YES;
        invalid[@"status"] = @"restored";
        assert(!MMFixCanUndo(invalid));
    } else {
        // A mix of closed jobs and still-open receipts. The desired return
        // is past page one even in the actor's filtered index.
        NSMutableArray *newer = [NSMutableArray array];
        for (unsigned i = 0; i < 202; i++) {
            NSString *key = [NSString stringWithFormat:@"%032x", i];
            [newer addObject:@{@"rid": key, @"jobId": key, @"status": @"done",
                               @"mode": i % 2 ? @"permanent" : @"reversible", @"canRestore": i % 2 ? @NO : @YES}];
        }
        feed.newer = newer;
    }
    feed.open = YES;
    [feed refresh];
    MMWaitForCard(^BOOL { return feed.canFix; });
    assert(feed.returns.count == (migrated ? 1 : 102) && [feed.returns.lastObject[@"rid"] isEqual:rid]);
    if (migrated) {
        [feed review:rid undo:YES confirm:^BOOL(NSString *title, NSString *text) {
            assert([title isEqual:@"Angre"] && [text containsString:rid]);
            feed.changed = YES;
            return YES;
        }];
        MMWaitForCard(^BOOL { return feed.canFix && [feed.notice containsString:@"endret"]; });
        assert(feed.returnChecks == 2 && !feed.submissions);
        feed.changed = NO;
        feed.returnChecks = 0;
    }
    [feed review:rid undo:YES confirm:^BOOL(NSString *title, NSString *text) {
        assert([title isEqual:@"Angre"] && [text containsString:rid]);
        return YES;
    }];
    MMWaitForCard(^BOOL { return feed.canFix && [feed.notice containsString:@"Gjenopprettet"]; });
    assert(feed.returnChecks == 2 && feed.submissions == 1 && feed.lookups == 1);
    assert(![[feed.returns valueForKey:@"rid"] containsObject:rid]);
    feed.open = NO;
}

static void MMFixtureReview(NSString *root) {
    MMFixtureFeed *feed = [[MMFixtureFeed alloc] initWithRoot:root];
    feed.open = YES;
    [feed refresh];
    MMWaitForCard(^BOOL { return feed.card.reviewEnabled && feed.choices.count == 2; });
    [feed review:nil undo:NO confirm:^BOOL(NSString *title, NSString *text) {
        assert([title isEqual:@"Slettes permanent · kan ikke angres"] && [text containsString:@"/fixture/a/target"]);
        assert([text containsString:@"/fixture/keep"] && [text containsString:@"GiB"]);
        feed.changed = YES;
        return YES;
    }];
    MMWaitForCard(^BOOL { return feed.canFix && [feed.notice containsString:@"endret"]; });
    assert(!feed.submissions);
    feed.changed = NO;
    BOOL (^approve)(NSString *, NSString *) = ^BOOL(NSString *title, NSString *text) {
        return NSThread.isMainThread && title.length && text.length;
    };
    [feed review:nil undo:NO confirm:approve];
    MMWaitForCard(^BOOL { return feed.canFix && [feed.notice containsString:@"(0 byte)"]; });
    assert(!feed.returns.count && feed.submissions == 1 && feed.lookups == 1);
    [feed review:returnID undo:YES confirm:approve];
    assert(feed.canFix);
    [feed review:firstID undo:NO confirm:approve];
    MMWaitForCard(^BOOL { return feed.returns.count == 1; });
    assert(feed.submissions == 2 && feed.lookups == 2);
    [feed review:returnID undo:YES confirm:approve];
    MMWaitForCard(^BOOL { return feed.canFix && [feed.notice containsString:@"Gjenopprettet"]; });
    assert(!feed.returns.count && feed.submissions == 3 && feed.lookups == 3);
    feed.open = NO;
}

int MMCheckObservatory(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    MMOffscreenShell *shell = [MMOffscreenShell new];
    NSString *root = shell.observatoryRoot;
    assert(root.length && mkdir(root.fileSystemRepresentation, 0700) == 0);
    NSString *dir = [root stringByAppendingPathComponent:@"v2"];
    assert(mkdir(dir.fileSystemRepresentation, 0700) == 0);
    NSString *host = @"0123456789abcdef0123456789abcdef";
    MMFixtureWrite(dir, @"core.lock", [host dataUsingEncoding:NSASCIIStringEncoding]);
    NSNumber *now = @(time(NULL));
    NSMutableDictionary *hud = MMFixtureDocument(@"hud.state.v1.json", host, now);
    NSMutableDictionary *pulse = MMFixtureDocument(@MMPulseFile, host, now);
    hud[@"rows"] = @[@{@"kind": @"protected", @"count": @1}];
    pulse[@"disk"][@"retention"] = @[@[@"t3db", @3, @"warn"], @[@"claude", @0, @"ok"]];
    pulse[@"disk"][@"reclaimMiB"] = @6144;
    pulse[@"disk"][@"reclaimAgeSec"] = @180;
    pulse[@"disk"][@"reclaimDirty"] = @NO;
    MMFixtureJSON(dir, @MMHUDFile, hud);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    MMFixtureUndo(root, YES);
    MMFixtureUndo(root, NO);
    MMFixtureReview(root);
    int listener = MMFixtureListen(dir);
    [shell prepareObservatory];
    MMObservatoryFeed *feed = shell.observatoryFeed;
    // The first result is still queued on main, even if the reader has finished.
    assert([feed.card.title isEqual:@"Henter måling …"] && !feed.card.summary.length);
    assert(!feed.canToggle && !feed.card.reviewEnabled);
    MMWaitForCard(^BOOL { return feed.canToggle; });
    assert(!shell.observatoryWindow && !shell.observatoryTimer);
    MMExpertItem *item = [MMExpertItem new];
    item.shell = shell;
    [shell setValue:[NSMutableArray arrayWithObject:item] forKey:@"items"];
    NSButton *button = [NSButton new];
    [item wireButton:button];
    assert([NSApp sendAction:button.action to:button.target from:button]);
    MMObservatoryWindow *window = shell.observatoryWindow;
    assert([window isKindOfClass:MMObservatoryWindow.class] && window.window.visible);
    assert([window.window isKindOfClass:NSPanel.class] && ![shell valueForKey:@"windowHolder"]);
    MMObservatoryView *view = window.observatory;
    assert([[view valueForKey:@"minnie"] isKindOfClass:MMMinnieView.class]);
    assert(view.card.underPressure && [view.card.summary containsString:@"CPU 18 %"]);
    assert([view.card.summary containsString:@"Ledig 18 GiB"]);
    NSString *text = [view.card.rows componentsJoinedByString:@"\n"];
    assert([text containsString:@"Kan frigjøres · ca. 6 GiB"] && [text containsString:@"Anslaget målt · 18"]);
    assert([text containsString:@"T3 · Vekst 3 MiB/døgn"] && ![text containsString:@"Claude · Vekst"]);
    assert([text containsString:@"Beholdes"] && [text containsString:@"Frigivelse ikke verifisert"]);
    NSButton *review = [view valueForKey:@"reviewButton"], *quiet = [view valueForKey:@"quietButton"];
    assert([review.title isEqual:@"Rydd"] && [quiet.title isEqual:@"Hold ro"]);
    assert(!review.enabled && !view.card.reviewEnabled && quiet.enabled);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ MMFixtureReply(listener, host); });
    MMWaitForCard(^BOOL { return [view.card.rows containsObject:@"T3 · abcde123 — Lokale endringer"]; });
    [quiet performClick:nil];
    MMWaitForCard(^BOOL { return feed.quiet && quiet.state == NSControlStateValueOn && quiet.enabled; });
    assert(view.card.underPressure);
    [shell toggleQuiet:nil];
    MMWaitForCard(^BOOL { return !feed.quiet && quiet.state == NSControlStateValueOff && quiet.enabled; });
    assert(view.card.underPressure && shell.observatoryTimer.valid);

    MMFixtureWrite(dir, @MMHUDFile, [@"{" dataUsingEncoding:NSUTF8StringEncoding]);
    [feed refresh];
    MMWaitForCard(^BOOL { return [view.card.rows containsObject:@"Ingen oppdatert liste"]; });
    assert([view.card.summary containsString:@"CPU 18 %"] && !review.enabled);
    pulse[@"seq"] = @9;
    pulse[@"ts"] = @(time(NULL) - 16);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    [feed refresh];
    MMWaitForCard(^BOOL { return [view.card.banner hasPrefix:@"Kun status · "] && !quiet.enabled && view.card.underPressure; });
    assert(!view.card.reviewEnabled && !review.enabled);
    pulse[@"seq"] = @10;
    pulse[@"ts"] = @(time(NULL) - 61);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    [feed refresh];
    MMWaitForCard(^BOOL { return [view.card.banner hasPrefix:@"Sist målt for "]; });
    assert(!review.enabled && !quiet.enabled && [view.card.title isEqual:@"Målingen er for gammel"]);
    assert([view.card.banner containsString:@"s siden"] && ![view.card.summary containsString:@"CPU"]);
    assert([[view.card.rows componentsJoinedByString:@" "] containsString:@"ca. 6 GiB"]);
    // A file can exist and still be rejected. Its timestamp says nothing about service availability.
    pulse[@"seq"] = @11;
    pulse[@"ts"] = @(time(NULL) + 3600);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    [feed refresh];
    MMWaitForCard(^BOOL { return [view.card.title isEqual:@"Ingen måling"]; });
    MMObservatoryHUDCard *rejected = view.card;
    assert([rejected.summary containsString:@"MinMacs får ikke lest en måling"] && !review.enabled && !quiet.enabled);
    assert(!unlink([dir stringByAppendingPathComponent:@MMPulseFile].fileSystemRepresentation));
    [feed refresh];
    MMWaitForCard(^BOOL { return view.card != rejected && [view.card.title isEqual:@"Ingen måling"]; });
    assert([view.card.summary isEqual:rejected.summary]);
    __block BOOL acted = NO;
    [view.card requestReview:^{ acted = YES; }];
    assert(!acted && !review.enabled && !quiet.enabled);
    NSTimer *tick = shell.observatoryTimer;
    assert([NSApp sendAction:button.action to:button.target from:button]);
    assert(!feed.open && !tick.valid && !shell.observatoryWindow && !window.window.visible);
    assert([NSApp sendAction:button.action to:button.target from:button]);
    assert([shell.observatoryWindow.observatory.card.title isEqual:@"Ingen måling"]);
    [shell.observatoryWindow close];
    assert(!feed.open && !shell.observatoryTimer);

    // With the panel shut, no more publications arrive to expire pressure.
    // Exercise the one-shot notification independently of the visible timer.
    pulse[@"seq"] = @11;
    pulse[@"ts"] = @(time(NULL) - 14);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    [feed refresh];
    MMWaitForCard(^BOOL { return feed.fresh; });
    assert([shell.iconSymbol isEqual:@"exclamationmark.triangle.fill"]);
    assert([shell.iconLabel containsString:@"Ledig 18 GiB"]);
    MMWaitForCard(^BOOL { return [shell.iconLabel isEqual:@"Sensor utilgjengelig"]; });
    assert([shell.iconSymbol isEqual:@"gauge.with.dots.needle.33percent"]);
    assert(!feed.fresh && !feed.canFix && !feed.canToggle && !shell.observatoryTimer);
    return 0;
}
