// Browser tabs: read, close and reopen, aimed at one process id. Ported from Browser.m on branch legacy.
// ScriptingBridge is loaded when a tab is first read, so build.sh links no extra framework
// and an app that never trims a browser never loads it.
#import <AppKit/AppKit.h>
#import <arpa/inet.h>
#import <errno.h>
#import "Experts/MinMacs/MMMinMacs.h"

static NSSet *Chromium(void) {
    static NSSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSSet setWithArray:@[@"com.google.Chrome", @"com.google.Chrome.canary", @"org.chromium.Chromium",
        @"com.brave.Browser", @"com.microsoft.edgemac", @"com.vivaldi.Vivaldi", @"com.operasoftware.Opera"]]; });
    return s;
}
// Browsers whose scripting model MinMacs does not speak.
static NSSet *Untrimmable(void) {
    static NSSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSSet setWithArray:@[@"company.thebrowser.Browser", @"org.mozilla.firefox"]]; });
    return s;
}

static NSMutableSet *TestBrowsers(void) {
    static NSMutableSet *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSMutableSet new]; });
    return s;
}
static BOOL IsTestBrowser(NSString *b) { @synchronized (TestBrowsers()) { return b && [TestBrowsers() containsObject:b]; } }
#ifdef MM_TESTS
void MMMinMacsAddTestBrowser(NSString *bundleID) { if (bundleID) @synchronized (TestBrowsers()) { [TestBrowsers() addObject:bundleID]; } }
#endif

BOOL MMMinMacsHasStableTabIDs(NSString *b) { return b.length && ([Chromium() containsObject:b] || IsTestBrowser(b)); }
BOOL MMMinMacsCanTrim(NSString *b) { return MMMinMacsHasStableTabIDs(b) || [b isEqualToString:@"com.apple.Safari"]; }
BOOL MMMinMacsIsBrowser(NSString *b) { return MMMinMacsCanTrim(b) || [Untrimmable() containsObject:b]; }

BOOL MMMinMacsIsLocalHost(NSString *host) {
    NSString *h = host.lowercaseString;
    if ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];   // localhost. is localhost
    if ([h hasPrefix:@"["] && [h hasSuffix:@"]"] && h.length > 2) h = [h substringWithRange:NSMakeRange(1, h.length - 2)];
    // Browsers send localhost and any name under it to loopback.
    if ([h isEqualToString:@"localhost"] || ([h hasSuffix:@".localhost"] && h.length > 10)) return YES;
    struct in6_addr a6;
    if ([h containsString:@":"]) return inet_pton(AF_INET6, h.UTF8String, &a6) == 1 &&
        (IN6_IS_ADDR_LOOPBACK(&a6) || (IN6_IS_ADDR_V4MAPPED(&a6) && a6.s6_addr[12] == 127));
    // Any address in 127.0.0.0/8, written as four numbers.
    struct in_addr a;
    return [h hasPrefix:@"127."] && inet_pton(AF_INET, h.UTF8String, &a) == 1 && (ntohl(a.s_addr) >> 24) == 127;
}

NSInteger MMMinMacsPortOf(NSString *url) {
    if (![url isKindOfClass:NSString.class]) return 0;
    NSURL *u = [NSURL URLWithString:url];
    NSString *scheme = u.scheme.lowercaseString;
    if (!u.host.length || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) return 0;
    NSNumber *port = u.port;
    if (port) return [port compare:@1] != NSOrderedAscending && [port compare:@65535] != NSOrderedDescending ? port.integerValue : 0;
    return [scheme isEqualToString:@"https"] ? 443 : 80;
}

MMProcKey MMMinMacsProcKey(NSString *instance) {
    NSArray<NSString *> *parts = [instance isKindOfClass:NSString.class] ? [instance componentsSeparatedByString:@":"] : nil;
    if (parts.count != 2) return (MMProcKey){0};
    errno = 0;
    MMProcKey key = { parts[0].intValue, strtoull(parts[1].UTF8String, NULL, 10) };
    if (errno == ERANGE || key.pid <= 1 || !key.startSec || ![MMProcKeyString(key) isEqualToString:instance]) return (MMProcKey){0};
    return key;
}

NSString *MMMinMacsReopenTabs(NSString *bid, NSString *path, NSArray<NSString *> *urls) {
    if (![bid isKindOfClass:NSString.class] || !MMMinMacsCanTrim(bid) ||
        (path && (![path isKindOfClass:NSString.class] || (path.length && !path.isAbsolutePath))))
        return @"the record does not say which browser the tabs came from";
    for (id url in urls) if (!MMMinMacsPortOf(url)) return @"its tabs cannot be read";
    return [MMMinMacsTabBridgeNow() open:urls bundleID:bid appPath:path];
}

/// A test home never sends an Apple event to a real browser. Tests use a fake bridge.
static NSString *TestHomeRefuses(void) {
    return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length ? @"a test home never reads a real browser" : nil;
}

#pragma mark Apple events

// The ScriptingBridge calls this file makes, declared here so nothing links the framework.
@protocol MMMinMacsSBElements <NSObject>
- (NSArray *)arrayByApplyingSelector:(SEL)selector;
- (id)objectWithID:(id)identifier;
- (NSUInteger)count;
- (id)objectAtIndexedSubscript:(NSUInteger)i;
@end
@protocol MMMinMacsSBObject <NSObject>
- (id)get;
- (NSError *)lastError;
- (id)sendEvent:(AEEventClass)eventClass id:(AEEventID)eventID parameters:(DescType)firstParamCode, ...;
@end
@protocol MMMinMacsSBApp <NSObject>
@property long timeout;
@end

static Class SBApplicationClass(void) {
    static Class c; static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSBundle bundleWithPath:@"/System/Library/Frameworks/ScriptingBridge.framework"] load];
        c = NSClassFromString(@"SBApplication");
    });
    return c;
}

static id Get(id obj, NSString *key) {
    @try { id v = [obj valueForKey:key]; return [v respondsToSelector:@selector(get)] ? [v get] : v; }
    @catch (NSException *e) { return nil; }
}

static NSString *HostOf(NSString *url) {
    NSString *h = [NSURL URLWithString:url ?: @""].host.lowercaseString ?: @"";
    if ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    return [h hasPrefix:@"www."] ? [h substringFromIndex:4] : h;
}

static id Identifier(id raw) {
    if ([raw isKindOfClass:NSString.class]) {
        NSString *text = raw;
        return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ? raw : nil;
    }
    if (![raw isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) return nil;
    NSInteger value = [raw integerValue];
    return value && [raw isEqualToNumber:@(value)] ? raw : nil;
}

@implementation MMMinMacsTab
- (void)setWindowID:(id)windowID { _windowID = Identifier(windowID); }
- (void)setTabID:(id)tabID {
    id identifier = Identifier(tabID);
    _tabID = [identifier isKindOfClass:NSNumber.class] && [identifier integerValue] < 0 ? nil : identifier;
}
@end

static NSComparisonResult CompareIdentifiers(id a, id b) {
    if (a == b) return NSOrderedSame;
    if (!a || !b) return a ? NSOrderedDescending : NSOrderedAscending;
    if ([a isKindOfClass:NSNumber.class])
        return [b isKindOfClass:NSNumber.class] ? [a compare:b] : NSOrderedAscending;
    if ([b isKindOfClass:NSNumber.class]) return NSOrderedDescending;
    return [a compare:b options:NSLiteralSearch];
}

/// Apple events through ScriptingBridge, to one process id. The person's permission is asked by macOS
/// the first time, under Privacy and Security, Automation.
@interface MMMinMacsAppleEvents : NSObject <MMMinMacsTabBridge>
#ifdef MM_TESTS
@property (strong) id fixtureApp;
#endif
@end

@implementation MMMinMacsAppleEvents

- (id)appFor:(pid_t)pid {
#ifdef MM_TESTS
    if (self.fixtureApp) return self.fixtureApp;
#endif
    if (TestHomeRefuses() || pid <= 1) return nil;
    Class sb = SBApplicationClass();
    // applicationWithProcessIdentifier: takes a pid_t, so it is called through an IMP of the right type.
    SEL sel = NSSelectorFromString(@"applicationWithProcessIdentifier:");
    if (!sb || ![sb respondsToSelector:sel]) return nil;
    id (*make)(id, SEL, pid_t) = (id (*)(id, SEL, pid_t))[sb methodForSelector:sel];
    id<MMMinMacsSBApp> a = make(sb, sel, pid);
    if ([a respondsToSelector:@selector(setTimeout:)]) a.timeout = 5 * 60;   // ticks: five seconds
    return a;
}

/// Asks macOS whether Apple events to pid may run, with askUserIfNeeded off, so no prompt shows.
- (BOOL)mayReadWithoutAsking:(pid_t)pid bundleID:(NSString *)bid {
    if (TestHomeRefuses() || !MMMinMacsCanTrim(bid) || pid <= 0) return NO;
    AEAddressDesc target = { typeNull, NULL };
    if (AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target) != noErr) return NO;
    OSStatus st = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false);
    AEDisposeDesc(&target);
    return st == noErr;
}

- (NSArray<MMMinMacsTab *> *)tabsOf:(pid_t)pid bundleID:(NSString *)bid error:(NSString **)error {
    if (!MMMinMacsCanTrim(bid)) { if (error) *error = @"MinMacs cannot read this browser's tabs"; return nil; }
    id app = [self appFor:pid];
    if (!app) { if (error) *error = TestHomeRefuses() ?: @"Apple events are not available"; return nil; }
    BOOL chromium = MMMinMacsHasStableTabIDs(bid);
    NSMutableArray<MMMinMacsTab *> *out = [NSMutableArray new];
    @try {
        id<MMMinMacsSBElements> windows = [app valueForKey:@"windows"];
        NSArray *wids = [windows arrayByApplyingSelector:NSSelectorFromString(@"id")];
        if (![wids isKindOfClass:NSArray.class]) { if (error) *error = @"MinMacs may not read tabs. Allow it in System Settings, Privacy and Security, Automation"; return nil; }
        for (id rawWindowID in wids) {
            id windowID = Identifier(rawWindowID);
            if (!windowID) continue;
            id window = [windows objectWithID:windowID];
            // Only Chromium's incognito windows are skipped. Safari's scripting does not say which windows are private.
            if (chromium && ![Get(window, @"mode") isEqual:@"normal"]) continue;
            id<MMMinMacsSBElements> tabs = [window valueForKey:@"tabs"];
            NSArray *urls = [tabs arrayByApplyingSelector:NSSelectorFromString(@"URL")];
            NSArray *titles = [tabs arrayByApplyingSelector:NSSelectorFromString(chromium ? @"title" : @"name")];
            NSArray *ids = chromium ? [tabs arrayByApplyingSelector:NSSelectorFromString(@"id")] : nil;
            if (![urls isKindOfClass:NSArray.class] ||
                (chromium && (![ids isKindOfClass:NSArray.class] || ids.count != urls.count))) continue;
            if (![titles isKindOfClass:NSArray.class] || titles.count != urls.count) titles = nil;
            for (NSUInteger i = 0; i < urls.count; i++) {
                if (![urls[i] isKindOfClass:NSString.class]) continue;
                MMMinMacsTab *t = [MMMinMacsTab new];
                t.tabID = chromium ? ids[i] : @(i + 1);
                if (!t.tabID) continue;
                t.url = urls[i];
                t.title = i < titles.count && [titles[i] isKindOfClass:NSString.class] ? titles[i] : t.url;
                t.windowID = windowID;
                t.host = HostOf(t.url);
                [out addObject:t];
            }
        }
    } @catch (NSException *e) {
        if (error) *error = [@"could not read tabs: " stringByAppendingString:e.reason ?: e.name];
        return nil;
    }
    return out;
}

- (NSArray<MMMinMacsTab *> *)close:(NSArray<MMMinMacsTab *> *)tabs pid:(pid_t)pid bundleID:(NSString *)bid {
    NSMutableArray<MMMinMacsTab *> *closed = [NSMutableArray new];
    if (!tabs.count || !MMMinMacsCanTrim(bid)) return closed;
    id app = [self appFor:pid];
    if (!app) return closed;
    BOOL chromium = MMMinMacsHasStableTabIDs(bid);
    // Safari names tabs by index, so each window closes from its highest index down.
    NSArray *ordered = [tabs sortedArrayUsingComparator:^NSComparisonResult(MMMinMacsTab *a, MMMinMacsTab *b) {
        NSComparisonResult windows = CompareIdentifiers(a.windowID, b.windowID);
        return windows == NSOrderedSame ? CompareIdentifiers(b.tabID, a.tabID) : windows;
    }];
    @try {
        id<MMMinMacsSBElements> windows = [app valueForKey:@"windows"];
        for (MMMinMacsTab *t in ordered) {
            if (t.privateWindow || !t.windowID || !t.tabID) continue;
            if (!chromium && ![t.tabID isKindOfClass:NSNumber.class]) continue;
            id window = [windows objectWithID:t.windowID];
            if (chromium && ![Get(window, @"mode") isEqual:@"normal"]) continue;
            id<MMMinMacsSBElements> wt = [window valueForKey:@"tabs"];
            id<MMMinMacsSBObject> tab;
            if (chromium) tab = [wt objectWithID:t.tabID];
            else {
                NSUInteger index = [t.tabID unsignedIntegerValue] - 1;
                tab = index < wt.count ? wt[index] : nil;
            }
            if (!tab) continue;
            // A tab that moved on since it was read stays open.
            NSString *now = Get(tab, @"URL");
            if (![now isKindOfClass:NSString.class] || ![now isEqualToString:t.url]) continue;
            [tab sendEvent:'core' id:'clos' parameters:0];
            if (![tab lastError]) [closed addObject:t];
        }
    } @catch (NSException *e) {
    }
    return closed;
}

- (NSString *)open:(NSArray<NSString *> *)urls bundleID:(NSString *)bid appPath:(NSString *)path {
    if (TestHomeRefuses()) return TestHomeRefuses();
    NSMutableArray<NSURL *> *list = [NSMutableArray new];
    for (NSString *u in urls) [list addObject:[NSURL URLWithString:u]];
    if (!list.count) return nil;
    __block NSString *problem = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_block_t open = ^{
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        NSURL *app = path.length ? [NSURL fileURLWithPath:path].URLByResolvingSymlinksInPath : nil;
        if (!app || ![[NSBundle bundleWithURL:app].bundleIdentifier isEqualToString:bid])
            app = [workspace URLForApplicationWithBundleIdentifier:bid];
        if (!app) { problem = @"the browser is no longer installed"; dispatch_semaphore_signal(done); return; }
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
        cfg.activates = NO;
        [workspace openURLs:list withApplicationAtURL:app configuration:cfg
                        completionHandler:^(NSRunningApplication *a, NSError *e) {
            if (e) problem = [@"the tabs would not open: " stringByAppendingString:e.localizedDescription];
            dispatch_semaphore_signal(done);
        }];
    };
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC);
    if (NSThread.isMainThread) {
        open();
        NSTimeInterval until = NSProcessInfo.processInfo.systemUptime + 20;
        while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW) != 0) {
            if (NSProcessInfo.processInfo.systemUptime >= until) return @"the browser took too long to open the tabs";
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    } else {
        dispatch_block_t start = dispatch_block_create(0, open);
        dispatch_async(dispatch_get_main_queue(), start);
        if (dispatch_semaphore_wait(done, deadline) != 0) {
            dispatch_block_cancel(start);
            return @"the browser took too long to open the tabs";
        }
    }
    return problem;
}

@end

#ifdef MM_TESTS
id<MMMinMacsTabBridge> MMMinMacsTabBridgeForTestApp(id app) {
    if (!app || !TestHomeRefuses()) return nil;
    MMMinMacsAppleEvents *bridge = [MMMinMacsAppleEvents new];
    bridge.fixtureApp = app;
    return bridge;
}
#endif

static id<MMMinMacsTabBridge> gBridge;
void MMMinMacsUseTabBridge(id<MMMinMacsTabBridge> bridge) { @synchronized (MMMinMacsTab.class) { gBridge = bridge; } }
id<MMMinMacsTabBridge> MMMinMacsTabBridgeNow(void) {
    @synchronized (MMMinMacsTab.class) {
        if (!gBridge) gBridge = [MMMinMacsAppleEvents new];
        return gBridge;
    }
}
