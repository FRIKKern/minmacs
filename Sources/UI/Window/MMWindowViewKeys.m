// The window's keyboard handling: shortcuts, Escape, and the keys that move the active row.
#import "UI/Window/MMWindowViewParts.h"
#import "UI/Window/MMWindowTree.h"

/// Home and End: the side's first or last row. Page Down and Page Up: as many rows as the active row's group shows
/// now, stopping at the group's end, and from there on into the next group's first row or the one before's last.
/// With no active row, End takes the last row and the others the first.
static NSString *MMWindowPageKey(MMWindowListView *list, NSString *active, unsigned short code) {
    NSArray<NSString *> *keys = list.rowKeys;
    if (code == 119) return keys.lastObject;
    if (code == 115 || !active) return keys.firstObject;
    BOOL down = code == 121;
    NSInteger groups = (NSInteger)list.groups.count;
    for (NSInteger i = 0; i < groups; i++) {
        NSArray<NSString *> *order = [list drawnOrder:i];
        NSUInteger found = [order indexOfObject:active];
        if (found == NSNotFound) continue;
        NSInteger at = (NSInteger)found, last = (NSInteger)order.count - 1, step = MAX((NSInteger)[list shownKeys:i].count, 1);
        if (down && at < last) return order[(NSUInteger)MIN(at + step, last)];
        if (!down && at > 0) return order[(NSUInteger)MAX(at - step, 0)];
        for (NSInteger j = down ? i + 1 : i - 1; j >= 0 && j < groups; j += down ? 1 : -1) {
            NSArray<NSString *> *other = [list drawnOrder:j];
            if (other.count) return down ? other.firstObject : other.lastObject;
        }
        return active;
    }
    return active;
}

@implementation MMWindowView (Keys)

- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSEventModifierFlags flags = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    // Only the key window's keys are the window's own. AppKit also offers a key no window took to every other window.
    if (self.window.isKeyWindow && (flags & ~NSEventModifierFlagCapsLock) == NSEventModifierFlagCommand) {
        NSString *key = e.charactersIgnoringModifiers.lowercaseString;
        // The welcome has no Settings behind it: its two choices are on it.
        if ([key isEqualToString:@","]) { if (!self.showsWelcome && !_quiet) self.showsSettings = !self.showsSettings; return YES; }
        if ([key isEqualToString:@"q"]) { [self.host windowQuit]; return YES; }
        if ([self editKey:e]) return YES;
    }
    return [super performKeyEquivalent:e];
}

- (void)keyDown:(NSEvent *)e {
    // Return presses Start, wherever the keyboard is in the welcome.
    if (self.showsWelcome && !_started && !e.isARepeat && (e.keyCode == 36 || e.keyCode == 76)) { [_welcome pressStart]; return; }
    // Until the menu has arrived no key reaches it, Tab among them. Escape still closes the window.
    if (_quiet && e.keyCode != 53) return;
    // The Menu key and Shift-F10 open the active row's menu, as a right-click does.
    if (self.model && !self.showsWelcome && !self.showsSettings && [self menuKey:e]) return;
    if (e.keyCode == 53 && self.window.isKeyWindow) [self cancelOperation:nil];
    else if (!(self.model && !self.showsWelcome && !self.showsSettings && [self arrow:e.keyCode]) && ![self typeIntoAsk:e]) [super keyDown:e];
}

- (void)cancelOperation:(id)sender {
    if (!self.window.isKeyWindow) return;
    [self escape];
}

/// The arrow keys move the active row: up and down in its side, group after group, left and right to the row of
/// the other side at its height. With none active, the first row of the side the key points to. Home, End, Page Up
/// and Page Down (115, 119, 116, 121) move it on its side, the left one with none active. Scrolls it in view.
- (BOOL)arrow:(unsigned short)code {
    BOOL page = code == 115 || code == 119 || code == 116 || code == 121;
    if (!page && (code < 123 || code > 126)) return NO;
    // → opens a row with insides and ← closes it, or goes up to the row it is in, MMWindowTree.m.
    if (!page && [self treeArrow:code]) return YES;
    NSArray<NSString *> *left = _left.rowKeys, *right = _right.rowKeys;
    BOOL onLeft = _active && [left containsObject:_active], onRight = _active && [right containsObject:_active];
    NSString *next = nil;
    if (page) next = MMWindowPageKey(onRight || (!onLeft && !left.count) ? _right : _left, onLeft || onRight ? _active : nil, code);
    else if (!onLeft && !onRight) next = code == 124 ? right.firstObject ?: left.firstObject : left.firstObject ?: right.firstObject;
    else if (code == 125 || code == 126) {
        NSArray<NSString *> *side = onLeft ? left : right;
        NSInteger at = (NSInteger)[side indexOfObject:_active] + (code == 125 ? 1 : -1);
        next = side[(NSUInteger)MIN(MAX(at, 0), (NSInteger)side.count - 1)];
    } else if ((code == 123 && onRight) || (code == 124 && onLeft)) {
        MMWindowListView *from = onLeft ? _left : _right, *to = onLeft ? _right : _left;
        CGFloat y = NSMidY([from frameOfRow:_active]), best = CGFLOAT_MAX;
        for (NSString *k in to.rowKeys) {
            NSRect f = [to frameOfRow:k];
            if (NSIsEmptyRect(f) || fabs(NSMidY(f) - y) >= best) continue;
            best = fabs(NSMidY(f) - y); next = k;
        }
        next = next ?: to.rowKeys.firstObject ?: _active;
    } else next = _active;
    if (next) { [_left reveal:next]; [_right reveal:next]; }
    // The keyboard picks what the middle tells: the row under the pointer gives it back once the pointer moves again.
    _hovered = nil;
    self.activeRow = next;
    return YES;
}

@end
