// The permissions panel's controller, MMPermsController.h.
#import <CoreServices/CoreServices.h>
#import <UserNotifications/UserNotifications.h>
#import "Shell/MMPermsController.h"
#import "Core/MMCore.h"
#import "Core/Know/MMClutter.h"
#import "Core/Runtime/MMRuntime.h"

static const NSTimeInterval kLook = 0.25;          // a look for System Settings' window, so the panel follows it
static const NSInteger kReadEvery = 4;             // a full read every fourth look: once a second
static const CGFloat kGap = 10;                    // between System Settings and the panel
static const NSTimeInterval kCloseAfter = 4;       // once every row is granted

/// A check runs with MINMACS_HOME: then nothing opens System Settings and nothing asks macOS a question.
static BOOL TestHome(void) { return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length > 0; }

@interface MMRealPermsActor : NSObject <MMPermsActor>
@end
@implementation MMRealPermsActor
- (void)openPane:(NSString *)url {
    NSURL *u = [NSURL URLWithString:url];
    if (!u || TestHome()) return;
    [NSWorkspace.sharedWorkspace openURL:u];
}
- (void)askNotifications:(void (^)(void))done {
    if (TestHome() || !NSBundle.mainBundle.bundleIdentifier.length || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) { done(); return; }
    // The same option the notifier asks for, MMAct.m, so the answer here is the one it uses.
    [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL ok, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), done);
    }];
}
- (void)askAutomation:(void (^)(void))done {
    if (TestHome()) { done(); return; }
    // macOS asks the person once per browser and waits for the answer, so this runs off main.
    dispatch_async(MMQueue(@"core", @"permissions-ask", QOS_CLASS_USER_INITIATED), ^{
        // Use the same supported browser list as the permission probe.
        for (NSString *bid in MMAutoBrowsers()) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:bid].firstObject;
            if (!app) continue;
            pid_t pid = app.processIdentifier;
            AEAddressDesc target = { typeNull, NULL };
            if (AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target) != noErr) continue;
            (void)AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, true);
            AEDisposeDesc(&target);
        }
        dispatch_async(dispatch_get_main_queue(), done);
    });
}
@end

NSArray<MMPermsFact *> *MMPermsFacts(NSArray<MMPermStatus *> *statuses) {
    NSMutableArray *out = [NSMutableArray new];
    for (MMPermStatus *s in statuses) {
        MMPermsLook look = s.state == MMPermGranted ? MMPermsLookGranted : s.state == MMPermAddedOff ? MMPermsLookAddedOff
                         : s.state == MMPermNotAdded ? MMPermsLookNotAdded : MMPermsLookUnknown;
        MMPermsFact *f = [MMPermsFact fact:s.permID look:look];
        f.offSpots = s.offSpots; f.waitingOn = s.waitingOn; f.deniedBy = s.deniedBy; f.dropped = s.dropped;
        [out addObject:f];
    }
    return out;
}

/// The panel takes the keyboard when the person clicks into it, without making MinMacs the front app, and Escape
/// closes it.
@interface MMPermsPanel : NSPanel
@property (copy) void (^onEscape)(void);
@end
@implementation MMPermsPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { if (self.onEscape) self.onEscape(); }
@end

@implementation MMPermsController {
    dispatch_queue_t _q;
    dispatch_source_t _timer;
    NSInteger _tick, _generation, _reads, _looks;
    BOOL _reading, _openedPane, _closing, _dragging, _dropped;
    MMPermTrack *_track;
    NSArray<MMPermStatus *> *_statuses;
    NSString *_picked, *_from;
    CGRect _settings;
    BOOL _docked;
    MMPermsGhost *_ghost;
    NSRect _ghostFrom;
    NSPoint _ghostTo;
}

+ (void)load {
    // The welcome and Settings open the panel through this, since Sources/UI cannot name the shell.
    MMPermsOpener = ^(NSString *from) {
        if ([from isEqualToString:MMPermFullDisk]) [MMPermsController.shared openFullDisk:@"settings"];
        else [MMPermsController.shared open:from];
    };
    [NSNotificationCenter.defaultCenter addObserverForName:MMPermFullDiskDidChange object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (![n.userInfo[MMPermFullDiskGrantedKey] boolValue] || !MMCoreRunning() ||
            !MMElevatedEnabled(MMElevatedTrashMeasurement)) return;
        dispatch_async(MMQueue(@"core", @"clutter", QOS_CLASS_UTILITY), ^{
            [MMClutterCatalog.shared refreshTrashMeasurement];
        });
    }];
}

+ (instancetype)shared {
    static MMPermsController *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [self new]; });
    return c;
}

- (instancetype)init {
    if ((self = [super init])) {
        _actor = [MMRealPermsActor new];
        _q = MMQueue(@"core", @"permissions", QOS_CLASS_UTILITY);
        _ghost = [MMPermsGhost new];
    }
    return self;
}

- (BOOL)isOpen { return _panel != nil; }
- (BOOL)ticking { @synchronized (self) { return _timer != nil; } }
- (NSInteger)reads { @synchronized (self) { return _reads; } }
- (NSInteger)looks { @synchronized (self) { return _looks; } }

#pragma mark Open and close

- (void)openFullDisk:(NSString *)from {
    [self open:from];
    _openedPane = YES;
    [self pane:MMPermFullDisk];
    [self readSoon];
}

- (void)open:(NSString *)from {
    if (_panel) { if (!self.headless) [_panel orderFrontRegardless]; return; }
    _generation++;
    _from = from; _track = [MMPermTrack new]; _statuses = nil; _picked = nil;
    _openedPane = _closing = _dragging = _docked = NO;
    @synchronized (self) { _dropped = NO; }
    MMPermsView *v = [[MMPermsView alloc] initWithFrame:NSMakeRect(0, 0, MMPermsWidth, MMPermsMinHeight)];
    v.cornerRadius = MMDockCornerRadius(NSProcessInfo.processInfo.operatingSystemVersion.majorVersion);
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    __weak typeof(self) me = self;
    v.onGrant = ^(NSString *row) { [me grant:row]; };
    v.onPane = ^(NSString *row) { [me pane:row]; };
    v.onPick = ^(NSString *row) { [me pick:row]; };
    v.onClose = ^{ [me close]; };
    v.icon.image = [self appIcon];
    v.icon.onBegan = ^{ [me dragBegan]; };
    v.icon.onEnded = ^(BOOL accepted) { [me dragEnded:accepted]; };
    MMPermsPanel *p = [[MMPermsPanel alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                        backing:NSBackingStoreBuffered defer:YES];
    p.releasedWhenClosed = NO; p.opaque = NO; p.backgroundColor = NSColor.clearColor; p.hasShadow = YES;
    p.level = NSFloatingWindowLevel; p.hidesOnDeactivate = NO; p.becomesKeyOnlyIfNeeded = YES;
    p.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
    p.accessibilityLabel = @"MinMacs permissions";
    p.onEscape = ^{ [me close]; };
    p.contentView = v;
    _panel = p; _view = v;
    [self dockTo:NO frame:CGRectZero];
    if (!self.headless) [p orderFrontRegardless];
    [self startTicking];
}

- (void)close {
    [self stopTicking];
    [_ghost stop];
    _ghostWanted = NO;
    [_panel orderOut:nil];
    _panel = nil; _view = nil; _model = nil;
    _generation++;
}

- (void)startTicking {
    NSInteger gen = _generation;
    __weak typeof(self) me = self;
    @synchronized (self) {
        _tick = -1;
        // The first tick reads at once; then a look each quarter second and a read each fourth look.
        _timer = MMTimer(_q, kLook, 0.05, ^{ [me tick:gen]; });
    }
    dispatch_async(_q, ^{ [me tick:gen]; });
}

- (void)stopTicking {
    @synchronized (self) {
        if (_timer) dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

/// On the permissions queue: where System Settings stands, and once a second every permission.
- (void)tick:(NSInteger)gen {
    id<MMPermProbe> probe = MMPermProbeNow();
    CGRect r = CGRectZero;
    BOOL found = [probe settingsWindow:&r];
    BOOL read = NO, dropped;
    @synchronized (self) {
        if (!_timer) return;
        _looks++;
        _tick++;
        if (_tick % kReadEvery == 0 && !_reading) { _reading = YES; _reads++; read = YES; }
        dropped = _dropped;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ if (gen == self->_generation) [self dockTo:found frame:r]; });
    if (!read) return;
    MMPermReadAll(probe, dropped, ^(NSArray<MMPermStatus *> *statuses) {
        @synchronized (self) { self->_reading = NO; }
        dispatch_async(dispatch_get_main_queue(), ^{ if (gen == self->_generation) [self take:statuses]; });
    });
}

/// The next look reads too, as after a press or a drop.
- (void)readSoon { @synchronized (self) { _tick = kReadEvery * (_tick / kReadEvery + 1) - 1; } }

#pragma mark A read

- (NSURL *)bundleURL { return [NSBundle.mainBundle.bundlePath hasSuffix:@".app"] ? NSBundle.mainBundle.bundleURL : nil; }

- (NSImage *)appIcon {
    NSURL *b = [self bundleURL];
    return b ? [NSWorkspace.sharedWorkspace iconForFile:b.path] : NSApp.applicationIconImage;
}

- (void)take:(NSArray<MMPermStatus *> *)statuses {
    NSArray *flipped = [_track take:statuses];
    _statuses = statuses;
    [self show:flipped];
    // The first read of an open: System Settings opens at the pane of the row worked on.
    if (!_openedPane && _panel) {
        _openedPane = YES;
        if (self.model.active) [self.actor openPane:MMPermPaneURL(self.model.active, NSBundle.mainBundle.bundleIdentifier)];
    }
    if (self.model.allDone && !_closing && _panel) {
        _closing = YES;
        NSInteger gen = _generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCloseAfter * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gen != self->_generation) return;
            // Not while the pointer rests on the panel: the next read tries again.
            if (!self.headless && NSPointInRect(NSEvent.mouseLocation, self->_panel.frame)) { self->_closing = NO; return; }
            [self close];
        });
    }
}

- (void)show:(NSArray<NSString *> *)flipped {
    if (!_statuses) return;
    NSString *bundle = [self bundleURL].path;
    NSString *active = [_picked isEqualToString:MMPermFullDisk] ? _picked : MMPermActive(_statuses, _picked);
    MMPermsModel *m = MMPermsModelFrom(MMPermsFacts(_statuses), active, [self bundleURL],
                                       bundle ? MMPermsFolderWords(bundle, NSHomeDirectory()) : nil);
    m.flipped = flipped ?: @[];
    _model = m;
    _view.model = m;
    [self updateGhost];
}

- (MMPermStatus *)status:(NSString *)rowID {
    for (MMPermStatus *s in _statuses) if ([s.permID isEqualToString:rowID]) return s;
    return nil;
}

#pragma mark Presses

- (void)pick:(NSString *)rowID { _picked = rowID; [self show:nil]; }

- (void)pane:(NSString *)rowID {
    [self pick:rowID];
    [self.actor openPane:MMPermPaneURL(rowID, NSBundle.mainBundle.bundleIdentifier)];
}

- (void)grant:(NSString *)rowID {
    [self pick:rowID];
    MMPermStatus *s = [self status:rowID];
    NSString *pane = MMPermPaneURL(rowID, NSBundle.mainBundle.bundleIdentifier);
    __weak typeof(self) me = self;
    if ([rowID isEqualToString:MMPermNotifications] && s.state == MMPermNotAdded) {
        // MinMacs is in Notifications' list only once it asked: ask, then open its own page.
        [self.actor askNotifications:^{ [me.actor openPane:pane]; [me readSoon]; }];
    } else if ([rowID isEqualToString:MMPermAutomation] && s.state == MMPermNotAdded) {
        [self.actor askAutomation:^{ [me readSoon]; }];
    } else {
        [self.actor openPane:pane];
    }
    [self readSoon];
}

- (void)dragBegan { _dragging = YES; [self updateGhost]; }

- (void)dragEnded:(BOOL)accepted {
    _dragging = NO;
    // System Settings took the drop: MinMacs is in the list now, so "off" can be said of it until it is on.
    if (accepted) @synchronized (self) { _dropped = YES; }
    [self readSoon];
    [self updateGhost];
}

#pragma mark Docking and the ghost

- (void)dockTo:(BOOL)found frame:(CGRect)cg {
    if (!_panel) return;
    NSArray<NSScreen *> *screens = NSScreen.screens;
    NSInteger n = MIN((NSInteger)screens.count, 16);
    CGRect frames[16], visible[16];
    for (NSInteger i = 0; i < n; i++) { frames[i] = screens[i].frame; visible[i] = screens[i].visibleFrame; }
    CGRect s = found && n ? MMDockFromCG(cg, frames[0].size.height) : CGRectZero;
    _settingsFound = found;
    // System Settings went behind another window or closed: the panel stays where it stood.
    if (!found && _docked) { [self updateGhost]; return; }
    MMDock d = MMDockPlace(CGSizeMake(MMPermsWidth, MMPermsMinHeight), MMPermsMinHeight, found, s, frames, visible, n, kGap);
    _dock = d;
    _settings = s;
    _view.settingsSide = d.side == MMDockLeft ? 1 : d.side == MMDockCentered ? 0 : -1;
    if (!NSEqualRects(_panel.frame, d.frame)) {
        // Following a window the person moves: a short glide, never a jump. The first place is taken at once.
        if (_docked && _panel.isVisible && !MMPermsReduceMotion()) {
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.18; [self->_panel.animator setFrame:d.frame display:YES]; }];
        } else [_panel setFrame:d.frame display:YES];
    }
    if (found) _docked = YES;
    [self updateGhost];
}

- (void)updateGhost {
    _ghostWanted = _panel && MMPermsGhostWanted(self.model, _settingsFound, _dragging, MMPermsReduceMotion());
    if (self.headless) return;
    if (!_ghostWanted) { [_ghost stop]; return; }
    NSRect target = _dock.frame;
    NSRect from = [_view iconOnScreen];
    // The panel may still glide: the ghost leaves from where the icon will stand.
    from = NSOffsetRect(from, NSMinX(target) - NSMinX(_panel.frame), NSMaxY(target) - NSMaxY(_panel.frame));
    NSPoint to = MMPermsGhostTarget(_settings);
    if (_ghost.playing && NSEqualRects(from, _ghostFrom) && NSEqualPoints(to, _ghostTo)) return;
    _ghostFrom = from; _ghostTo = to;
    [_ghost playFrom:from to:to image:[self appIcon]];
}

@end
