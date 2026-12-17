#import "MMObservatoryWindow.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

// Keep the Cocoa-only UI link independent of Core. Reject special files before
// open and recheck the descriptor in case the name changed underneath us.
static NSData *MMHUDSnapshot(NSString *path) {
    if (!path.length || [path containsString:@"\0"]) return nil;
    const char *name = path.fileSystemRepresentation;
    struct stat st;
    if (!name || lstat(name, &st) || !S_ISREG(st.st_mode)) return nil;
    int fd = open(name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY | O_NOFOLLOW_ANY);
    if (fd < 0) return nil;
    NSMutableData *data = nil;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= MMHUDStateMaxBytes) {
        data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
        NSUInteger used = 0;
        while (used < data.length) {
            ssize_t n = read(fd, (char *)data.mutableBytes + used, data.length - used);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            used += (NSUInteger)n;
        }
        // Never present a prefix if the snapshot shrank or grew during the read.
        if (used != data.length || fstat(fd, &st) || st.st_size != (off_t)used) data = nil;
    }
    close(fd);
    return data;
}

@interface MMObservatoryPanel : NSView
@property (nonatomic, strong) MMObservatoryView *stage;
@end

@implementation MMObservatoryPanel

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    self.needsLayout = YES;
}

- (void)layout {
    [super layout];
    NSSize size = self.bounds.size;
    CGFloat width = MMHUDColumnsForWidth(size.width).stageWidth;
    _stage.frame = NSMakeRect(floor((size.width - width) / 2), 16, width, MAX(0, size.height - 32));
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    NSAppearance *appearance = self.effectiveAppearance;
    BOOL dark = [appearance.name containsString:@"Dark"];
    BOOL contrast = [appearance.name containsString:@"HighContrast"];
    MMHUDMode mode = contrast ? (dark ? MMHUDHighContrastDark : MMHUDHighContrastLight)
                              : (dark ? MMHUDDark : MMHUDLight);
    uint32_t rgb = MMHUDEvergreen[MMHUDGlass][mode];
    [[NSColor colorWithSRGBRed:(rgb >> 16) / 255. green:((rgb >> 8) & 255) / 255.
                          blue:(rgb & 255) / 255. alpha:1] setFill];
    NSRectFill(dirtyRect);
}

@end

@implementation MMObservatoryWindow

- (instancetype)initWithHost:(NSString *)host review:(void (^)(void))review {
    NSRect frame = {NSZeroPoint, MMHUDPanelSize};
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:style
                                                   backing:NSBackingStoreBuffered defer:YES];
    if ((self = [super initWithWindow:window])) {
        window.title = @"Quiet Observatory";
        window.releasedWhenClosed = NO;
        window.animationBehavior = NSWindowAnimationBehaviorNone;
        _observatory = [[MMObservatoryView alloc] initWithHost:host review:review];
        NSSize minimum = _observatory.frame.size;
        window.contentMinSize = NSMakeSize(minimum.width + 32, minimum.height + 32);
        MMObservatoryPanel *panel = [[MMObservatoryPanel alloc] initWithFrame:frame];
        panel.stage = _observatory;
        [panel addSubview:_observatory];
        window.contentView = panel;
        panel.needsLayout = YES;
        [window center];
    }
    return self;
}

- (BOOL)reloadFromPath:(NSString *)path now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    // Empty input takes the presenter's normal unavailable path, including Minnie and the button.
    NSData *data = MMHUDSnapshot(path) ?: [NSData data];
    return [_observatory presentData:data now:now monotonicSec:mono reclaim:reclaim
                    completedReceipt:completed reduceMotion:reduceMotion];
}

@end
