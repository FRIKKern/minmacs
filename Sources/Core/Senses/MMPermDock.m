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

static BOOL MMUsableRect(CGRect r) {
    return isfinite(r.origin.x) && isfinite(r.origin.y) &&
           r.size.width > 0 && r.size.height > 0 && isfinite(CGRectGetMaxX(r)) && isfinite(CGRectGetMaxY(r));
}

CGRect MMDockFromCG(CGRect cg, CGFloat primaryHeight) {
    if (!MMUsableRect(cg) || !isfinite(primaryHeight) || primaryHeight <= 0) return CGRectNull;
    return CGRectMake(cg.origin.x, primaryHeight - CGRectGetMaxY(cg), cg.size.width, cg.size.height);
}

MMDock MMDockPlace(CGSize panel, CGFloat minHeight, BOOL found, CGRect settings, const CGRect *frames, const CGRect *visible, NSInteger count, CGFloat gap) {
    panel.width = isfinite(panel.width) ? MAX(0, panel.width) : 0;
    panel.height = isfinite(panel.height) ? MAX(0, panel.height) : 0;
    minHeight = isfinite(minHeight) ? MAX(0, minHeight) : 0;
    gap = isfinite(gap) ? MAX(0, gap) : 0;
    MMDock d = { CGRectMake(0, 0, panel.width, MAX(panel.height, minHeight)), MMDockCentered, 0 };
    if (!visible) return d;
    BOOL match = found && frames && MMUsableRect(settings);
    NSInteger s = -1;
    CGFloat most = 0;
    for (NSInteger i = 0; i < count; i++) {
        if (!MMUsableRect(visible[i])) continue;
        if (s < 0) s = i;
        if (!match || !MMUsableRect(frames[i])) continue;
        CGRect overlap = CGRectIntersection(settings, frames[i]);
        CGFloat area = CGRectIsNull(overlap) ? 0 : overlap.size.width * overlap.size.height;
        if (area > most) { most = area; s = i; }
    }
    if (s < 0) return d;
    CGRect v = visible[s];
    d.screen = s;
    CGFloat w = MIN(panel.width, v.size.width);
    CGFloat h = MIN(round(most > 0 ? MAX(settings.size.height, minHeight) : d.frame.size.height), v.size.height);
    CGFloat x, y;
    if (most == 0) {
        // No System Settings to stand beside: centered on the first screen, a little above the middle, as a window opens.
        x = CGRectGetMidX(v) - w / 2;
        y = CGRectGetMinY(v) + (v.size.height - h) * 0.6;
    } else {
        y = MIN(CGRectGetMaxY(settings), CGRectGetMaxY(v)) - h;
        CGFloat right = CGRectGetMaxX(settings) + gap, left = CGRectGetMinX(settings) - gap - w;
        if (right + w <= CGRectGetMaxX(v)) { x = right; d.side = MMDockRight; }
        else if (left >= CGRectGetMinX(v)) { x = left; d.side = MMDockLeft; }
        else { x = CGRectGetMaxX(v) - w; d.side = MMDockOver; }
    }
    x = MAX(CGRectGetMinX(v), MIN(round(x), CGRectGetMaxX(v) - w));
    y = MAX(CGRectGetMinY(v), MIN(round(y), CGRectGetMaxY(v) - h));
    d.frame = CGRectMake(x, y, w, h);
    return d;
}

CGFloat MMDockCornerRadius(NSInteger major) {
    // macOS 26 rounds a window with a toolbar and sidebar, as System Settings is, much more than macOS 14 and 15.
    return major >= 26 ? 26 : 10;
}
