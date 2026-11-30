// The permissions panel's inks, its presses and the big icon that drags, MMPermsUI.h.
// Core Animation's classes are looked up by name, as MMWindowMotion.m does, so the render tool links Cocoa alone.
#import <QuartzCore/QuartzCore.h>
#import "UI/Window/MMPermsParts.h"

const CGFloat MMPermsWidth = 420, MMPermsMinHeight = 700;

BOOL MMPermsDark(void) {
    // By the name: bestMatchFromAppearancesWithNames: answers dark for an Aqua loaded from the system's appearance
    // bundle, as the render tool loads its four appearances.
    return [NSAppearance.currentDrawingAppearance.name rangeOfString:@"Dark"].location != NSNotFound;
}

static NSColor *RGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a]; }

NSColor *MMPermsColor(MMPermsInk ink) {
    BOOL dark = MMPermsDark(), hc = MMWindowContrast();
    // The menu window's glass in dark, and a calm near-white in light. Text keeps one hue at three strengths.
    NSColor *(^ink3)(CGFloat) = ^NSColor *(CGFloat a) { return dark ? RGBA(240, 240, 246, MIN(1, a + (hc ? 0.25 : 0))) : RGBA(28, 28, 32, MIN(1, a + (hc ? 0.25 : 0))); };
    switch (ink) {
        case MMPermsInkBack: return dark ? RGBA(30, 30, 35, 1) : RGBA(250, 250, 252, 1);
        case MMPermsInkEdge: return dark ? RGBA(255, 255, 255, hc ? 0.4 : 0.12) : RGBA(0, 0, 0, hc ? 0.45 : 0.12);
        case MMPermsInkText: return ink3(dark ? 0.96 : 0.92);
        case MMPermsInkText2: return ink3(dark ? 0.66 : 0.64);
        case MMPermsInkText3: return ink3(dark ? 0.46 : 0.46);
        case MMPermsInkWell: return dark ? RGBA(255, 255, 255, hc ? 0.1 : 0.045) : RGBA(0, 0, 0, hc ? 0.08 : 0.035);
        case MMPermsInkLine: return dark ? RGBA(255, 255, 255, hc ? 0.3 : 0.08) : RGBA(0, 0, 0, hc ? 0.3 : 0.08);
        case MMPermsInkAccent: return dark ? RGBA(255, 154, 77, 1) : RGBA(232, 118, 34, 1);
        case MMPermsInkAccentWash: return dark ? RGBA(255, 154, 77, hc ? 0.2 : 0.1) : RGBA(255, 140, 50, hc ? 0.18 : 0.09);
        case MMPermsInkGreen: return dark ? RGBA(98, 214, 138, 1) : RGBA(26, 140, 66, 1);
        case MMPermsInkGreenWash: return dark ? RGBA(52, 199, 89, hc ? 0.3 : 0.17) : RGBA(52, 199, 89, hc ? 0.28 : 0.15);
        case MMPermsInkAmber: return dark ? RGBA(255, 186, 72, 1) : RGBA(176, 104, 0, 1);
    }
    return NSColor.textColor;
}

void MMPermsDrawSymbol(NSString *name, NSRect r, CGFloat pt, NSFontWeight weight, NSColor *color) {
    NSImage *base = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!base) return;
    NSImageSymbolConfiguration *c = [[NSImageSymbolConfiguration configurationWithPointSize:pt weight:weight]
                                     configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]];
    NSImage *img = [base imageWithSymbolConfiguration:c] ?: base;
    NSSize s = img.size;
    [img drawInRect:NSMakeRect(round(NSMidX(r) - s.width / 2), round(NSMidY(r) - s.height / 2), s.width, s.height)];
}

#pragma mark Presses

@implementation MMPermsButton {
    BOOL _hover;
    NSTrackingArea *_tracking;
}

+ (instancetype)kind:(MMPermsButtonKind)kind {
    MMPermsButton *b = [[self alloc] initWithFrame:NSZeroRect];
    b.kind = kind; b.title = @""; b.bordered = NO;
    [b setButtonType:NSButtonTypeMomentaryChange];
    b.wantsLayer = YES;
    return b;
}

- (BOOL)isFlipped { return YES; }

- (void)setGranted:(BOOL)granted { [self setGranted:granted animated:NO]; }

- (void)setGranted:(BOOL)granted animated:(BOOL)animated {
    if (_granted == granted && !animated) { [self say]; return; }
    BOOL was = _granted;
    _granted = granted;
    [self say];
    self.needsDisplay = YES;
    if (!animated || was == granted || !self.layer || !self.window.isVisible) return;
    // The swap: the old face fades into the new one, and the pill settles from a touch smaller, unless Reduce Motion
    // is on, where only the fade stays.
    CATransition *fade = [(Class)NSClassFromString(@"CATransition") animation];
    fade.type = @"fade"; fade.duration = 0.28;
    [self.layer addAnimation:fade forKey:@"face"];
    if (MMPermsReduceMotion() || !granted) return;
    CASpringAnimation *pop = [(Class)NSClassFromString(@"CASpringAnimation") animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.84; pop.toValue = @1; pop.damping = 12; pop.stiffness = 260; pop.mass = 0.8;
    pop.duration = pop.settlingDuration;
    // The layer scales about its middle, so the pill grows in place.
    NSRect f = self.frame;
    self.layer.anchorPoint = CGPointMake(0.5, 0.5);
    self.layer.position = CGPointMake(NSMidX(f), NSMidY(f));
    [self.layer addAnimation:pop forKey:@"pop"];
}

/// What VoiceOver reads, and the tooltip.
- (void)say {
    switch (self.kind) {
        case MMPermsButtonGrant:
            self.accessibilityLabel = !self.rowTitle.length ? (self.granted ? @"Granted" : @"Grant")
                : self.granted ? [NSString stringWithFormat:@"%@, granted", self.rowTitle] : [NSString stringWithFormat:@"Grant %@", self.rowTitle];
            self.enabled = !self.granted; break;
        case MMPermsButtonDone: self.accessibilityLabel = @"Done"; break;
        case MMPermsButtonClose: self.accessibilityLabel = @"Close"; self.toolTip = @"Close"; break;
        case MMPermsButtonPane: break;
    }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
/// The panel never takes focus from System Settings, so its presses take the first click.
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)drawFocusRingMask { CGFloat r = self.bounds.size.height / 2; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:r yRadius:r] fill]; }
- (NSRect)focusRingMaskBounds { return self.bounds; }

- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds;
    CGFloat r = b.size.height / 2;
    switch (self.kind) {
        case MMPermsButtonGrant:
        case MMPermsButtonDone: {
            NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:b xRadius:r yRadius:r];
            if (self.kind == MMPermsButtonGrant && self.granted) {
                // Granted: a soft green pill with a check, quiet beside the orange of what is left to do.
                [MMPermsColor(MMPermsInkGreenWash) setFill]; [pill fill];
                NSAttributedString *t = MMWindowText(@"Granted", 12.5, NSFontWeightSemibold, MMPermsColor(MMPermsInkGreen));
                CGFloat w = MMWindowWidth(t) + 16, x = round(NSMidX(b) - w / 2);
                MMPermsDrawSymbol(@"checkmark", NSMakeRect(x, 0, 12, b.size.height), 10.5, NSFontWeightBold, MMPermsColor(MMPermsInkGreen));
                MMWindowDraw(t, x + 16, NSMidY(b), -1);
                return;
            }
            // MinMacs's orange, as Start and Fix Everything, a step smaller.
            [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:1 green:0.714 blue:0.388 alpha:1]
                                           endingColor:[NSColor colorWithSRGBRed:1 green:0.541 blue:0.239 alpha:1]] drawInBezierPath:pill angle:-90];
            if (_hover || self.isHighlighted) { [(self.isHighlighted ? [NSColor colorWithWhite:0 alpha:0.1] : [NSColor colorWithWhite:1 alpha:0.12]) setFill]; [pill fill]; }
            NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5) xRadius:r - 0.5 yRadius:r - 0.5];
            edge.lineWidth = 1; [[NSColor colorWithWhite:MMPermsDark() ? 1 : 0 alpha:MMWindowContrast() ? 0.5 : 0.12] setStroke]; [edge stroke];
            NSString *word = self.kind == MMPermsButtonDone ? @"Done" : @"Grant…";
            MMWindowDraw(MMWindowText(word, 12.5, NSFontWeightSemibold, [NSColor colorWithSRGBRed:0.169 green:0.078 blue:0.016 alpha:1]), NSMidX(b), NSMidY(b), 0);
            return;
        }
        case MMPermsButtonClose: {
            if (_hover) { [MMPermsColor(MMPermsInkWell) setFill]; [[NSBezierPath bezierPathWithOvalInRect:b] fill]; }
            MMPermsDrawSymbol(@"xmark", b, 10.5, NSFontWeightBold, MMPermsColor(_hover ? MMPermsInkText : MMPermsInkText3));
            return;
        }
        case MMPermsButtonPane: {
            if (_hover) { [MMPermsColor(MMPermsInkWell) setFill]; [[NSBezierPath bezierPathWithRoundedRect:b xRadius:5 yRadius:5] fill]; }
            MMPermsDrawSymbol(@"arrow.up.right", b, 9, NSFontWeightBold, MMPermsColor(_hover ? MMPermsInkAccent : MMPermsInkText3));
            return;
        }
    }
}

@end

#pragma mark The icon that drags

@implementation MMPermsIconView {
    BOOL _hover;
    NSTrackingArea *_tracking;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)setLifted:(BOOL)lifted { _lifted = lifted; self.needsDisplay = YES; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect | NSTrackingCursorUpdate owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
- (void)cursorUpdate:(NSEvent *)e { [NSCursor.openHandCursor set]; }

/// The icon sits inside the view with room around it for its shadow and its lift.
- (NSRect)iconRect { return NSInsetRect(self.bounds, 10, 10); }

/// The full icon, at the pixels of the view's size: the app's own .icns has every size, so it stays crisp.
- (NSImage *)shown { return self.image ?: NSApp.applicationIconImage; }

- (NSDraggingItem *)draggingItem {
    if (!self.bundleURL.isFileURL) return nil;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:self.bundleURL.absoluteURL];
    // The drag image is the same big icon, under the pointer where it was taken.
    [item setDraggingFrame:[self iconRect] contents:[self shown]];
    return item;
}

- (void)mouseDown:(NSEvent *)e {
    NSDraggingItem *item = [self draggingItem];
    if (!item) return;
    NSDraggingSession *s = [self beginDraggingSessionWithItems:@[item] event:e source:self];
    s.animatesToStartingPositionsOnCancelOrFail = YES;
    s.draggingFormation = NSDraggingFormationNone;
    self.lifted = YES;
    if (self.onBegan) self.onBegan();
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric : NSDragOperationNone;
}

- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation {
    self.lifted = NO;
    if (self.onEnded) self.onEnded(operation != NSDragOperationNone);
}

- (void)drawRect:(NSRect)dirty {
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    // A soft shadow under it, a touch deeper while the pointer rests on it, so it reads as a thing to pick up.
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:MMPermsDark() ? 0.5 : 0.22];
    sh.shadowBlurRadius = _hover ? 14 : 9; sh.shadowOffset = NSMakeSize(0, _hover ? -5 : -3);
    [sh set];
    BOOL up = _hover && !self.lifted;
    NSRect icon = up ? NSInsetRect([self iconRect], -2, -2) : [self iconRect];
    [[self shown] drawInRect:NSOffsetRect(icon, 0, up ? -2 : 0) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                    fraction:self.lifted ? 0.3 : 1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    CGContextRestoreGState(c);
}

@end
