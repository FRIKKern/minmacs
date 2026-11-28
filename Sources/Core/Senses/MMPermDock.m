// Where the permissions panel stands beside System Settings, MMPermissions.h. Pure geometry: the window lookup is the
// probe's, and the panel's controller moves the window.
#import "Core/Senses/MMPermissions.h"

NSString *MMDockSideWord(MMDockSide side) {
    switch (side) {
        case MMDockRight: return @"right";
        case MMDockLeft: return @"left";
        case MMDockOver: return @"over";
        case MMDockCentered: break;
    }
    return @"centered";
}

CGRect MMDockFromCG(CGRect cg, CGFloat primaryHeight) {
    return CGRectMake(cg.origin.x, primaryHeight - cg.origin.y - cg.size.height, cg.size.width, cg.size.height);
}

/// The screen that holds most of r, or -1 when none touches it.
static NSInteger ScreenOf(CGRect r, const CGRect *frames, NSInteger count) {
    NSInteger best = -1;
    CGFloat most = 0;
    for (NSInteger i = 0; i < count; i++) {
        CGRect x = CGRectIntersection(r, frames[i]);
        CGFloat a = CGRectIsNull(x) ? 0 : x.size.width * x.size.height;
        if (a > most) { most = a; best = i; }
    }
    return best;
}

MMDock MMDockPlace(CGSize panel, CGFloat minHeight, BOOL found, CGRect settings, const CGRect *frames, const CGRect *visible, NSInteger count, CGFloat gap) {
    MMDock d = { CGRectMake(0, 0, panel.width, MAX(panel.height, minHeight)), MMDockCentered, 0 };
    if (count <= 0) return d;
    NSInteger s = found ? ScreenOf(settings, frames, count) : -1;
    if (s < 0) {
        // No System Settings to stand beside: centered on the first screen, a little above the middle, as a window opens.
        CGRect v = visible[0];
        CGFloat h = MIN(d.frame.size.height, v.size.height);
        d.frame = CGRectMake(round(CGRectGetMidX(v) - panel.width / 2), round(CGRectGetMinY(v) + (v.size.height - h) * 0.6), panel.width, h);
        return d;
    }
    CGRect v = visible[s];
    d.screen = s;
    // As tall as Settings, so the two read as one pair, but never shorter than the panel needs or taller than the screen.
    CGFloat h = MIN(MAX(settings.size.height, minHeight), v.size.height);
    CGFloat top = MIN(CGRectGetMaxY(settings), CGRectGetMaxY(v));
    CGFloat y = MAX(top - h, CGRectGetMinY(v));
    CGFloat right = CGRectGetMaxX(settings) + gap, left = CGRectGetMinX(settings) - gap - panel.width;
    CGFloat x;
    if (right + panel.width <= CGRectGetMaxX(v)) { x = right; d.side = MMDockRight; }
    else if (left >= CGRectGetMinX(v)) { x = left; d.side = MMDockLeft; }
    else { x = CGRectGetMaxX(v) - panel.width; d.side = MMDockOver; }
    d.frame = CGRectMake(round(x), round(y), panel.width, round(h));
    return d;
}

CGFloat MMDockCornerRadius(NSInteger major) {
    // macOS 26 rounds a window with a toolbar and sidebar, as System Settings is, much more than macOS 14 and 15.
    return major >= 26 ? 26 : 10;
}
