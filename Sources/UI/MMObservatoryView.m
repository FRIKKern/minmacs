#import "MMObservatoryView.h"

static NSString *MMDisplayMiB(id value, BOOL estimate) {
    if (![value isKindOfClass:NSNumber.class] || [value unsignedLongLongValue] > (INT64_MAX >> 20))
        return @"Ukjent";
    return MMHUDBytes([value longLongValue] << 20, estimate);
}

@interface MMObservatoryHUDCard ()
@property (nonatomic, readonly) BOOL showsPulseSpace;
@end

@implementation MMObservatoryHUDCard

- (instancetype)initWaitingForPulse {
    if ((self = [super init])) {
        _title = @"Henter måling …";
        _summary = @"";
        _banner = @"";
        _rows = @[];
    }
    return self;
}

- (instancetype)initWithCard:(MMObservatoryCard *)card {
    if ((self = [super init])) {
        _title = card.phaseLabel;
        _underPressure = card.state.phase == MMHUDPressure;
        _reviewEnabled = card.canReview;
        _banner = card.pulseNotice;
        _summary = @"";
        _rows = @[];
        MMHUDState *state = card.state;
        if (!state) return self;

        if (card.estimateNotice.length)
            _banner = _banner.length ? [NSString stringWithFormat:@"%@ · %@", _banner, card.estimateNotice]
                                     : card.estimateNotice;
        NSString *power = state.battery ? (state.battery.boolValue ? @"Batteri" : @"Nettstrøm")
                                        : @"Ukjent strømkilde";
        _summary = [NSString stringWithFormat:@"CPU %@ · Ledig %@\n%@ · Stillemodus %@",
                    card.cpuLabel, card.freeSpaceLabel, power, state.quiet ? @"på" : @"av"];

        NSDictionary *names = @{@"builds": @"Bygg", @"agents": @"Agenter",
                                @"trees": @"Arbeidstrær", @"protected": @"Beskyttet"};
        NSMutableArray *lines = [NSMutableArray arrayWithCapacity:state.rows.count];
        for (MMHUDRow *row in state.rows)
            [lines addObject:[NSString stringWithFormat:@"%@  %llu", names[row.kind], row.count]];
        _rows = [lines copy];
    }
    return self;
}

- (instancetype)initWithPulse:(NSDictionary *)pulse state:(MMHUDState *)state
                          age:(uint64_t)age kept:(NSArray<NSString *> *)kept {
    return [self initWithPulse:pulse state:state age:age kept:kept canFix:NO];
}

- (instancetype)initWithPulse:(NSDictionary *)pulse state:(MMHUDState *)state age:(uint64_t)age
                          kept:(NSArray<NSString *> *)kept canFix:(BOOL)canFix {
    if (!(self = [super init])) return nil;
    NSDictionary *disk = pulse[@"disk"];
    NSNumber *base = disk[@"reclaimAgeSec"];
    uint64_t seconds = [base isKindOfClass:NSNumber.class] ? base.unsignedLongLongValue : UINT64_MAX;
    MMHUDFreshness freshness = MMHUDAges(age, seconds, [disk[@"reclaimDirty"] boolValue]);
    BOOL available = pulse && freshness.pulse != MMHUDUnavailable;
    MMHUDPhase phase = available ? MMHUDPhaseFromToken(pulse[@"phase"]) : MMHUDUnknown;
    _title = MMHUDPhaseLabel(phase);
    _underPressure = phase == MMHUDPressure;
    _reviewEnabled = canFix && state && pulse && freshness.pulse == MMHUDCurrent;
    _rows = @[];
    if (!pulse) {
        _title = @"Ingen måling";
        _summary = @"MinMacs får ikke lest en måling. Sjekk at måletjenesten er installert og kjører.";
        _banner = @"Rydd og Hold ro krever en fersk måling.";
        return self;
    }

    if (available) {
        id cpu = pulse[@"cpuPct"];
        NSString *percent = cpu == NSNull.null ? @"Ukjent" : [NSString stringWithFormat:@"%@ %%", cpu];
        NSString *power = state.battery ? (state.battery.boolValue ? @" · Batteri" : @" · Nettstrøm") : @"";
        _showsPulseSpace = [disk[@"freeMiB"] isKindOfClass:NSNumber.class];
        NSString *space = _showsPulseSpace ? [@" · Ledig " stringByAppendingString:MMDisplayMiB(disk[@"freeMiB"], NO)] : @"";
        _summary = [NSString stringWithFormat:@"CPU %@%@%@", percent, space, power];
        _banner = freshness.pulse == MMHUDCurrent ? [NSString stringWithFormat:@"Målt for %llu s siden", age]
                                                  : [NSString stringWithFormat:@"Kun status · Målt for %llu s siden", age];
    } else {
        _title = @"Målingen er for gammel";
        _summary = @"Sjekk at måletjenesten til MinMacs kjører.";
        _banner = [NSString stringWithFormat:@"Sist målt for %llu s siden · Kun lesing", age];
    }

    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"Kan frigjøres · %@", MMDisplayMiB(disk[@"reclaimMiB"], YES)]];
    NSString *when = seconds >= UINT64_MAX - age ? @"Ukjent alder" :
        [NSString stringWithFormat:@"%llu s siden", seconds + age];
    [lines addObject:[NSString stringWithFormat:@"Anslaget målt · %@%@", when,
                      freshness.estimateStale ? @" · Må oppdateres" : @""]];
    if (available) {
        NSDictionary *owners = @{@"t3db": @"T3", @"claude": @"Claude", @"codex": @"Codex"};
        for (NSArray *row in disk[@"retention"]) {
            if (![row isKindOfClass:NSArray.class] || row.count != 3 || ![row[2] isEqual:@"warn"] ||
                ![row[0] isKindOfClass:NSString.class] || !owners[row[0]]) continue;
            NSString *reason = @"Kontroller lagringsgrensen";
            if ([row[1] isKindOfClass:NSNumber.class] && [row[1] longLongValue] >= 0)
                reason = [NSString stringWithFormat:@"Vekst %@ MiB/døgn", [row[1] longLongValue] ? row[1] : @"<1"];
            [lines addObject:[NSString stringWithFormat:@"%@ · %@", owners[row[0]], reason]];
        }
        [lines addObject:@""];
        [lines addObject:@"Beholdes"];
        NSNumber *count = nil;
        for (MMHUDRow *row in state.rows)
            if ([row.kind isEqual:@"protected"]) count = @(row.count);
        if (kept.count > count.unsignedLongLongValue) kept = @[];
        [lines addObjectsFromArray:kept];
        if (!count) [lines addObject:@"Ingen oppdatert liste"];
        else if (!count.unsignedLongLongValue) [lines addObject:@"Ingen beskyttede arbeidstrær"];
        else if (count.unsignedLongLongValue > kept.count) {
            uint64_t remaining = count.unsignedLongLongValue - kept.count;
            [lines addObject:[NSString stringWithFormat:@"%llu %@ · Frigivelse ikke verifisert",
                              remaining, remaining == 1 ? @"arbeidstre" : @"arbeidstrær"]];
        }
        [lines addObject:@""];
        NSDictionary *names = @{@"builds": @"Bygg", @"agents": @"Agenter", @"trees": @"Arbeidstrær"};
        for (MMHUDRow *row in state.rows)
            if (names[row.kind]) [lines addObject:[NSString stringWithFormat:@"%@  %llu", names[row.kind], row.count]];
    }
    _rows = [lines copy];
    return self;
}

- (void)requestReview:(void (^)(void))review {
    if (self.reviewEnabled) review();
}

@end

/// The list, read by keyboard too: it takes focus, shows it, and the arrows and page keys scroll it.
@interface MMObservatoryText : NSTextView
@end

@implementation MMObservatoryText

- (BOOL)becomeFirstResponder { [self showFocus]; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { [self showFocus]; return [super resignFirstResponder]; }
- (void)showFocus {
    NSView *stage = self.enclosingScrollView.superview;
    stage.needsDisplay = YES;
}

- (void)scrollTo:(CGFloat)y {
    NSClipView *clip = self.enclosingScrollView.contentView;
    CGFloat most = MAX(0, NSHeight(self.frame) - NSHeight(clip.bounds));
    [clip scrollToPoint:NSMakePoint(0, MIN(MAX(0, y), most))];
    [self.enclosingScrollView reflectScrolledClipView:clip];
}
- (void)scrollBy:(CGFloat)dy { [self scrollTo:NSMinY(self.enclosingScrollView.contentView.bounds) + dy]; }
- (CGFloat)page { return MAX(16, NSHeight(self.enclosingScrollView.contentView.bounds) - 32); }

- (void)moveUp:(id)sender { [self scrollBy:-16]; }
- (void)moveDown:(id)sender { [self scrollBy:16]; }
// AppKit may send these for the arrows in a text view that cannot be edited.
- (void)scrollLineUp:(id)sender { [self scrollBy:-16]; }
- (void)scrollLineDown:(id)sender { [self scrollBy:16]; }
- (void)pageUp:(id)sender { [self scrollBy:-self.page]; }
- (void)pageDown:(id)sender { [self scrollBy:self.page]; }
- (void)scrollPageUp:(id)sender { [self scrollBy:-self.page]; }
- (void)scrollPageDown:(id)sender { [self scrollBy:self.page]; }
- (void)moveToBeginningOfDocument:(id)sender { [self scrollTo:0]; }
- (void)moveToEndOfDocument:(id)sender { [self scrollTo:CGFLOAT_MAX]; }
- (void)scrollToBeginningOfDocument:(id)sender { [self scrollTo:0]; }
- (void)scrollToEndOfDocument:(id)sender { [self scrollTo:CGFLOAT_MAX]; }
- (void)insertTab:(id)sender { [self.window selectKeyViewFollowingView:self]; }
- (void)insertBacktab:(id)sender { [self.window selectKeyViewPrecedingView:self]; }

/// Changes only the lines that differ, so the age that counts up each second moves neither the place nor a selection.
- (void)show:(NSAttributedString *)want {
    NSString *old = self.string, *new = want.string;
    if ([old isEqual:new]) return;
    NSUInteger head = [old commonPrefixWithString:new options:NSLiteralSearch].length, tail = 0;
    while (head && [old characterAtIndex:head - 1] != '\n') head--;
    NSUInteger most = MIN(old.length, new.length) - head;
    while (tail < most && [old characterAtIndex:old.length - tail - 1] == [new characterAtIndex:new.length - tail - 1]) tail++;
    while (tail && [new characterAtIndex:new.length - tail] != '\n') tail--;
    [self.textStorage replaceCharactersInRange:NSMakeRange(head, old.length - head - tail)
                          withAttributedString:[want attributedSubstringFromRange:NSMakeRange(head, new.length - head - tail)]];
}

@end

@implementation MMObservatoryView {
    MMObservatoryHUD *_hud;
    MMMinnieView *_minnie;
    NSTextField *_title, *_summary, *_freeSpace, *_disk, *_diskWhy, *_banner, *_index, *_note;
    MMObservatoryText *_rows;
    NSScrollView *_scroll;
    NSArray<NSDictionary *> *_sections;
    NSString *_command, *_commandNote;
    NSButton *_accessButton, *_indexButton, *_copyButton, *_reviewButton, *_quietButton, *_singleButton, *_undoButton;
    NSArray<NSDictionary *> *_choices, *_returns;
    NSString *_notice;
    void (^_review)(void);
}

- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, MMHUDZoomSize.width, 540)])) {
        _review = [review copy];
        _minnie = [[MMMinnieView alloc] initWithFrame:(NSRect){NSZeroPoint, MMMinnieDockSlot.size}];
        _hud = [[MMObservatoryHUD alloc] initWithHost:host minnie:_minnie];
        _title = [NSTextField labelWithString:@""];
        _title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
        _summary = [NSTextField wrappingLabelWithString:@""];
        _freeSpace = [NSTextField labelWithString:@""];
        _freeSpace.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _freeSpace.hidden = YES;
        _disk = [NSTextField wrappingLabelWithString:@""];
        _disk.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _diskWhy = [NSTextField wrappingLabelWithString:@""];
        _diskWhy.font = [NSFont systemFontOfSize:12];
        _index = [NSTextField wrappingLabelWithString:@""];
        _note = [NSTextField wrappingLabelWithString:@""];
        _index.font = _note.font = [NSFont systemFontOfSize:12];
        _disk.hidden = _diskWhy.hidden = _index.hidden = _note.hidden = YES;
        _banner = [NSTextField wrappingLabelWithString:@""];
        _banner.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];

        // The wire permits 32 rows. Only the list scrolls, keeping notices in view.
        // A text view draws only what is in sight, and the list of locked folders can be hundreds of lines.
        _rows = [MMObservatoryText textViewUsingTextLayoutManager:NO];
        _rows.editable = NO;
        _rows.selectable = YES;
        _rows.drawsBackground = NO;
        _rows.textContainerInset = NSZeroSize;
        _rows.textContainer.lineFragmentPadding = 2;    // in line with the labels above
        _rows.textContainer.widthTracksTextView = YES;
        _rows.verticallyResizable = YES;
        _rows.horizontallyResizable = NO;
        _rows.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
        _rows.autoresizingMask = NSViewWidthSizable;
        _rows.accessibilityLabel = @"Detaljer om disken";
        _scroll = [NSScrollView new];
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = YES;
        _scroll.autohidesScrollers = YES;
        _scroll.documentView = _rows;
        _accessButton = [NSButton buttonWithTitle:@"Gi disktilgang …" target:self action:@selector(openFullDiskAccess:)];
        _accessButton.toolTip = @"Åpne Systeminnstillinger → Personvern og sikkerhet → Full disktilgang";
        [_accessButton sizeToFit];
        _indexButton = [NSButton buttonWithTitle:@"Oppdater indeks" target:self action:@selector(refreshIndex:)];
        _indexButton.toolTip = @"Leser på nytt med git, hdiutil og, hvis PostgreSQL går, psql. Skriver MinMacs’ egen indeks og fjerner ingenting. "
                               @"macOS kan spørre om tilgang til data fra andre apper.";
        _copyButton = [NSButton buttonWithTitle:@"Kopier kommando" target:self action:@selector(copyCommand:)];
        _copyButton.toolTip = @"Kopierer en kommando for Terminal som prøver å måle de låste mappene. Den leser bare, og MinMacs kjører den ikke.";
        for (NSButton *button in @[_indexButton, _copyButton]) [button sizeToFit];
        _accessButton.hidden = _indexButton.hidden = _copyButton.hidden = YES;
        _reviewButton = [NSButton buttonWithTitle:@"Gå gjennom" target:self action:@selector(review:)];
        [_reviewButton sizeToFit];
        _quietButton = [NSButton checkboxWithTitle:@"Hold ro" target:self action:@selector(changeQuiet:)];
        [_quietButton sizeToFit];
        _quietButton.hidden = YES;
        _singleButton = [NSButton buttonWithTitle:@"Enkeltvalg …" target:self action:@selector(choose:)];
        _undoButton = [NSButton buttonWithTitle:@"Angre …" target:self action:@selector(choose:)];
        for (NSButton *button in @[_singleButton, _undoButton]) {
            [button sizeToFit];
            button.hidden = YES;
            [self addSubview:button];
        }
        for (NSView *view in @[_minnie, _title, _summary, _banner, _freeSpace, _disk, _diskWhy, _index,
                               _accessButton, _indexButton, _copyButton, _note, _scroll, _reviewButton, _quietButton])
            [self addSubview:view];
        [self displayCard];
    }
    return self;
}

- (BOOL)presentData:(NSData *)data now:(uint64_t)now monotonicSec:(uint64_t)mono
            reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    BOOL accepted = [_hud presentData:data now:now monotonicSec:mono reclaim:reclaim
                     completedReceipt:completed reduceMotion:reduceMotion];
    [self displayCard];
    return accepted;
}

- (void)displayCard {
    [self applyCard:[[MMObservatoryHUDCard alloc] initWithCard:_hud.card]];
}

- (void)showStatus:(MMObservatoryHUDCard *)card quiet:(BOOL)quiet canToggle:(BOOL)canToggle {
    if (_quietButton.hidden) {
        _reviewButton.title = @"Rydd";
        [_reviewButton sizeToFit];
    }
    _quietButton.hidden = NO;
    _quietButton.state = quiet ? NSControlStateValueOn : NSControlStateValueOff;
    _quietButton.enabled = canToggle;
    [_minnie showMood:MMMinnieResting reduceMotion:YES];
    [self applyCard:card];
}

- (void)showChoices:(NSArray *)choices returns:(NSArray *)returns notice:(NSString *)notice {
    _choices = choices;
    _returns = returns;
    _singleButton.hidden = _undoButton.hidden = NO;
    _singleButton.enabled = choices.count > 0;
    _undoButton.enabled = returns.count > 0;
    if (![_notice isEqual:notice]) {
        _notice = [notice copy];
        [self applyCard:_card];
        [_rows scrollPoint:NSZeroPoint];
    }
    self.needsLayout = YES;
}

- (void)showDisk:(NSString *)line why:(NSString *)why freeBytes:(NSNumber *)freeBytes needsFullDiskAccess:(BOOL)denied {
    if (!line.length) why = nil;
    NSString *space = @"";
    if (!_card.showsPulseSpace && freeBytes && freeBytes.unsignedLongLongValue <= INT64_MAX)
        space = [@"Ledig plass på disken · " stringByAppendingString:MMHUDBytes(freeBytes.longLongValue, NO)];
    if ([_disk.stringValue isEqual:line ?: @""] && [_diskWhy.stringValue isEqual:why ?: @""] &&
        [_freeSpace.stringValue isEqual:space] && _accessButton.hidden == !denied) return;
    _freeSpace.stringValue = space;
    _freeSpace.hidden = !space.length;
    _disk.stringValue = line ?: @"";
    _diskWhy.stringValue = why ?: @"";
    _disk.hidden = !line.length;
    _diskWhy.hidden = !why.length;
    _accessButton.hidden = !denied;
    self.needsLayout = YES;
}

- (void)openFullDiskAccess:(NSButton *)sender {
    if (!sender.hidden && sender.enabled && self.onFullDiskAccess) self.onFullDiskAccess();
}

- (void)showExplanation:(NSArray<NSDictionary *> *)sections command:(NSString *)command note:(NSString *)note {
    BOOL same = _sections == sections || [_sections isEqual:sections] || (!_sections && !sections.count);
    if (same && (_command == command || [_command isEqual:command])) return;
    if (!(_command == command || [_command isEqual:command])) [self say:nil];
    _sections = [sections copy];
    _command = [command copy];
    _commandNote = [note copy];
    _copyButton.hidden = !_command.length;
    [self applyCard:_card];
}

- (void)showIndex:(NSString *)words updating:(BOOL)updating {
    if ([_index.stringValue isEqual:words] && !_indexButton.hidden && _indexButton.enabled == !updating) return;
    _index.stringValue = words;
    _index.hidden = _indexButton.hidden = NO;
    _indexButton.enabled = !updating;
    self.needsLayout = YES;
}

- (void)refreshIndex:(NSButton *)sender {
    if (!sender.hidden && sender.enabled && self.onRefreshIndex) self.onRefreshIndex();
}

- (void)copyCommand:(NSButton *)sender {
    if (sender.hidden || !_command.length || !self.onCopyCommand) return;
    [self say:self.onCopyCommand(_command) ? _commandNote : @"Kommandoen ble ikke kopiert. Prøv igjen."];
}

/// What a press led to, seen under the buttons and heard by a screen reader.
- (void)say:(NSString *)note {
    _note.stringValue = note ?: @"";
    _note.hidden = !note.length;
    self.needsLayout = YES;
    if (note.length) NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: note, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh)});
}

- (void)choose:(NSButton *)sender {
    if (!sender.enabled) return;
    BOOL undo = sender == _undoButton;
    NSMenu *menu = [NSMenu new];
    for (NSDictionary *row in (undo ? _returns : _choices)) {
        NSString *key = row[undo ? @"rid" : @"id"];
        NSString *kind = [row[@"class"] isEqual:@"R"] ? @"Konfigurasjon" :
                         [row[@"rid"] length] ? @"Byggprodukt" : @"Arbeidstre";
        NSString *title = undo ? [NSString stringWithFormat:@"Kvittering · %@", key] :
            [NSString stringWithFormat:@"%@ · %@ · %@", kind, [key substringToIndex:8],
             MMHUDBytes([row[@"bytes"] longLongValue], YES)];
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(chosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = key;
        item.tag = undo;
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds)) inView:sender];
}

- (void)chosen:(NSMenuItem *)sender {
    if (self.onChoice) self.onChoice(sender.representedObject, sender.tag != 0);
}

- (void)changeQuiet:(NSButton *)sender {
    if (sender.enabled && self.onQuiet) self.onQuiet(sender.state == NSControlStateValueOn);
}

- (void)applyCard:(MMObservatoryHUDCard *)card {
    _reviewButton.toolTip = nil;
    _card = card;
    _title.stringValue = _card.title;
    _summary.stringValue = _card.summary;
    _banner.stringValue = _card.banner;
    _banner.hidden = !_card.banner.length;
    [_rows show:[self list]];
    _reviewButton.enabled = _card.reviewEnabled;
    // A fresh inventory can have rows but nothing cleanable and no notice.
    NSString *reason = _card.banner.length ? _card.banner : @"Ingenting å gå gjennom";
    if (!_quietButton.hidden && [_card.banner hasPrefix:@"Målt for "]) reason = @"Ingen kontrollert liste å gå gjennom";
    _reviewButton.toolTip = _reviewButton.accessibilityHelp = _card.reviewEnabled ? nil : reason;
    self.needsLayout = YES;
}

/// The notice, each cause under its own heading, then the card's rows.
- (NSAttributedString *)list {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    NSMutableParagraphStyle *hang = [NSMutableParagraphStyle new];
    hang.headIndent = 12;                                   // a long path goes on under itself
    hang.paragraphSpacing = 2;
    NSDictionary *row = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular],
                          NSForegroundColorAttributeName: NSColor.labelColor};
    NSDictionary *head = @{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
                           NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: hang};
    NSDictionary *line = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular],
                           NSForegroundColorAttributeName: NSColor.labelColor, NSParagraphStyleAttributeName: hang};
    void (^add)(NSString *, NSDictionary *) = ^(NSString *text, NSDictionary *look) {
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:look]];
    };
    if (_notice.length) add([_notice stringByAppendingString:@"\n\n"], row);
    for (NSDictionary *section in _sections) {
        add([section[@"title"] stringByAppendingString:@"\n"], head);
        add([[section[@"lines"] componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"], line);
        add(@"\n", row);
    }
    add([_card.rows componentsJoinedByString:@"\n"], row);
    return out;
}

/// Around the list while the keyboard is in it.
- (void)drawRect:(NSRect)dirtyRect {
    if (!_rows || self.window.firstResponder != _rows) return;
    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(_scroll.frame, -4, -4) xRadius:5 yRadius:5];
    ring.lineWidth = 3;
    [NSColor.keyboardFocusIndicatorColor setStroke];
    [ring stroke];
}

- (void)dealloc {
    _reviewButton.toolTip = nil;
}

- (void)review:(id)sender {
    (void)sender;
    // Recheck the current card even if the action was sent directly.
    [_card requestReview:_review];
}

- (BOOL)isFlipped { return YES; }

- (void)layout {
    [super layout];
    CGFloat inset = 16, width = MAX(0, NSWidth(self.bounds) - 2 * inset);
    _minnie.frameOrigin = NSMakePoint(inset, inset);
    CGFloat textX = NSMaxX(_minnie.frame) + 12, textWidth = MAX(0, width + inset - textX);
    _title.frame = NSMakeRect(textX, inset, textWidth, 22);
    NSSize summary = [_summary.cell cellSizeForBounds:NSMakeRect(0, 0, textWidth, CGFLOAT_MAX)];
    _summary.frame = NSMakeRect(textX, NSMaxY(_title.frame) + 2, textWidth, ceil(summary.height));
    CGFloat y = MAX(NSMaxY(_minnie.frame), NSMaxY(_summary.frame)) + 12;
    for (NSTextField *text in @[_banner, _freeSpace, _disk, _diskWhy, _index]) {
        if (text.hidden) continue;
        CGFloat height = ceil([text.cell cellSizeForBounds:NSMakeRect(0, 0, width, CGFLOAT_MAX)].height);
        text.frame = NSMakeRect(inset, y, width, height);
        y += height + (text == _disk && !_diskWhy.hidden ? 2 : 12);
    }
    CGFloat x = inset, under = y;
    for (NSButton *action in @[_accessButton, _indexButton, _copyButton]) {
        if (action.hidden) continue;
        if (x > inset && x + NSWidth(action.frame) > inset + width) { x = inset; y = under + 6; }
        action.frameOrigin = NSMakePoint(x, y);
        x = NSMaxX(action.frame) + 8;
        under = NSMaxY(action.frame);
    }
    if (x > inset) y = under + 12;
    if (!_note.hidden) {
        CGFloat height = ceil([_note.cell cellSizeForBounds:NSMakeRect(0, 0, width, CGFLOAT_MAX)].height);
        _note.frame = NSMakeRect(inset, y, width, height);
        y += height + 12;
    }

    NSSize button = _reviewButton.frame.size;
    _reviewButton.frameOrigin = NSMakePoint(inset + width - button.width, NSHeight(self.bounds) - inset - button.height);
    _quietButton.frameOrigin = NSMakePoint(inset, NSMidY(_reviewButton.frame) - NSHeight(_quietButton.frame) / 2);
    CGFloat bottom = NSMinY(_reviewButton.frame);
    if (!_singleButton.hidden) {
        bottom -= NSHeight(_singleButton.frame) + 6;
        _singleButton.frameOrigin = NSMakePoint(inset, bottom);
        _undoButton.frameOrigin = NSMakePoint(inset + width - NSWidth(_undoButton.frame), bottom);
    }
    _scroll.frame = NSMakeRect(inset, y, width, MAX(0, bottom - y - 8));
    CGFloat listWidth = _scroll.contentSize.width;
    if (NSWidth(_rows.frame) != listWidth) _rows.frameSize = NSMakeSize(listWidth, NSHeight(_rows.frame));
    _rows.minSize = NSMakeSize(listWidth, 0);
    [_rows sizeToFit];
}

@end
