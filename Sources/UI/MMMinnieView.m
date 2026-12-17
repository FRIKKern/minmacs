#import "MMMinnieView.h"
#import <QuartzCore/QuartzCore.h>

// scripts/hero/minnie.mjs, face(). The 22-stitch head sits in a 24-stitch
// square. The compact grid has its own outline so no stitch is fractional.
static const char Head[][23] = {
    "......##########......",
    "...###affffffffa###...",
    "..#ee#fffaaffffafee#..",
    ".#emm#fattaaattaf#me#.",
    "#emm#afaaffffaafa#mme#",
    "#emm#ffftfffftfff#mme#",
    "#ee#fattatfftattaf#ee#",
    "#ee#aaaaaffffaaaaa#ee#",
    ".##taaaaaffffaaaaat##.",
    "..#aaaaaaattaaaaaaa#..",
    "..#aaaaat####taaaaa#..",
    "..#taaat#ew###taaat#..",
    "...#aat#ee##ee#taa#...",
    "...#tat#e####e#tat#...",
    "....#ta##emme##at#....",
    ".....#ta######at#.....",
    "......##tttttt##......",
    "........######........",
};
static const char EarsUp[][23] = {
    ".###..............###.",
    ".#ee##############ee#.",
    "#eemm#affffffffa#mmee#",
    "#eemm#fffaaffffaf#mee#",
    "#emm#tfattaaattaft#me#",
    "#ee#tafaaffffaafat#ee#",
    ".##taffftfffftfffat##.",
    "..#tfattatfftattaft#..",
    "..#aaaaaaffffaaaaaa#..",
    "..#taaaaaffffaaaaat#..",
};
static const char SmallHead[][19] = {
    ".....########.....",
    "..###affffffa###..",
    ".#em#fffaafffaem#.",
    "#emm#fattatta#mme#",
    "#em#afffffftfa#me#",
    "#ee#fatattataf#ee#",
    ".##taaaaffaaaat##.",
    "..#aaaaattaaaaa#..",
    "..#aaat####taaa#..",
    "..#tat#ew###tat#..",
    "...#a#ee##ee#a#...",
    "...#t#e####e#t#...",
    "....#a##mm##a#....",
    ".....#t####t#.....",
    "......######......",
};

typedef enum { Sleep, Drowsy, Peek, Awake, Perk } Pose;
static const char Eyes[][4][6] = {
    [Sleep]  = {".....", ".....", "#...#", ".###."},
    [Drowsy] = {".....", ".....", "#####", ".###."},
    [Peek]   = {".....", ".###.", "#####", ".###."},
    [Awake]  = {".###.", "##w##", "#####", ".###."},
    [Perk]   = {".....", ".###.", "##.##", "#...#"},
};

static const char *Row(Pose pose, int y, BOOL small) {
    if (small) {
        if (pose == Perk) {
            if (y == -1) return ".###..........###.";
            if (y == 0) return "#ee############ee#";
            if (y == 1) return "#emm#affffffa#mme#";
            if (y == 12) return "....#a##rr##a#....";
            if (y == 13) return ".....#t#rr#t#.....";
        }
        return SmallHead[y];
    }
    if (pose == Perk) {
        if (y < 9) return EarsUp[y + 1];
        if (y == 14) return "....#ta##erre##at#....";
        if (y == 15) return ".....#ta##rr##at#.....";
    }
    // Keep the alert ear but reserve pink for a completed receipt.
    if (pose == Awake && y == 1) return "...###affffffffa####..";
    if (pose == Awake && y == 2) return "..#ee#fffaaffffafeme#.";
    return Head[y];
}

static uint32_t Wool(char stitch) {
    switch (stitch) {
        case 'e': return 0x4B3934;
        case 'm': return 0x634A40;
        case 't': return 0xB8865E;
        case 'a': return 0xE3B880;
        case 'f': return 0xF6D49E;
        case 'w': return 0xFFFFFF;
        case 'r': return MMMinnieTongueRGB;
        default:  return 0x261F20;
    }
}

static id Face(NSUInteger points, NSUInteger grid, Pose pose) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, points, points, 8, 0, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;

    BOOL small = grid == 18;
    int top = small ? 1 : 3, left = small ? 0 : 1, eyeTop = small ? 5 : 7;
    CGFloat size = points / grid;
    CGContextClearRect(ctx, CGRectMake(0, 0, points, points));
    CGContextTranslateCTM(ctx, left * size, points - top * size);
    CGContextScaleCTM(ctx, size, -size);
    CGContextSetShouldAntialias(ctx, false);
    CGContextSetFillColorSpace(ctx, CGBitmapContextGetColorSpace(ctx));
    for (int y = pose == Perk ? -1 : 0; y < (small ? 15 : 18); y++) {
        char row[23];
        strlcpy(row, Row(pose, y, small), sizeof row);
        if (y >= eyeTop && y < eyeTop + 4) {
            const char *eye = Eyes[pose][y - eyeTop];
            for (int i = 0; i < 5; i++) {
                if (eye[i] != '.') row[(small ? 3 : 4) + i] = row[(small ? 10 : 13) + i] = eye[i];
            }
        }
        for (int x = 0; row[x]; ) {
            int start = x++;
            while (row[x] == row[start]) x++;
            if (row[start] == '.') continue;
            uint32_t rgb = Wool(row[start]);
            CGFloat color[] = {(rgb >> 16) / 255., ((rgb >> 8) & 255) / 255., (rgb & 255) / 255., 1};
            CGContextSetFillColor(ctx, color);
            CGContextFillRect(ctx, CGRectMake(start, y, x - start, 1));
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return CFBridgingRelease(image);
}

NSArray *MMMinnieFaceFrames(NSUInteger points, MMMinnieMood from, MMMinnieMood to, BOOL reduceMotion) {
    NSUInteger grid = MMMinnieStitches(points);
    if (!grid) return @[];
    Pose pose = to == MMMinnieJoyful ? Perk : to == MMMinnieHungry ? Awake : Sleep;
    id still = Face(points, grid, pose);
    if (!still) return @[];
    if (!reduceMotion && from == MMMinnieResting && to == MMMinnieHungry) {
        id drowsy = Face(points, grid, Drowsy), peek = Face(points, grid, Peek);
        if (drowsy && peek) return @[drowsy, peek, still];
    }
    return @[still];
}

@implementation MMMinnieView {
    MMMinnieMood _mood, _shown;
    BOOL _reduceMotion;
    id _motionObserver;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    }
    return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    if (_motionObserver) {
        [center removeObserver:_motionObserver];
        _motionObserver = nil;
    }
    [self.layer removeAnimationForKey:@"wake"];
    _shown = _mood;
    if (!self.window) return;
    self.needsDisplay = YES;
    __weak MMMinnieView *weakSelf = self;
    _motionObserver = [center addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                         object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        (void)note;
        if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
            [weakSelf.layer removeAnimationForKey:@"wake"];
    }];
}

- (void)dealloc {
    if (_motionObserver) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:_motionObserver];
}

- (void)showFreshness:(MMHUDFreshness)freshness cleanable:(BOOL)cleanable completedReceipt:(BOOL)completed {
    [self showMood:MMMinnieMoodFor(freshness, cleanable, completed) reduceMotion:NO];
}

- (void)showMood:(MMMinnieMood)next reduceMotion:(BOOL)reduceMotion {
    if (next != _mood || (reduceMotion && !_reduceMotion)) [self.layer removeAnimationForKey:@"wake"];
    _reduceMotion = reduceMotion;
    if (next == _mood) return;
    _mood = next;
    self.needsDisplay = YES;
}

- (void)updateLayer {
    CALayer *layer = self.layer;
    [layer removeAnimationForKey:@"wake"];
    NSSize size = self.bounds.size;
    NSUInteger points = size.width == size.height && size.width > 0 && size.width <= 240 &&
                        size.width == floor(size.width) ? (NSUInteger)size.width : 0;
    BOOL still = _reduceMotion || !self.window.isVisible || self.isHiddenOrHasHiddenAncestor ||
                 NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    NSArray *frames = MMMinnieFaceFrames(points, _shown, _mood, still);
    _shown = _mood;
    layer.magnificationFilter = @"nearest";
    layer.contents = frames.lastObject;
    if (frames.count != 3) return;

    // As in MMWindowMotion, keep Cocoa-only render tools linkable. The two
    // intermediate poses last 220 and 160 ms, then the model layer takes over.
    CAKeyframeAnimation *wake = [(Class)NSClassFromString(@"CAKeyframeAnimation") animationWithKeyPath:@"contents"];
    if (!wake) return;
    wake.calculationMode = @"discrete";
    wake.values = frames;
    wake.keyTimes = @[@0, @(0.22 / 0.38), @1];
    wake.duration = 0.38;
    [layer addAnimation:wake forKey:@"wake"];
}

@end
