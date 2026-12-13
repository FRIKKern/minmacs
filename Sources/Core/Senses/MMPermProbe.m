// The real permission probes, MMPermissions.h. Each is a read: no prompt, no write, nothing opened in System Settings.
// The panel calls them only while it is open, off main, D11.
#import <AppKit/AppKit.h>
#import <CoreServices/CoreServices.h>
#import <UserNotifications/UserNotifications.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#import "Core/Senses/MMPermissions.h"
#import "Core/MMCore.h"

#ifndef MM_TESTS
static
#endif
NSInteger MMProbeDiskPaths(NSArray<NSString *> *paths, int (*MMOpenPath)(const char *, int, ...)) {
    BOOL refused = NO;
    for (NSString *p in paths) {
        int fd;
        do {
            fd = MMOpenPath(p.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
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

@interface MMRealPermProbe : NSObject <MMPermProbe>
@end

@implementation MMRealPermProbe

/// The TCC database, opened read only. Its folder is one macOS guards for Full Disk Access alone, so the open
/// succeeds only with it. The descriptor is closed at once, and nothing is read from it.
- (NSInteger)fullDiskAccess {
    if (getenv("MINMACS_HOME") || getenv("MINMACS_PREFS_TRIPWIRE")) return -1;
    return MMProbeDiskPaths(@[[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/com.apple.TCC/TCC.db"],
                             @"/Library/Application Support/com.apple.TCC/TCC.db"], open);
}

/// Only an app with a bundle id may ask UNUserNotificationCenter: a bare binary, such as a check, reads unknown.
- (void)notificationSettings:(void (^)(MMNoteSettings))done {
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    if (!bid.length || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) { done((MMNoteSettings){0}); return; }
    [UNUserNotificationCenter.currentNotificationCenter getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *st) {
        MMNoteSettings n = {0};
        switch (st.authorizationStatus) {
            case UNAuthorizationStatusNotDetermined: n.auth = MMNoteAuthNotDetermined; break;
            case UNAuthorizationStatusDenied: n.auth = MMNoteAuthDenied; break;
            case UNAuthorizationStatusAuthorized: n.auth = MMNoteAuthAuthorized; break;
            case UNAuthorizationStatusProvisional: n.auth = MMNoteAuthProvisional; break;
            default: n.auth = MMNoteAuthAuthorized; break;
        }
        n.style = st.alertStyle == UNAlertStyleAlert ? MMNoteStyleAlert : st.alertStyle == UNAlertStyleBanner ? MMNoteStyleBanner : MMNoteStyleNone;
        MMNoteSwitch (^sw)(UNNotificationSetting) = ^MMNoteSwitch(UNNotificationSetting v) {
            return v == UNNotificationSettingEnabled ? MMNoteSwitchOn : v == UNNotificationSettingDisabled ? MMNoteSwitchOff : MMNoteSwitchNotSupported;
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
        MMAutoAnswer answer = MMAutoNotRunning;
        if (AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &target) == noErr) {
            OSStatus st = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false);
            AEDisposeDesc(&target);
            answer = st == noErr ? MMAutoGranted : st == errAEEventNotPermitted ? MMAutoDenied : st == errAEEventWouldRequireUserConsent ? MMAutoWouldAsk : MMAutoNotRunning;
        }
        [out addObject:[MMAutoTarget target:bid name:app.localizedName ?: bid answer:answer]];
    }
    return out;
}

/// The bounds of System Settings' windows, which CoreGraphics gives without Screen Recording: only names need that.
- (BOOL)settingsWindow:(CGRect *)frame {
    NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.systempreferences"].firstObject;
    if (!app) return NO;
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!list) return NO;
    BOOL found = NO;
    CGFloat best = 0;
    for (NSDictionary *w in (__bridge NSArray *)list) {
        if ([w[(id)kCGWindowOwnerPID] intValue] != app.processIdentifier || [w[(id)kCGWindowLayer] intValue] != 0) continue;
        if ([w[(id)kCGWindowAlpha] doubleValue] <= 0) continue;
        CGRect r;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r)) continue;
        // The main window, not a sheet or a popover: the biggest one, at least of a usable size.
        if (r.size.width < 300 || r.size.height < 200 || r.size.width * r.size.height <= best) continue;
        best = r.size.width * r.size.height;
        *frame = r; found = YES;
    }
    CFRelease(list);
    return found;
}

@end

static id<MMPermProbe> gProbe;
static NSInteger gFullDisk = -1;
static NSTimeInterval gFullDiskAt;
static dispatch_group_t gFullDiskRefresh;
NSNotificationName const MMPermFullDiskDidChange = @"MMPermFullDiskDidChange";
NSString *const MMPermFullDiskGrantedKey = @"granted";

id<MMPermProbe> MMPermProbeNow(void) {
    @synchronized (MMRealPermProbe.class) {
        if (!gProbe) gProbe = [MMRealPermProbe new];
        return gProbe;
    }
}

#ifdef MM_TESTS
void MMUsePermProbe(id<MMPermProbe> probe) {
    @synchronized (MMRealPermProbe.class) {
        gProbe = probe;
        gFullDisk = -1;
        gFullDiskAt = 0;
        gFullDiskRefresh = nil;
    }
}
#endif

static NSInteger ReadFullDisk(id<MMPermProbe> probe, dispatch_group_t refresh) {
    NSInteger got;
    BOOL changed = NO;
    @try {
        NSTimeInterval at = NSProcessInfo.processInfo.systemUptime;
        got = [probe fullDiskAccess];
        if (got != 0 && got != 1) got = -1;
        if (got <= 0) {
            BOOL current;
            @synchronized (MMRealPermProbe.class) { current = probe == gProbe; }
            BOOL app = MMCoreRunning();
#ifdef MM_TESTS
            app |= MMClutterRoot().length > 0;
#endif
            if (current && app) [MMClutterCatalog.shared invalidateTrashMeasurement];
        }
        @synchronized (MMRealPermProbe.class) {
            if (probe == gProbe && at >= gFullDiskAt) {
                changed = got != gFullDisk;
                gFullDisk = got;
                gFullDiskAt = at;
            }
        }
    } @finally {
        if (refresh) {
            @synchronized (MMRealPermProbe.class) {
                if (gFullDiskRefresh == refresh) gFullDiskRefresh = nil;
                dispatch_group_leave(refresh);
            }
        }
    }
    if (changed) [NSNotificationCenter.defaultCenter postNotificationName:MMPermFullDiskDidChange object:nil
                                                                  userInfo:@{MMPermFullDiskGrantedKey: @(got == 1)}];
    return got;
}

#ifndef MM_TESTS
static
#endif
NSInteger MMReadFullDiskQuick(dispatch_block_t onMiss) {
    for (;;) {
        id<MMPermProbe> probe;
        dispatch_group_t refresh;
        NSTimeInterval previousAt;
        BOOL start;
        @synchronized (MMRealPermProbe.class) {
            previousAt = gFullDiskAt;
            if (previousAt && NSProcessInfo.processInfo.systemUptime - previousAt < 60) return gFullDisk;
            probe = MMPermProbeNow();
            refresh = gFullDiskRefresh;
            start = !refresh;
            if (start) {
                refresh = dispatch_group_create();
                dispatch_group_enter(refresh);
                gFullDiskRefresh = refresh;
            }
        }
        if (onMiss) onMiss();
        if (start) return ReadFullDisk(probe, refresh);
        dispatch_group_wait(refresh, DISPATCH_TIME_FOREVER);
        @synchronized (MMRealPermProbe.class) {
            // Take the completed reading even if the probe itself outlasted the cache interval.
            if (probe == gProbe && gFullDiskAt > previousAt) return gFullDisk;
        }
    }
}

NSInteger MMPermFullDiskQuick(void) { return MMReadFullDiskQuick(nil); }

NSInteger MMPermFullDiskFresh(void) {
    return ReadFullDisk(MMPermProbeNow(), nil);
}

void MMPermReadAll(id<MMPermProbe> probe, BOOL dropped, void (^done)(NSArray<MMPermStatus *> *)) {
    MMPermStatus *disk = MMPermFromFullDisk(ReadFullDisk(probe, nil), dropped);
    MMPermStatus *automation = MMPermFromAutomation([probe automation]);
    // The notification settings come back on a queue of their own. A read that never answers still ends: after two
    // seconds it says unknown, and an answer after that is dropped.
    __block BOOL answered = NO;
    NSObject *lock = [NSObject new];
    void (^finish)(MMNoteSettings) = ^(MMNoteSettings n) {
        @synchronized (lock) { if (answered) return; answered = YES; }
        done(@[disk, MMPermFromNotes(n), automation]);
    };
    [probe notificationSettings:finish];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        finish((MMNoteSettings){0});
    });
}
