// Drive the ordinary target/action with a stand-in button. No app launch,
// real status bar, legacy Core, graph, daemon or live home.
#import "Shell/MMShell.h"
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
@end

@implementation MMOffscreenShell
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
                            @"ok": @YES, @"result": @{@"rows": @[row]}, @"error": NSNull.null};
    NSData *body = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
    n = htonl((uint32_t)body.length);
    assert(write(client, &n, sizeof n) == (ssize_t)sizeof n);
    assert(write(client, body.bytes, body.length) == (ssize_t)body.length);
    close(client);
    close(listener);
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
    pulse[@"disk"][@"reclaimMiB"] = @6144;
    pulse[@"disk"][@"reclaimAgeSec"] = @180;
    pulse[@"disk"][@"reclaimDirty"] = @NO;
    MMFixtureJSON(dir, @MMHUDFile, hud);
    MMFixtureJSON(dir, @MMPulseFile, pulse);
    int listener = MMFixtureListen(dir);
    [shell prepareObservatory];
    MMObservatoryFeed *feed = shell.observatoryFeed;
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
    assert([text containsString:@"Kan frigjøres · ca. 6 GiB"] && [text containsString:@"Diskindeks · 18"]);
    assert([text containsString:@"Beholdes"] && [text containsString:@"Frigivelse ikke verifisert"]);
    NSButton *review = [view valueForKey:@"reviewButton"], *quiet = [view valueForKey:@"quietButton"];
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
    MMWaitForCard(^BOOL { return [view.card.banner hasPrefix:@"Sensor utilgjengelig · "]; });
    assert(!review.enabled && !quiet.enabled && !view.card.summary.length);
    assert([[view.card.rows componentsJoinedByString:@" "] containsString:@"ca. 6 GiB"]);
    assert(!unlink([dir stringByAppendingPathComponent:@MMPulseFile].fileSystemRepresentation));
    [feed refresh];
    MMWaitForCard(^BOOL { return [view.card.banner isEqual:@"Sensor utilgjengelig"]; });
    __block BOOL acted = NO;
    [view.card requestReview:^{ acted = YES; }];
    assert(!acted && !review.enabled && !quiet.enabled);
    NSTimer *tick = shell.observatoryTimer;
    assert([NSApp sendAction:button.action to:button.target from:button]);
    assert(!feed.open && !tick.valid && !shell.observatoryWindow && !window.window.visible);
    assert([NSApp sendAction:button.action to:button.target from:button]);
    assert([shell.observatoryWindow.observatory.card.banner isEqual:@"Sensor utilgjengelig"]);
    [shell.observatoryWindow close];
    assert(!feed.open && !shell.observatoryTimer);
    return 0;
}
