#import "MMCard.h"
#import <objc/runtime.h>
#import <stdatomic.h>
#import "MMCardFit.h"
#import "MMFormat.h"

static const CGFloat kPad = 16, kTextSize = 12.5, kFactSize = 12, kLabelSize = 11.5;
static const CGFloat kItemText = 24;   // where a native menu item's title text starts, past the state column
static const CGFloat kItemTitleTop = 3; // how far below a native item's top its title's line starts

/// A card's view holds its card, so a status measured off main finds the card for as long as its view is shown.
static const void *kCardOfView = &kCardOfView;

#ifdef MM_TESTS
static atomic_uint gSwaps;
NSUInteger MMCardStatusSwaps(void) { return atomic_load(&gSwaps); }
#endif

#pragma mark Links

static void (^gOpener)(NSString *expert, NSString *key);
void MMSetLinkOpener(void (^opener)(NSString *expert, NSString *key)) { gOpener = [opener copy]; }
void MMOpenLink(NSString *expert, NSString *key) { if (gOpener && expert.length && key.length) gOpener(expert, key); }

/// The target of every link row. The row carries its link as its representedObject.
@interface MMLinkTarget : NSObject
+ (instancetype)shared;
- (void)openLink:(NSMenuItem *)sender;
@end
@implementation MMLinkTarget
+ (instancetype)shared { static MMLinkTarget *t; static dispatch_once_t once; dispatch_once(&once, ^{ t = [MMLinkTarget new]; }); return t; }
- (void)openLink:(NSMenuItem *)sender {
    NSDictionary *l = MMLinkOfItem(sender);
    MMOpenLink(l[@"expert"], l[@"key"]);
}
@end

NSDictionary<NSString *, NSString *> *MMLinkOfItem(NSMenuItem *item) {
    if (item.action != @selector(openLink:) || item.target != MMLinkTarget.shared) return nil;
    NSDictionary *l = item.representedObject;
    return [l isKindOfClass:NSDictionary.class] ? l : nil;
}

@implementation MMCard {
    NSMutableArray<NSArray *> *_facts;          // @[label, value, linked]
    NSMutableArray<NSDictionary *> *_links;
    NSMutableArray<NSMenuItem *> *_actions, *_more;
    NSInteger _offered;                         // non-empty facts offered, to report when more than five came
}

- (instancetype)init {
    if ((self = [super init])) { _facts = [NSMutableArray new]; _links = [NSMutableArray new]; _actions = [NSMutableArray new]; _more = [NSMutableArray new]; }
    return self;
}

static CGFloat Inner(void) { return MMMenuWidth - 2 * kPad; }

/// The height of one native menu item that holds a link row, measured once from a menu of one such item and one of
/// two, so it follows the system's menu metrics rather than a number written here.
static CGFloat ItemPitch(void) {
    static CGFloat pitch;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSAttributedString *t = [[NSAttributedString alloc] initWithString:@"\tLabel\tValue" attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:kFactSize]}];
        NSMenu *one = [NSMenu new], *two = [NSMenu new];
        for (NSMenu *m in @[one, two, two]) { NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:@"x" action:NULL keyEquivalent:@""]; i.attributedTitle = t; [m addItem:i]; }
        pitch = two.size.height - one.size.height;
        if (pitch < 16 || pitch > 40) pitch = 22;
    });
    return pitch;
}

/// The height of one fact row: the value's line, which is taller than the label's.
static CGFloat FactLine(void) {
    static CGFloat h;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ NSTextField *x = [NSTextField labelWithString:@"Xg"]; x.font = [NSFont systemFontOfSize:kFactSize]; h = x.fittingSize.height; });
    return h;
}
static CGFloat ValueWidth(void) { return Inner() - MMLabelColumn - 10; }

- (void)fact:(NSString *)label value:(NSString *)value {
    if (![value isKindOfClass:NSString.class] || !value.length) return;
    _offered++;
    if (_facts.count < MMMaxCardFacts) [_facts addObject:@[label ?: @"", value, @NO]];
}

- (void)link:(NSString *)label value:(NSString *)value expert:(NSString *)expert key:(NSString *)key {
    if (![value isKindOfClass:NSString.class] || !value.length) return;
    _offered++;
    if (_facts.count >= MMMaxCardFacts) return;
    [_facts addObject:@[label ?: @"", value, @YES]];
    [_links addObject:@{@"label": label ?: @"", @"value": value, @"expert": expert ?: @"", @"key": key ?: @""}];
}

/// A link row: the label right-aligned in the card's label column and the value where the card's values start,
/// both measured from where a native item's title begins.
- (NSArray<NSMenuItem *> *)linkItems {
    NSMutableArray *out = [NSMutableArray new];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:kPad + MMLabelColumn - kItemText options:@{}],
                    [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:kPad + MMLabelColumn + 10 - kItemText options:@{}]];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSFont *vf = [NSFont systemFontOfSize:kFactSize];
    for (NSDictionary *l in _links) {
        NSString *value = MMFitWidth(l[@"value"], vf, ValueWidth());
        NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:[NSString stringWithFormat:@"\t%@\t", l[@"label"]] attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:kLabelSize], NSForegroundColorAttributeName: NSColor.secondaryLabelColor, NSParagraphStyleAttributeName: ps}];
        [t appendAttributedString:[[NSAttributedString alloc] initWithString:value attributes:@{
            NSFontAttributeName: vf, NSForegroundColorAttributeName: NSColor.linkColor, NSParagraphStyleAttributeName: ps}]];
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@ %@", l[@"label"], l[@"value"]] action:@selector(openLink:) keyEquivalent:@""];
        i.attributedTitle = t;
        i.target = MMLinkTarget.shared;
        i.representedObject = @{@"expert": l[@"expert"], @"key": l[@"key"]};
        i.toolTip = l[@"value"];
        [out addObject:i];
    }
    return out;
}

- (NSArray<NSDictionary *> *)links { return [_links copy]; }
- (void)action:(NSMenuItem *)item { if (item) [_actions addObject:item]; }
- (void)more:(NSMenuItem *)item { if (item) [_more addObject:item]; }

- (BOOL)noteAddsSomething {
    NSString *note = [self.note stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if (!note.length) return NO;
    NSString *said = [@[self.title ?: @"", self.statusWord ?: @"", self.statusText ?: @""] componentsJoinedByString:@" "].lowercaseString;
    // A note that opens the way the status or title already reads says the same thing twice.
    NSString *head = [note substringToIndex:MIN(note.length, 40)];
    if ([head hasSuffix:@"."]) head = [head substringToIndex:head.length - 1];
    return !(note.length > 12 && [said containsString:head]) && ![said containsString:note];
}

- (NSColor *)wordColor {
    // The word takes its mark's color, so the two never disagree. MMMarkColor is dark enough to read on a light menu.
    return self.statusColor ?: MMMarkColor(self.mark);
}

static NSString *Trimmed(NSString *s) { return [s ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; }

/// As many whole sentences of the status text as fit in two lines after the mark and the bold status word. It touches
/// no view and no color, only NSFont and NSAttributedString, so it runs on MMCardFit's queue as well as on main:
/// the soak saw main held 64 to 73 ms here on a fresh VM, one measurement a sentence.
static NSString *FitStatus(MMMark mark, NSString *word, NSString *text) {
    NSFont *bold = [NSFont systemFontOfSize:kTextSize weight:NSFontWeightSemibold], *plain = [NSFont systemFontOfSize:kTextSize];
    // The same runs as -statusWith: draws, without their colors, which do not change where a line breaks.
    NSString *head = [(mark != MMMarkNone ? [MMMarkGlyph(mark) stringByAppendingString:@" "] : @"") stringByAppendingString:word ?: @""];
    text = text ?: @"";
    NSMutableArray *parts = [NSMutableArray new];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationBySentences usingBlock:^(NSString *x, NSRange r, NSRange er, BOOL *stop) {
        [parts addObject:[text substringWithRange:er]];
    }];
    CGFloat limit = MMLinesHeight(bold, MMMaxCardStatusLines);
    NSMutableString *out = [NSMutableString new];
    for (NSString *p in parts) {
        NSString *next = Trimmed([out stringByAppendingString:p]);
        NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:head attributes:@{NSFontAttributeName: bold}];
        if (next.length) [a appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:next] attributes:@{NSFontAttributeName: plain}]];
        CGFloat h = [a boundingRectWithSize:NSMakeSize(Inner(), 4000) options:NSStringDrawingUsesLineFragmentOrigin].size.height;
        if (h > limit && out.length) break;
        [out appendString:p];
    }
    return Trimmed(out);
}

- (NSString *)fitKey { return MMCardFitKey(self.mark, self.statusWord ?: @"", self.statusText ?: @""); }

/// The mark, the bold status word and rest, the status text as it shows.
- (NSAttributedString *)statusWith:(NSString *)rest {
    NSFont *bold = [NSFont systemFontOfSize:kTextSize weight:NSFontWeightSemibold];
    NSMutableAttributedString *a = [NSMutableAttributedString new];
    if (self.mark != MMMarkNone)
        [a appendAttributedString:[[NSAttributedString alloc] initWithString:[MMMarkGlyph(self.mark) stringByAppendingString:@" "] attributes:@{
            NSFontAttributeName: bold, NSForegroundColorAttributeName: MMMarkColor(self.mark)}]];
    [a appendAttributedString:MMRich(self.statusWord ?: @"", [self wordColor], rest, kTextSize)];
    return a;
}

/// The mark, the bold status word and as many whole sentences of the status text as fit in two lines, measured here
/// unless that content was measured before. The render check and -layoutProblems read it at once.
- (NSAttributedString *)statusString {
    NSString *key = [self fitKey], *fitted = MMCardFitKept(key);
    if (!fitted) { fitted = FitStatus(self.mark, self.statusWord, self.statusText); MMCardFitKeep(key, fitted); }
    return [self statusWith:fitted];
}

/// Off main, the card shows its whole status text at first, cut at two lines by the field, and asks MMCardFit for
/// the whole sentences that fit. The result replaces that field only while it still means something.
- (void)fitLater:(NSString *)key field:(NSTextField *)field in:(NSStackView *)s {
    MMMark mark = self.mark;
    NSString *word = [self.statusWord copy] ?: @"", *text = [self.statusText copy] ?: @"";
    __weak MMCard *weakCard = self;
    __weak NSTextField *weakField = field;
    __weak NSStackView *weakStack = s;
    MMCardFitRequest(key, ^NSString *{ return FitStatus(mark, word, text); }, ^(NSString *fitted) {
        MMCard *c = weakCard; NSTextField *f = weakField; NSStackView *st = weakStack;
        // The card or its view went away while it was measured, as when the menu closed: nothing to write to.
        if (!c || !f || !st) return;
        // The card's status changed since it asked: this result is for content it no longer shows.
        if (![key isEqualToString:[c fitKey]]) return;
        [c showStatus:fitted replacing:f in:st];
    });
}

/// Main thread. The measured status in place of the stand-in, and the card's view at its new height.
- (void)showStatus:(NSString *)fitted replacing:(NSTextField *)old in:(NSStackView *)s {
    NSUInteger at = [s.arrangedSubviews indexOfObject:old];
    if (at == NSNotFound) return;
#ifdef MM_TESTS
    atomic_fetch_add(&gSwaps, 1);
#endif
    NSTextField *f = MMParaRich([self statusWith:fitted], Inner(), MMMaxCardStatusLines);
    [s insertArrangedSubview:f atIndex:at];
    [s removeArrangedSubview:old];
    [old removeFromSuperview];
    s.frame = NSMakeRect(0, 0, MMMenuWidth, s.fittingSize.height);
}

- (NSString *)noteString {
    NSString *n = MMSentence(self.note);
    return self.noteBy.length ? [NSString stringWithFormat:@"%@: %@", self.noteBy, n] : n;
}

- (NSMenuItem *)cardItem {
    CGFloat inner = Inner();
    NSStackView *s = [NSStackView new];
    s.orientation = NSUserInterfaceLayoutOrientationVertical; s.alignment = NSLayoutAttributeLeading; s.spacing = 8;
    // Link rows follow as native items of their own. With links, the fact rows are spaced at the native item's
    // height, and the card ends where the first link row's title then starts one pitch below the last fact.
    // A menu draws an item's title kItemTitleTop below the item's top.
    CGFloat gap = MAX(4, ItemPitch() - FactLine());
    s.edgeInsets = NSEdgeInsetsMake(10, kPad, _links.count ? MAX(2, ItemPitch() - FactLine() - kItemTitleTop) : 10, kPad);

    [s addArrangedSubview:MMPara(MMCapitalized(self.title), [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.labelColor, inner, MMMaxCardTitleLines)];
    // Off main, a status never measured before shows whole at first and is measured on MMCardFit's queue. Main never
    // measures it here: the field's two lines cut the stand-in, which costs one layout, the one any status costs.
    NSString *key = [self fitKey];
    BOOL later = MMCardMeasuresOffMain() && !MMCardFitKept(key);
    NSTextField *status = MMParaRich(later ? [self statusWith:Trimmed(self.statusText)] : [self statusString], inner, MMMaxCardStatusLines);
    [s addArrangedSubview:status];

    // Facts as label and value, in two columns. The label column is the same on every card.
    if (_facts.count > _links.count) {
        NSMutableArray *rows = [NSMutableArray new];
        for (NSArray *f in _facts) {
            if ([f[2] boolValue]) continue;   // a link is a row of its own under the card
            NSTextField *l = [NSTextField labelWithString:f[0]];
            l.font = [NSFont systemFontOfSize:kLabelSize]; l.textColor = NSColor.secondaryLabelColor; l.alignment = NSTextAlignmentRight;
            NSTextField *x = [NSTextField labelWithString:f[1]];
            x.font = [NSFont systemFontOfSize:kFactSize]; x.textColor = NSColor.labelColor;
            x.lineBreakMode = NSLineBreakByTruncatingTail; x.toolTip = f[1];
            [x.widthAnchor constraintLessThanOrEqualToConstant:ValueWidth()].active = YES;
            [rows addObject:@[l, x]];
        }
        NSGridView *g = [NSGridView gridViewWithViews:rows];
        g.rowSpacing = _links.count ? gap : 4; g.columnSpacing = 10;
        [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing; [g columnAtIndex:0].width = MMLabelColumn;
        [g columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
        g.rowAlignment = NSGridRowAlignmentFirstBaseline;
        [s addArrangedSubview:g];
    }
    // With link rows the note follows them, so the facts and the links read as one list.
    if ([self noteAddsSomething] && !_links.count) [s addArrangedSubview:[self noteView]];
    NSSize fit = s.fittingSize;
    s.frame = NSMakeRect(0, 0, MMMenuWidth, fit.height);
    NSMenuItem *i = [NSMenuItem new]; i.view = s;
    objc_setAssociatedObject(s, kCardOfView, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (later) [self fitLater:key field:status in:s];
    return i;
}

- (NSTextField *)noteView {
    NSFont *f = [NSFont systemFontOfSize:kLabelSize];
    CGFloat inner = Inner();
    return MMPara(MMFitSentences([self noteString], f, inner, MMMaxCardNoteLines), f, NSColor.secondaryLabelColor, inner, MMMaxCardNoteLines);
}

- (NSMenu *)menu {
    NSMenu *m = [NSMenu new];
    [m addItem:[self cardItem]];
    for (NSMenuItem *l in [self linkItems]) [m addItem:l];
    if (_links.count && [self noteAddsSomething]) {
        NSStackView *s = [NSStackView new];
        s.orientation = NSUserInterfaceLayoutOrientationVertical; s.alignment = NSLayoutAttributeLeading;
        s.edgeInsets = NSEdgeInsetsMake(6, kPad, 10, kPad);
        [s addArrangedSubview:[self noteView]];
        s.frame = NSMakeRect(0, 0, MMMenuWidth, s.fittingSize.height);
        NSMenuItem *i = [NSMenuItem new]; i.view = s;
        [m addItem:i];
    }
    NSMutableArray *rest = [NSMutableArray new];
    NSInteger shown = 0;
    BOOL lastShown = NO;
    for (NSMenuItem *a in _actions) {
        // An alternate stays with the action before it, wherever that went.
        if (a.isAlternate) { if (lastShown) [m addItem:a]; else [rest addObject:a]; continue; }
        lastShown = shown < MMMaxCardActions;
        if (lastShown) {
            if (shown == 0) [m addItem:NSMenuItem.separatorItem];
            [m addItem:a]; shown++;
        } else [rest addObject:a];
    }
    [rest addObjectsFromArray:_more];
    if (rest.count) {
        if (!shown) [m addItem:NSMenuItem.separatorItem];
        [m addItem:MMMoreItem(rest)];
    }
    return m;
}

- (NSArray<NSString *> *)layoutProblems {
    NSMutableArray *p = [NSMutableArray new];
    CGFloat inner = Inner();
    NSFont *tf = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    CGFloat th = [MMCapitalized(self.title) boundingRectWithSize:NSMakeSize(inner, 4000) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: tf}].size.height;
    if (!self.title.length) [p addObject:@"no title"];
    else if (th > MMLinesHeight(tf, MMMaxCardTitleLines)) [p addObject:@"the title is longer than two lines"];
    NSString *w = self.statusWord ?: @"";
    if (!w.length || ![NSCharacterSet.letterCharacterSet characterIsMember:[w characterAtIndex:0]]) [p addObject:@"the status does not start with a word"];
    if (self.mark == MMMarkNone) [p addObject:@"the status has no mark"];
    NSAttributedString *st = [self statusString];
    CGFloat sh = [st boundingRectWithSize:NSMakeSize(inner, 4000) options:NSStringDrawingUsesLineFragmentOrigin].size.height;
    if (sh > MMLinesHeight([NSFont systemFontOfSize:kTextSize weight:NSFontWeightSemibold], MMMaxCardStatusLines)) [p addObject:@"the status is longer than two lines"];
    if (self.statusText.length && ![st.string hasSuffix:[self.statusText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]])
        [p addObject:@"the status lost a sentence to fit two lines"];
    if (_offered > MMMaxCardFacts) [p addObject:[NSString stringWithFormat:@"%ld facts given, five shown", (long)_offered]];
    NSFont *ff = [NSFont systemFontOfSize:kFactSize];
    for (NSArray *f in _facts) {
        NSString *v = f[1];
        if ([v sizeWithAttributes:@{NSFontAttributeName: ff}].width <= ValueWidth()) continue;
        // A long value may lose its tail, but never its first fact.
        NSString *first = v;
        for (NSString *sep in @[@" · ", @", "]) first = [first componentsSeparatedByString:sep].firstObject;
        if ([first sizeWithAttributes:@{NSFontAttributeName: ff}].width > ValueWidth()) [p addObject:[NSString stringWithFormat:@"the %@ fact is cut in its first part", f[0]]];
    }
    NSFont *lf = [NSFont systemFontOfSize:kLabelSize];
    for (NSArray *f in _facts)
        if ([f[0] sizeWithAttributes:@{NSFontAttributeName: lf}].width > MMLabelColumn) [p addObject:[NSString stringWithFormat:@"the label %@ is wider than the label column", f[0]]];
    if (self.note.length && [self noteAddsSomething]) {
        NSString *n = [self noteString];
        if (![MMFitSentences(n, lf, inner, MMMaxCardNoteLines) isEqualToString:[n stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]])
            [p addObject:@"the note is longer than two lines"];
    }
    return p;
}

@end
