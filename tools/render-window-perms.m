// The permissions panel, drawn from its fixtures into build/render/perms/, in light and dark and both with Increase
// Contrast, with its checks. tools/render.m includes this file. It never opens System Settings and never reads a
// permission: the fixtures are made-up models, MMPermsFixture.
#import "UI/Window/MMPermsParts.h"

static const CGFloat kPermsShotHeight = 700;           // MMPermsMinHeight: the least the panel is ever given

static MMPermsView *PermsView(NSString *name, NSInteger side) {
    MMPermsView *v = [[MMPermsView alloc] initWithFrame:NSMakeRect(0, 0, MMPermsWidth, kPermsShotHeight)];
    v.cornerRadius = 26;                     // System Settings' radius on macOS 26, MMDockCornerRadius
    v.settingsSide = side;
    v.model = MMPermsFixture(name);
    return v;
}

/// Draws a view's own drawing and its subviews' into nothing, for the checks that read what was drawn.
static void PermsDraw(NSView *v, NSAppearance *ap) {
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [ap performAsCurrentDrawingAppearance:^{ [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep]; }];
}

static void PermsChecks(NSDictionary<NSString *, NSAppearance *> *appearances) {
    NSAppearance *light = appearances[@"light"] ?: [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    // Every string of every state: none past its box or its view, and no ellipsis but the one of Grant…, the macOS
    // word for a press that leads on to more.
    NSMutableArray<NSString *> *faults = [NSMutableArray new];
    __block NSMutableArray<NSString *> *seen = [NSMutableArray new];
    MMWindowWatchDraws(^(NSString *text, NSRect used, NSRect allowed, NSRect bounds) {
        [seen addObject:text];
        NSString *fault = nil;
        if (([text containsString:@"…"] && ![text isEqualToString:@"Grant…"]) || [text containsString:@"..."]) fault = @"ellipsis";
        else if (!NSIsEmptyRect(allowed) && (NSWidth(used) > NSWidth(allowed) + 1 || NSMaxY(used) > NSMaxY(allowed) + 1)) fault = @"past its box";
        else if (!NSIsEmptyRect(bounds) && (NSMinX(used) < NSMinX(bounds) - 1 || NSMaxX(used) > NSMaxX(bounds) + 1 || NSMaxY(used) > NSMaxY(bounds) + 1)) fault = @"past its view";
        if (fault && faults.count < 10) [faults addObject:[NSString stringWithFormat:@"%@: %@", fault, text]];
    });
    NSMutableArray *misaligned = [NSMutableArray new], *overlaps = [NSMutableArray new], *tall = [NSMutableArray new];
    for (NSString *name in MMPermsFixtureNames()) {
        MMPermsView *v = PermsView(name, -1);
        PermsDraw(v, light);
        // Every row's press ends at one right edge, and is centered on its row.
        NSArray<NSValue *> *rows = v.rowFrames;
        CGFloat right = -1;
        for (NSUInteger i = 0; i < rows.count; i++) {
            MMPermsButton *b = [v buttonFor:v.model.rows[i].rowID];
            if (right < 0) right = NSMaxX(b.frame);
            if (fabs(NSMaxX(b.frame) - right) > 0.01 || fabs(NSMidY(b.frame) - NSMidY(rows[i].rectValue)) > 0.5) [misaligned addObject:name];
            if (i > 0 && NSMinY(rows[i].rectValue) < NSMaxY(rows[i - 1].rectValue)) [overlaps addObject:name];
        }
        // The last row stands clear of the foot, at the least height the panel ever has.
        if (rows.count && NSMaxY(rows.lastObject.rectValue) > MMPermsMinHeight - 44 - 4)
            [tall addObject:[NSString stringWithFormat:@"%@ ends at %.0f", name, NSMaxY(rows.lastObject.rectValue)]];
    }
    MMWindowWatchDraws(nil);
    Check(faults.count == 0 && seen.count > 40, @"perms: in every state no string holds an ellipsis but Grant's, none is past its box and none leaves the panel",
          [faults componentsJoinedByString:@" | "]);
    Check(misaligned.count == 0, @"perms: every row's press ends at one right edge and is centered on its row", [misaligned componentsJoinedByString:@", "]);
    Check(overlaps.count == 0 && tall.count == 0, @"perms: the rows stand one under another and clear of the foot at the least height", [[overlaps arrayByAddingObjectsFromArray:tall] componentsJoinedByString:@", "]);
    NSArray *banned = @[@"LocoHost", @"WorkForest", @"Noo-Noo", @"Insomnia", @"!", @"(", @")", @"forever", @"permanently"];
    NSMutableArray *bad = [NSMutableArray new];
    for (NSString *s in seen) for (NSString *w in banned) if ([s containsString:w]) [bad addObject:s];
    Check(bad.count == 0, @"perms: the words follow DESIGN.md: no expert's name, no exclamation, no aside in parentheses", [bad componentsJoinedByString:@" | "]);

    MMPermsView *start = PermsView(@"start", -1);
    Check(!start.icon.hidden && fabs(NSMidX(start.icon.frame) - MMPermsWidth / 2) < 0.5 && [start.icon draggingItem] != nil,
          @"perms start: the icon to drag shows, centered, and carries a drag", @"");
    Check(PermsView(@"notifications", -1).icon.hidden && PermsView(@"done", -1).icon.hidden, @"perms: the icon shows only for a row added by a drag", @"");
    MMPermsView *done = PermsView(@"done", -1);
    BOOL greens = YES;
    for (MMPermsRow *r in done.model.rows) if (![done buttonFor:r.rowID].granted || [done buttonFor:r.rowID].enabled) greens = NO;
    Check(greens && done.model.allDone, @"perms done: every press is the green Granted pill and takes no press", @"");
    MMPermsForceReduceMotion(1);
    Check(PermsView(@"start", -1).showsStillHint && !PermsView(@"notifications", -1).showsStillHint, @"perms: under Reduce Motion the still arrow shows for the drag row only", @"");
    MMPermsForceReduceMotion(0);
    Check(!PermsView(@"start", -1).showsStillHint, @"perms: with motion the arrow is away, since the ghost shows the drag", @"");
    MMPermsForceReduceMotion(-1);
}

static void RenderPerms(NSString *out, NSDictionary<NSString *, NSAppearance *> *appearances, NSMutableArray *unwritten) {
    NSString *dir = [out stringByAppendingPathComponent:@"perms"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    PermsChecks(appearances);
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = appearances[mode];
        if (!ap) continue;
        MMWindowForceContrast([mode hasPrefix:@"contrast"]);
        NSMutableArray *shots = [MMPermsFixtureNames() mutableCopy];
        [shots addObject:@"start-still"];
        for (NSString *shot in shots) {
            BOOL still = [shot hasSuffix:@"-still"];
            MMPermsForceReduceMotion(still ? 1 : 0);
            MMPermsView *v = PermsView(still ? @"start" : shot, -1);
            NSString *path = [dir stringByAppendingFormat:@"/perms-%@-%@.png", shot, mode];
            if (!MMRenderView(v, path, ap)) [unwritten addObject:path.lastPathComponent];
        }
        MMPermsForceReduceMotion(-1);
    }
    MMWindowForceContrast(NO);
}
