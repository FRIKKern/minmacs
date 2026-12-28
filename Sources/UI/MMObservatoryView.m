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
    [lines addObject:[NSString stringWithFormat:@"Diskindeks · %@%@", when,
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

@implementation MMObservatoryView {
    MMObservatoryHUD *_hud;
    MMMinnieView *_minnie;
    NSTextField *_title, *_summary, *_freeSpace, *_disk, *_diskWhy, *_banner, *_rows;
    NSScrollView *_scroll;
    NSButton *_accessButton, *_reviewButton, *_quietButton, *_singleButton, *_undoButton;
    NSArray<NSDictionary *> *_choices, *_returns;
    NSString *_notice;
    void (^_review)(void);
}

- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, MMHUDZoomSize.width, 400)])) {
        _review = [review copy];
        _minnie = [[MMMinnieView alloc] initWithFrame:(NSRect){NSZeroPoint, MMMinnieDockSlot.size}];
        _hud = [[MMObservatoryHUD alloc] initWithHost:host minnie:_minnie];
        _title = [NSTextField labelWithString:@""];
        _title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
        _summary = [NSTextField wrappingLabelWithString:@""];
        _summary.textColor = NSColor.secondaryLabelColor;
        _freeSpace = [NSTextField labelWithString:@""];
        _freeSpace.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _freeSpace.hidden = YES;
        _disk = [NSTextField wrappingLabelWithString:@""];
        _disk.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _diskWhy = [NSTextField wrappingLabelWithString:@""];
        _diskWhy.font = [NSFont systemFontOfSize:12];
        _diskWhy.textColor = NSColor.secondaryLabelColor;
        _disk.hidden = _diskWhy.hidden = YES;
        _banner = [NSTextField wrappingLabelWithString:@""];
        _banner.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];

        // The wire permits 32 rows. Only the list scrolls, keeping notices in view.
        _rows = [NSTextField wrappingLabelWithString:@""];
        _rows.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
        _scroll = [NSScrollView new];
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = YES;
        _scroll.autohidesScrollers = YES;
        _scroll.documentView = _rows;
        _accessButton = [NSButton buttonWithTitle:@"Åpne Full disktilgang" target:self action:@selector(openFullDiskAccess:)];
        _accessButton.toolTip = @"Åpne Systeminnstillinger → Personvern og sikkerhet → Full disktilgang";
        [_accessButton sizeToFit];
        _accessButton.hidden = YES;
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
        for (NSView *view in @[_minnie, _title, _summary, _banner, _freeSpace, _disk, _diskWhy,
                               _accessButton, _scroll, _reviewButton, _quietButton])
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
    NSString *lines = [_card.rows componentsJoinedByString:@"\n"];
    if (_notice.length) lines = [NSString stringWithFormat:@"%@\n\n%@", _notice, lines];
    if (![_rows.stringValue isEqual:lines]) _rows.stringValue = lines;
    _reviewButton.enabled = _card.reviewEnabled;
    // A fresh inventory can have rows but nothing cleanable and no notice.
    NSString *reason = _card.banner.length ? _card.banner : @"Ingenting å gå gjennom";
    if (!_quietButton.hidden && [_card.banner hasPrefix:@"Målt for "]) reason = @"Ingen kontrollert liste å gå gjennom";
    _reviewButton.toolTip = _reviewButton.accessibilityHelp = _card.reviewEnabled ? nil : reason;
    self.needsLayout = YES;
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
    for (NSTextField *text in @[_banner, _freeSpace, _disk, _diskWhy]) {
        if (text.hidden) continue;
        CGFloat height = ceil([text.cell cellSizeForBounds:NSMakeRect(0, 0, width, CGFLOAT_MAX)].height);
        text.frame = NSMakeRect(inset, y, width, height);
        y += height + (text == _disk && !_diskWhy.hidden ? 2 : 12);
    }
    if (!_accessButton.hidden) {
        _accessButton.frameOrigin = NSMakePoint(inset, y);
        y = NSMaxY(_accessButton.frame) + 12;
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
    NSSize size = [_rows.cell cellSizeForBounds:NSMakeRect(0, 0, listWidth, CGFLOAT_MAX)];
    _rows.frame = NSMakeRect(0, 0, listWidth, ceil(size.height));
}

@end
