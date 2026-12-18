#import "MMObservatoryView.h"

@implementation MMObservatoryHUDCard

- (instancetype)initWithCard:(MMObservatoryCard *)card {
    if ((self = [super init])) {
        _title = card.phaseLabel;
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

- (void)requestReview:(void (^)(void))review {
    if (self.reviewEnabled) review();
}

@end

@implementation MMObservatoryView {
    MMObservatoryHUD *_hud;
    MMMinnieView *_minnie;
    NSTextField *_title, *_summary, *_banner, *_rows;
    NSScrollView *_scroll;
    NSButton *_reviewButton;
    void (^_review)(void);
}

- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, MMHUDZoomSize.width, 264)])) {
        _review = [review copy];
        _minnie = [[MMMinnieView alloc] initWithFrame:(NSRect){NSZeroPoint, MMMinnieDockSlot.size}];
        _hud = [[MMObservatoryHUD alloc] initWithHost:host minnie:_minnie];
        _title = [NSTextField labelWithString:@""];
        _title.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
        _summary = [NSTextField wrappingLabelWithString:@""];
        _summary.textColor = NSColor.secondaryLabelColor;
        _banner = [NSTextField labelWithString:@""];
        _banner.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];

        // The wire permits 32 rows. Only the list scrolls, keeping notices in view.
        _rows = [NSTextField wrappingLabelWithString:@""];
        _rows.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
        _scroll = [NSScrollView new];
        _scroll.drawsBackground = NO;
        _scroll.hasVerticalScroller = YES;
        _scroll.autohidesScrollers = YES;
        _scroll.documentView = _rows;
        _reviewButton = [NSButton buttonWithTitle:@"Gå gjennom" target:self action:@selector(review:)];
        [_reviewButton sizeToFit];
        for (NSView *view in @[_minnie, _title, _summary, _banner, _scroll, _reviewButton])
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
    _card = [[MMObservatoryHUDCard alloc] initWithCard:_hud.card];
    _title.stringValue = _card.title;
    _summary.stringValue = _card.summary;
    _banner.stringValue = _card.banner;
    _banner.hidden = !_card.banner.length;
    NSString *lines = [_card.rows componentsJoinedByString:@"\n"];
    if (![_rows.stringValue isEqual:lines]) _rows.stringValue = lines;
    _reviewButton.enabled = _card.reviewEnabled;
    // A fresh inventory can have rows but nothing cleanable and no notice.
    NSString *reason = _card.banner.length ? _card.banner : @"Ingenting å gå gjennom";
    _reviewButton.toolTip = _reviewButton.accessibilityHelp = _card.reviewEnabled ? nil : reason;
    self.needsLayout = YES;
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
    _banner.frame = NSMakeRect(inset, y, width, 20);
    if (!_banner.hidden) y += 28;

    NSSize button = _reviewButton.frame.size;
    _reviewButton.frameOrigin = NSMakePoint(inset + width - button.width, NSHeight(self.bounds) - inset - button.height);
    _scroll.frame = NSMakeRect(inset, y, width, MAX(0, NSMinY(_reviewButton.frame) - y - 8));
    CGFloat listWidth = _scroll.contentSize.width;
    NSSize size = [_rows.cell cellSizeForBounds:NSMakeRect(0, 0, listWidth, CGFLOAT_MAX)];
    _rows.frame = NSMakeRect(0, 0, listWidth, ceil(size.height));
}

@end
