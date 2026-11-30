// The middle of the window: a strip with memory in use and disk free over the last hour or the last 7 days, small,
// MMWindowStrip.m, the log under it and Ask MinMacs at its foot, MMWindowAsk.m, whose answer stands in the log's
// place. Or the story of the row the pointer rests on, over all of it but the field.
#import "UI/Window/MMWindowParts.h"
#import "UI/MMFormat.h"

static const CGFloat kStrip = MMWindowStripHeight;   // the strip, from the middle's top to the hairline under it

static const CGFloat kPullButton = 24;               // the Open pull request press, high

@implementation MMWindowMiddleView {
    NSString *_storyKey;                             // the row whose story was last told to onStory
    NSMutableArray<MMWindowButton *> *_presses;       // the story's Go to and its links, placePresses
    NSTrackingArea *_tracking;                       // the pointer coming onto the middle and leaving it
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _logView = [[MMWindowLogView alloc] initWithFrame:[self logFrame]];
        [self addSubview:_logView];
        _pullButton = [MMWindowButton kind:MMWindowButtonOutline title:MMWindowOpenPull target:self action:@selector(pressPull:)];
        _pullButton.hidden = YES;
        [self addSubview:_pullButton];
        [self makeStripPresses];
        _answerView = [MMWindowAnswerView new]; _askBar = [MMWindowAskBar new]; [self makeAsk];
    }
    return self;
}

- (CGFloat)stripHeight { return kStrip; }
- (NSRect)logFrame { return NSMakeRect(0, kStrip + 1, self.bounds.size.width, MAX(self.bounds.size.height - kStrip - 1 - MMWindowAskBand, 0)); }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; _logView.frame = [self logFrame]; [self placeAsk]; [self placePull]; [self placePresses]; [self placeStripPresses]; }

- (void)setModel:(MMWindowModel *)model {
    _model = model; _logView.log = model.log; [self showAnswer];
    // Ask uses Claude, on unless the model's switch says off: the field's help promises Claude only while it is on.
    BOOL claude = YES;
    for (MMWindowSwitch *s in model.settings.switches) if ([s.switchID isEqualToString:@"askclaude"]) claude = s.on;
    _askBar.asksClaude = claude; [self placePull]; self.needsDisplay = YES; [self placePresses];
    [self takeStripWeek:model.stripWeek];
}
- (void)setMemoryHour:(MMWindowHour *)h { _memoryHour = h; self.needsDisplay = YES; }
- (void)setDiskHour:(MMWindowHour *)h { _diskHour = h; self.needsDisplay = YES; }
- (void)setRow:(MMWindowRow *)row {
    if (_row == row) return;
    _row = row;
    // A row's story stands over the whole middle, so the log and an answer are away while it shows.
    [self showAnswer];
    [self placePull];
    [self placeStripPresses];
    self.needsDisplay = YES;
    [self placePresses];
    // Told once a row, not at every model: a new model of the same row is the same story.
    NSString *key = row.key.length ? row.key : nil;
    if (key == _storyKey || [key isEqualToString:_storyKey]) return;
    _storyKey = [key copy];
    if (self.onStory) self.onStory(key);
}

/// The press opens the pull request's page in the default browser. Only a web address the model holds.
- (void)pressPull:(id)sender {
    NSURL *url = self.row.pull.opens ? [NSURL URLWithString:self.row.pull.url] : nil; if ([url.scheme isEqualToString:@"https"]) [NSWorkspace.sharedWorkspace openURL:url];
}

/// A press on the middle keeps the active row: its story is what the person reads there. Only the log's own presses
/// take a press here. The pointer on the middle keeps the story that shows: the window hears when it comes and goes.
- (void)mouseDown:(NSEvent *)e {}
- (void)updateTrackingAreas {
    [super updateTrackingAreas]; if (_tracking) [self removeTrackingArea:_tracking];
    [self addTrackingArea:_tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { if (self.onPointer) self.onPointer(YES); }
- (void)mouseExited:(NSEvent *)e { [self pointStripAt:NSMakePoint(-1, -1)]; if (self.onPointer) self.onPointer(NO); }
/// The pointer over the strip shows the reading under it: a redraw of the strip, nothing read.
- (void)mouseMoved:(NSEvent *)e { [self pointStripAt:[self convertPoint:e.locationInWindow fromView:nil]]; }

- (void)drawRect:(NSRect)dirty {
    MMWindowCrisp();
    if (self.row) { [self drawStory:self.row]; return; }
    [self drawStrips];
    [[NSColor colorWithWhite:1 alpha:MMWindowContrast() ? 0.3 : 0.07] setFill];
    NSRectFillUsingOperation(NSMakeRect(14, kStrip, self.bounds.size.width - 28, 1), NSCompositingOperationSourceOver);
}

/// How long ago the minute at this index was, as an end of a line says it. The newest minute is "now".
NSString *MMWindowAgo(NSInteger index, NSInteger count) {
    NSInteger minutes = count - 1 - index;
    if (minutes <= 0) return @"now";
    if (minutes >= 59) return @"an hour ago";
    return [NSString stringWithFormat:@"%ld min ago", (long)minutes];
}

#pragma mark A row's story

static NSString *GroupKey(MMWindowKind kind) {
    switch (kind) {
        case MMWindowServer: return @"servers";
        case MMWindowAgent: return @"agents";
        case MMWindowApp: case MMWindowHelper: case MMWindowTabs: return @"apps";
        case MMWindowWorktree: return @"worktrees";
        case MMWindowCache: return @"caches";
        case MMWindowSystem: return @"rest";
    }
    return @"";
}

- (MMWindowGroup *)groupOf:(MMWindowRow *)row {
    for (NSArray<MMWindowGroup *> *side in @[self.model.memoryGroups ?: @[], self.model.diskGroups ?: @[]])
        for (MMWindowGroup *g in side) if ([g.rows containsObject:row]) return g;
    return nil;
}

/// Under the name: the group it is listed in, and its quiet word.
- (NSString *)subOf:(MMWindowRow *)row {
    NSString *sub = [self groupOf:row].title ?: @"";
    NSString *state = row.stateInFull ?: row.state;
    if (state.length) sub = sub.length ? [NSString stringWithFormat:@"%@ · %@", sub, state] : state;
    return sub;
}

/// How much lower than one line each the name and the line under it reach, so everything under them moves down.
- (CGFloat)headMore:(MMWindowRow *)row {
    CGFloat w = self.bounds.size.width - 28, nameRoom = w - 46 - 72;
    NSInteger nameLines = (NSInteger)MMWindowLines(row.shownName, 15, NSFontWeightSemibold, nameRoom).count;
    CGFloat nameHeight = MMWindowLineHeight(15) * nameLines, subHeight = MMWindowBlockHeight([self subOf:row], 11.5, 11.5, NSFontWeightRegular, nameRoom);
    return nameHeight + subHeight - MMWindowLineHeight(15) - MMWindowLineHeight(11.5);
}

static NSParagraphStyle *Wrapping(void) {
    NSMutableParagraphStyle *wrap = [NSMutableParagraphStyle new];
    wrap.lineBreakMode = NSLineBreakByWordWrapping;
    return wrap;
}

/// The one line: the lead in bold and the sentence after it, in the color of what it says, and how high it stands.
static NSAttributedString *FateLine(MMWindowFate *fate, NSColor *ink, CGFloat width, CGFloat *height) {
    NSMutableAttributedString *line = [NSMutableAttributedString new];
    if (fate.lead.length) [line appendAttributedString:MMWindowText(fate.note.length ? [fate.lead stringByAppendingString:@" "] : fate.lead, 12, NSFontWeightSemibold, ink)];
    if (fate.note.length) [line appendAttributedString:MMWindowText(fate.note, 12, NSFontWeightRegular, ink)];
    [line addAttribute:NSParagraphStyleAttributeName value:Wrapping() range:NSMakeRange(0, line.length)];
    if (height) *height = MAX(ceil([line boundingRectWithSize:NSMakeSize(width, 200) options:NSStringDrawingUsesLineFragmentOrigin].size.height), 15);
    return line;
}

/// Where the part under the numbers starts: the fate line, then a worktree's pull request.
- (CGFloat)afterNumbers:(MMWindowRow *)row { return 72 + [self headMore:row] + 66; }

/// Where a worktree's pull request starts: under the fate line, or in its place when there is none.
- (CGFloat)pullTop:(MMWindowRow *)row {
    CGFloat y = [self afterNumbers:row], h = 0, w = self.bounds.size.width - 28;
    if (row.fate) { FateLine(row.fate, NSColor.whiteColor, w - 19, &h); y += h + 9; }
    return y;
}

/// The pull request's part of the story, DESIGN rule 2: its line, its title and, when it has a page, the press under
/// them. Drawn when draw is YES; either way it says how high it is and where the press goes.
static CGFloat PullBlock(MMWindowPull *pull, CGFloat x, CGFloat y, CGFloat w, BOOL draw, NSRect *press) {
    NSColor *text = MMWindowColor(MMWindowInkText), *t2 = MMWindowColor(MMWindowInkText2), *t3 = MMWindowColor(MMWindowInkText3);
    CGFloat at = y;
    BOOL found = pull.known == MMWindowPullFound && pull.number > 0;
    NSString *line = pull.line;
    NSColor *ink = found ? text : pull.known == MMWindowPullLooking ? t3 : t2;
    NSFontWeight weight = found ? NSFontWeightSemibold : NSFontWeightRegular;
    at += draw ? MMWindowDrawBlock(line, 12, 10, weight, ink, x, at, w, -1, -1, 0) : MMWindowBlockHeight(line, 12, 10, weight, w);
    if (found && pull.title.length) {
        at += 2;
        at += draw ? MMWindowDrawBlock(pull.title, 12.5, 10, NSFontWeightRegular, t2, x, at, w, -1, -1, 0) : MMWindowBlockHeight(pull.title, 12.5, 10, NSFontWeightRegular, w);
    }
    // Its milestone as a fact row, label left and the title beside it, in the facts' own column and type.
    if (found && pull.milestone.length) {
        CGFloat column = MIN(MAX(MMWindowWidth(MMWindowText(@"Milestone", 12, NSFontWeightRegular, t2)) + 16, 100), 150);
        at += 6;
        CGFloat h = draw ? MMWindowDrawBlock(pull.milestone, 12.5, 10, NSFontWeightRegular, text, x + column, at, w - column, -1, -1, 0)
                         : MMWindowBlockHeight(pull.milestone, 12.5, 10, NSFontWeightRegular, w - column);
        if (draw) MMWindowDrawBlock(@"Milestone", 12, 12, NSFontWeightRegular, t2, x, at, column, -1, -1, 0);
        at += MAX(h, 16);
    }
    if (pull.opens) {
        CGFloat bw = ceil(MMWindowWidth(MMWindowText(MMWindowOpenPull, 12, NSFontWeightRegular, text))) + 28;
        at += 8;
        if (press) *press = NSMakeRect(x, at, bw, kPullButton);
        at += kPullButton;
    } else if (press) *press = NSZeroRect;
    return at - y;
}

/// The press stands under the pull request's title, where drawStory draws the part, and only while it shows whole.
- (void)placePull {
    MMWindowRow *row = self.row;
    NSRect press = NSZeroRect;
    if (row.pull.opens) {
        CGFloat w = self.bounds.size.width - 28;
        PullBlock(row.pull, 14, [self pullTop:row], w, NO, &press);
        if (NSMaxY(press) > [self storyBottom]) press = NSZeroRect;
    }
    BOOL shows = !NSIsEmptyRect(press);
    if (!shows && self.window.firstResponder == _pullButton) [self.window makeFirstResponder:self.window.contentView];
    _pullButton.hidden = !shows;
    if (shows) _pullButton.frame = press;
    _pullButton.toolTip = shows ? row.pull.url : nil;
    _pullButton.accessibilityLabel = shows ? [NSString stringWithFormat:@"%@, #%ld", MMWindowOpenPull, (long)row.pull.number] : MMWindowOpenPull;
}

static const CGFloat kGoPad = 8, kGoHigh = 18, kGoGap = 8;

/// The width of the Go to press beside where an agent runs.
static CGFloat GoWidth(void) { return ceil(MMWindowWidth(MMWindowText(@"Go to", 10.5, NSFontWeightSemibold, NSColor.whiteColor))) + 2 * kGoPad; }

/// The fact beside which the Go to press stands: where the agent runs.
static BOOL HoldsGo(MMWindowRow *row, MMWindowFact *f) { return row.goTo.length && [f.label isEqualToString:@"Runs in"]; }

/// Where the story's facts start: under its one line and a worktree's pull request, the same sums drawStory: makes.
- (CGFloat)factsTop:(MMWindowRow *)row {
    CGFloat y = [self pullTop:row], w = self.bounds.size.width - 28;
    if (row.pull) {
        CGFloat need = PullBlock(row.pull, 14, y, w, NO, NULL);
        if (y + need <= [self storyBottom]) y += need + 12;
    }
    return y;
}

/// The label column of the facts, and one fact's value with the room it has and its height.
static CGFloat FactColumn(NSArray<MMWindowFact *> *facts) {
    CGFloat column = 0;
    for (MMWindowFact *f in facts) column = MAX(column, MMWindowWidth(MMWindowText(f.label, 12, NSFontWeightRegular, NSColor.whiteColor)));
    return MIN(MAX(column + 16, 100), 150);
}

- (NSAttributedString *)value:(MMWindowFact *)f {
    NSMutableParagraphStyle *wrap = [NSMutableParagraphStyle new];
    wrap.lineBreakMode = NSLineBreakByWordWrapping;
    // A fact that names another row is a press to it, in the color of that row's group. In Increase Contrast color
    // alone does not mark it, so it is underlined too; an underline keeps the measured size, so the frames hold.
    MMWindowRow *to = f.link ? [self.model row:f.link] : nil;
    NSColor *ink = to ? MMWindowGroupColor(GroupKey(to.kind)) : MMWindowColor(MMWindowInkText);
    NSMutableDictionary *look = [@{NSFontAttributeName: MMWindowFont(12.5, to ? NSFontWeightMedium : NSFontWeightRegular),
                                   NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: wrap} mutableCopy];
    if (to && MMWindowContrast()) look[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    return [[NSAttributedString alloc] initWithString:f.value ?: @"" attributes:look];
}

static CGFloat ValueRoom(MMWindowRow *row, MMWindowFact *f, CGFloat w, CGFloat column) { return w - column - (HoldsGo(row, f) ? GoWidth() + kGoGap : 0); }

/// What the story's small ring shows, in the dock's words for a pointed row: "1.2 GB of 42.4 GB memory in use", or
/// the disk's. Nil when the row holds no size to share, and then the ring says nothing more than the numbers do.
static NSString *RingWords(MMWindowModel *model, MMWindowRow *row) {
    MMWindowRing *ring = model.ring;
    if (!ring || !row.showsSize || row.sizeWord) return nil;
    BOOL disk = row.kind == MMWindowWorktree || row.kind == MMWindowCache;
    uint64_t used = disk ? (ring.diskTotal > ring.diskFree ? ring.diskTotal - ring.diskFree : 0) : ring.memoryUsed;
    return [NSString stringWithFormat:@"%@ of %@ %@ in use", MMWindowBytes(row.bytes, disk), MMWindowBytes(used, disk), disk ? @"disk" : @"memory"];
}

/// Where drawStory draws the small ring: 62 points across at the head's right.
static NSRect RingRect(CGFloat x, CGFloat w) { return NSMakeRect(x + w - 62, 6, 62, 62); }

/// The presses of a story: Go to beside where an agent runs, and each fact that names another row. Real buttons, so
/// Tab, Space and VoiceOver reach them. Placed with the same sums the story is drawn with, for the facts that show.
- (void)placePresses {
    for (NSView *b in _presses) {
        if (self.window.firstResponder == b) {
            NSView *top = self;
            while (top.superview) top = top.superview;
            [self.window makeFirstResponder:top];
        }
        [b removeFromSuperview];
    }
    _presses = [NSMutableArray new];
    MMWindowRow *row = self.row;
    [self removeAllToolTips];
    if (!row) [self placeStripTips];
    if (!row || !self.model) return;
    CGFloat x = 14, w = self.bounds.size.width - 28, bottom = [self storyBottom], y = [self factsTop:row];
    NSArray<MMWindowFact *> *facts = row.storyFacts;
    CGFloat column = FactColumn(facts);
    for (MMWindowFact *f in facts) {
        CGFloat room = ValueRoom(row, f, w, column);
        NSRect need = [[self value:f] boundingRectWithSize:NSMakeSize(room, 400) options:NSStringDrawingUsesLineFragmentOrigin];
        CGFloat h = MAX(ceil(need.size.height), 16);
        if (y + h > bottom) break;
        if (HoldsGo(row, f)) {
            MMWindowButton *go = [MMWindowButton kind:MMWindowButtonLink title:@"Go to" target:self action:@selector(pressGo:)];
            go.identifier = row.key;
            go.frame = NSMakeRect(x + w - GoWidth(), round(y + 8 - kGoHigh / 2), GoWidth(), kGoHigh);
            go.accessibilityLabel = [@"Go to " stringByAppendingString:row.goTo];
            go.toolTip = go.accessibilityHelp = [NSString stringWithFormat:@"Brings %@ forward, where this agent runs.", row.goTo];
            [self addSubview:go]; [_presses addObject:go];
        }
        if (f.link && [self.model row:f.link]) {
            MMWindowButton *link = [MMWindowButton kind:MMWindowButtonClear title:f.value target:self action:@selector(pressLink:)];
            link.identifier = f.link;
            link.frame = NSMakeRect(x + column, y, MIN(ceil(need.size.width) + 2, room), h);
            link.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", f.label, f.value];
            link.toolTip = link.accessibilityHelp = [NSString stringWithFormat:@"Shows this %@ in its list.", f.label.lowercaseString];
            [self addSubview:link]; [_presses addObject:link];
        }
        y += h + 6;
    }
    // A category's process lines carry their details as tooltips, laid with the sums its drawing uses.
    if (row.kind == MMWindowSystem) [self placeRestTips:row from:y];
    // The ring's tooltip after placeRestTips, which clears every tooltip: what share of the Mac the row holds.
    NSString *ringWords = RingWords(self.model, row);
    if (ringWords) [self addToolTipRect:RingRect(x, w) owner:ringWords userData:NULL];
    if (self.window) [self.window recalculateKeyViewLoop];
}

- (NSArray<MMWindowButton *> *)storyPresses { return [_presses copy] ?: @[]; }
- (void)pressGo:(MMWindowButton *)b { if (b.identifier.length && self.onGoTo) self.onGoTo(b.identifier); }
- (void)pressLink:(MMWindowButton *)b { if (b.identifier.length && self.onLink) self.onLink(b.identifier); }

/// A row's story, 195-a's: its icon, name and group with the Mac's ring small beside them; its number large, CPU and
/// its own hour; the one line on whether it stays, goes or asks; a worktree's pull request; its facts; and, for a row that
/// stands for several, its biggest members.
- (void)drawStory:(MMWindowRow *)row {
    NSColor *text = MMWindowColor(MMWindowInkText), *t2 = MMWindowColor(MMWindowInkText2), *t3 = MMWindowColor(MMWindowInkText3);
    CGFloat x = 14, w = self.bounds.size.width - 28, bottom = [self storyBottom];
    BOOL disk = row.kind == MMWindowWorktree || row.kind == MMWindowCache;
    NSColor *backing = [NSColor colorWithSRGBRed:0.12 green:0.115 blue:0.16 alpha:1];

    // The whole name, on as many lines as it needs. Everything under it moves down by those lines.
    NSString *name = row.shownName;
    CGFloat nameLeft = x + 46, nameRoom = w - 46 - 72;
    NSInteger nameLines = (NSInteger)MMWindowLines(name, 15, NSFontWeightSemibold, nameRoom).count;
    NSString *sub = [self subOf:row];
    CGFloat nameHeight = MMWindowLineHeight(15) * nameLines;
    CGFloat more = [self headMore:row];
    MMWindowDrawIcon(row, NSMakeRect(x, 21, 28, 28), backing);
    MMWindowDrawBlock(name, 15, 15, NSFontWeightSemibold, text, nameLeft, 17, nameRoom, -1, -1, 0);
    MMWindowDrawBlock(sub, 11.5, 11.5, NSFontWeightRegular, t2, nameLeft, 17 + nameHeight + 0.5, nameRoom, -1, -1, 0);
    // The Mac's ring, small, with this row's arc lit: its share at a glance.
    MMWindowDrawRing(self.model, NSMakePoint(x + w - 31, 37), YES, row, NO);

    // The numbers: memory or disk, CPU when known, and the row's own hour to the right.
    CGFloat top = 72 + more, at = x;
    // Tabs that hold no bytes of their own show their count where the size would stand.
    // A size not measured yet is said in words, smaller and quieter than a number.
    NSAttributedString *big = row.sizeWord ? MMWindowText(MMWindowNotMeasured, 15, NSFontWeightRegular, t2)
                            : row.showsSize ? MMWindowNumber(row.bytes, disk, 24, NSFontWeightMedium, text, 12)
                                            : MMWindowText(@(row.tabs).stringValue, 24, NSFontWeightMedium, text);
    MMWindowDraw(MMWindowText(row.kind == MMWindowTabs && !row.showsSize ? @"Tabs" : disk ? @"Disk" : @"Memory", 11, NSFontWeightRegular, t2), at, top + 7, -1);
    MMWindowDraw(big, at, top + 28, -1);
    at += MAX(MMWindowWidth(big), 44) + 20;
    if (row.cpuPercent >= 0) {
        MMWindowDraw(MMWindowText(@"CPU", 11, NSFontWeightRegular, t2), at, top + 7, -1);
        NSAttributedString *c = MMWindowJoin(@[MMWindowText(MMWindowCPU(row.cpuPercent) ?: @"0", 24, NSFontWeightMedium, text), MMWindowText([MMWindowThin stringByAppendingString:@"%"], 12, NSFontWeightRegular, t2)]);
        MMWindowDraw(c, at, top + 28, -1);
        at += MAX(MMWindowWidth(c), 44) + 20;
    }
    NSInteger a, b;
    if (MMWindowHourSpan(row.hour, &a, &b, NULL) && x + w - at >= 90) {
        NSColor *ink = MMWindowColor(disk ? MMWindowInkDisk : MMWindowInkMemory);
        MMWindowDraw(MMWindowText(@"Its last hour", 11, NSFontWeightRegular, t2), at, top + 7, -1);
        MMWindowDrawHour(row.hour, NSMakeRect(at, top + 16, x + w - at, 28), ink, MMWindowHourStory);
        // Where the line began, under it, when it fits on its one line at 10 points or more. A detail: left out when it does not.
        NSString *began = [NSString stringWithFormat:@"%@, %@", MMWindowAgo(a, (NSInteger)row.hour.count), MMWindowBytes([row.hour[a] unsignedLongLongValue], disk)];
        if (MMWindowLines(began, 10, NSFontWeightRegular, x + w - at).count == 1) MMWindowDrawBlock(began, 10.5, 10, NSFontWeightRegular, t3, at, top + 44, x + w - at, -1, -1, 14);
    }
    CGFloat y = top + 66;

    // The one line: a mark, the lead in bold and the sentence after it, in the color of what it says.
    MMWindowFate *fate = row.fate;
    if (fate) {
        NSColor *ink = fate.kind == MMWindowFateAsks ? NSColor.whiteColor : fate.kind == MMWindowFateGoes ? MMWindowColor(MMWindowInkFix) : MMWindowGroupColor(GroupKey(row.kind));
        CGFloat h = 0;
        NSAttributedString *line = FateLine(fate, ink, w - 19, &h);
        NSRect mark = NSMakeRect(x, y + 2, 12, 12);
        if (fate.kind == MMWindowFateAsks) MMWindowDrawDiamond(mark, ink);
        else if (fate.kind == MMWindowFateGoes) {
            NSBezierPath *tri = [NSBezierPath bezierPath];
            [tri moveToPoint:NSMakePoint(x + 1.8, y + 5)]; [tri lineToPoint:NSMakePoint(x + 10.2, y + 5)]; [tri lineToPoint:NSMakePoint(x + 6, y + 11.6)]; [tri closePath];
            [ink setFill]; [tri fill];
        } else { [ink setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x + 2.4, y + 4.4, 7.2, 7.2)] fill]; }
        MMWindowDrawIn(line, NSMakeRect(x + 19, y, w - 19, h));
        y += h + 9;
    }

    // A worktree's pull request, as the person's gh told it: its line, its title and the press, under a hairline.
    // While gh is asked it says so on one line, and the answer takes its place.
    if (row.pull) {
        CGFloat need = PullBlock(row.pull, x, y, w, NO, NULL);
        if (y + need <= bottom) { y += PullBlock(row.pull, x, y, w, YES, NULL) + 12; }
    }

    // The facts, labels in one column. A long value wraps and is never cut. Where an agent runs has its Go to press
    // at the right, and a fact that names another row is a press to it: placePresses lays both with these sums.
    NSArray<MMWindowFact *> *facts = row.storyFacts;
    CGFloat column = FactColumn(facts);
    for (MMWindowFact *f in facts) {
        NSAttributedString *value = [self value:f];
        CGFloat room = ValueRoom(row, f, w, column);
        NSRect need = [value boundingRectWithSize:NSMakeSize(room, 400) options:NSStringDrawingUsesLineFragmentOrigin];
        CGFloat h = MAX(ceil(need.size.height), 16);
        if (y + h > bottom) return;
        MMWindowDraw(MMWindowText(f.label, 12, NSFontWeightRegular, t2), x, y + 8, -1);
        MMWindowDrawIn(value, NSMakeRect(x + column, y, room, h));
        y += h + 6;
    }

    // A row that stands for several lists its biggest members under a hairline, DESIGN rule 16: what it holds is what
    // the person wants to see. A row's place among the others of its group is not told: it said nothing worth reading.
    // A category of the rest of the memory lists its processes, MMWindowMiddleRest.m.
    if (row.kind == MMWindowSystem && row.members.count) [self drawRest:row from:y];
    else if (row.members.count) [self drawMembers:row from:y in:NSMakeRect(x, 0, w, bottom) disk:disk];
}

/// What tells a member from the others: its name, or, where every member has the row's own name, as the scratch of
/// one session has, the project or session it is for, then its folder's name.
static NSString *MemberName(MMWindowRow *m, MMWindowRow *row) {
    if (![m.shownName isEqualToString:row.name]) return m.shownName;
    for (NSString *label in @[@"Project", @"Folder"])
        for (MMWindowFact *f in m.facts) if ([f.label isEqualToString:label] && f.value.length) return [label isEqualToString:@"Folder"] ? f.value.lastPathComponent : f.value;
    return m.shownName;
}

/// The biggest members of a row that stands for several, five at most and as many as fit whole under y: each line's
/// name, its size or nil, its height and the room its name has. outer counts the members not inside another.
static NSArray<NSArray *> *MemberLines(MMWindowRow *row, CGFloat y, CGFloat w, CGFloat bottom, BOOL disk, NSInteger *outer) {
    NSColor *t2 = MMWindowColor(MMWindowInkText2);
    NSMutableArray<NSArray *> *lines = [NSMutableArray new];   // name, size, height, room
    *outer = 0;
    if (y + 12 + 26 + 21 > bottom) return lines;
    CGFloat at = y + 6 + 28;
    for (MMWindowRow *m in row.members) if (!m.kin.within) (*outer)++;
    for (MMWindowRow *m in row.members) {
        // A member inside another is part of that one: it is not listed beside it.
        if (m.kin.within) continue;
        NSString *name = m.state.length ? [NSString stringWithFormat:@"%@ · %@", MemberName(m, row), m.state] : MemberName(m, row);
        NSAttributedString *size = m.showsSize ? MMWindowText(MMWindowBytes(m.bytes, disk), 11.5, NSFontWeightRegular, t2)
                                 : m.sizeWord ? MMWindowText(m.sizeWord, 11.5, NSFontWeightRegular, t2) : nil;
        CGFloat room = w - (size ? MMWindowWidth(size) + 12 : 0), h = MAX(21, MMWindowBlockHeight(name, 12.5, 12.5, NSFontWeightRegular, room) + 4);
        if (lines.count >= 5 || at + h > bottom) break;
        [lines addObject:@[name, size ?: (id)NSNull.null, @(h), @(room)]];
        at += h;
    }
    return lines;
}

/// The biggest members of a row that stands for several, as MemberLines lays them, under a line that says how many
/// of how many they are.
- (void)drawMembers:(MMWindowRow *)row from:(CGFloat)y in:(NSRect)r disk:(BOOL)disk {
    NSColor *text = MMWindowColor(MMWindowInkText), *t2 = MMWindowColor(MMWindowInkText2);
    CGFloat x = r.origin.x, w = r.size.width;
    NSInteger outer = 0;
    NSArray<NSArray *> *lines = MemberLines(row, y, w, NSMaxY(r), disk, &outer);
    if (!lines.count) return;
    y += 6;
    [[NSColor colorWithWhite:1 alpha:MMWindowContrast() ? 0.3 : 0.07] setFill];
    NSRectFillUsingOperation(NSMakeRect(x, y, w, 1), NSCompositingOperationSourceOver);
    MMWindowKin *kin = row.kin;
    MMWindowDraw(MMWindowText(MMWindowMembersLine((NSInteger)lines.count, outer, kin.one, kin.many), 11, NSFontWeightRegular, t2), x, y + 17, -1);
    y += 28;
    for (NSArray *l in lines) {
        MMWindowDrawBlock(l[0], 12.5, 12.5, NSFontWeightRegular, text, x, y + 2, [l[3] doubleValue], -1, -1, 0);
        if (l[1] != NSNull.null) MMWindowDraw(l[1], x + w, y + 10.5, 1);
        y += [l[2] doubleValue];
    }
}

#pragma mark Accessibility

/// VoiceOver hears what the middle draws as text. A story: the name and its group, the number, the one line, a pull request and each
/// fact that shows, then its presses and the rest of the subviews. Else one element for each side of the strip, then
/// the subviews: the two words, the log and Ask MinMacs.
- (NSArray *)accessibilityChildren {
    NSMutableArray *out = [NSMutableArray new];
    void (^say)(NSString *, NSRect) = ^(NSString *label, NSRect rect) {
        if (!label.length) return;
        NSRect screen = self.window && !NSIsEmptyRect(rect) ? NSAccessibilityFrameInView(self, rect) : NSZeroRect;
        [out addObject:[NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityStaticTextRole frame:screen label:label parent:self]];
    };
    MMWindowRow *row = self.row;
    CGFloat x = 14, w = self.bounds.size.width - 28;
    if (row) {
        CGFloat top = 72 + [self headMore:row];
        NSString *sub = [self subOf:row];
        say(sub.length ? [NSString stringWithFormat:@"%@, %@", row.shownName, sub] : row.shownName, NSMakeRect(x, 14, w, top - 14));
        say(RingWords(self.model, row), RingRect(x, w));
        BOOL disk = row.kind == MMWindowWorktree || row.kind == MMWindowCache;
        NSMutableArray<NSString *> *numbers = [NSMutableArray new];
        if (row.sizeWord) [numbers addObject:[NSString stringWithFormat:@"%@ %@", disk ? @"Disk" : @"Memory", MMWindowNotMeasured]];
        else if (row.showsSize) [numbers addObject:[NSString stringWithFormat:@"%@ %@", disk ? @"Disk" : @"Memory", MMWindowBytes(row.bytes, disk)]];
        else [numbers addObject:MMWindowCount(row.tabs, @"tab", @"tabs")];
        if (row.cpuPercent >= 0) [numbers addObject:[NSString stringWithFormat:@"CPU %@%%", MMWindowCPU(row.cpuPercent) ?: @"0"]];
        // The row's own hour, which the story draws as a small graph: the same words the list's rows say.
        NSString *hour = MMWindowHourSpan(row.hour, NULL, NULL, NULL) ? MMWindowHourWords(row.hour, disk) : nil;
        if (hour) [numbers addObject:hour];
        say([numbers componentsJoinedByString:@", "], NSMakeRect(x, top, w, 60));
        CGFloat y = [self afterNumbers:row];
        if (row.fate) {
            CGFloat h = 0;
            FateLine(row.fate, NSColor.whiteColor, w - 19, &h);
            say([@[row.fate.lead ?: @"", row.fate.note ?: @""] componentsJoinedByString:@" "], NSMakeRect(x, y, w, h));
        }
        // A worktree's pull request, as PullBlock draws it and only when it shows whole: its line, its title, its milestone.
        MMWindowPull *pull = row.pull;
        CGFloat at = [self pullTop:row], need = pull ? PullBlock(pull, x, at, w, NO, NULL) : 0;
        if (pull && at + need <= [self storyBottom]) {
            BOOL found = pull.known == MMWindowPullFound && pull.number > 0;
            CGFloat end = at + need - (pull.opens ? 8 + kPullButton : 0);
            CGFloat h = MMWindowBlockHeight(pull.line, 12, 10, found ? NSFontWeightSemibold : NSFontWeightRegular, w);
            say(pull.line, NSMakeRect(x, at, w, h));
            at += h;
            if (found && pull.title.length) {
                h = MMWindowBlockHeight(pull.title, 12.5, 10, NSFontWeightRegular, w);
                say(pull.title, NSMakeRect(x, at + 2, w, h));
                at += 2 + h;
            }
            if (found && pull.milestone.length) say([NSString stringWithFormat:@"Milestone, %@", pull.milestone], NSMakeRect(x, at + 6, w, end - at - 6));
        }
        // The facts drawStory: draws, by the same sums, and no fact past the story's bottom.
        NSArray<MMWindowFact *> *facts = row.storyFacts;
        CGFloat column = FactColumn(facts), bottom = [self storyBottom];
        y = [self factsTop:row];
        BOOL whole = YES;
        for (MMWindowFact *f in facts) {
            CGFloat room = ValueRoom(row, f, w, column);
            CGFloat h = MAX(ceil([[self value:f] boundingRectWithSize:NSMakeSize(room, 400) options:NSStringDrawingUsesLineFragmentOrigin].size.height), 16);
            if (y + h > bottom) { whole = NO; break; }
            say([NSString stringWithFormat:@"%@, %@", f.label, f.value ?: @""], NSMakeRect(x, y, w, h));
            y += h + 6;
        }
        // Under the facts, as drawStory: draws them: a category's processes, or a row's biggest members with their sizes.
        if (whole && row.kind == MMWindowSystem && row.members.count) [self sayRest:row from:y to:say];
        else if (whole && row.members.count) {
            NSInteger outer = 0;
            NSArray<NSArray *> *lines = MemberLines(row, y, w, bottom, disk, &outer);
            if (lines.count) {
                say(MMWindowMembersLine((NSInteger)lines.count, outer, row.kin.one, row.kin.many), NSMakeRect(x, y + 6, w, 28));
                CGFloat at = y + 6 + 28;
                for (NSArray *l in lines) {
                    NSString *size = l[1] != NSNull.null ? [l[1] string] : nil;
                    say(size ? [NSString stringWithFormat:@"%@, %@", l[0], size] : l[0], NSMakeRect(x, at, w, [l[2] doubleValue]));
                    at += [l[2] doubleValue];
                }
            }
        }
        [out addObjectsFromArray:self.storyPresses];
    } else {
        for (NSInteger side = 1; side <= 2; side++) say([self stripSpoken:side], [self sideRect:side]);
    }
    for (id kid in [super accessibilityChildren] ?: @[]) if (![out containsObject:kid]) [out addObject:kid];
    return out;
}

@end
