// Exercise the real controls without ordering the window on screen.
#import "UI/MMObservatoryWindow.h"
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "observatory_window.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)

// Count calls to the file reader, including attempts with an empty path.
@interface MMFixtureWindow : MMObservatoryWindow
@property (nonatomic, readonly) NSUInteger reads;
@end

@implementation MMFixtureWindow
- (BOOL)reloadFromPath:(NSString *)path now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    _reads++;
    return [super reloadFromPath:path now:now monotonicSec:mono reclaim:reclaim
               completedReceipt:completed reduceMotion:reduceMotion];
}
@end

static void checkGlass(NSAppearanceName name, MMHUDMode expected, uint32_t rgb) {
    MMHUDMode mode = MMObservatoryModeForAppearanceName(name);
    CHECK(mode == expected && MMHUDEvergreen[MMHUDGlass][mode] == rgb);
}

static void checkLayout(MMObservatoryWindow *host, CGFloat width) {
    NSWindow *window = host.window;
    [window setContentSize:NSMakeSize(width, MMHUDPanelSize.height)];
    [window.contentView layoutSubtreeIfNeeded];
    NSRect frame = host.observatory.frame;
    CHECK(NSWidth(frame) == MMHUDColumnsForWidth(width).stageWidth);
    CHECK(NSMidX(frame) == width / 2 && NSContainsRect(window.contentView.bounds, frame));
}

static void checkUnavailable(MMObservatoryView *view, NSButton *button, MMMinnieView *face) {
    CHECK([view.card.banner isEqual:@"Sensor utilgjengelig"] && [view.card.title isEqual:@"Fase ukjent"]);
    CHECK([button.toolTip isEqual:view.card.banner] && [button.accessibilityHelp isEqual:view.card.banner]);
    CHECK(!view.card.rows.count && !view.card.summary.length && !view.card.reviewEnabled && !button.enabled);
    CHECK(![[view valueForKey:@"summary"] stringValue].length && ![[view valueForKey:@"rows"] string].length);
    CHECK([[face valueForKey:@"reduceMotion"] boolValue]);
    CHECK([NSApp sendAction:button.action to:button.target from:button]);
}

// A verified list alone cannot rescue a stale or absent pulse. A disk warning
// alone cannot take a fresh one away. Exercise the same panel across transitions.
static void checkLivePanel(NSString *json) {
    MMHUDState *state = [[MMHUDState alloc] initWithData:[json dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
    CHECK(state != nil);
    NSDictionary *pulse = @{@"phase": @"pressure", @"cpuPct": @18, @"disk": @{@"freeMiB": @18432}};
    MMObservatoryWindow *host = [[MMObservatoryWindow alloc] initWithHost:state.host review:^{}];
    [host.window setContentSize:host.window.contentMinSize];
    MMObservatoryView *view = host.observatory;
    NSButton *review = [view valueForKey:@"reviewButton"], *quiet = [view valueForKey:@"quietButton"];
    NSButton *access = [view valueForKey:@"accessButton"];
    NSTextField *space = [view valueForKey:@"freeSpace"], *why = [view valueForKey:@"diskWhy"];
    NSScrollView *list = [view valueForKey:@"scroll"];
    for (NSNumber *seconds in @[@15, @16, @61, @(UINT64_MAX)]) {
        uint64_t age = seconds.unsignedLongLongValue;
        BOOL missing = age == UINT64_MAX, fresh = age <= 15;
        MMObservatoryHUDCard *card = [[MMObservatoryHUDCard alloc] initWithPulse:missing ? nil : pulse
            state:state age:age kept:@[] canFix:YES];
        [view showStatus:card quiet:NO canToggle:fresh];
        [view showChoices:@[] returns:@[] notice:@""];
        for (NSNumber *refused in @[@YES, @NO]) {
            BOOL denied = refused.boolValue;
            [view showDisk:@"Ca. 140 GiB på denne disken kan ikke MinMacs se"
                       why:denied ? @"MinMacs målte disken uten full disktilgang." : @"1 mappe er låst. Størrelsen er ukjent."
                 freeBytes:@(20ull << 30) needsFullDiskAccess:denied];
            [host.window.contentView layoutSubtreeIfNeeded];
            CHECK([review.title isEqual:@"Rydd"] && [quiet.title isEqual:@"Hold ro"]);
            CHECK(view.card.reviewEnabled == fresh && review.enabled == fresh && quiet.enabled == fresh);
            CHECK(access.hidden == !denied && access.enabled);
            CHECK(!why.hidden && NSMaxY(why.frame) <= NSMinY(list.frame) && NSHeight(list.frame) > 0);
            if (denied) CHECK(NSMaxY(why.frame) <= NSMinY(access.frame) && NSMaxY(access.frame) <= NSMinY(list.frame));
            CHECK(space.hidden == (age <= 60));
            if (age > 60) {
                CHECK([space.stringValue containsString:@"20 GiB"]);
                CHECK([view.card.title isEqual:missing ? @"Ingen måling" : @"Målingen er for gammel"]);
                CHECK([view.card.banner containsString:@"s siden"] == !missing);
            } else {
                CHECK([view.card.title isEqual:@"▲ Under press"] && [view.card.summary containsString:@"Ledig 18 GiB"]);
                CHECK([view.card.banner hasPrefix:fresh ? @"Målt for " : @"Kun status"]);
            }
        }
    }
    [view showDisk:nil why:nil freeBytes:nil needsFullDiskAccess:YES];
    CHECK(space.hidden && why.hidden && !access.hidden);
}

static CGFloat luminance(NSColor *color) {
    CGFloat c[4];
    [[color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] getComponents:c];
    for (int i = 0; i < 3; i++) c[i] = c[i] <= 0.04045 ? c[i] / 12.92 : pow((c[i] + 0.055) / 1.055, 2.4);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}

/// WCAG's ratio of text laid over glass, with the text's own alpha counted in.
static CGFloat contrast(NSColor *text, uint32_t rgb) {
    NSColor *glass = [NSColor colorWithSRGBRed:(rgb >> 16) / 255. green:((rgb >> 8) & 255) / 255. blue:(rgb & 255) / 255. alpha:1];
    NSColor *over = [text colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    over = [glass blendedColorWithFraction:over.alphaComponent ofColor:[over colorWithAlphaComponent:1]];
    CGFloat a = luminance(over), b = luminance(glass);
    return (MAX(a, b) + 0.05) / (MIN(a, b) + 0.05);
}

// The explanation, the command and the index, at the smallest size and with every button in view.
static void checkExplanation(void) {
    MMObservatoryWindow *host = [[MMObservatoryWindow alloc] initWithHost:@"air" review:^{}];
    [host.window setContentSize:host.window.contentMinSize];
    MMObservatoryView *view = host.observatory;
    NSButton *access = [view valueForKey:@"accessButton"], *update = [view valueForKey:@"indexButton"], *copy = [view valueForKey:@"copyButton"];
    NSTextField *index = [view valueForKey:@"index"], *note = [view valueForKey:@"note"], *why = [view valueForKey:@"diskWhy"];
    NSTextView *text = [view valueForKey:@"rows"];
    NSScrollView *list = [view valueForKey:@"scroll"];
    CHECK(access.hidden && update.hidden && copy.hidden && index.hidden && note.hidden);

    NSDictionary *pulse = @{@"phase": @"normal", @"cpuPct": @18, @"disk": @{@"freeMiB": @18432}};
    NSMutableArray *paths = [NSMutableArray new];
    for (int i = 0; i < 300; i++) [paths addObject:[NSString stringWithFormat:@"/private/var/folder-%d · eier root · stengt av rettigheter", i]];
    NSArray *sections = @[@{@"title": @"Låste systemmapper", @"lines": @[@"300 mapper", @"Eier: root 300"]}, @{@"title": @"Alle låste mapper (300)", @"lines": paths}];
    void (^status)(uint64_t) = ^(uint64_t age) {
        [view showStatus:[[MMObservatoryHUDCard alloc] initWithPulse:pulse state:nil age:age kept:@[]] quiet:NO canToggle:YES];
        [view showChoices:@[] returns:@[] notice:@"Kun lesing"];
    };
    status(3);
    [view showDisk:@"Ca. 140 GiB på denne disken kan ikke MinMacs se" why:@"300 mapper er låst. Størrelsen er ukjent."
         freeBytes:nil needsFullDiskAccess:YES];
    [view showIndex:@"Indeksen er gammel, sist oppdatert 2. januar kl. 10:00. Siste forsøk ble ikke ferdig." updating:NO];
    [view showExplanation:sections command:@"the command" note:@"Kopiert. Lim inn i Terminal og trykk Retur. Kommandoen leser bare, og prøver å måle 300 låste mapper."];
    __block NSString *copied = nil;
    __block unsigned updates = 0;
    __block BOOL copies = YES;
    view.onCopyCommand = ^BOOL(NSString *command) { copied = command; return copies; };
    view.onRefreshIndex = ^{ updates++; };
    [copy performClick:nil];
    [update performClick:nil];
    CHECK([copied isEqual:@"the command"] && updates == 1);
    [host.window.contentView layoutSubtreeIfNeeded];
    NSArray<NSView *> *shown = @[why, index, access, update, copy, note, list];
    for (NSView *a in shown) {
        CHECK(!a.hidden && NSContainsRect(view.bounds, a.frame) && NSWidth(a.frame) > 0 && NSHeight(a.frame) > 0);
        for (NSView *b in shown) CHECK(a == b || !NSIntersectsRect(a.frame, b.frame));
    }
    CHECK(NSHeight(list.frame) >= 40 && NSMinY(why.frame) < NSMinY(index.frame) && NSMinY(index.frame) < NSMinY(access.frame));
    CHECK([note.stringValue hasPrefix:@"Kopiert."]);
    copies = NO;
    [copy performClick:nil];
    CHECK([note.stringValue isEqual:@"Kommandoen ble ikke kopiert. Prøv igjen."]);

    // The notice, then each cause, then the rows of before. Every line is there and the headings stand out.
    NSRange notice = [text.string rangeOfString:@"Kun lesing"], first = [text.string rangeOfString:@"Låste systemmapper"],
            last = [text.string rangeOfString:@"/private/var/folder-299 · eier root · stengt av rettigheter"], rows = [text.string rangeOfString:@"Anslaget målt"];
    CHECK(notice.location == 0 && first.location != NSNotFound && first.location < last.location && last.location < rows.location && rows.location != NSNotFound);
    NSFont *heading = [text.textStorage attribute:NSFontAttributeName atIndex:first.location effectiveRange:NULL],
           *plain = [text.textStorage attribute:NSFontAttributeName atIndex:last.location effectiveRange:NULL];
    CHECK([NSFontManager.sharedFontManager weightOfFont:heading] > [NSFontManager.sharedFontManager weightOfFont:plain]);

    // By keyboard: the list takes focus, scrolls to its end and back, and keeps its place while the ages count up.
    CHECK(text.acceptsFirstResponder && text.canBecomeKeyView && [host.window makeFirstResponder:text]);
    CHECK(host.window.autorecalculatesKeyViewLoop && !text.editable && text.accessibilityLabel.length);
    CGFloat (^top)(void) = ^CGFloat { return NSMinY(list.contentView.bounds); };
    [text scrollPoint:NSZeroPoint];
    [text doCommandBySelector:@selector(moveDown:)];
    CGFloat line = top();
    if (line <= 0 || line > 40) fprintf(stderr, "the arrow scrolled to %.1f\n", line);
    CHECK(line > 0 && line <= 40);
    [text doCommandBySelector:@selector(moveUp:)];
    CHECK(top() == 0);
    [text doCommandBySelector:@selector(moveToEndOfDocument:)];
    CGFloat end = top();
    CHECK(end > 1000 && fabs(end + NSHeight(list.contentView.bounds) - NSHeight(text.frame)) < 1);
    [text doCommandBySelector:@selector(scrollPageUp:)];
    CGFloat place = top();
    CHECK(place < end && place > 0);
    status(4);
    [host.window.contentView layoutSubtreeIfNeeded];
    CHECK(top() == place && [text.string containsString:@"folder-150"]);
    [text doCommandBySelector:@selector(moveToBeginningOfDocument:)];
    CHECK(top() == 0);

    // While an update runs the button waits, and without a cause or a command nothing of them is left.
    [view showIndex:@"Oppdaterer indeksen …" updating:YES];
    [update performClick:nil];
    CHECK(!update.enabled && updates == 1 && [index.stringValue isEqual:@"Oppdaterer indeksen …"]);
    [view showDisk:nil why:nil freeBytes:nil needsFullDiskAccess:NO];
    [view showExplanation:@[] command:nil note:nil];
    CHECK(access.hidden && copy.hidden && note.hidden && !update.hidden && ![text.string containsString:@"Låste"]);

    NSDictionary *glass = @{NSAppearanceNameAqua: @(MMHUDLight), NSAppearanceNameDarkAqua: @(MMHUDDark),
        NSAppearanceNameAccessibilityHighContrastAqua: @(MMHUDHighContrastLight), NSAppearanceNameAccessibilityHighContrastDarkAqua: @(MMHUDHighContrastDark)};
    for (NSAppearanceName name in glass) [[NSAppearance appearanceNamed:name] performAsCurrentDrawingAppearance:^{
        uint32_t rgb = MMHUDEvergreen[MMHUDGlass][[glass[name] intValue]];
        for (NSColor *color in @[[[view valueForKey:@"summary"] textColor], why.textColor, index.textColor, note.textColor,
                                 [text.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL]]) CHECK(contrast(color, rgb) >= 7);
    }];
}

int main(void) { @autoreleasepool {
    checkGlass(NSAppearanceNameAqua, MMHUDLight, 0xFAFDFB);
    checkGlass(NSAppearanceNameDarkAqua, MMHUDDark, 0x151A17);
    checkGlass(NSAppearanceNameAccessibilityHighContrastAqua, MMHUDHighContrastLight, 0xFFFFFF);
    checkGlass(NSAppearanceNameAccessibilityHighContrastDarkAqua, MMHUDHighContrastDark, 0x000000);
    CHECK(MMObservatoryModeForAppearanceName(nil) == MMHUDLight);
    CHECK(MMObservatoryModeForAppearanceName(@"unknown") == MMHUDLight);

    CHECK(MMObservatorySnapshotPathForHome(@"") == nil);
    CHECK(MMObservatorySnapshotPathForHome(@"relative") == nil);
    CHECK(MMObservatorySnapshotPathForHome(@"~/home") == nil);
    CHECK(MMObservatorySnapshotPathForHome(@"/home\0suffix") == nil);
    CHECK([MMObservatorySnapshotPathForHome(@"/fixture home/") isEqual:
           @"/fixture home/Library/Application Support/MinMacs/v2/hud.state.json"]);

    NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
    if (!home.length) return 1;
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *fixtureHome = [home stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dir = [fixtureHome stringByAppendingPathComponent:@"Library/Application Support/MinMacs/v2"];
    NSString *path = [dir stringByAppendingPathComponent:@"hud.state.json"];
    CHECK([MMObservatorySnapshotPathForHome(fixtureHome) isEqual:path]);
    CHECK(![files fileExistsAtPath:fixtureHome]);
    if (![files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) return 1;
    NSString *link = [dir stringByAppendingPathComponent:@"link"];
    NSString *alias = [home stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *snapshotViaAlias = [alias stringByAppendingPathComponent:path.lastPathComponent];
    NSString *leafLinkViaAlias = [alias stringByAppendingPathComponent:link.lastPathComponent];
    NSString *empty = [dir stringByAppendingPathComponent:@"empty"];
    NSString *bad = [dir stringByAppendingPathComponent:@"corrupt"];
    NSString *large = [dir stringByAppendingPathComponent:@"oversized"];
    NSString *pipe = [dir stringByAppendingPathComponent:@"pipe"];
    NSString *missing = [dir stringByAppendingPathComponent:@"missing"];

    // A valid prefix exactly at the cap makes a truncating reader fail this test.
    NSString *json = [NSString stringWithContentsOfFile:@"docs/2.0/contracts/valid/hud.state.v1.json"
                                             encoding:NSUTF8StringEncoding error:NULL];
    NSString *full = [json stringByPaddingToLength:65535 withString:@" " startingAtIndex:0];
    CHECK([full writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    CHECK([[full stringByAppendingString:@" "] writeToFile:large atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    CHECK([@"{" writeToFile:bad atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    CHECK([files createSymbolicLinkAtPath:link withDestinationPath:path error:NULL]);
    CHECK([files createSymbolicLinkAtPath:alias withDestinationPath:dir error:NULL]);
    CHECK([[NSData data] writeToFile:empty atomically:NO]);
    CHECK(mkfifo(pipe.fileSystemRepresentation, 0600) == 0);

    // An unpaired surrogate cannot be encoded as a filesystem name.
    unichar surrogate = 0xD800;
    NSString *invalidName = [NSString stringWithCharacters:&surrogate length:1];
    NSString *invalidLeaf = [[dir stringByAppendingString:@"/"] stringByAppendingString:invalidName];
    NSString *invalidParent = [invalidLeaf stringByAppendingString:@"/hud.state.json"];
    NSMutableArray *failuresToRead = [@[leafLinkViaAlias, missing, empty, large, bad, link, dir, pipe,
                                        invalidLeaf, invalidParent] mutableCopy];
    if (geteuid() != 0) {
        NSString *locked = [dir stringByAppendingPathComponent:@"unreadable"];
        CHECK([files copyItemAtPath:path toPath:locked error:NULL]);
        CHECK(chmod(locked.fileSystemRepresentation, 0000) == 0);
        [failuresToRead addObject:locked];
    }

    [NSApplication sharedApplication];
    checkLivePanel(json);
    checkExplanation();
    __block unsigned presses = 0;
    MMFixtureWindow *host = [[MMFixtureWindow alloc] initWithHost:@"air" review:^{ presses++; }];
    MMObservatoryView *view = host.observatory;
    NSScrollView *review = [host reviewDetails:@"/fixture/tree\n/fixture/tree/target"];
    NSTextView *details = (NSTextView *)review.documentView;
    CHECK(review.hasVerticalScroller && details.selectable && !details.editable);
    CHECK([details.string isEqual:@"/fixture/tree\n/fixture/tree/target"]);
    NSButton *button = [view valueForKey:@"reviewButton"];
    MMMinnieView *face = [view valueForKey:@"minnie"];
    // What MinMacs cannot see: one line and one explanation above the list, and no trace of either without them.
    NSTextField *disk = [view valueForKey:@"disk"], *why = [view valueForKey:@"diskWhy"];
    NSScrollView *list = [view valueForKey:@"scroll"];
    [host.window.contentView layoutSubtreeIfNeeded];
    CGFloat listTop = NSMinY(list.frame);
    CHECK(disk.hidden && why.hidden);
    [view showDisk:@"Ca. 140 GiB på denne disken kan ikke MinMacs se"
               why:@"MinMacs målte disken uten full disktilgang. Ca. 72 GiB er kommet til siden forrige måling."
         freeBytes:nil needsFullDiskAccess:NO];
    [host.window.contentView layoutSubtreeIfNeeded];
    CHECK(!disk.hidden && !why.hidden && NSMaxY(disk.frame) <= NSMinY(why.frame) && NSMaxY(why.frame) <= NSMinY(list.frame));
    CHECK(NSMinY([[view valueForKey:@"summary"] frame]) < NSMinY(disk.frame) && NSMaxX(why.frame) <= NSWidth(view.bounds));
    CHECK(NSHeight(why.frame) >= 28 && NSHeight(list.frame) > 60);
    [view showDisk:nil why:@"alone" freeBytes:nil needsFullDiskAccess:NO];
    [host.window.contentView layoutSubtreeIfNeeded];
    CHECK(disk.hidden && why.hidden && !why.stringValue.length && NSMinY(list.frame) == listTop);
    CHECK(view.window == host.window && !host.window.visible);
    CHECK(NSEqualSizes(host.window.contentView.bounds.size, MMHUDPanelSize));
    CHECK(host.window.animationBehavior == NSWindowAnimationBehaviorNone);
    CHECK(!view.card.reviewEnabled && !button.enabled);
    // Odd widths leave half-point margins when the stage is fixed at 380 points.
    checkLayout(host, 1021);
    checkLayout(host, 1020);
    checkLayout(host, 1019);
    checkLayout(host, 960);
    checkLayout(host, 959);
    checkLayout(host, 741);
    checkLayout(host, 740);
    checkLayout(host, 739);
    checkLayout(host, 600);

    MMHUDReclaim reclaim = {.cleanable = YES};
    CHECK([host reloadFromHome:fixtureHome now:1000 monotonicSec:0 reclaim:&reclaim completedReceipt:NO reduceMotion:YES]);
    CHECK([view.card.title isEqual:@"▲ Under press"] && [view.card.summary containsString:@"CPU 18 %"]);
    CHECK([view.card.rows isEqual:@[@"Bygg  1"]] && !view.card.banner.length);
    CHECK([[face valueForKey:@"reduceMotion"] boolValue]);
    MMObservatoryHUDCard *card = view.card;
    NSArray<NSAppearanceName> *names = @[
        NSAppearanceNameAccessibilityHighContrastDarkAqua, NSAppearanceNameAccessibilityHighContrastAqua,
        NSAppearanceNameDarkAqua, NSAppearanceNameAqua
    ];
    // High-contrast names are match results only. AppKit applies Increase Contrast to the base appearance.
    BOOL contrast = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast;
    for (NSAppearanceName base in @[NSAppearanceNameDarkAqua, NSAppearanceNameAqua]) {
        host.window.appearance = [NSAppearance appearanceNamed:base];
        [host.window.contentView displayIfNeeded];
        NSAppearanceName name = base;
        if (contrast) name = [base isEqual:NSAppearanceNameDarkAqua] ? NSAppearanceNameAccessibilityHighContrastDarkAqua
                                                                    : NSAppearanceNameAccessibilityHighContrastAqua;
        CHECK([[host.window.contentView.effectiveAppearance bestMatchFromAppearancesWithNames:names] isEqual:name]);
        CHECK([[view.effectiveAppearance bestMatchFromAppearancesWithNames:names] isEqual:name]);
        CHECK(view.card == card && button.enabled && presses == 0);
    }
    CHECK(button.enabled && view.card.reviewEnabled && presses == 0);
    [button performClick:nil];
    CHECK(presses == 1);

    // The same row stays visible as the caller changes only the matching inventory.
    MMHUDReclaim nothing = {.cleanable = NO};
    CHECK([host reloadFromPath:path now:1000 monotonicSec:1 reclaim:&nothing completedReceipt:NO reduceMotion:YES]);
    CHECK(!button.enabled && !view.card.banner.length && [view.card.rows isEqual:card.rows]);
    CHECK([button.toolTip isEqual:@"Ingenting å gå gjennom"] && [button.accessibilityHelp isEqual:button.toolTip]);

    CHECK([host reloadFromPath:path now:1000 monotonicSec:1 reclaim:NULL completedReceipt:NO reduceMotion:NO]);
    CHECK(![[face valueForKey:@"reduceMotion"] boolValue]);
    CHECK(!view.card.reviewEnabled && !button.enabled && view.card.rows.count == 1);
    CHECK([button.toolTip isEqual:@"Må oppdateres"] && [button.accessibilityHelp isEqual:button.toolTip]);
    // Send the action directly too, bypassing the disabled button.
    CHECK([NSApp sendAction:button.action to:button.target from:button]);
    CHECK(presses == 1);

    // A parent link is fine, even though a link at the leaf under that same parent is not.
    for (NSString *rejected in failuresToRead) {
        CHECK([host reloadFromPath:snapshotViaAlias now:1000 monotonicSec:2 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
        CHECK(view.card.reviewEnabled && button.enabled);
        CHECK(!button.toolTip.length && !button.accessibilityHelp.length);
        CHECK(![host reloadFromPath:rejected now:1000 monotonicSec:2 reclaim:&reclaim completedReceipt:YES reduceMotion:YES]);
        checkUnavailable(view, button, face);
        CHECK(presses == 1);
    }

    // A truncated NUL-containing home would point at the valid fixture.
    for (NSString *invalid in @[@"relative", @"", [fixtureHome stringByAppendingString:@"\0suffix"]]) {
        CHECK([host reloadFromHome:fixtureHome now:1000 monotonicSec:3 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
        CHECK(view.card.reviewEnabled && button.enabled && view.card.rows.count == 1);
        CHECK(![host reloadFromHome:invalid now:1000 monotonicSec:3 reclaim:&reclaim completedReceipt:YES reduceMotion:YES]);
        checkUnavailable(view, button, face);
        CHECK(presses == 1);
    }

    // A missing home clears a live card without consulting the file reader.
    CHECK(MMObservatorySnapshotPathForHome(nil) == nil);
    NSData *snapshot = [full dataUsingEncoding:NSUTF8StringEncoding];
    CHECK([view presentData:snapshot now:1000 monotonicSec:4 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(view.card.reviewEnabled && button.enabled && view.card.rows.count == 1 && view.card.summary.length);
    NSUInteger reads = host.reads;
    CHECK(![host reloadFromHome:nil now:1000 monotonicSec:5 reclaim:&reclaim completedReceipt:YES reduceMotion:YES]);
    CHECK(host.reads == reads && reads > 0);
    checkUnavailable(view, button, face);
    CHECK(presses == 1);

    // A delayed replay from second 10 must not make the next reload count seconds 10–15 twice.
    CHECK([host reloadFromHome:fixtureHome now:1000 monotonicSec:15 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(view.card.reviewEnabled && button.enabled && !view.card.banner.length);
    CHECK([view presentData:snapshot now:1000 monotonicSec:10 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK([host reloadFromHome:fixtureHome now:1000 monotonicSec:15 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK(view.card.reviewEnabled && button.enabled && !view.card.banner.length);

    // Replaying the same bytes must still age from the first load at second zero.
    CHECK([view presentData:snapshot now:1000 monotonicSec:16 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK([view.card.banner isEqual:@"16 s siden"] && !button.enabled && presses == 1);
    CHECK([host reloadFromHome:fixtureHome now:1000 monotonicSec:16 reclaim:&reclaim completedReceipt:NO reduceMotion:NO]);
    CHECK([view.card.banner isEqual:@"16 s siden"] && !button.enabled && presses == 1);
    CHECK([button.toolTip isEqual:view.card.banner] && [button.accessibilityHelp isEqual:view.card.banner]);
    return failures ? 1 : 0;
} }
