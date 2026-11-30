// The permissions panel's view, MMPermsUI.h. It lays out and draws only an MMPermsModel: the header, the icon to drag
// for a row added by a drag, the one instruction for the row worked on, the rows and the foot. The presses and the
// icon are real views, so a press, Tab, Space and VoiceOver work. Nothing here reads a permission or a window.
// Core Animation's classes are looked up by name, as MMWindowMotion.m does, so the render tool links Cocoa alone.
#import <QuartzCore/QuartzCore.h>
#import "UI/Window/MMPermsParts.h"

// Two edges, so every part lines up: kEdge for the washes, the well and the rows, kIn for what stands inside them,
// the mark, the tiles, the foot and the right edge of every press.
static const CGFloat kEdge = 12, kIn = 24, kTile = 30, kButtonW = 86, kButtonH = 28, kWellH = 160, kIconBox = 118, kFoot = 44;

/// Each row's look: its tile's color and mark.
static NSColor *TileColor(NSString *row) {
    if ([row isEqualToString:MMPermsFullDisk]) return [NSColor colorWithSRGBRed:0.31 green:0.55 blue:1 alpha:1];
    if ([row isEqualToString:MMPermsNotifications]) return [NSColor colorWithSRGBRed:1 green:0.33 blue:0.3 alpha:1];
    return [NSColor colorWithSRGBRed:0.56 green:0.47 blue:0.98 alpha:1];
}
static NSString *TileMark(NSString *row) {
    if ([row isEqualToString:MMPermsFullDisk]) return @"internaldrive.fill";
    if ([row isEqualToString:MMPermsNotifications]) return @"bell.badge.fill";
    return @"gearshape.2.fill";
}

@implementation MMPermsView {
    MMPermsIconView *_icon;
    MMPermsButton *_close, *_done;
    NSMutableDictionary<NSString *, MMPermsButton *> *_grants, *_panes;
    NSRect _well, _callout, _hero, _foot, _optionalHead;
    NSMutableArray<NSValue *> *_rows;
    CGFloat _stepH, _withoutH, _summaryH;
    NSString *_built;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _cornerRadius = 16; _rows = [NSMutableArray new];
        _grants = [NSMutableDictionary new]; _panes = [NSMutableDictionary new];
        self.wantsLayer = YES;
        _icon = [[MMPermsIconView alloc] initWithFrame:NSZeroRect];
        _icon.accessibilityRole = NSAccessibilityImageRole;
        _icon.accessibilityLabel = @"MinMacs. Drag it into the list in System Settings.";
        [self addSubview:_icon];
        _close = [MMPermsButton kind:MMPermsButtonClose];
        _close.target = self; _close.action = @selector(closed:);
        [_close say];
        [self addSubview:_close];
        _done = [MMPermsButton kind:MMPermsButtonDone];
        _done.target = self; _done.action = @selector(closed:);
        [_done say];
        [self addSubview:_done];
        self.accessibilityRole = NSAccessibilityGroupRole;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (MMPermsIconView *)icon { return _icon; }
- (MMPermsButton *)buttonFor:(NSString *)rowID { return _grants[rowID]; }
- (NSArray<MMPermsButton *> *)buttons {
    NSMutableArray *out = [NSMutableArray new];
    for (MMPermsRow *r in self.model.rows) { if (_panes[r.rowID]) [out addObject:_panes[r.rowID]]; if (_grants[r.rowID]) [out addObject:_grants[r.rowID]]; }
    [out addObject:_close];
    if (!_done.hidden) [out addObject:_done];
    return out;
}
- (NSArray<NSValue *> *)rowFrames { return [_rows copy]; }
- (BOOL)showsStillHint { return self.model.dragWanted && !self.model.done && MMPermsReduceMotion(); }

- (void)closed:(id)sender { if (self.onClose) self.onClose(); }
- (void)granted:(MMPermsButton *)b { if (b.rowID && self.onGrant) self.onGrant(b.rowID); }
- (void)paned:(MMPermsButton *)b { if (b.rowID && self.onPane) self.onPane(b.rowID); }

- (NSRect)iconOnScreen {
    if (_icon.hidden || !self.window) return NSZeroRect;
    NSRect inWindow = [_icon convertRect:NSInsetRect(_icon.bounds, 10, 10) toView:nil];
    return [self.window convertRectToScreen:inWindow];
}

#pragma mark The model

- (void)setSettingsSide:(NSInteger)side { _settingsSide = side; self.needsDisplay = YES; }
- (void)setCornerRadius:(CGFloat)r { _cornerRadius = r; self.needsDisplay = YES; }

- (void)setModel:(MMPermsModel *)model {
    MMPermsModel *was = _model;
    _model = model;
    for (MMPermsRow *r in model.rows) {
        MMPermsButton *g = _grants[r.rowID];
        if (!g) {
            g = [MMPermsButton kind:MMPermsButtonGrant];
            g.rowID = r.rowID; g.target = self; g.action = @selector(granted:);
            _grants[r.rowID] = g; [self addSubview:g];
            MMPermsButton *p = [MMPermsButton kind:MMPermsButtonPane];
            p.rowID = r.rowID; p.target = self; p.action = @selector(paned:);
            _panes[r.rowID] = p; [self addSubview:p];
        }
        g.rowTitle = r.title;
        // A row that became granted with this read turns its press into the green pill, animated. Any other just is.
        [g setGranted:r.look == MMPermsLookGranted animated:[model.flipped containsObject:r.rowID]];
        g.accessibilityHelp = r.status ?: r.say;
        _panes[r.rowID].toolTip = r.paneHelp;
        _panes[r.rowID].accessibilityLabel = r.paneHelp;
    }
    _icon.bundleURL = model.bundleURL;
    NSMutableArray *read = [NSMutableArray arrayWithObjects:model.title ?: @"", model.summary ?: @"", nil];
    for (MMPermsRow *r in model.rows) [read addObject:[NSString stringWithFormat:@"%@: %@ %@", r.title, r.status ?: @"granted.", r.say]];
    self.accessibilityLabel = [read componentsJoinedByString:@" "];
    // What shows changed its parts, such as the icon leaving once Full Disk Access is on: a short crossfade, so
    // nothing jumps.
    NSString *sig = [NSString stringWithFormat:@"%@|%d|%d|%@", model.active, model.dragWanted, model.done, model.step];
    if (was && _built && ![sig isEqualToString:_built] && self.window.isVisible && self.layer) {
        CATransition *fade = [(Class)NSClassFromString(@"CATransition") animation];
        fade.type = @"fade"; fade.duration = 0.22;
        [self.layer addAnimation:fade forKey:@"parts"];
    }
    _built = sig;
    [self place];
}

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self place]; }

#pragma mark Where each part sits

- (CGFloat)textX { return kIn + kTile + 12; }
- (CGFloat)textWidth { return self.bounds.size.width - kIn - kButtonW - 14 - [self textX]; }

/// A row is 86 points with its state line, and grows by a line for each line more that line needs, such as three
/// spots that are off. A granted row has no state line and is 74, so its green pill centers on its words.
- (CGFloat)heightOf:(MMPermsRow *)r {
    if (!r.status.length) return 74;
    return 62 + MAX(MMWindowBlockHeight(r.status, 11.5, 11.5, NSFontWeightMedium, [self textWidth] - 12), 15) + 9;
}

- (void)place {
    MMPermsModel *m = self.model;
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    _close.frame = NSMakeRect(W - kIn - 22, 22, 22, 22);
    _summaryH = m ? MMWindowBlockHeight(m.summary ?: @"", 12, 12, NSFontWeightRegular, W - [self textX] - kIn - 30) : 16;
    CGFloat y = MAX(18 + kTile, 35 + _summaryH) + 16;
    _well = _callout = _hero = _optionalHead = NSZeroRect;
    if (m.done) {
        _hero = NSMakeRect(kEdge, y, W - 2 * kEdge, 132);
        y = NSMaxY(_hero) + 10;
    }
    {
        if (m.dragWanted && !m.done) {
            _well = NSMakeRect(kEdge, y, W - 2 * kEdge, kWellH);
            y = NSMaxY(_well) + 10;
        }
        if (m.step.length) {
            CGFloat tw = W - 2 * kEdge - 24 - 12;
            _stepH = MMWindowBlockHeight(m.step, 12.5, 12.5, NSFontWeightMedium, tw);
            _withoutH = m.without.length ? MMWindowBlockHeight(m.without, 11.5, 11.5, NSFontWeightRegular, tw) : 0;
            _callout = NSMakeRect(kEdge, y, W - 2 * kEdge, 14 + _stepH + (_withoutH ? 6 + _withoutH : 0) + 14);
            y = NSMaxY(_callout) + 10;
        }
    }
    _icon.hidden = NSIsEmptyRect(_well);
    if (!_icon.hidden) _icon.frame = NSMakeRect(round(NSMidX(_well) - kIconBox / 2), NSMinY(_well) + 4, kIconBox, kIconBox);
    [_rows removeAllObjects];
    BOOL optionalSeen = NO;
    for (MMPermsRow *r in m.rows) {
        if (r.optional && !optionalSeen) {
            optionalSeen = YES;
            _optionalHead = NSMakeRect(kIn, y + 4, W - 2 * kIn, 20);
            y = NSMaxY(_optionalHead);
        }
        NSRect row = NSMakeRect(kEdge, y, W - 2 * kEdge, [self heightOf:r]);
        [_rows addObject:[NSValue valueWithRect:row]];
        _grants[r.rowID].frame = NSMakeRect(self.bounds.size.width - kIn - kButtonW, round(NSMidY(row) - kButtonH / 2), kButtonW, kButtonH);
        CGFloat tw = ceil(MMWindowWidth(MMWindowText(r.title, 13.5, NSFontWeightSemibold, NSColor.blackColor)));
        _panes[r.rowID].frame = NSMakeRect([self textX] + tw + 3, NSMinY(row) + 12, 18, 18);
        y = NSMaxY(row) + 2;
    }
    _foot = NSMakeRect(0, H - kFoot, W, kFoot);
    _done.hidden = !m.done;
    _done.frame = NSMakeRect(W - kIn - 72, NSMidY(_foot) - 14, 72, 28);
    self.needsDisplay = YES;
}

#pragma mark Presses on a row

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    for (NSUInteger i = 0; i < _rows.count && i < self.model.rows.count; i++)
        if (NSPointInRect(p, _rows[i].rectValue)) { if (self.onPick) self.onPick(self.model.rows[i].rowID); return; }
}

#pragma mark Drawing

/// MinMacs's mark: the orange tile of Start with the M drawn on it.
static void DrawMark(NSRect r) {
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8.5 yRadius:8.5];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:1 green:0.714 blue:0.388 alpha:1]
                                   endingColor:[NSColor colorWithSRGBRed:1 green:0.541 blue:0.239 alpha:1]] drawInBezierPath:tile angle:-90];
    CGFloat s = r.size.width / 16, x = r.origin.x, y = r.origin.y;
    NSBezierPath *g = [NSBezierPath new];
    [g moveToPoint:NSMakePoint(x + 4.6 * s, y + 11 * s)];
    [g lineToPoint:NSMakePoint(x + 4.6 * s, y + 5 * s)];
    [g lineToPoint:NSMakePoint(x + 8 * s, y + 8.6 * s)];
    [g lineToPoint:NSMakePoint(x + 11.4 * s, y + 5 * s)];
    [g lineToPoint:NSMakePoint(x + 11.4 * s, y + 11 * s)];
    g.lineWidth = 1.5 * s; g.lineCapStyle = NSLineCapStyleRound; g.lineJoinStyle = NSLineJoinStyleRound;
    [[NSColor colorWithSRGBRed:0.169 green:0.078 blue:0.016 alpha:0.92] setStroke]; [g stroke];
}

- (void)drawRect:(NSRect)dirty {
    MMPermsModel *m = self.model;
    NSRect b = self.bounds;
    CGFloat W = b.size.width;
    NSBezierPath *back = [NSBezierPath bezierPathWithRoundedRect:b xRadius:self.cornerRadius yRadius:self.cornerRadius];
    [MMPermsColor(MMPermsInkBack) setFill]; [back fill];
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:self.cornerRadius - 0.5 yRadius:self.cornerRadius - 0.5];
    edge.lineWidth = 1; [MMPermsColor(MMPermsInkEdge) setStroke]; [edge stroke];
    if (!m) return;
    NSColor *text = MMPermsColor(MMPermsInkText), *t2 = MMPermsColor(MMPermsInkText2), *t3 = MMPermsColor(MMPermsInkText3);

    DrawMark(NSMakeRect(kIn, 18, kTile, kTile));
    MMPermsBlock(m.title, 16, NSFontWeightSemibold, text, [self textX], 13, W - [self textX] - kIn - 30, 20);
    MMPermsBlock(m.summary, 12, NSFontWeightRegular, t2, [self textX], 35, W - [self textX] - kIn - 30, _summaryH);

    if (!NSIsEmptyRect(_hero)) [self drawHero:m];
    if (!NSIsEmptyRect(_well)) [self drawWell:m];
    if (!NSIsEmptyRect(_callout)) {
        NSBezierPath *c = [NSBezierPath bezierPathWithRoundedRect:_callout xRadius:12 yRadius:12];
        [MMPermsColor(MMPermsInkAccentWash) setFill]; [c fill];
        // A short bar of the accent at its left, so the one thing to do reads first.
        [MMPermsColor(MMPermsInkAccent) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(kIn, NSMinY(_callout) + 14, 3, _callout.size.height - 28) xRadius:1.5 yRadius:1.5] fill];
        CGFloat tx = NSMinX(_callout) + 24, tw = _callout.size.width - 24 - 12;
        MMPermsBlock(m.step, 12.5, NSFontWeightMedium, text, tx, NSMinY(_callout) + 14, tw, _stepH);
        if (_withoutH) MMPermsBlock(m.without, 11.5, NSFontWeightRegular, t2, tx, NSMinY(_callout) + 14 + _stepH + 6, tw, _withoutH);
    }
    if (!NSIsEmptyRect(_optionalHead)) MMWindowDraw(MMWindowText(@"Optional", 11, NSFontWeightSemibold, t3), NSMinX(_optionalHead), NSMidY(_optionalHead) + 2, -1);
    for (NSUInteger i = 0; i < _rows.count && i < m.rows.count; i++) [self drawRow:m.rows[i] in:_rows[i].rectValue active:[m.active isEqualToString:m.rows[i].rowID]];

    [MMPermsColor(MMPermsInkLine) setFill];
    NSRectFillUsingOperation(NSMakeRect(kIn, NSMinY(_foot), W - 2 * kIn, 1), NSCompositingOperationSourceOver);
    NSString *foot = m.allDone ? @"Every permission is on." : @"Read again each second while this panel is open.";
    MMPermsBlock(foot, 11, NSFontWeightRegular, t3, kIn, NSMidY(_foot) - 7, W - 2 * kIn - (m.done ? 84 : 0), 15);
}

- (void)drawWell:(MMPermsModel *)m {
    [MMPermsColor(MMPermsInkWell) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:_well xRadius:16 yRadius:16] fill];
    CGFloat captionY = NSMaxY(_well) - 28;
    if (self.showsStillHint && self.settingsSide != 0) {
        // Reduce Motion: no ghost travels. A still arrow beside the icon points to where System Settings stands.
        BOOL left = self.settingsSide < 0;
        NSRect a = NSMakeRect(left ? NSMinX(_icon.frame) - 44 : NSMaxX(_icon.frame) + 12, NSMidY(_icon.frame) - 16, 32, 32);
        MMPermsDrawSymbol(left ? @"arrow.left" : @"arrow.right", a, 20, NSFontWeightSemibold, MMPermsColor(MMPermsInkAccent));
    }
    NSString *caption = m.dragCaption ?: @"";
    if (self.showsStillHint && self.settingsSide) caption = [caption stringByAppendingString:self.settingsSide < 0 ? @" on the left" : @" on the right"];
    MMWindowDraw(MMWindowText(caption, 12.5, NSFontWeightMedium, MMPermsColor(MMPermsInkText2)), NSMidX(_well), captionY + 9, 0);
}

- (void)drawHero:(MMPermsModel *)m {
    [MMPermsColor(MMPermsInkWell) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:_hero xRadius:16 yRadius:16] fill];
    NSRect circle = NSMakeRect(round(NSMidX(_hero) - 22), NSMinY(_hero) + 18, 44, 44);
    [MMPermsColor(MMPermsInkGreenWash) setFill]; [[NSBezierPath bezierPathWithOvalInRect:circle] fill];
    MMPermsDrawSymbol(@"checkmark", circle, 19, NSFontWeightBold, MMPermsColor(MMPermsInkGreen));
    CGFloat tw = _hero.size.width - 40;
    MMWindowDrawBlock(m.doneTitle ?: @"", 15, 15, NSFontWeightSemibold, MMPermsColor(MMPermsInkText), NSMidX(_hero), NSMinY(_hero) + 72, tw, 0, -1, 20);
    MMWindowDrawBlock(m.doneSay ?: @"", 12, 12, NSFontWeightRegular, MMPermsColor(MMPermsInkText2), NSMidX(_hero), NSMinY(_hero) + 96, tw, 0, -1, 30);
}

- (void)drawRow:(MMPermsRow *)r in:(NSRect)row active:(BOOL)active {
    if (active) {
        NSBezierPath *lit = [NSBezierPath bezierPathWithRoundedRect:row xRadius:12 yRadius:12];
        [MMPermsColor(MMPermsInkAccentWash) setFill]; [lit fill];
        NSBezierPath *e = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(row, 0.5, 0.5) xRadius:11.5 yRadius:11.5];
        e.lineWidth = 1; [[MMPermsColor(MMPermsInkAccent) colorWithAlphaComponent:MMWindowContrast() ? 0.6 : 0.28] setStroke]; [e stroke];
    }
    NSRect tile = NSMakeRect(kIn, NSMinY(row) + 13, kTile, kTile);
    [TileColor(r.rowID) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:8 yRadius:8] fill];
    MMPermsDrawSymbol(TileMark(r.rowID), tile, 14, NSFontWeightSemibold, NSColor.whiteColor);
    CGFloat x = [self textX], w = [self textWidth];
    MMWindowDraw(MMWindowText(r.title, 13.5, NSFontWeightSemibold, MMPermsColor(MMPermsInkText)), x, NSMinY(row) + 21, -1);
    MMPermsBlock(r.say, 11.5, NSFontWeightRegular, MMPermsColor(MMPermsInkText2), x, NSMinY(row) + 32, w, 32);
    if (!r.status.length) return;
    BOOL off = r.look == MMPermsLookAddedOff;
    NSColor *c = off ? MMPermsColor(MMPermsInkAmber) : MMPermsColor(MMPermsInkText3);
    // The state's dot: filled where MinMacs is in the list but off, a ring where it is not in yet.
    NSRect dot = NSMakeRect(x, NSMinY(row) + 70 - 3, 6, 6);
    if (off) { [c setFill]; [[NSBezierPath bezierPathWithOvalInRect:dot] fill]; }
    else { NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot, 0.6, 0.6)]; ring.lineWidth = 1.2; [c setStroke]; [ring stroke]; }
    MMPermsBlock(r.status, 11.5, NSFontWeightMedium, c, x + 12, NSMinY(row) + 62, w - 12, row.size.height - 62 - 9);
}

@end
