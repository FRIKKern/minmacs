// The app delegate and the status items. Ported from the main() and -toggleLogin of LocoHost and WorkForest,
// and the URL handlers of LocoHost and MinMacs 1.2, now one router in Sources/CLI/MMRouter.
#import "Core/MMStabilization.h"
#import "Shell/MMShell.h"
#import <ServiceManagement/ServiceManagement.h>
#ifdef MM_TESTS
#import <QuartzCore/CATransaction.h>
#endif
#import "Core/MMCore.h"
#import "Core/MMPace.h"
#import "Core/Know/MMClutterIndex.h"
#import "Core/Know/MMDiskAccount.h"
#import "CLI/MMCLI.h"
#import "CLI/MMRouter.h"
#import "UI/MMUI.h"
#import "UI/MMSettings.h"
#import "UI/MMSpecMenu.h"
#import "UI/MMConfirm.h"
#import "UI/MMObservatoryWindow.h"
#import "Shell/MMObservatoryFeed.h"
#import "Shell/MMWatchdog.h"
#import "Shell/MMWindowCLI.h"
#import "Shell/MMWindowController.h"
#import "Shell/MMWindowFeed.h"
#import "Shell/MMWindowLog.h"
#import "Shell/MMAsk.h"
#import "Shell/MMPermsController.h"

NSString *const MMLoginNotice = @"MinMacs opens at login. Settings can turn that off.";
static NSString *const kLaunchedKey = @"core.launched";          // set on the first launch
static NSString *const kLoginNoticeKey = @"core.loginNoticeUntil";   // seconds since 1970
static NSString *const kOneIconExpert = @"minmacs";               // One Icon stands in for MinMacs's item in Settings
NSString *const MMOneIconAutosaveName = @"minmacs.oneicon";
// Only the separately linked legacy fixtures honor the old window preference.
#ifdef MM_APP_PULSE_OBJECT
static const BOOL kObservatoryOnly = YES;
#else
static const BOOL kObservatoryOnly = NO;
#endif
static NSString *const kWindowKey = @"core.window";
static NSString *const kOneIconSymbol = @"gauge.with.dots.needle.33percent";
/// How long the window, opened by a way to Settings, stays open whatever app comes to the front.
static const NSTimeInterval MMWindowRouteHold = 1.5;
static const NSTimeInterval kMigrateDelay = 20;                    // the migration's follow-up waits for the menu bar

NSArray<NSString *> *MMBuiltInExpertClasses(void) {
    return @[@"MMMinMacsExpert", @"MMLocoHost", @"MMWorkForestExpert", @"MMNooNooExpert", @"MMInsomniaExpert"];
}

NSUInteger MMRegisterBuiltInExperts(void) {
    NSUInteger n = 0;
    for (NSString *name in MMBuiltInExpertClasses()) {
        Class c = NSClassFromString(name);
        if (![c conformsToProtocol:@protocol(MMExpert)]) continue;
        // An expert with a shared instance registers that one, so its verbs and menus see the same object.
        id<MMExpert> e = [c respondsToSelector:@selector(shared)] ? [c performSelector:@selector(shared)] : [c new];
        MMRegisterExpert(e);
        n++;
    }
    return n;
}

BOOL MMMayRegisterLoginItem(NSDictionary<NSString *, NSString *> *env, NSString *bundlePath) {
#ifdef MM_TESTS
    return NO;
#else
    if (env[@"MINMACS_HOME"].length || env[@"MM_TESTS"].length) return NO;
    return [bundlePath.pathExtension isEqualToString:@"app"];
#endif
}

BOOL MMWindowMode(void) { return kObservatoryOnly || MMPrefBool(kWindowKey, YES); }

BOOL MMFirstLaunchAddsLogin(BOOL windowMode) { return !windowMode; }

NSNumber *MMIconVisibleFor(BOOL fieldEmpty, BOOL seen, BOOL firstLaunch) {
    if (seen) return nil;
    if (!fieldEmpty) return @YES;                          // the field appeared: show the icon, once
    return firstLaunch ? @NO : nil;
}

BOOL MMOneIconShows(NSString *expertID, BOOL fieldEmpty, BOOL iconVisible) {
    if (fieldEmpty) return NO;
    // MinMacs's own visible state is the one icon's, so it never hides its own section.
    return iconVisible || [expertID isEqualToString:kOneIconExpert];
}

static NSString *SeenKey(NSString *expert) { return [NSString stringWithFormat:@"core.fieldSeen.%@", expert]; }

#pragma mark - Menus

static MMCardProvider CardsFor(id<MMExpert> e, MMSnapshot *s) {
    return ^MMCardSpec *(NSString *fid) {
        MMFinding *f = [s finding:fid];
        return f ? [e cardFor:f snapshot:s] : nil;
    };
}

/// A row gets a card when its finding is in the snapshot. The card itself waits for the hover.
static MMCardCheck HasCard(MMSnapshot *s) { return ^BOOL(NSString *fid) { return [s finding:fid] != nil; }; }

NSMenu *MMShellMenu(id<MMExpert> e, MMSnapshot *s, NSString *notice, id footerTarget) {
    return MMMenuFromSpecOnHover([e menuFor:s], HasCard(s), CardsFor(e, s), notice, footerTarget);
}

NSMenu *MMShellOneIconMenu(MMSnapshot *s, NSString *notice, id footerTarget) {
    NSMutableArray *parts = [NSMutableArray new];
    for (id<MMExpert> e in MMExperts()) {
        if (!MMOneIconShows(e.expertID, [e fieldEmptyIn:s], MMIconVisible(e.expertID))) continue;
        MMOneIconPart *p = [MMOneIconPart new];
        p.name = e.name; p.spec = [e menuFor:s]; p.cards = CardsFor(e, s); p.has = HasCard(s);
        [parts addObject:p];
    }
    return MMOneIconMenu(parts, notice, footerTarget);
}

/// The finding a link names, as the snapshot holds it. An expert may name a path as the repo index keeps it, such as
/// /var/folders/x, where WorkForest keeps the kernel's /private/var/folders/x, so both spellings are tried.
static NSString *LinkedFinding(MMSnapshot *s, NSString *fid) {
    if (!fid.length || [s finding:fid]) return fid;
    for (NSString *dir in @[@"/var/", @"/tmp/"]) {
        NSString *bare = [@":" stringByAppendingString:dir], *priv = [@":/private" stringByAppendingString:dir];
        NSString *alt = [fid containsString:priv] ? [fid stringByReplacingOccurrencesOfString:priv withString:bare]
                      : [fid containsString:bare] ? [fid stringByReplacingOccurrencesOfString:bare withString:priv] : nil;
        if (alt && [s finding:alt]) return alt;
    }
    return fid;
}

/// One expert's menu, or with expert nil the One Icon menu. focusID names the finding a link opened, in focusExpert.
static NSMenu *BuildMenu(id<MMExpert> expert, MMSnapshot *s, NSString *notice, id footer, NSString *focusExpert, NSString *focusID) {
    if (!focusID.length) return expert ? MMShellMenu(expert, s, notice, footer) : MMShellOneIconMenu(s, notice, footer);
    focusID = LinkedFinding(s, focusID);
    if (expert) {
        NSString *focus = [expert.expertID isEqualToString:focusExpert] ? focusID : nil;
        return MMMenuFromSpecFocused([expert menuFor:s], CardsFor(expert, s), notice, footer, focus);
    }
    NSMutableArray *parts = [NSMutableArray new];
    for (id<MMExpert> e in MMExperts()) {
        BOOL linked = [e.expertID isEqualToString:focusExpert];
        // A link names a finding, so its expert shows even when the person hid its section.
        if (!linked && !MMOneIconShows(e.expertID, [e fieldEmptyIn:s], MMIconVisible(e.expertID))) continue;
        MMOneIconPart *p = [MMOneIconPart new];
        p.name = e.name; p.spec = [e menuFor:s]; p.cards = CardsFor(e, s); p.has = HasCard(s);
        if (linked) p.focusID = focusID;
        [parts addObject:p];
    }
    return MMOneIconMenu(parts, notice, footer);
}

NSMenu *MMLinkMenu(NSString *expertID, NSString *findingID, MMSnapshot *s, BOOL oneIcon, id footerTarget) {
    id<MMExpert> e = MMExpertNamed(expertID);
    if (!e || !s) return nil;
    return BuildMenu(oneIcon ? nil : e, s, nil, footerTarget, expertID, findingID);
}

#pragma mark - Startup times

static uint64_t gStartNs;
static NSMutableDictionary *gStartup;      // main only
static BOOL gTraceSummaries;                // the bench asks for each expert's first summary line

static uint64_t NowNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

void MMStartupBegin(void) {
    gStartNs = NowNs();
    gStartup = [NSMutableDictionary new];
}

static void Mark(NSString *key) {
    if (!gStartNs || !gStartup || gStartup[key]) return;
    gStartup[key] = @(round((NowNs() - gStartNs) / 1e4) / 100);
}

NSDictionary *MMStartupTimes(void) { return [gStartup copy] ?: @{}; }

#pragma mark - One status item

/// One expert's status item and menu. The menu is built when it opens, from the current snapshot.
@interface MMExpertItem : NSObject <NSMenuDelegate>
@property (strong) id<MMExpert> expert;                 // nil for the One Icon item
@property (strong) NSStatusItem *item;                  // nil until made, and always nil headless
@property BOOL made;                                    // the item is made, or counted as made headless
@property BOOL seen;                                    // core.fieldSeen.<expert>, read once
@property BOOL summarized;
@property (strong) NSMenu *menu;
@property (weak) MMShell *shell;
- (void)label:(MMSnapshot *)s;
@property (strong) MMLinkFocus *focus;                  // the link that opens the menu next
@property BOOL opensWindow;                             // window mode: a click opens the menu window, and there is no menu
@end

@interface MMShell () <MMWindowLogin, NSWindowDelegate>
@property (strong) NSMutableArray<MMExpertItem *> *items;
@property (strong) MMSettings *settings;
@property (strong) id graphToken;
@property BOOL headless;                                // the bench: no NSStatusItem and no NSApp run loop
@property BOOL sawSnapshot;
@property BOOL launched;                                // -launch has made the items; a way to Settings waits for it
@property BOOL settingsWaits;                           // Settings was asked for before that
@property (copy) NSString *askWaits;                    // or a link's question for Ask MinMacs was
@property (strong) MMObservatoryFeed *observatoryFeed;
@property (strong) MMObservatoryWindow *observatoryWindow;
@property (strong) NSTimer *observatoryTimer;
- (void)prepareObservatory;
- (void)clickObservatory:(NSStatusBarButton *)button;
@property (strong) MMWindowHolder *windowHolder;       // legacy Settings, Ask and window fixtures
@property (readonly) MMWindowPanel *windowPanel;       // the holder's panel, made again when it was let go
@property (strong) MMWindowController *windowController;
- (void)toggleWindow:(NSStatusBarButton *)button;
- (BOOL)showWindow;
- (BOOL)showWindowSettings;
- (void)makeWindow;
- (NSString *)notice;
- (void)showSettings:(id)sender;
- (void)rebuildItems;
- (void)launch;
- (void)followUpMigration;
@end

@implementation MMLinkFocus {
    NSUInteger _turn;
    BOOL _opened;
}
- (void)set:(NSString *)expert finding:(NSString *)findingID click:(void (^)(void))click {
    NSUInteger turn = ++_turn;
    _expert = [expert copy]; _findingID = [findingID copy]; _opened = NO;
    if (!click) return;
    click();
    if (_opened) return;
    // The menu may open on a later turn of the run loop. When it has not opened by then, no menu will.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MMLinkFocusWait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (turn == self->_turn && !self->_opened) [self closed];
    });
}
- (void)opened { _opened = YES; }
- (void)closed { _expert = nil; _findingID = nil; _opened = NO; _turn++; }
@end

@implementation MMExpertItem

- (NSString *)itemName { return self.expert ? self.expert.name : @"MinMacs"; }
- (NSString *)itemSymbol { return self.expert ? self.expert.symbol : kOneIconSymbol; }
- (NSString *)visibleKey { return self.expert ? MMIconVisibleKey(self.expert.expertID) : MMIconVisibleKey(@"oneicon"); }

/// Makes the status item. Headless, it makes the icon image and label the item would show, and no item.
- (void)make {
    if (self.made) return;
    self.made = YES;
    if (self.shell.headless) { (void)MMStatusImage(self.itemSymbol, MMStatusLabel(self.itemName, nil)); return; }
    // The saved position and the Visible state live under minmacs.<expert id>, which Settings reads too.
    // The one icon has a name of its own, so its Hide Icon never hides MinMacs's own item.
    self.item = MMMakeStatusItemSaved(self.itemName, self.itemSymbol, self.expert ? MMStatusAutosaveName(self.expert.expertID) : MMOneIconAutosaveName);
    if (!self.expert && MMWindowMode()) {
        // The window stands in for every menu: a click toggles it, and the item holds no menu.
        self.opensWindow = YES;
        // The window has no Hide Icon, and nothing else brings a hidden icon back. So whatever was saved, by Hide Icon
        // of before or by dragging the icon out of the bar, the icon is there at every start.
        self.item.visible = YES;
        [self wireButton:self.item.button];
        [self.shell prepareObservatory];
        return;
    }
    self.menu = [NSMenu new];
    self.menu.delegate = self;
    self.menu.autoenablesItems = NO;
    self.item.menu = self.menu;
}

- (void)wireButton:(NSButton *)button {
    button.target = self;
    button.action = @selector(clicked:);
    [button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
}

- (void)clicked:(NSStatusBarButton *)sender { [self.shell clickObservatory:sender]; }

- (BOOL)visible { return self.item ? self.item.visible : MMPrefBool(self.visibleKey, YES); }

/// Shows or hides the icon. An item not made yet is made to be shown. Headless, the pref stands in for the item.
- (void)setVisible:(BOOL)on {
    if (on && !self.made) [self make];
    if (self.item) self.item.visible = on;
    else MMSetPref(self.visibleKey, @(on));
}

- (NSMenu *)build {
    MMSnapshot *s = MMGraph.shared.current;
    NSString *notice = [self.shell notice];
    if (!s) {
        NSMenu *m = [NSMenu new];
        [m addItem:MMTextItem(MMWindowLookingNote, 2)];
        MMAddFooter(m, self);
        return m;
    }
    return BuildMenu(self.expert, s, notice, self, self.focus.expert, self.focus.findingID);
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self.focus opened];
    NSMenu *built = [self build];
    NSArray *items = built.itemArray;
    [built removeAllItems];
    [menu removeAllItems];
    for (NSMenuItem *i in items) [menu addItem:i];
}

- (void)menuDidClose:(NSMenu *)menu { [self.focus closed]; }

- (void)hideIcon:(id)sender { [self setVisible:NO]; }
- (void)showSettings:(id)sender { [self.shell showSettings:sender]; }

/// The expert item's label, state and badge from this snapshot. Headless, only the label is made.
- (void)label:(MMSnapshot *)s {
    id<MMExpert> e = self.expert;
    NSString *state = [e accessibilityStateFor:s], *badge = [e badgeFor:s];
    if (self.item) MMUpdateStatusItem(self.item, e.name, e.symbol, state, badge);
    else (void)MMStatusLabel(e.name, state);
}

- (void)update:(MMSnapshot *)s {
    if (self.opensWindow) return; // Only the v2 feed owns the ordinary icon.
    if (!self.expert) {
        NSInteger acts = 0;
        for (id<MMExpert> e in MMExperts()) acts += [MMStatusBadge([e badgeFor:s]) integerValue];
        // The label names the state too, DESIGN.md menu bar rule 5: "MinMacs, 3 to act on".
        NSString *state = acts ? [NSString stringWithFormat:@"%ld to act on", (long)acts] : nil;
        NSString *badge = acts ? [NSString stringWithFormat:@"%ld", (long)acts] : nil;
        if (self.item) MMUpdateStatusItem(self.item, @"MinMacs", kOneIconSymbol, state, badge);
        else (void)MMStatusLabel(@"MinMacs", state);
        return;
    }
    id<MMExpert> e = self.expert;
    if (gTraceSummaries && !self.summarized && [e menuFor:s].summary.length) {
        self.summarized = YES;
        Mark([@"summary." stringByAppendingString:e.expertID]);
    }
    BOOL empty = [e fieldEmptyIn:s];
    // An item not made yet waits for its field. Only the first time the field appears does it show, as DESIGN.md asks.
    if (!self.made) {
        if (empty || self.seen) return;
        [self setVisible:YES];
        self.seen = YES;
        MMSetPref(SeenKey(e.expertID), @YES);
    }
    [self label:s];
    if (self.seen) return;
    NSNumber *v = MMIconVisibleFor(empty, NO, MMPref(self.visibleKey) == nil || !MMPrefBool(kLaunchedKey, NO));
    if (v) {
        [self setVisible:v.boolValue];
        if (v.boolValue) { self.seen = YES; MMSetPref(SeenKey(e.expertID), @YES); }
    }
}

@end

#pragma mark - The app

@implementation MMShell

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    if (kObservatoryOnly) {
        // An isolated trial and an installed copy may have the same ID.
        // Only suppress a duplicate of this exact bundle.
        NSRunningApplication *me = NSRunningApplication.currentApplication;
        for (NSRunningApplication *other in [NSRunningApplication runningApplicationsWithBundleIdentifier:me.bundleIdentifier ?: @"no.guerrilla.minmacs"]) {
            if (other.processIdentifier < me.processIdentifier && [other.bundleURL isEqual:me.bundleURL]) {
                [NSApp terminate:nil];
                return;
            }
        }
        [self launch];
        return;
    }
    // A second copy hands over to the one that runs: it opens Settings there, as opening MinMacs again does.
    if (MMAnotherInstanceRuns()) {
        [MMCoreSocket ask:@{@"verb": @"reopen"} timeout:1];
        [NSApp terminate:nil];
        return;
    }
    if (MMWatchdogWanted(NSProcessInfo.processInfo.environment)) MMWatchdogStart(MMWatchdogDefaultMs);
    [self launch];
}

/// The launch after the instance check, shared with the bench's headless start.
- (void)launch {
    // Do not open the legacy socket, graph or expert clocks. Ignore
    // old icon preferences even when this build inherits a 1.x home.
    // The log opens for one thing: the pace keeps the disk's free space in it. MMCoreStart is never called, so none of
    // its recovery, import or cleanup runs, and MMPaceTick stops before its own in a read-only build.
    if (kObservatoryOnly) {
        MMLogOpenOffMain();
        MMPaceStart();
        MMDiskAccountStart();   // reads names and sizes only, at background priority, and first after 5 minutes
        MMClutterIndexStart();  // MMCoreStart's clutter timer never runs here, so without this the index stays as it was
        MMExpertItem *one = [MMExpertItem new];
        one.shell = self;
        self.items = [NSMutableArray arrayWithObject:one];
        [one make];
        self.launched = YES;
        if (self.settingsWaits) [self clickObservatory:one.item.button];
        return;
    }
    // The verbs the app adds to core.sock. Core answers ping and status itself.
    MMCoreServe(@"reopen", ^NSDictionary *(NSDictionary *req) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self showSettings:nil]; });
        return @{@"ok": @YES};
    });
    MMCoreServeConcurrent(@"cli", ^NSDictionary *(NSDictionary *req) { return MMCLIReply(req); },
                          ^BOOL(NSDictionary *req) { return MMCLIRequestRunsConcurrently(req); });
#ifdef MM_TESTS
    // Only in a build with MM_TESTS: the window checks open and close the window and ask what it holds.
    MMCoreServe(@"_window", ^NSDictionary *(NSDictionary *req) {
        __block NSDictionary *reply = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{ reply = [self testWindow:req[@"do"]]; });
        return reply;
    });
#endif
    MMCoreStart();
    Mark(@"core");

    BOOL first = !MMPrefBool(kLaunchedKey, NO);
    if (first && MMLegacyEffectsAllowed()) {
        MMStartWatching();
        // With the menu window the welcome asks first, and Start adds the login item: MMWindowController. The mark
        // says the login item was left alone, so the welcome knows "off" is not yet this person's answer.
        if (!MMFirstLaunchAddsLogin(MMWindowMode())) MMSetPref(MMWindowLoginNotAskedKey, @YES);
        if (!self.headless && MMFirstLaunchAddsLogin(MMWindowMode()) &&
            MMMayRegisterLoginItem(NSProcessInfo.processInfo.environment, NSBundle.mainBundle.bundlePath)) {
            NSError *e = nil;
            if ([SMAppService.mainAppService registerAndReturnError:&e])
                MMSetPref(kLoginNoticeKey, @(NSDate.date.timeIntervalSince1970 + 86400));
            else NSLog(@"MinMacs: the login item did not register: %@", e.localizedDescription);
        }
    }
    [self rebuildItems];
    if (MMLegacyEffectsAllowed()) MMSetPref(kLaunchedKey, @YES);
    // D3: on a Mac that runs unattended nobody presses Start, so the welcome's defaults apply now, and again when
    // `minmacs unattended on` runs in this app.
    if (MMLegacyEffectsAllowed() && !self.headless) {
        [self skipWelcomeIfUnattended];
        [NSNotificationCenter.defaultCenter addObserverForName:MMUnattendedChangedNotification object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *n) { [self skipWelcomeIfUnattended]; }];
    }
    // Issue #37. The import ran in MMCoreStart. The follow-up asks nobody, D3, and waits for the menu bar.
    if (MMLegacyEffectsAllowed() && !self.headless && MMMigrateWanted(NSProcessInfo.processInfo.environment)) [self followUpMigration];
    __weak MMShell *weak = self;
    // Every card's link rows open through here, whichever expert drew the card.
    MMSetLinkOpener(^(NSString *expert, NSString *key) { [weak openLink:expert finding:key]; });
    // A card's status is fitted off main: the Soak saw main held over 50 ms measuring it on a fresh Mac.
    MMCardMeasureOffMain(YES);
    self.graphToken = [MMGraph.shared observe:^(MMSnapshot *s) {
        MMShell *me = weak;
        if (!me) return;
        if (!me.sawSnapshot) { me.sawSnapshot = YES; Mark(@"snapshot"); }
        BOOL all = YES;
        for (MMExpertItem *i in me.items) { [i update:s]; if (i.expert && !i.summarized) all = NO; }
        if (gTraceSummaries && all) Mark(@"summaries");
    }];
    self.launched = YES;
    if (self.settingsWaits) { self.settingsWaits = NO; [self showSettings:nil]; }
    if (self.askWaits) { NSString *q = self.askWaits; self.askWaits = nil; [self showAsk:q]; }
}

/// PLAN.md section 8, once: a lid override the old Insomnia left on goes off, then Noo-Noo's LaunchAgent and the old
/// apps go to the Trash, each with its undo record. D3: nobody is asked, since each keeps a way back, and what stayed
/// is one notice in the log. It runs on its own queue and never touches main.
- (void)followUpMigration {
    dispatch_queue_t q = MMQueue(@"core", @"migrate", QOS_CLASS_UTILITY);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kMigrateDelay * NSEC_PER_SEC)), q, ^{ (void)MMMigrateFollowUpUnasked(nil); });
}

/// D3, on main. With the menu window and the Mac unattended, the welcome is skipped and its defaults applied.
- (void)skipWelcomeIfUnattended {
    if (!MMWindowMode()) return;
    [MMWindowController skipWelcomeUnattended:self];
}

/// A run of Fix Everything is never cut in the middle of a step. Quit, from the window, the Dock, a URL or a log out,
/// asks the run to stop after the step it is in, and the app quits when the run has ended.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    BOOL waits = [self.windowController stopRunThen:^{ [NSApp replyToApplicationShouldTerminate:YES]; }];
    return waits ? NSTerminateLater : NSTerminateNow;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [self.observatoryWindow close];
    [self.observatoryTimer invalidate];
    self.observatoryFeed = nil;
    if (kObservatoryOnly) return;
    [MMGraph.shared stopObserving:self.graphToken];
    MMCoreStop();
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)flag {
    [self showSettings:nil];
    return NO;
}

- (NSString *)notice {
    double until = MMPrefDouble(kLoginNoticeKey, 0);
    return until > NSDate.date.timeIntervalSince1970 ? MMLoginNotice : nil;
}

/// Five icons by default, decision 3. One Icon gives MinMacs's item a flat menu with a section per expert.
/// An expert whose icon was hidden at the last run waits: no status item, menu or update until its field appears or
/// Settings shows it. On this Mac that is an expert with an empty field, or one the person hid.
- (void)rebuildItems {
    for (MMExpertItem *i in self.items) if (i.item) [NSStatusBar.systemStatusBar removeStatusItem:i.item];
    self.items = [NSMutableArray new];
    NSMutableArray *wanted = [NSMutableArray new];
    if (MMPrefBool(MMOneIconKey, NO) || MMWindowMode()) [wanted addObject:NSNull.null];
    else [wanted addObjectsFromArray:MMExperts()];
    NSMutableArray *made = [NSMutableArray new], *deferred = [NSMutableArray new];
    MMSnapshot *s = MMGraph.shared.current;
    for (id e in wanted) {
        MMExpertItem *x = [MMExpertItem new];
        x.shell = self;
        x.expert = e == NSNull.null ? nil : e;
        NSString *eid = x.expert ? x.expert.expertID : @"oneicon";
        x.seen = x.expert && MMPrefBool(SeenKey(eid), NO);
        BOOL wait = x.expert && MMPref(x.visibleKey) != nil && !MMPrefBool(x.visibleKey, YES);
        if (!wait) [x make];
        [(wait ? deferred : made) addObject:eid];
        [self.items addObject:x];
        if (s) [x update:s];
    }
    if (gStartup && !gStartup[@"made"]) { gStartup[@"made"] = made; gStartup[@"deferred"] = deferred; }
    Mark(@"items");
}

- (MMExpertItem *)itemFor:(NSString *)expert {
    for (MMExpertItem *i in self.items) if ([i.expert.expertID isEqualToString:expert]) return i;
    // In One Icon mode the one icon stands in for MinMacs's own item, under its own autosave name.
    if ([expert isEqualToString:kOneIconExpert]) for (MMExpertItem *i in self.items) if (!i.expert) return i;
    return nil;
}

/// A link row was picked. Its menu is closing, so the linked expert's menu opens on the next turn of the run loop,
/// with the linked card as its first row. In One Icon mode the one icon opens. An item the system hides, or one the
/// person hid, cannot open, so the same menu pops up at the pointer instead.
- (void)openLink:(NSString *)expert finding:(NSString *)findingID {
    // In window mode the icon holds no menu, so a link opens the window and leaves an open one as it is.
    if ([self showWindow]) return;
    MMExpertItem *i = MMPrefBool(MMOneIconKey, NO) ? nil : [self itemFor:expert];
    if (!i) for (MMExpertItem *x in self.items) if (!x.expert) i = x;
    if (!i) return;
    if (!i.focus) i.focus = [MMLinkFocus new];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSStatusBarButton *b = i.item.button;
        if (i.item.visible && (b.window.occlusionState & NSWindowOcclusionStateVisible)) {
            // A click that opens no menu leaves no focus, so the next plain click opens the plain menu.
            [i.focus set:expert finding:findingID click:^{ [b performClick:nil]; }];
            return;
        }
        [i.focus set:expert finding:findingID click:nil];
        NSMenu *m = [i build];
        [i.focus closed];
        [m popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    });
}

// The default icon never calls the legacy window, builds a graph or waits for a reader.
- (NSString *)observatoryRoot {
#ifdef MM_TESTS
    return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"] ?: @"";
#else
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MinMacs"];
#endif
}

- (void)prepareObservatory {
    if (self.observatoryFeed) return;
    self.observatoryFeed = [[MMObservatoryFeed alloc] initWithRoot:self.observatoryRoot];
    __weak MMShell *weak = self;
    self.observatoryFeed.onChange = ^{ [weak displayObservatory]; };
    [self.observatoryFeed refresh];
}

- (void)displayObservatory {
    MMObservatoryFeed *feed = self.observatoryFeed;
    MMObservatoryHUDCard *card = feed.card;
    if (feed.open) {
        MMObservatoryView *view = self.observatoryWindow.observatory;
        [view showStatus:card quiet:feed.quiet canToggle:feed.canToggle];
        [view showChoices:feed.choices returns:feed.returns notice:feed.notice];
        MMDiskAccount *disk = MMDiskAccount.published;
        [view showDisk:disk.observatoryLine why:disk.observatoryWhy
             freeBytes:disk ? @(disk.reading.free) : nil needsFullDiskAccess:feed.needsFullDiskAccess];
        NSArray *sections = disk.observatorySections;
        [view showExplanation:sections command:sections.count ? disk.diagnosticCommand : nil note:disk.diagnosticNote];
        BOOL updating = MMClutterIndex.updating;
        NSString *index = [MMClutterIndex wordsFor:MMClutterIndex.updatedAt updating:updating failed:MMClutterIndex.failed
                                             unread:MMClutterIndex.unread now:NSDate.date];
        [view showIndex:MMDiskAccount.measuring ? [index stringByAppendingString:@" Disken måles på nytt."] : index updating:updating];
    }
    // A closed menu has no ticking age label. Expire the whole sample,
    // including the pressure symbol, even when the writer dies silently.
    BOOL current = feed.fresh;
    NSString *status = current ? [NSString stringWithFormat:@"%@ · %@", card.title, card.summary]
                               : @"Sensor utilgjengelig";
    NSString *label = feed.quiet ? [status stringByAppendingString:@" · Stay Quiet på"] : status;
    NSString *symbol = current && card.underPressure ? @"exclamationmark.triangle.fill" :
                       feed.quiet ? @"bell.slash" : kOneIconSymbol;
    [self updateObservatorySymbol:symbol label:label];
}

- (void)updateObservatorySymbol:(NSString *)symbol label:(NSString *)label {
    NSStatusItem *item = [self itemFor:kOneIconExpert].item;
    if (item) MMUpdateStatusItem(item, @"MinMacs", symbol, label, nil);
}

- (void)reviewObservatory:(NSString *)identifier undo:(BOOL)undo {
    if (!MMPersonPresses()) return;
    __weak MMObservatoryWindow *window = self.observatoryWindow;
    [self.observatoryFeed review:identifier undo:undo confirm:^BOOL(NSString *title, NSString *text) {
        MMObservatoryWindow *panel = window;
        if (!panel.window.visible || MMUnattended()) return NO;
        return MMAskPerson(title, @"Kontroller hele listen før du godkjenner lokalt.",
                           undo ? @"Angre" : @"Fortsett", [panel reviewDetails:text]) &&
               panel.window.visible && !MMUnattended();
    }];
}

/// The person's press: the index and the disk are both measured again. Reads only.
- (void)refreshObservatoryIndex {
    MMClutterIndexRefresh();
    if (!MMDiskAccount.measuring) MMDiskAccountMeasureNow();
    [self displayObservatory];
}

- (NSPasteboard *)commandPasteboard { return NSPasteboard.generalPasteboard; }

/// Only the text is copied. MinMacs never runs it.
- (BOOL)copyDiagnosticCommand:(NSString *)command {
    NSPasteboard *board = self.commandPasteboard;
    [board clearContents];
    return [board setString:command forType:NSPasteboardTypeString];
}

- (void)observatoryBecameActive:(NSNotification *)note { [self.observatoryFeed refreshAccess]; }

- (void)toggleQuiet:(id)sender {
    (void)sender;
    [self.observatoryFeed requestQuiet:!self.observatoryFeed.quiet];
}

- (void)clickObservatory:(NSStatusBarButton *)button {
    MMObservatoryFeed *feed = self.observatoryFeed;
    if (NSApp.currentEvent.type == NSEventTypeRightMouseUp) {
        NSMenu *menu = [NSMenu new];
        menu.autoenablesItems = NO;
        NSMenuItem *quiet = [menu addItemWithTitle:@"Stay Quiet" action:@selector(toggleQuiet:) keyEquivalent:@""];
        quiet.target = self;
        quiet.state = feed.quiet ? NSControlStateValueOn : NSControlStateValueOff;
        quiet.enabled = feed.canToggle;
        [menu popUpMenuPositioningItem:nil atLocation:NSZeroPoint inView:button];
        return;
    }
    if (feed.open) { [self.observatoryWindow close]; return; }
    __weak MMShell *weak = self;
    self.observatoryWindow = [[MMObservatoryWindow alloc] initWithHost:feed.host ?: @"unavailable" review:^{
        [weak reviewObservatory:nil undo:NO];
    }];
    self.observatoryWindow.observatory.onChoice = ^(NSString *identifier, BOOL undo) {
        [weak reviewObservatory:identifier undo:undo];
    };
    self.observatoryWindow.observatory.onFullDiskAccess = ^{
        [MMPermsController.shared.actor openPane:MMPermPaneURL(MMPermFullDisk, nil)];
    };
    self.observatoryWindow.observatory.onRefreshIndex = ^{ [weak refreshObservatoryIndex]; };
    self.observatoryWindow.observatory.onCopyCommand = ^BOOL(NSString *command) { return [weak copyDiagnosticCommand:command]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(observatoryBecameActive:)
                                               name:NSApplicationDidBecomeActiveNotification object:nil];
    self.observatoryWindow.window.delegate = self;
    self.observatoryWindow.observatory.onQuiet = ^(BOOL quiet) { [weak.observatoryFeed requestQuiet:quiet]; };
    feed.open = YES;
    [self displayObservatory];
    if (button.window.screen) {
        NSWindow *panel = self.observatoryWindow.window;
        NSRect room = button.window.screen.visibleFrame;
        NSRect anchor = [button.window convertRectToScreen:[button convertRect:button.bounds toView:nil]];
        CGFloat x = MIN(NSMidX(anchor) - NSWidth(panel.frame) / 2, NSMaxX(room) - NSWidth(panel.frame));
        [panel setFrameTopLeftPoint:NSMakePoint(MAX(NSMinX(room), x), NSMaxY(room))];
    }
    [self orderObservatory:button];
    [feed refresh];
    // The vnode watch follows publications even with the panel closed. Only a
    // visible panel needs a clock for expiry and the five-second fallback read.
    __block unsigned tick = 0;
    self.observatoryTimer = [NSTimer timerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        MMShell *shell = weak;
        if (!shell || !shell.observatoryFeed.open) { [timer invalidate]; return; }
        [shell displayObservatory];
        if (++tick % 5 == 0) [shell.observatoryFeed refresh];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.observatoryTimer forMode:NSRunLoopCommonModes];
}

- (void)orderObservatory:(id)sender {
    if (NSApp.activationPolicy == NSApplicationActivationPolicyAccessory) [NSApp activate];
    [self.observatoryWindow showWindow:sender];
}

- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object != self.observatoryWindow.window) return;
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidBecomeActiveNotification object:nil];
    self.observatoryFeed.open = NO;
    [self.observatoryTimer invalidate];
    self.observatoryTimer = nil;
    self.observatoryWindow.window.delegate = nil;
    self.observatoryWindow = nil;
    [self displayObservatory];
}

/// Legacy cross-links and the old panel's memory fixture only.
- (BOOL)showWindow {
    MMExpertItem *one = nil;
    for (MMExpertItem *x in self.items) if (x.opensWindow) one = x;
    if (!one) return NO;
    if (!self.windowPanel.isOpen) [self toggleWindow:one.item.button];
    return YES;
}

/// Opens the menu window under the icon, or closes it. The controller builds models only while it is open.
- (void)toggleWindow:(NSStatusBarButton *)button {
    [self makeWindow];
    [self.windowPanel toggleUnder:button];
}

/// The panel and its controller, made once, at the first click on the icon or the first way to Settings.
/// The holder lets the panel go once the window stayed closed a while, never while a run plays, and makes it again.
- (void)makeWindow {
    if (self.windowHolder) return;
    self.windowController = [MMWindowController new];
    self.windowController.shell = self;
    self.windowController.desk = MMWindowRealDesk();
    self.windowHolder = [[MMWindowHolder alloc] initWithHost:self.windowController];
    __weak MMShell *weak = self;
    self.windowController.onModel = ^(MMWindowModel *model) { [weak.windowHolder show:model]; };
    // D11: while the window is open, MinMacs's numbers and the agents' last hour follow every pass. A build on open
    // brings the numbers the window shows up to now, rather than from the last build, up to 30 seconds old.
    self.windowHolder.onOpenChange = ^(BOOL open) {
        MMSetSomeoneLooks(open);
        [weak.windowController setOpen:open];
        if (open) [MMGraph.shared rebuild:@"window open"];
    };
    self.windowHolder.busy = ^BOOL { return weak.windowController.running; };
#ifdef MM_TESTS
    NSString *rest = NSProcessInfo.processInfo.environment[@"MINMACS_TEST_WINDOW_REST"];
    if (rest.length) self.windowHolder.rest = rest.doubleValue;
#endif
}

- (MMWindowPanel *)windowPanel { return self.windowHolder.panel; }

#ifdef MM_TESTS
/// Main. "open" opens the window as the icon does and says how long that took, "close" closes it, and "state" says
/// whether it is open and whether a panel is held.
- (NSDictionary *)testWindow:(NSString *)what {
    if ([what isEqualToString:@"open"] && !self.windowHolder.isOpen) {
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        BOOL had = self.windowHolder.madePanel != nil;
        if (![self showWindow]) [self toggleWindow:nil];
        [CATransaction flush];   // the time runs to the first frame handed to the screen
        double ms = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
        return @{@"ok": @YES, @"ms": @(ms), @"made": @(!had), @"open": @(self.windowHolder.isOpen)};
    }
    if ([what isEqualToString:@"close"]) [self.windowHolder.madePanel close];
    return @{@"ok": @YES, @"open": @(self.windowHolder.isOpen), @"panel": @(self.windowHolder.madePanel != nil),
             @"made": @(self.windowHolder.made), @"letGoAlive": @(self.windowHolder.lastLetGo != nil)};
}
#endif

- (BOOL)loginEnabled { return SMAppService.mainAppService.status == SMAppServiceStatusEnabled; }

- (void)setLogin:(BOOL)on {
    if (!MMMayRegisterLoginItem(NSProcessInfo.processInfo.environment, NSBundle.mainBundle.bundlePath)) return;
    if (!MMLegacyEffectsAllowed()) return;
    MMSetPref(MMWindowLoginNotAskedKey, nil);   // from here on the login item's state is the person's answer
    if (self.loginEnabled == on) return;
    NSError *e = nil;
    BOOL ok = on ? [SMAppService.mainAppService registerAndReturnError:&e] : [SMAppService.mainAppService unregisterAndReturnError:&e];
    if (!ok) NSBeep();
    if (!on) MMSetPref(kLoginNoticeKey, nil);
}

- (void)fillSettings {
    MMSnapshot *s = MMGraph.shared.current;
    NSMutableArray *rows = [NSMutableArray new];
    for (id<MMExpert> e in MMExperts()) {
        MMSettingsExpert *x = [MMSettingsExpert expert:e.expertID name:e.name symbol:e.symbol];
        if (s) {
            MMMenuSpec *m = [e menuFor:s];
            x.headline = MMHeaderLine(m);
            NSString *first = [m.summary componentsSeparatedByString:@". "].firstObject;
            x.summary = first.length ? MMSentence(first) : nil;
        }
        MMExpertItem *i = [self itemFor:e.expertID];
        x.iconVisible = i ? i.visible : MMIconVisible(e.expertID);
        x.mode = MMModeName(MMModeFor(e.expertID));
        // An expert's own prefs get a pane of their own. The expert reads what it holds, never disk.
        if ([e respondsToSelector:@selector(prefSpecs)]) x.prefs = [e prefSpecs];
        [rows addObject:x];
    }
    self.settings.experts = rows;
    self.settings.model = MMPrefString(MMReviewModelKey, @"auto");
    self.settings.oneIcon = MMPrefBool(MMOneIconKey, NO);
    self.settings.openAtLogin = self.loginEnabled;
    [self fillElevatedSettings:self.settings.fullDisk];
}

- (void)fillElevatedSettings:(MMPermsLook)look {
    self.settings.fullDisk = look;
    self.settings.elevatedSwitches = MMSettingsElevatedSwitches(MMElevatedEnabled(MMElevatedTrashMeasurement),
                                                               MMElevatedEnabled(MMElevatedTempCleanup), MMElevatedEnabled(MMElevatedPurgeOwnTrash), look);
}

- (void)refreshSettingsFullDisk {
    if (!self.settings.window.visible) return;
    __weak MMShell *weak = self;
    dispatch_async(MMQueue(@"core", @"permissions", QOS_CLASS_UTILITY), ^{
        NSInteger disk = MMPermFullDiskQuick();
        MMPermsLook look = disk > 0 ? MMPermsLookGranted : disk == 0 ? MMPermsLookNotAdded : MMPermsLookUnknown;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weak.settings.window.visible || weak.settings.fullDisk == look) return;
            [weak fillElevatedSettings:look];
            if (weak.settings.pane == MMSettingsGeneral) [weak.settings reload];
        });
    });
}

/// Window mode only: Settings is the window turned over in place, as its gear and Command-comma do, so the window
/// opens and shows Settings. While the welcome shows it stays the welcome, which holds its two choices itself.
/// NO when the icon opens menus.
- (BOOL)showWindowSettings {
    MMExpertItem *one = nil;
    for (MMExpertItem *x in self.items) if (x.opensWindow) one = x;
    if (!one) return NO;
    // MinMacs comes to the front, as it did for the Settings window. A second copy that handed over then quits
    // without the app behind it coming back over the panel.
    [NSApp activateIgnoringOtherApps:YES];
    [self makeWindow];
    // Turned over before it opens, so its first frame is Settings and nothing fades. Before Start the first frame
    // is the welcome alone.
    if (MMPrefBool(MMWindowWelcomedKey, NO)) self.windowPanel.view.showsSettings = YES;
    [self.windowPanel holdOpen:MMWindowRouteHold];
    if (!self.windowPanel.isOpen) [self toggleWindow:one.item.button];
    return YES;
}

/// Opening MinMacs again, minmacs://settings and the Settings row of a menu all come here. With the menu window it
/// is the window's own Settings. The Settings window below opens only while core.window is off.
- (void)showSettings:(id)sender {
    // A URL that starts MinMacs arrives before the launch: it waits until Core runs and the icon is made.
    if (!self.launched) { self.settingsWaits = YES; return; }
    if (kObservatoryOnly) {
        if (!self.observatoryFeed.open) [self clickObservatory:[self itemFor:kOneIconExpert].item.button];
        return;
    }
    // With the menu window there is no other Settings, whether or not the window can show, as in the bench.
    if (MMWindowMode()) { [self showWindowSettings]; return; }
    if (!self.settings) {
        MMSettings *st = [MMSettings new];
        __weak MMShell *weak = self;
        // In One Icon mode an expert has no item of its own, so its visible state goes to the pref its item reads.
        st.onIcon = ^(NSString *expert, BOOL visible) {
            MMExpertItem *i = [weak itemFor:expert];
            if (i) [i setVisible:visible]; else MMSetPref(MMIconVisibleKey(expert), @(visible));
            // An item made just now shows its state and badge from the current snapshot, not only at the next one.
            if (visible && i.item && i.expert && MMGraph.shared.current) [i label:MMGraph.shared.current];
        };
        st.onMode = ^(NSString *expert, NSString *mode) { NSInteger m = MMModeFrom(mode); if (m >= 0) MMSetMode(expert, (MMMode)m, @"settings"); };
        st.onModel = ^(NSString *model) { MMSetSetting(MMReviewModelKey, model, @"settings"); };
        st.onOneIcon = ^(BOOL on) { MMSetSetting(MMOneIconKey, @(on), @"settings"); [weak rebuildItems]; };
        st.onElevated = ^(NSString *switchID, BOOL on) {
            if (MMWindowSetElevatedSwitch(switchID, on, @"settings")) {
                [weak fillElevatedSettings:weak.settings.fullDisk];
                [weak.settings reload];
            }
        };
        st.onOpenAtLogin = ^(BOOL on) {
            BOOL before = weak.loginEnabled;
            [weak setLogin:on];
            MMLogSetting(MMWindowLoginKey, @(before), @(weak.loginEnabled), @"settings");
        };
        st.onPref = ^(NSString *expert, NSString *key, NSNumber *value) {
            id<MMExpert> e = MMExpertNamed(expert);
            if ([e respondsToSelector:@selector(setPref:value:)]) [e setPref:key value:value];
        };
        st.onOpenMenu = ^(NSString *expert, NSView *from) {
            if ([weak showWindow]) return;
            MMExpertItem *i = [weak itemFor:expert];
            // In One Icon mode the expert has no item, so the one icon's menu opens. An item left for later stays shut.
            if (!i) for (MMExpertItem *x in weak.items) if (x.item.visible) { i = x; break; }
            [i.item.button performClick:nil];
        };
        self.settings = st;
        [NSNotificationCenter.defaultCenter addObserverForName:MMPermFullDiskDidChange object:nil queue:nil usingBlock:^(NSNotification *n) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weak refreshSettingsFullDisk]; });
        }];
    }
    [self fillSettings];
    [self.settings reload];
    [NSApp activateIgnoringOtherApps:YES];
    [self.settings show:MMSettingsOverview];
    [self refreshSettingsFullDisk];
}

/// minmacs://ask?q=: the menu window opens, as for Settings, with the question in Ask's field. It asks nothing: a link
/// can come from any web page, so only the person's Return asks it. With core.window off, or no window, Settings opens.
- (void)showAsk:(NSString *)question {
    if (!self.launched) { self.askWaits = question; return; }
    MMExpertItem *one = nil;
    for (MMExpertItem *x in self.items) if (x.opensWindow) one = x;
    if (!MMWindowMode() || !one) { [self showSettings:nil]; return; }
    [NSApp activateIgnoringOtherApps:YES];
    [self makeWindow];
    if (self.windowPanel.view.showsSettings) self.windowPanel.view.showsSettings = NO;
    [self.windowPanel holdOpen:MMWindowRouteHold];
    if (!self.windowPanel.isOpen) [self toggleWindow:one.item.button];
    [self.windowController askFromLink:question];
}

/// The words of a link that act on something: tidy stops, removes and cleans. review and restore do not.
BOOL MMURLWordsAct(NSArray<NSString *> *words) { return [words.firstObject isEqualToString:@"tidy"]; }

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) {
        MMRoute *r = MMRouteURL(u, nil);
        if (kObservatoryOnly && r.kind != MMRouteSettings) continue;
        if (!MMLegacyEffectsAllowed() && r.kind != MMRouteSettings && r.kind != MMRouteAsk) continue;
        switch (r.kind) {
            case MMRouteQuit: [NSApp terminate:nil]; break;
            case MMRouteLoginOn: [self setLogin:YES]; break;
            case MMRouteLoginOff: [self setLogin:NO]; break;
            case MMRouteSettings: [self showSettings:nil]; break;
            case MMRouteAsk: [self showAsk:r.question]; break;
            case MMRouteExpert: {
                id<MMExpert> e = MMExpertNamed(r.expert);
                BOOL handled = [e respondsToSelector:@selector(openURL:)] && [e openURL:r.url];
                if (!handled && r.words) {
                    // A link can come from any web page. One that acts, such as run-now, which runs tidy, asks a
                    // person who is here first, and never acts unasked. Unattended, D3, it runs as it is.
                    if (MMURLWordsAct(r.words) && !MMUnattended() &&
                        !MMAskPerson(@"Run the Rules Now?",
                                     @"A link asks MinMacs to act on what its rules find now. Each thing is checked again first, "
                                     @"and everything it removes keeps a way back.", @"Run Now", nil)) break;
                    // A verb that blocks, such as a review, runs off main, as it does for the CLI.
                    NSArray *words = r.words;
                    dispatch_async(MMQueue(@"core", @"url", QOS_CLASS_USER_INITIATED), ^{ MMCLIReply(@{@"cli": words}); });
                }
                break;
            }
            case MMRouteNone: break;
        }
    }
}

@end

id MMShellStartHeadless(void) {
    MMShell *shell = [MMShell new];
    shell.headless = YES;
    gTraceSummaries = YES;
    [shell launch];
    return shell;
}

void MMShellStopHeadless(id shell) {
    MMShell *sh = shell;
    [MMGraph.shared stopObserving:sh.graphToken];
    MMCoreStop();
}

int MMMain(int argc, const char *argv[]) {
    MMStartupBegin();
    if (!kObservatoryOnly || MMWantsCLI(argc, argv)) {
        // The window's feed lives in the shell, so the shell adds the verb that prints it, for the CLI and for the app.
        MMAddVerb(MMWindowVerbSpec());
        MMAddVerb(MMLogVerbSpec());
        MMAddVerb(MMAskVerbSpec());
        MMAddVerb(MMKeepVerbSpec());
        MMAddVerb(MMPermsVerbSpec());
        MMAddVerb(MMSettingsVerbSpec());
        if (MMWantsCLI(argc, argv)) return MMRunCLI(argc, argv);
    }
    NSApplication *app = NSApplication.sharedApplication;
    MMShell *delegate = [MMShell new];
    app.delegate = delegate;
    app.activationPolicy = NSApplicationActivationPolicyAccessory;
    [app run];
    return 0;
}
