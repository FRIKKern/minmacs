#import "MMObservatoryWindow.h"
#include "Core/V2/MMState.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

MMHUDMode MMObservatoryModeForAppearanceName(NSAppearanceName name) {
    if ([name isEqual:NSAppearanceNameAccessibilityHighContrastDarkAqua]) return MMHUDHighContrastDark;
    if ([name isEqual:NSAppearanceNameAccessibilityHighContrastAqua]) return MMHUDHighContrastLight;
    if ([name isEqual:NSAppearanceNameDarkAqua]) return MMHUDDark;
    return MMHUDLight;
}

NSString * _Nullable MMObservatorySnapshotPathForHome(NSString * _Nullable home) {
    if (![home hasPrefix:@"/"] || [home containsString:@"\0"]) return nil;
    return [home stringByAppendingPathComponent:@"Library/Application Support/MinMacs/v2/" MMHUDFile];
}

// Resolve parent aliases such as /tmp, then refuse any new link on the physical path.
static int MMOpenHUDSnapshot(NSString *path) {
    if (!path.length || [path containsString:@"\0"] || [path hasSuffix:@"/"]) return -1;
    NSString *parent = path.stringByDeletingLastPathComponent;
    if (!parent.length) parent = @".";
    // The fileSystemRepresentation getter can throw for unencodable paths.
    char directory[PATH_MAX], leaf[PATH_MAX], resolved[PATH_MAX];
    if (![parent getFileSystemRepresentation:directory maxLength:sizeof directory] ||
        ![path.lastPathComponent getFileSystemRepresentation:leaf maxLength:sizeof leaf] ||
        !realpath(directory, resolved)) return -1;

    int dirfd = open(resolved, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
    if (dirfd < 0) return -1;
    int fd = openat(dirfd, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_NOCTTY);
    close(dirfd);
    return fd;
}

static NSData *MMHUDSnapshot(NSString *path) {
    int fd = MMOpenHUDSnapshot(path);
    if (fd < 0) return nil;
    struct stat st;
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
    _stage.frame = NSMakeRect((size.width - width) / 2, 16, width, MAX(0, size.height - 32));
}

/// The app has no menu bar of its own, so Command-Q is the panel's, as in the menu window.
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSEventModifierFlags flags = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    // AppKit also offers a key no window took to every other window.
    if (self.window.isKeyWindow && (flags & ~NSEventModifierFlagCapsLock) == NSEventModifierFlagCommand &&
        [e.charactersIgnoringModifiers.lowercaseString isEqualToString:@"q"]) {
        [NSApp terminate:nil];
        return YES;
    }
    return [super performKeyEquivalent:e];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    NSAppearanceName match = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameAccessibilityHighContrastDarkAqua, NSAppearanceNameAccessibilityHighContrastAqua,
        NSAppearanceNameDarkAqua, NSAppearanceNameAqua
    ]];
    MMHUDMode mode = MMObservatoryModeForAppearanceName(match);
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
    NSPanel *window = [[NSPanel alloc] initWithContentRect:frame styleMask:style
                                                   backing:NSBackingStoreBuffered defer:YES];
    window.hidesOnDeactivate = NO;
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

- (NSScrollView *)reviewDetails:(NSString *)details {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(0, 0, 480, 300);
    scroll.hasVerticalScroller = YES;
    NSTextView *text = (NSTextView *)scroll.documentView;
    text.editable = NO;
    text.selectable = YES;
    text.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    text.textContainer.widthTracksTextView = YES;
    text.textContainer.lineBreakMode = NSLineBreakByCharWrapping;
    text.string = details;
    [text scrollRangeToVisible:NSMakeRange(0, 0)];
    return scroll;
}

- (BOOL)reloadFromHome:(NSString * _Nullable)home now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    NSString *path = MMObservatorySnapshotPathForHome(home);
    if (!path)
        return [_observatory presentData:[NSData data] now:now monotonicSec:mono reclaim:reclaim
                        completedReceipt:completed reduceMotion:reduceMotion];
    return [self reloadFromPath:path now:now monotonicSec:mono reclaim:reclaim
               completedReceipt:completed reduceMotion:reduceMotion];
}

- (BOOL)reloadFromPath:(NSString *)path now:(uint64_t)now monotonicSec:(uint64_t)mono
               reclaim:(const MMHUDReclaim *)reclaim completedReceipt:(BOOL)completed reduceMotion:(BOOL)reduceMotion {
    // Empty input takes the presenter's normal unavailable path, including Minnie and the button.
    NSData *data = MMHUDSnapshot(path) ?: [NSData data];
    return [_observatory presentData:data now:now monotonicSec:mono reclaim:reclaim
                    completedReceipt:completed reduceMotion:reduceMotion];
}

@end
