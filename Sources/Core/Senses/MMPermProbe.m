// The real permission probes, MMPermissions.h. Each is a read: no prompt, no write, nothing opened in System Settings.
// The panel calls them only while it is open, off main, D11.
#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <UserNotifications/UserNotifications.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#import "Core/Senses/MMPermissions.h"

#ifndef MM_TESTS
static
#endif
NSInteger MMProbeDiskPaths(NSArray<NSString *> *paths) {
    BOOL refused = NO;
    for (NSString *p in paths) {
        int fd;
        do {
            fd = open(p.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
        } while (fd < 0 && errno == EINTR);
        if (fd < 0) {
            if (errno == EPERM || errno == EACCES) refused = YES;
            continue;
        }
        struct stat st;
        BOOL regular = fstat(fd, &st) == 0 && S_ISREG(st.st_mode);
        close(fd);
        if (regular) return 1;
    }
    return refused ? 0 : -1;
}

static NSNumber *MMWindowNumber(NSDictionary *row, NSString *key) {
    id value = row[key];
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

#ifndef MM_TESTS
static
#endif
BOOL MMFindSettingsWindow(NSArray *windows, pid_t pid, CGRect *frame) {
    if (pid <= 0 || !frame) return NO;
    CGFloat best = 0;
    for (id w in windows) {
        if (![w isKindOfClass:NSDictionary.class]) continue;
        if (![MMWindowNumber(w, (id)kCGWindowOwnerPID) isEqualToNumber:@(pid)] ||
            ![MMWindowNumber(w, (id)kCGWindowLayer) isEqualToNumber:@0]) continue;
        double alpha = MMWindowNumber(w, (id)kCGWindowAlpha).doubleValue;
        if (!isfinite(alpha) || alpha <= 0) continue;
        id bounds = w[(id)kCGWindowBounds];
        if (![bounds isKindOfClass:NSDictionary.class]) continue;
        NSNumber *x = MMWindowNumber(bounds, @"X"), *y = MMWindowNumber(bounds, @"Y");
        NSNumber *width = MMWindowNumber(bounds, @"Width"), *height = MMWindowNumber(bounds, @"Height");
        if (!x || !y || !width || !height) continue;
        CGRect r = CGRectMake(x.doubleValue, y.doubleValue, width.doubleValue, height.doubleValue);
        CGFloat area = r.size.width * r.size.height;
        if (!isfinite(CGRectGetMaxX(r)) || !isfinite(CGRectGetMaxY(r)) || !isfinite(area) ||
            r.size.width < 300 || r.size.height < 200 || area <= best) continue;
        best = area;
        *frame = r;
    }
    return best > 0;
}

@interface MMRealPermProbe : NSObject <MMPermProbe>
@end

@implementation MMRealPermProbe

/// The TCC database, opened read only. The descriptor is closed at once, and nothing is read from it.
- (NSInteger)fullDiskAccess {
    return MMProbeDiskPaths(@[[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/com.apple.TCC/TCC.db"],
                             @"/Library/Application Support/com.apple.TCC/TCC.db"]);
}

/// Only an app with a bundle id may ask UNUserNotificationCenter: a bare binary, such as a check, reads unknown.
- (void)notificationSettings:(void (^)(MMNoteSettings))done {
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    if (!bid.length || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) { done((MMNoteSettings){0}); return; }
    [UNUserNotificationCenter.currentNotificationCenter getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st) {
        MMNoteSettings n = {0};
        if (!st) { done(n); return; }
        switch (st.authorizationStatus) {
            case UNAuthorizationStatusNotDetermined: n.auth = MMNoteAuthNotDetermined; break;
            case UNAuthorizationStatusDenied: n.auth = MMNoteAuthDenied; break;
            case UNAuthorizationStatusAuthorized: n.auth = MMNoteAuthAuthorized; break;
            case UNAuthorizationStatusProvisional: n.auth = MMNoteAuthProvisional; break;
            default: done(n); return;
        }
        switch (st.alertStyle) {
            case UNAlertStyleNone: n.style = MMNoteStyleNone; break;
            case UNAlertStyleBanner: n.style = MMNoteStyleBanner; break;
            case UNAlertStyleAlert: n.style = MMNoteStyleAlert; break;
            default: done((MMNoteSettings){0}); return;
        }
        MMNoteSwitch (^sw)(UNNotificationSetting) = ^MMNoteSwitch(UNNotificationSetting v) {
            switch (v) {
                case UNNotificationSettingEnabled: return MMNoteSwitchOn;
                case UNNotificationSettingDisabled: return MMNoteSwitchOff;
                case UNNotificationSettingNotSupported: return MMNoteSwitchNotSupported;
                default: return (MMNoteSwitch)-1;
            }
        };
        n.center = sw(st.notificationCenterSetting);
        n.lockScreen = sw(st.lockScreenSetting);
        done(n);
    }];
}

/// Asked of macOS with askUserIfNeeded off, so no prompt ever shows from here.
- (NSArray<MMAutoTarget *> *)automation {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *bid in MMAutoBrowsers()) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:bid].firstObject;
        if (!app) continue;
        pid_t pid = app.processIdentifier;
        AEAddressDesc target = { typeNull, NULL };
        MMAutoAnswer answer = MMAutoUnknown;
        if (AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target) == noErr) {
            OSStatus st = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false);
            AEDisposeDesc(&target);
            if (st == noErr) answer = MMAutoGranted;
            else if (st == errAEEventNotPermitted) answer = MMAutoDenied;
            else if (st == errAEEventWouldRequireUserConsent) answer = MMAutoWouldAsk;
            else if (st == procNotFound) answer = MMAutoNotRunning;
        }
        [out addObject:[MMAutoTarget target:bid name:app.localizedName ?: bid answer:answer]];
    }
    return out;
}

/// The bounds of System Settings' windows, which CoreGraphics gives without Screen Recording: only names need that.
- (BOOL)settingsWindow:(CGRect *)frame {
    if (!frame) return NO;
    NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.systempreferences"].firstObject;
    if (!app) return NO;
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return NO;
    return MMFindSettingsWindow(CFBridgingRelease(list), app.processIdentifier, frame);
}

@end

static id<MMPermProbe> gProbe;
static NSInteger gDiskLast = -1;
static NSTimeInterval gDiskUntil;

id<MMPermProbe> MMPermProbeNow(void) {
    @synchronized (MMRealPermProbe.class) {
        if (!gProbe) gProbe = [MMRealPermProbe new];
        return gProbe;
    }
}

#ifdef MM_TESTS
void MMUsePermProbe(id<MMPermProbe> probe) {
    @synchronized (MMRealPermProbe.class) { gProbe = probe; gDiskUntil = 0; }
}
#endif

NSInteger MMPermFullDiskQuick(void) {
    @synchronized (MMRealPermProbe.class) {
        if (NSProcessInfo.processInfo.systemUptime < gDiskUntil) return gDiskLast;
        gDiskLast = [MMPermProbeNow() fullDiskAccess];
        gDiskUntil = NSProcessInfo.processInfo.systemUptime + 60;
        return gDiskLast;
    }
}

void MMPermReadAll(id<MMPermProbe> probe, BOOL dropped, void (^done)(NSArray<MMPermStatus *> *)) {
    MMPermStatus *disk = MMPermFromFullDisk([probe fullDiskAccess], dropped);
    MMPermStatus *automation = MMPermFromAutomation([probe automation]);
    // The notification settings come back on a queue of their own. A read that never answers still ends: after two
    // seconds it says unknown, and an answer after that is dropped.
    __block BOOL answered = NO;
    NSObject *lock = [NSObject new];
    void (^finish)(MMNoteSettings) = ^(MMNoteSettings n) {
        @synchronized (lock) { if (answered) return; answered = YES; }
        done(@[disk, MMPermFromNotes(n), automation]);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        finish((MMNoteSettings){0});
    });
    [probe notificationSettings:finish];
}
