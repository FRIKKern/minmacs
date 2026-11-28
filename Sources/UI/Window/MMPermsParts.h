// What the permissions panel's view files share. Only Sources/UI/Window/MMPerms*.m and the render tool import this.
// The panel follows the system's appearance, light or dark, unlike the menu window's dark glass, since it stands
// beside System Settings and should read as its companion. Its accent is MinMacs's own warm orange.
#import "UI/Window/MMPermsUI.h"
#import "UI/Window/MMWindowParts.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MMPermsInk) {
    MMPermsInkBack = 0,     // the panel
    MMPermsInkEdge,         // its hairline edge
    MMPermsInkText,         // titles
    MMPermsInkText2,        // what a row unlocks
    MMPermsInkText3,        // the quietest lines
    MMPermsInkWell,         // the icon's well and a quiet wash
    MMPermsInkLine,         // hairlines between parts
    MMPermsInkAccent,       // MinMacs's orange
    MMPermsInkAccentWash,   // the row worked on, and the instruction
    MMPermsInkGreen,        // granted: the check and its words
    MMPermsInkGreenWash,    // granted: the pill
    MMPermsInkAmber,        // in the list but off
};
/// The ink for the current drawing appearance, with Increase Contrast.
NSColor *MMPermsColor(MMPermsInk ink);
BOOL MMPermsDark(void);

@interface MMPermsButton ()
/// Sets what VoiceOver reads and the tooltip from the kind and the state.
- (void)say;
@end

/// Text drawn whole, through the window's own block drawing, so the render's checks read every string.
static inline CGFloat MMPermsBlock(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color, CGFloat x, CGFloat y, CGFloat width, CGFloat room) {
    return MMWindowDrawBlock(text, size, size, weight, color, x, y, width, -1, -1, room);
}

/// An SF Symbol tinted one color, drawn centered in r at a point size.
void MMPermsDrawSymbol(NSString *name, NSRect r, CGFloat pointSize, NSFontWeight weight, NSColor *color);

NS_ASSUME_NONNULL_END
