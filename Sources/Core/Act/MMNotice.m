// No person needed, D3. MMNotice.h says what each part does.
#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <IOKit/IOKitLib.h>
#import "Core/Act/MMNotice.h"
#import "Core/Act/MMAct.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMStore.h"

NSString *const MMUnattendedKey = @"core.unattended";
NSString *const MMLogNoticeTable = @"notice";
NSString *const MMUnattendedChangedNotification = @"MMUnattendedChanged";

/// "1" or "0" from the environment, or nil when it says neither.
static NSString *EnvWord(void) {
    NSString *v = NSProcessInfo.processInfo.environment[@"MINMACS_UNATTENDED"];
    return [v isEqualToString:@"1"] || [v isEqualToString:@"0"] ? v : nil;
}

BOOL MMUnattended(void) {
    NSString *env = EnvWord();
    if (env) return [env isEqualToString:@"1"];
    return MMPrefBool(MMUnattendedKey, NO);
}

BOOL MMNoPersonAtTerminal(void) {
    if ([EnvWord() isEqualToString:@"0"]) return NO;
    return !isatty(STDIN_FILENO) || MMUnattended();
}

BOOL MMPersonPresses(void) {
    if (!NSThread.isMainThread || !NSApp || MMUnattended()) return NO;
    switch (NSApp.currentEvent.type) {
        case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp:
        case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp:
        case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp:
        case NSEventTypeKeyDown: case NSEventTypeKeyUp:
            return YES;
        default:
            return NO;
    }
}

const double MMPromptAwayLimit = 60;

double MMAwaySeconds(void) {
#ifdef MM_TESTS
    const char *fake = getenv("MINMACS_AWAY_SECONDS");   // tests set how long the person has been away
    if (fake && *fake) return atof(fake);
#endif
    static io_service_t hid; static dispatch_once_t once;
    dispatch_once(&once, ^{ hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem")); });
    if (!hid) return -1;
    CFTypeRef v = IORegistryEntryCreateCFProperty(hid, CFSTR("HIDIdleTime"), kCFAllocatorDefault, 0);
    uint64_t ns = 0;
    BOOL ok = v && CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberSInt64Type, &ns);
    if (v) CFRelease(v);
    return ok ? ns / 1e9 : -1;
}

NSString *MMPromptWhyNot(BOOL unattended, BOOL pressed, double awaySeconds) {
    if (unattended) return @"this Mac runs unattended, so nobody would answer macOS's prompt";
    if (pressed) return nil;
    if (awaySeconds < 0) return @"MinMacs cannot tell whether a person is at this Mac, so it did not wait on macOS's prompt";
    if (awaySeconds >= MMPromptAwayLimit)
        return @"nobody has used this Mac's keyboard or pointer in the last minute, so nobody would answer macOS's prompt";
    return nil;
}

NSString *MMPromptWhyNotNow(BOOL pressed) {
    BOOL unattended = MMUnattended();
    // The idle time is read only when it decides.
    return MMPromptWhyNot(unattended, pressed, unattended || pressed ? 0 : MMAwaySeconds());
}

void MMNotice(NSString *expert, NSString *title, NSString *text) {
    NSString *e = expert.length ? expert : @"core", *t = title.length ? title : @"Something Did Not Work";
    NSDictionary *body = @{@"expert": e, @"title": t, @"text": text ?: @""};
    MMLogWhenOpen(^(MMLog *log) { [log append:MMLogNoticeTable rid:nil expert:e subject:t state:@"notice" body:body]; });
    MMNotify(e, t, text ?: @"", nil);
}

NSString *MMNoticeLines(NSArray<NSArray<NSString *> *> *failures) {
    NSMutableArray<NSString *> *order = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *by = [NSMutableDictionary new];
    for (id row in failures) {
        if (![row isKindOfClass:NSArray.class] || [row count] < 2) continue;
        NSArray *x = row;
        NSString *why = [x[1] isKindOfClass:NSString.class] && [x[1] length] ? x[1] : @"it failed";
        NSString *subject = [x[0] isKindOfClass:NSString.class] && [x[0] length] ? x[0] : @"something";
        if (!by[why]) { by[why] = [NSMutableArray new]; [order addObject:why]; }
        [by[why] addObject:subject];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    for (NSString *why in order) {
        NSArray<NSString *> *names = by[why];
        NSString *who;
        if (names.count == 1) who = names[0];
        else if (names.count <= 3) who = [[[names subarrayWithRange:NSMakeRange(0, names.count - 1)] componentsJoinedByString:@", "] stringByAppendingFormat:@" and %@", names.lastObject];
        else who = [[[names subarrayWithRange:NSMakeRange(0, 2)] componentsJoinedByString:@", "] stringByAppendingFormat:@" and %lu more", (unsigned long)(names.count - 2)];
        [lines addObject:[NSString stringWithFormat:@"%@: %@", who, why]];
    }
    return [lines componentsJoinedByString:@"\n"];
}
