// `minmacs device ready screen|work`, issue #157: device's report judged once, so a remote orchestrator that picks a
// Mac for a task need not rebuild the judgement from its fields. It exits 0 when this Mac can take the task now and 1
// when it cannot, with each reason as a plain sentence. It reads MMDeviceReport and nothing else.
#import "CLI/MMCLI.h"
#import "UI/MMFormat.h"

/// A work task needs this much free on the home volume.
static const unsigned long long MMReadyDiskBytes = 10ULL << 30;

static NSString *NoStop(NSString *s) { return [s hasSuffix:@"."] ? [s substringToIndex:s.length - 1] : s; }
static BOOL IsTask(NSString *task) { return [task isEqualToString:@"screen"] || [task isEqualToString:@"work"]; }

NSArray<NSString *> *MMDeviceReadyReasons(NSDictionary *j, NSString *task) {
    if (!IsTask(task)) return nil;
    BOOL screen = [task isEqualToString:@"screen"];
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    if (screen && ![j[@"display"][@"canCaptureScreen"] boolValue]) {
        NSString *active = j[@"display"][@"active"];
        [out addObject:[active isEqual:@"asleep"] ? @"The display is asleep, so a screenshot or recording would show nothing."
                       : [active isEqual:@"unknown"] ? @"The displays could not be read, so a screenshot or recording may show nothing."
                       : @"No display is lit, so a screenshot or recording would show nothing."];
    }
    if (!screen) {
        NSDictionary *pw = j[@"power"], *load = j[@"load"];
        id pct = pw[@"batteryPercent"];
        if (![pw[@"onAC"] boolValue]) {
            if (![pct isKindOfClass:NSNumber.class]) [out addObject:@"It runs on battery, and the charge cannot be read."];
            else if ([pct doubleValue] <= 30)
                [out addObject:[NSString stringWithFormat:@"It runs on battery at %@ %%, and a work task needs the charger or more than 30 %%.", pct]];
        }
        NSString *thermal = pw[@"thermal"];
        if (!([thermal isEqual:@"nominal"] || [thermal isEqual:@"fair"]))
            [out addObject:[NSString stringWithFormat:@"It runs hot: the thermal state is %@, and a work task needs nominal or fair.", thermal]];
        NSString *pressure = load[@"memoryPressure"];
        if (![pressure isEqual:@"normal"])
            [out addObject:[NSString stringWithFormat:@"Memory is under pressure, at the %@ level, and a work task needs it normal.", pressure]];
        unsigned long long diskFree = [load[@"diskFreeBytes"] unsignedLongLongValue];
        if (![load[@"diskTotalBytes"] unsignedLongLongValue]) [out addObject:@"The free space on disk cannot be read."];
        else if (diskFree < MMReadyDiskBytes)
            [out addObject:[NSString stringWithFormat:@"Only %@ is free on disk, and a work task needs 10 GB.", MMBytes(diskFree)]];
    }
    for (NSDictionary *h in j[@"quiet"][@"holders"]) {
        NSString *why = [h[@"reason"] length] ? NoStop(h[@"reason"]) : @"a task";
        [out addObject:[NSString stringWithFormat:@"Another task holds quiet until pid %@ exits: %@.", h[@"pid"], why]];
    }
    return out;
}

int MMDeviceReady(MMArgs *a) {
    NSString *task = [a word:1];
    if (a.words.count != 2) return [a usageError];
    if (!IsTask(task)) { [a error:@"device ready takes screen or work, not %@", task]; return [a usageError]; }
    NSArray<NSString *> *reasons = MMDeviceReadyReasons(MMDeviceReport(a.inApp), task);
    BOOL ready = reasons.count == 0;
    if (a.json) [a printJSON:@{@"task": task, @"ready": @(ready), @"reasons": reasons}];
    else {
        [a print:ready ? @"Ready for a %@ task." : @"Not ready for a %@ task.", task];
        for (NSString *r in reasons) [a print:@"%@", r];
    }
    return ready ? MMExitOK : MMExitFailed;
}
