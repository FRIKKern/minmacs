// One side of the window: its groups under each other, each with a still header and rows that scroll on their own.
// The whole side is one view drawn in one drawRect, so opening the window lays out no row views. MMWindowRow.m draws a
// row, and MMWindowListInput.m takes the pointer, the scrolling and VoiceOver.
#import "UI/Window/MMWindowListParts.h"
#import "UI/Window/MMWindowTree.h"
#import "UI/MMFormat.h"

// A header, a row, the gap between groups, and the two fades: 22 points at the foot where rows wait below, 16 under
// the header once the group is scrolled. A side with room to spare keeps its rows one line high, and with more than
// 84 points still left it closes, right under its rows, with what it holds in all.
static const CGFloat kHead = 24, kRow = 24, kGap = 2, kFade = 22, kTopFade = 16, kTall = 36, kSumLeast = 84, kSumRow = 22;
static const CGFloat kNote = 28;

static CGFloat HeaderHeight(MMWindowGroup *g) { return kHead + (g.note.length ? kNote : 0); }

static BOOL HasHour(MMWindowGroup *g) {
    for (MMWindowRow *r in g.rows) if (MMWindowHourSpan(r.hour, NULL, NULL, NULL)) return YES;
    return NO;
}

@implementation MMWindowListView

- (NSInteger)flashed { return _flashed; }

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _groups = @[]; _offsets = [NSMutableDictionary new]; _anchors = [NSMutableDictionary new]; _frames = [NSMutableArray new]; _tops = [NSMutableArray new];
        _order = [NSMutableArray new]; _leads = [NSMutableArray new]; _trails = [NSMutableArray new]; _steps = [NSMutableArray new];
        _rowHeight = kRow; _sumTop = -1;
        self.accessibilityElement = YES;
        self.accessibilityRole = NSAccessibilityListRole;
    }
    return self;
}

- (void)setGroups:(NSArray<MMWindowGroup *> *)groups { [self setGroups:groups ring:_ring]; }
- (void)setRing:(MMWindowRing *)ring { [self setGroups:_groups ring:ring]; }

/// A new model: the groups and the Mac's numbers together, laid out once.
- (void)setGroups:(NSArray<MMWindowGroup *> *)groups ring:(MMWindowRing *)ring {
    _groups = [groups copy] ?: @[]; _ring = ring;
    [self place];
    [self flashNew];
    self.accessibilityLabel = _groups.firstObject.side == MMWindowDisk ? @"What holds disk" : @"What holds memory";
    self.needsDisplay = YES;
}

/// A row that was not in the model before this one gets a short light under it, where it shows. A model that comes
/// after none, or after one with no rows at all, lights nothing: then every row is new. Nor does a list that is hidden.
- (void)flashNew {
    NSMutableSet<NSString *> *now = [NSMutableSet new];
    BOOL may = _known.count > 0 && !self.isHiddenOrHasHiddenAncestor;
    _flashed = 0;
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_frames.count; i++) {
        MMWindowGroup *g = _groups[i];
        NSRect box = [self boxOf:i];
        CGFloat off = _offsets[g.key].doubleValue;
        for (NSInteger r = 0; r < (NSInteger)g.rows.count; r++) {
            NSString *key = [self drawn:r in:i].key;
            [now addObject:key];
            if (!may || [_known containsObject:key] || _flashed >= 8) continue;
            NSRect row = [self rowRect:r in:i box:box offset:off];
            if (!NSContainsRect(box, row)) continue;
            MMWindowFlash(self, row);
            _flashed++;
        }
    }
    _known = now;
}

- (void)setHotKey:(NSString *)hotKey {
    if (_hotKey == hotKey || [_hotKey isEqualToString:hotKey]) return;
    _hotKey = [hotKey copy];
    self.needsDisplay = YES;
    // VoiceOver hears that the selected row changed.
    NSAccessibilityPostNotification(self, NSAccessibilitySelectedChildrenChangedNotification);
}

- (void)setHoverKey:(NSString *)hoverKey {
    if (_hoverKey == hoverKey || [_hoverKey isEqualToString:hoverKey]) return;
    _hoverKey = [hoverKey copy];
    self.needsDisplay = YES;
}

- (NSArray<NSString *> *)rowKeys {
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_order.count; i++)
        for (NSInteger r = 0; r < (NSInteger)MIN(_groups[i].rows.count, _order[i].count); r++) [out addObject:[self drawn:r in:i].key];
    return out;
}

#pragma mark Layout

/// How far a group can scroll: to the row that brings its last row fully into the box.
- (CGFloat)maxOffset:(NSInteger)i box:(CGFloat)boxHeight {
    NSArray<NSNumber *> *tops = _tops[i];
    CGFloat end = tops.lastObject.doubleValue;
    for (NSNumber *t in tops) if (end - t.doubleValue <= boxHeight + 0.5) return t.doubleValue;
    return 0;
}

/// The row start nearest to an offset: a group rests with a whole row under its header.
- (CGFloat)snap:(CGFloat)off in:(NSInteger)i {
    CGFloat best = 0;
    for (NSNumber *t in _tops[i]) if (fabs(t.doubleValue - off) < fabs(best - off)) best = t.doubleValue;
    return best;
}

/// Remembers which row a scrolled group shows first, or forgets it at the top.
- (void)anchor:(NSInteger)i at:(CGFloat)off {
    MMWindowGroup *g = _groups[i];
    NSUInteger r = [_tops[i] indexOfObject:@(off)];
    if (off > 0 && r != NSNotFound && r < g.rows.count) _anchors[g.key] = [self drawn:(NSInteger)r in:i].key; else [_anchors removeObjectForKey:g.key];
}

/// Rows differ in height, so a scrolled box does not always end on a row's foot. At rest the rows that show share
/// what is left under the last whole one, each a little taller, so the group has no blank strip at its foot and a
/// pointer there is on a row that is drawn. Zero while the group moves and where every row shows.
- (CGFloat)stretch:(NSInteger)i shown:(NSRange)shown box:(NSRect)box offset:(CGFloat)off {
    MMWindowGroup *g = _groups[i];
    if ([_scrolling isEqualToString:g.key] || !shown.length || shown.length == g.rows.count) return 0;
    CGFloat blank = box.size.height - (_tops[i][NSMaxRange(shown)].doubleValue - off);
    return blank > 0.5 ? blank / shown.length : 0;
}

- (NSRect)rowRect:(NSInteger)r in:(NSInteger)i box:(NSRect)box offset:(CGFloat)off {
    NSRange shown = [self shown:i moving:[_scrolling isEqualToString:_groups[i].key]];
    return [self rowRect:r in:i box:box offset:off shown:shown stretch:[self stretch:i shown:shown box:box offset:off]];
}

/// The same for a caller that goes through many rows of one group and has asked what shows once.
- (NSRect)rowRect:(NSInteger)r in:(NSInteger)i box:(NSRect)box offset:(CGFloat)off shown:(NSRange)shown stretch:(CGFloat)stretch {
    NSArray<NSNumber *> *tops = _tops[i];
    CGFloat more = r >= (NSInteger)shown.location && r < (NSInteger)NSMaxRange(shown) ? stretch : 0;
    // A project's sub-header stands above the row and the line of what waits under it: the row is what is left.
    CGFloat lead = _leads[i][r].doubleValue, trail = _trails[i][r] == NSNull.null ? 0 : MMListMore;
    return NSMakeRect(5, box.origin.y + tops[r].doubleValue - off + more * (r - (NSInteger)shown.location) + lead, self.bounds.size.width - 10,
                      tops[r + 1].doubleValue - tops[r].doubleValue - lead - trail + more);
}

/// Each group gets the height its rows need. When they do not all fit, the long ones share what the short ones leave,
/// in whole rows: no group ever ends on half a row. What is left over goes between the groups. A group with projects
/// shows each project's most active row first, and the space left goes to the most active rows that wait.
- (void)place {
    [_frames removeAllObjects]; [_tops removeAllObjects]; [_order removeAllObjects]; [_leads removeAllObjects]; [_trails removeAllObjects]; [_steps removeAllObjects];
    _rowHeight = kRow; _sumTop = -1;
    NSInteger n = (NSInteger)_groups.count;
    if (!n) return;
    CGFloat H = self.bounds.size.height, room = H - kGap * (n - 1), gap = kGap, total = 0;
    for (MMWindowGroup *g in _groups) room -= HeaderHeight(g);
    NSMutableArray<NSNumber *> *give = [NSMutableArray new], *pick = [NSMutableArray new], *least = [NSMutableArray new];
    NSMutableArray *plans = [NSMutableArray new], *projects = [NSMutableArray new], *heights = [NSMutableArray new];
    for (NSInteger i = 0; i < n; i++) {
        MMWindowGroup *g = _groups[i];
        BOOL hasHour = HasHour(g);
        NSMutableArray<NSNumber *> *rowH = [NSMutableArray arrayWithCapacity:g.rows.count];
        for (MMWindowRow *r in g.rows) [rowH addObject:@([self heightOf:r in:g hasHour:hasHour row:kRow])];
        NSArray<NSArray<NSNumber *> *> *byProject = g.grouped ? MMWindowListProjectsOf(g) : nil;
        NSMutableArray<NSNumber *> *steps = [NSMutableArray new];
        NSArray<NSData *> *groupPlans = byProject ? [self plansOf:g projects:byProject heights:rowH out:steps] : nil;
        [_order addObject:@[]]; [_leads addObject:@[]]; [_trails addObject:@[]]; [_tops addObject:@[]];
        [self arrange:i plan:groupPlans.lastObject projects:byProject heights:rowH];
        // A group with no rows keeps one line under its header, for the words that say so. Any other ends on a row.
        if (!byProject) for (NSUInteger k = 1; k < _tops[i].count; k++) [steps addObject:_tops[i][k]];
        if (!steps.count) [steps addObject:@(g.note.length && !g.emptyNote.length ? 0 : kRow)];
        [_steps addObject:steps]; [plans addObject:groupPlans ?: NSNull.null]; [projects addObject:byProject ?: NSNull.null]; [heights addObject:rowH];
        [pick addObject:@(steps.count - 1)];
        // The least a group with projects takes: every project with its first row, where the plans have that one.
        NSUInteger all = 0;
        for (NSUInteger k = 0; k < groupPlans.count; k++) {
            const NSInteger *shown = groupPlans[k].bytes;
            BOOL every = YES;
            for (NSUInteger p = 0; p < byProject.count; p++) if (shown[p] < 1) every = NO;
            if (every) { all = k; break; }
        }
        // The Agents group shows at least 6 agents, or every agent when there are fewer, before another group shows more.
        // An open agent's tabs and panes count with it, not as agents: the floor ends on the 6th top-level row.
        if (!byProject && [g.key isEqualToString:@"agents"] && g.rows.count) {
            NSUInteger k = 0, top = 0;
            for (; k < g.rows.count; k++) if (MMWindowRowDepth(g.rows[k]) == 0 && ++top == 6) break;
            all = MIN(MIN(k, g.rows.count - 1), steps.count - 1);
        }
        [least addObject:@(all)];
        total += steps.lastObject.doubleValue;
    }
    // A side with room to spare stays compact: its rows keep one line each and the room is left under them.
    if (total > room) {
        // The short groups get all their rows. The long ones share the rest, each as many whole rows as its share holds.
        NSMutableArray<NSNumber *> *wants = [NSMutableArray new];
        for (NSArray<NSNumber *> *s in _steps) [wants addObject:s.lastObject];
        NSArray<NSNumber *> *order = [wants sortedArrayUsingSelector:@selector(compare:)];
        CGFloat left = MAX(room, 0), cap = 0, used = 0;
        for (NSInteger i = 0; i < n; i++) {
            cap = left / (n - i);
            if (order[i].doubleValue <= cap) left -= order[i].doubleValue; else break;
        }
        for (NSInteger i = 0; i < n; i++) {
            NSArray<NSNumber *> *steps = _steps[i];
            NSInteger k = 0;
            while (k + 1 < (NSInteger)steps.count && steps[k + 1].doubleValue <= cap) k++;
            pick[i] = @(k); used += steps[k].doubleValue;
        }
        // Each project shows its most active worktree before another group shows more than its first row: where its
        // share holds fewer, the group takes that much, and the other groups give a row each, the longest first, as
        // long as the side holds every group's least.
        CGFloat floors = 0;
        for (NSInteger i = 0; i < n; i++) floors += _steps[i][least[i].unsignedIntegerValue].doubleValue;
        if (floors <= room) for (NSInteger i = 0; i < n; i++) {
            NSInteger want = least[i].integerValue;
            if (pick[i].integerValue >= want) continue;
            used += _steps[i][want].doubleValue - _steps[i][pick[i].integerValue].doubleValue;
            pick[i] = @(want);
            while (used > room) {
                NSInteger longest = -1;
                for (NSInteger j = 0; j < n; j++)
                    if (pick[j].integerValue > least[j].integerValue && (longest < 0 || _steps[j][pick[j].integerValue].doubleValue > _steps[longest][pick[longest].integerValue].doubleValue)) longest = j;
                if (longest < 0) break;
                NSInteger k = pick[longest].integerValue;
                used -= _steps[longest][k].doubleValue - _steps[longest][k - 1].doubleValue;
                pick[longest] = @(k - 1);
            }
        }
        // What the shares left over goes to the groups that can show one more row with it.
        for (BOOL any = YES; any;) {
            any = NO;
            for (NSInteger i = 0; i < n; i++) {
                NSArray<NSNumber *> *steps = _steps[i];
                NSInteger k = pick[i].integerValue;
                if (k + 1 >= (NSInteger)steps.count) continue;
                CGFloat more = steps[k + 1].doubleValue - steps[k].doubleValue;
                if (used + more > room) continue;
                pick[i] = @(k + 1); used += more; any = YES;
            }
        }
        if (n > 1) gap += floor(MAX(room - used, 0) / (n - 1));
    }
    for (NSInteger i = 0; i < n; i++) {
        NSInteger k = pick[i].integerValue;
        [give addObject:_steps[i][k]];
        if (plans[i] != NSNull.null) [self arrange:i plan:plans[i][k] projects:projects[i] heights:heights[i]];
    }
    CGFloat y = 0;
    for (NSInteger i = 0; i < n; i++) {
        MMWindowGroup *g = _groups[i];
        CGFloat header = HeaderHeight(g), h = header + give[i].doubleValue;
        [_frames addObject:[NSValue valueWithRect:NSMakeRect(0, y, self.bounds.size.width, h)]];
        y += h + gap;
        // A scrolled group keeps the row it showed first, whatever grew or went above it. While the fingers still move
        // it, a new model leaves it where they have it. Else it rests on a whole row, as far as its rows still reach.
        CGFloat most = [self maxOffset:i box:h - header], was = MIN(MAX(_offsets[g.key].doubleValue, 0), most);
        if (![_scrolling isEqualToString:g.key]) {
            NSString *anchor = _anchors[g.key];
            NSInteger at = anchor ? [self drawnIndexOf:anchor in:i] : -1;
            was = at >= 0 && was > 0 ? MIN(_tops[i][(NSUInteger)at].doubleValue, most) : [self snap:was in:i];
            [self anchor:i at:was];
        }
        _offsets[g.key] = @(was);
    }
    CGFloat sum = kHead + kSumRow * self.sumLines.count;
    // The closing lines stand right under the last group, so the side reads as one compact block with no blank
    // between its rows and what it holds in all.
    if (self.ring && H - (y - gap) > MAX(kSumLeast, sum + 8)) _sumTop = y - gap + 10;
    [self placeHourTips];
}

/// Each drawn hour line says in words what it shows when the pointer rests on it, MMWindowHourWords. Laid again
/// wherever the rows move: a new layout, a scroll, a reveal.
- (void)placeHourTips {
    [self removeAllToolTips];
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_frames.count; i++) {
        MMWindowGroup *g = _groups[i];
        if (!HasHour(g)) continue;
        NSRect box = [self boxOf:i];
        CGFloat off = _offsets[g.key].doubleValue;
        NSRange shown = [self shown:i moving:[_scrolling isEqualToString:g.key]];
        CGFloat stretch = [self stretch:i shown:shown box:box offset:off];
        for (NSUInteger r = shown.location; r < NSMaxRange(shown); r++) {
            MMWindowRow *row = [self drawn:(NSInteger)r in:i];
            NSString *words = MMWindowHourWords(row.hour, g.side == MMWindowDisk);
            if (!words) continue;
            NSRect at = [self rowRect:(NSInteger)r in:i box:box offset:off shown:shown stretch:stretch];
            MMWindowRowColumns col;
            MMWindowRowNameAs(row, [self nameOf:row in:g], g.side, YES, MMWindowRowDepth(row) > 0 ? MMWindowTreeContent(row, at) : at, &col);
            NSRect cell = NSIntersectionRect(NSMakeRect(NSMinX(col.hour), NSMinY(at), NSWidth(col.hour), NSHeight(at)), box);
            if (!NSIsEmptyRect(cell)) [self addToolTipRect:cell owner:words userData:NULL];
        }
    }
}

/// What closes a side that has room left: what it holds in all. Only numbers that are true as they stand: what the
/// rows hold is not summed, since one row can hold another, an app its servers or a worktree its caches.
- (NSArray<NSArray<NSString *> *> *)sumLines {
    MMWindowRing *ring = self.ring;
    if (!ring) return @[];
    BOOL disk = _groups.firstObject.side == MMWindowDisk;
    // "182 of 994 GB": the unit once, where both numbers share it.
    NSArray<NSString *> *part = MMWindowSize2(disk ? ring.diskFree : ring.memoryUsed, disk);
    NSString *whole = MMWindowWhole(disk ? ring.diskTotal : ring.memoryTotal, disk);
    BOOL same = [whole hasSuffix:part[1]];
    NSMutableArray<NSArray<NSString *> *> *out = [NSMutableArray new];
    [out addObject:@[disk ? @"Free" : @"In use", same ? [NSString stringWithFormat:@"%@ of %@", part[0], whole] : [NSString stringWithFormat:@"%@ %@ of %@", part[0], part[1], whole]]];
    if (disk && ring.diskTotal > ring.diskFree) [out addObject:@[@"In use", MMWindowBytes(ring.diskTotal - ring.diskFree, YES)]];
    if (disk) [out addObjectsFromArray:MMWindowPaceLines(ring)];
    return out;
}

- (void)setFrameSize:(NSSize)size {
    BOOL changed = !NSEqualSizes(size, self.frame.size);
    [super setFrameSize:size];
    if (changed) [self place];
}

- (NSRect)boxOf:(NSInteger)i {
    NSRect f = _frames[i].rectValue;
    CGFloat header = HeaderHeight(_groups[i]);
    return NSMakeRect(f.origin.x, f.origin.y + header, f.size.width, f.size.height - header);
}

- (NSInteger)groupAt:(NSPoint)p {
    for (NSInteger i = 0; i < (NSInteger)_frames.count; i++) if (NSPointInRect(p, _frames[i].rectValue)) return i;
    return -1;
}

- (MMWindowRow *)rowAt:(NSPoint)p {
    NSInteger i = [self groupAt:p];
    if (i < 0 || p.x < 5 || p.x > self.bounds.size.width - 5) return nil;
    NSRect box = [self boxOf:i];
    if (!NSPointInRect(p, box)) return nil;
    MMWindowGroup *g = _groups[i];
    // Only a row that is drawn can be pointed at, where it is drawn.
    NSRange shown = [self shown:i moving:[_scrolling isEqualToString:g.key]];
    CGFloat off = _offsets[g.key].doubleValue;
    for (NSUInteger r = shown.location; r < NSMaxRange(shown); r++) if (NSPointInRect(p, [self rowRect:(NSInteger)r in:i box:box offset:off])) return [self drawn:(NSInteger)r in:i];
    return nil;
}

- (void)reveal:(NSString *)key {
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_frames.count; i++) {
        MMWindowGroup *g = _groups[i];
        NSInteger at = [self drawnIndexOf:key in:i];
        if (at < 0) continue;
        NSArray<NSNumber *> *tops = _tops[i];
        CGFloat boxH = [self boxOf:i].size.height, off = _offsets[g.key].doubleValue, top = tops[at].doubleValue, end = tops[at + 1].doubleValue;
        if (top < off) off = top;
        // The row shows whole, with the next one under it where there is one, so it is not the row that fades.
        CGFloat need = at + 2 < (NSInteger)tops.count ? tops[at + 2].doubleValue : end;
        if (need > off + boxH) for (NSNumber *t in tops) if (need - t.doubleValue <= boxH) { off = t.doubleValue; break; }
        _offsets[g.key] = @(MIN(MAX(off, 0), [self maxOffset:i box:boxH]));
        [self anchor:i at:_offsets[g.key].doubleValue];
        [self placeHourTips];
        self.needsDisplay = YES;
        return;
    }
}

#pragma mark Drawing

- (void)drawRect:(NSRect)dirty {
    MMWindowCrisp();
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_frames.count; i++) {
        if (NSIntersectsRect(dirty, _frames[i].rectValue)) [self drawGroup:i];
    }
    if (_sumTop >= 0) [self drawSum];
}

/// The side's closing lines: "This disk", free of the whole, and what is in use.
- (void)drawSum {
    NSColor *t2 = MMWindowColor(MMWindowInkText2);
    BOOL disk = _groups.firstObject.side == MMWindowDisk;
    CGFloat w = self.bounds.size.width, y = _sumTop;
    MMWindowDraw(MMWindowText(disk ? @"This disk" : @"Memory", 11, NSFontWeightBold, t2), 14, y + kHead / 2, -1);
    y += kHead;
    for (NSArray<NSString *> *line in self.sumLines) {
        MMWindowDraw(MMWindowText(line[0], 12.5, NSFontWeightRegular, t2), 14, y + kSumRow / 2, -1);
        MMWindowDraw(MMWindowText(line[1], 12.5, NSFontWeightRegular, MMWindowColor(MMWindowInkText)), w - 14, y + kSumRow / 2, 1);
        y += kSumRow;
    }
}

static void Fade(CGContextRef cg, CGFloat from, CGFloat to) {
    // Thins what is drawn so far, from nothing at `from` to most of it at `to`.
    CGContextSetBlendMode(cg, kCGBlendModeDestinationOut);
    CGFloat parts[8] = {0, 0, 0, 0, 0, 0, 0, 0.82};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGGradientRef grad = CGGradientCreateWithColorComponents(space, parts, NULL, 2);
    CGContextDrawLinearGradient(cg, grad, CGPointMake(0, from), CGPointMake(0, to), 0);
    CGGradientRelease(grad); CGColorSpaceRelease(space);
    CGContextSetBlendMode(cg, kCGBlendModeNormal);
}

/// The rows of a group that show now: the first under the header, and the last that is whole inside the box. While
/// the group moves under the fingers, rows cut by the box's edges show too.
- (NSRange)shown:(NSInteger)i moving:(BOOL)moving {
    MMWindowGroup *g = _groups[i];
    NSArray<NSNumber *> *tops = _tops[i];
    CGFloat off = _offsets[g.key].doubleValue, end = off + [self boxOf:i].size.height;
    NSInteger first = -1, last = -1;
    for (NSInteger r = 0; r < (NSInteger)g.rows.count; r++) {
        CGFloat top = tops[r].doubleValue, bottom = tops[r + 1].doubleValue;
        BOOL in = moving ? bottom > off && top < end : top >= off - 0.5 && bottom <= end + 0.5;
        if (!in) continue;
        if (first < 0) first = r;
        last = r;
    }
    return first < 0 ? NSMakeRange(0, 0) : NSMakeRange((NSUInteger)first, (NSUInteger)(last - first + 1));
}

- (NSString *)headerWord:(NSInteger)i {
    MMWindowGroup *g = _groups[i];
    NSRange shown = [self shown:i moving:[_scrolling isEqualToString:g.key]];
    NSInteger below = (NSInteger)g.rows.count - (NSInteger)NSMaxRange(shown), above = (NSInteger)shown.location;
    return MMWindowMoreLine(below, above) ?: (g.rows.count ? (g.byProject ? @"by activity" : g.side == MMWindowDisk ? @"by disk" : @"by memory") : nil);
}

- (void)drawGroup:(NSInteger)i {
    MMWindowGroup *g = _groups[i];
    NSRect f = _frames[i].rectValue, box = [self boxOf:i];
    CGFloat off = _offsets[g.key].doubleValue;
    BOOL moving = [_scrolling isEqualToString:g.key];
    NSRange shown = [self shown:i moving:moving];
    NSInteger below = (NSInteger)g.rows.count - (NSInteger)NSMaxRange(shown), above = (NSInteger)shown.location;
    NSColor *t2 = MMWindowColor(MMWindowInkText2), *t3 = MMWindowColor(MMWindowInkText3);

    // The header stays still: the title, how many, and how many rows wait under the fold.
    NSAttributedString *head = MMWindowJoin(@[MMWindowText(g.title, 11, NSFontWeightBold, t2),
                                              MMWindowText([NSString stringWithFormat:@"   %ld", (long)MMWindowTreeTopRows(g)], 11, NSFontWeightMedium, t3)]);
    MMWindowDraw(head, 14, f.origin.y + kHead / 2, -1);
    // Rows wait under the fold, or, once the group is scrolled to its end, above it. With all of them in view the
    // header says what they are sorted by.
    NSString *more = [self headerWord:i];
    if (more) MMWindowDraw(MMWindowText(more, 11, NSFontWeightRegular, below > 0 || above > 0 ? t2 : t3), f.size.width - 14, f.origin.y + kHead / 2, 1);
    if (g.note.length) MMWindowDrawBlock(g.note, 11, 10, NSFontWeightRegular, t2, 14, f.origin.y + kHead, f.size.width - 28, -1, 0, kNote);
    if (box.size.height <= 0) return;
    if (!g.rows.count) {
        if (g.emptyNote.length) MMWindowDrawBlock(g.emptyNote, 12, 10, NSFontWeightRegular, t3, 14, box.origin.y + kRow / 2, f.size.width - 28, -1, 0, 26);
        return;
    }
    if (!shown.length) return;

    BOOL hasHour = HasHour(g);
    CGContextRef cg = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(cg);
    CGContextClipToRect(cg, box);
    // Where a fade is due, the rows go into a layer of their own, so it thins the rows and not the glass.
    BOOL fadeFoot = below > 0, fadeHead = off > 0.5;
    if (fadeFoot || fadeHead) CGContextBeginTransparencyLayer(cg, NULL);
    CGFloat foot = NSMaxY(box), stretch = [self stretch:i shown:shown box:box offset:off];
    NSMutableArray<NSArray *> *lines = [NSMutableArray new];
    for (NSUInteger r = shown.location; r < NSMaxRange(shown); r++) {
        NSRect at = [self rowRect:(NSInteger)r in:i box:box offset:off shown:shown stretch:stretch];
        MMWindowRow *row = [self drawn:(NSInteger)r in:i];
        CGFloat lead = _leads[i][r].doubleValue;
        if (lead > 0) [self drawProjectOf:row in:g top:NSMinY(at) - lead];
        MMWindowRowLook look = [row.key isEqualToString:_hotKey] ? MMWindowRowActive : [row.key isEqualToString:_hoverKey] ? MMWindowRowHover : MMWindowRowRest;
        MMWindowTreeDrawRow(row, [self nameOf:row in:g], at, g.side, hasHour, look, _rowHeight >= kTall);
        foot = NSMaxY(at);
        if (_trails[i][r] != NSNull.null) [lines addObject:@[_trails[i][r], @(foot)]];
    }
    // Where rows wait below, the last row shown fades as a whole. Once scrolled, so does the edge under the header.
    if (fadeFoot) Fade(cg, (moving ? NSMaxY(box) : foot) - kFade, moving ? NSMaxY(box) : foot);
    if (fadeHead) Fade(cg, NSMinY(box) + kTopFade, NSMinY(box));
    if (fadeFoot || fadeHead) CGContextEndTransparencyLayer(cg);
    // How many rows of a project wait below, under its last row shown: not faded, since it is what the fade means.
    for (NSArray *line in lines)
        MMWindowDraw(MMWindowText(line[0], 11, NSFontWeightRegular, t3), 36, [line[1] doubleValue] + MMListMore / 2 - 1, -1);
    CGContextRestoreGState(cg);

    // The overlay scroller shows only while the group moves.
    CGFloat content = _tops[i].lastObject.doubleValue;
    if (moving && content > box.size.height) {
        CGFloat h = MAX(18, box.size.height * box.size.height / content), y = box.origin.y + (box.size.height - h) * off / (content - box.size.height);
        [[NSColor colorWithWhite:1 alpha:0.34] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(f.size.width - 5, y + 1, 3, h - 2) xRadius:1.5 yRadius:1.5] fill];
    }
}

- (NSArray<NSString *> *)drawnNames {
    NSMutableArray *out = [NSMutableArray new];
    for (MMWindowGroup *g in _groups) {
        BOOL hasHour = HasHour(g);
        for (MMWindowRow *row in g.rows) [out addObject:[MMWindowRowNameAs(row, [self nameOf:row in:g], g.side, hasHour, NSMakeRect(5, 0, self.bounds.size.width - 10, kRow), NULL) componentsJoinedByString:@"\n"]];
    }
    return out;
}

- (NSRect)frameOfRow:(NSString *)key {
    for (NSInteger i = 0; i < (NSInteger)_groups.count && i < (NSInteger)_frames.count; i++) {
        MMWindowGroup *g = _groups[i];
        NSRange shown = [self shown:i moving:[_scrolling isEqualToString:g.key]];
        for (NSUInteger r = shown.location; r < NSMaxRange(shown); r++)
            if ([[self drawn:(NSInteger)r in:i].key isEqualToString:key]) return [self rowRect:(NSInteger)r in:i box:[self boxOf:i] offset:_offsets[g.key].doubleValue];
    }
    return NSZeroRect;
}

- (NSDictionary<NSString *, NSNumber *> *)offsets { return [_offsets copy]; }
- (CGFloat)rowHeight { return _rowHeight; }
- (NSArray<NSValue *> *)groupFrames { return [_frames copy]; }
- (NSArray<NSArray<NSNumber *> *> *)rowTops { return [_tops copy]; }
- (BOOL)showsSum { return _sumTop >= 0; }

#pragma mark Closing

/// The window closed. The next time it opens, every group starts at its first row.
- (void)rest {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideScroller) object:nil];
    _scrolling = nil; _known = nil;
    [_offsets removeAllObjects]; [_anchors removeAllObjects];
    self.needsDisplay = YES;
}

@end
