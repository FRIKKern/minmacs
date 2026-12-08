// VoiceOver's reading of the middle, cut from MMWindowMiddle.m: a story's lines by the sums its drawing uses, or the
// strip's two sides, then the subviews.
#import "UI/Window/MMWindowMiddleParts.h"
#import "UI/MMFormat.h"

@implementation MMWindowMiddleView (Spoken)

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
        say(MMMiddleRingWords(self.model, row), MMMiddleRingRect(x, w));
        BOOL disk = row.kind == MMWindowWorktree || row.kind == MMWindowCache;
        NSMutableArray<NSString *> *numbers = [NSMutableArray new];
        if (row.sizeDetail) [numbers addObject:[NSString stringWithFormat:@"%@ %@", disk ? @"Disk" : @"Memory", row.sizeDetail.lowercaseString]];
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
            MMMiddleFateLine(row.fate, NSColor.whiteColor, w - 19, &h);
            say([@[row.fate.lead ?: @"", row.fate.note ?: @""] componentsJoinedByString:@" "], NSMakeRect(x, y, w, h));
        }
        // A worktree's pull request, as MMMiddlePullBlock draws it and only when it shows whole: its line, its title, its milestone.
        MMWindowPull *pull = row.pull;
        CGFloat at = [self pullTop:row], need = pull ? MMMiddlePullBlock(pull, x, at, w, NO, NULL) : 0;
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
        CGFloat column = MMMiddleFactColumn(facts), bottom = [self storyBottom];
        y = [self factsTop:row];
        BOOL whole = YES;
        for (MMWindowFact *f in facts) {
            CGFloat room = MMMiddleValueRoom(row, f, w, column);
            CGFloat h = MAX(ceil([[self value:f] boundingRectWithSize:NSMakeSize(room, 400) options:NSStringDrawingUsesLineFragmentOrigin].size.height), 16);
            if (y + h > bottom) { whole = NO; break; }
            say([NSString stringWithFormat:@"%@, %@", f.label, f.value ?: @""], NSMakeRect(x, y, w, h));
            y += h + 6;
        }
        // Under the facts, as drawStory: draws them: a category's processes, or a row's biggest members with their sizes.
        if (whole && row.kind == MMWindowSystem && row.members.count) [self sayRest:row from:y to:say];
        else if (whole && row.members.count) {
            NSInteger outer = 0;
            NSArray<NSArray *> *lines = MMMiddleMemberLines(row, y, w, bottom, disk, &outer);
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
