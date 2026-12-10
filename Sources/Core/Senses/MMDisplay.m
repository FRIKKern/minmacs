// The displays on demand. See MMDisplay.h.
#import <CoreGraphics/CoreGraphics.h>
#import <os/lock.h>
#import "Core/Senses/MMDisplay.h"

@interface MMDisplay ()
@property (readwrite) uint32_t displayID, vendor, model;
@property (readwrite) BOOL builtin, asleep, active, main, mirrored;
@property (readwrite) NSInteger width, height;
@end

@implementation MMDisplay
- (NSDictionary *)json {
    return @{@"id": @(self.displayID), @"builtin": @(self.builtin), @"asleep": @(self.asleep), @"active": @(self.active),
             @"main": @(self.main), @"mirrored": @(self.mirrored), @"vendor": @(self.vendor), @"model": @(self.model),
             @"width": @(self.width), @"height": @(self.height)};
}
@end

static NSArray<MMDisplay *> *MMSortedDisplays(NSArray<MMDisplay *> *displays) {
    return [displays sortedArrayUsingComparator:^NSComparisonResult(MMDisplay *a, MMDisplay *b) {
        if (a.builtin != b.builtin) return a.builtin ? NSOrderedAscending : NSOrderedDescending;
        if (a.displayID == b.displayID) return NSOrderedSame;
        return a.displayID < b.displayID ? NSOrderedAscending : NSOrderedDescending;
    }];
}

#ifdef MM_TESTS
static NSArray<MMDisplay *> *gFake;
static os_unfair_lock gFakeLock = OS_UNFAIR_LOCK_INIT;

static NSNumber *MMDisplayNumber(NSDictionary *row, NSString *key) {
    id value = row[key];
    return [value isKindOfClass:NSNumber.class] ? value : nil;
}

void MMUseDisplays(NSArray<NSDictionary *> *displays) {
    NSMutableArray<MMDisplay *> *fake = displays ? [NSMutableArray new] : nil;
    for (id row in displays) {
        if (![row isKindOfClass:NSDictionary.class]) continue;
        MMDisplay *d = [MMDisplay new];
        d.displayID = [MMDisplayNumber(row, @"displayID") unsignedIntValue];
        d.builtin = [MMDisplayNumber(row, @"builtin") boolValue];
        d.asleep = [MMDisplayNumber(row, @"asleep") boolValue];
        d.active = [MMDisplayNumber(row, @"active") boolValue];
        d.main = [MMDisplayNumber(row, @"main") boolValue];
        d.mirrored = [MMDisplayNumber(row, @"mirrored") boolValue];
        d.vendor = [MMDisplayNumber(row, @"vendor") unsignedIntValue];
        d.model = [MMDisplayNumber(row, @"model") unsignedIntValue];
        d.width = d.asleep ? 0 : MAX(0, [MMDisplayNumber(row, @"width") integerValue]);
        d.height = d.asleep ? 0 : MAX(0, [MMDisplayNumber(row, @"height") integerValue]);
        [fake addObject:d];
    }
    NSArray<MMDisplay *> *sorted = fake ? MMSortedDisplays(fake) : nil;
    os_unfair_lock_lock(&gFakeLock);
    gFake = sorted;
    os_unfair_lock_unlock(&gFakeLock);
}
#endif

static NSData *MMOnlineDisplayIDs(void) {
    for (int attempt = 0; attempt < 3; attempt++) {
        uint32_t count = 0;
        if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count == UINT32_MAX) return nil;
        // Leave one extra slot so a full reply tells us the list grew between calls.
        uint32_t capacity = count + 1;
        CGDirectDisplayID *ids = calloc(capacity, sizeof *ids);
        if (!ids) return nil;
        CGError error = CGGetOnlineDisplayList(capacity, ids, &count);
        if (error == kCGErrorSuccess && count < capacity) {
            return [NSData dataWithBytesNoCopy:ids length:count * sizeof *ids freeWhenDone:YES];
        }
        free(ids);
        if (error != kCGErrorSuccess) return nil;
    }
    return nil;
}

NSArray<MMDisplay *> *MMDisplaysNow(void) {
#ifdef MM_TESTS
    os_unfair_lock_lock(&gFakeLock);
    NSArray *fake = gFake;
    os_unfair_lock_unlock(&gFakeLock);
    if (fake) return fake;
#endif
    NSData *list = MMOnlineDisplayIDs();
    if (!list) return nil;
    const CGDirectDisplayID *ids = list.bytes;
    NSMutableArray<MMDisplay *> *out = [NSMutableArray new];
    for (NSUInteger i = 0; i < list.length / sizeof *ids; i++) {
        CGDirectDisplayID d = ids[i];
        if (d == kCGNullDirectDisplay) continue;
        MMDisplay *x = [MMDisplay new];
        x.displayID = d;
        x.builtin = CGDisplayIsBuiltin(d) != 0;
        x.asleep = CGDisplayIsAsleep(d) != 0;
        x.active = CGDisplayIsActive(d) != 0;
        x.main = CGDisplayIsMain(d) != 0;
        x.mirrored = CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay;
        x.vendor = CGDisplayVendorNumber(d);
        x.model = CGDisplayModelNumber(d);
        if (!x.asleep) {
            size_t width = CGDisplayPixelsWide(d), height = CGDisplayPixelsHigh(d);
            if (width <= NSIntegerMax && height <= NSIntegerMax) {
                x.width = (NSInteger)width;
                x.height = (NSInteger)height;
            }
        }
        [out addObject:x];
    }
    return MMSortedDisplays(out);
}

MMDisplayState MMDisplayStateFrom(NSArray<MMDisplay *> *displays, BOOL lidClosed, BOOL lidLive, BOOL screenOff) {
    MMDisplayState st = {0};
    if (!displays) return st;
    st.known = YES;
    for (MMDisplay *d in displays) {
        if (d.asleep) { st.anyAsleep = YES; continue; }
        if (!d.active) continue;
        if (d.builtin) {
            // Shut, the panel is dark, unless the lid override keeps the Mac running and the screen is left on.
            if (!lidClosed || (lidLive && !screenOff)) st.builtinLit = YES;
        } else st.externalAwake = YES;
    }
    st.canCapture = st.builtinLit || st.externalAwake;
    return st;
}

NSString *MMDisplayActiveWord(MMDisplayState st) {
    if (!st.known) return @"unknown";
    if (st.externalAwake) return @"external";
    if (st.builtinLit) return @"builtin";
    if (st.anyAsleep) return @"asleep";
    return @"none";
}
