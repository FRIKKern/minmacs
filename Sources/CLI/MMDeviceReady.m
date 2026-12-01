// `minmacs device ready screen|work`, issue #157: whether this Mac can take a task now, as an exit code and a sentence
// per reason, so a remote orchestrator that picks a Mac need not rebuild the judgement from device --json's fields.
// It reads only MMDeviceReport, so it adds no read of its own.
#import "CLI/MMCLI.h"
#import "UI/MMFormat.h"

static const uint64_t kReadyDiskBytes = 10ULL << 30;   // 10 GB, as MMBytes counts it
static const double kReadyBatteryPercent = 30;

/// Why this Mac cannot take the task now, one sentence each, from device's report. Empty when it can.
static NSArray<NSString *> *ReadyReasons(NSDictionary *report, NSString *task) {
    NSMutableArray<NSString *> *why = [NSMutableArray new];
    NSDictionary *pw = report[@"power"], *load = report[@"load"];
    if ([task isEqualToString:@"screen"] && ![report[@"display"][@"canCaptureScreen"] boolValue])
        [why addObject:@"No display is awake and lit, so a screenshot or a recording would show nothing."];
    if ([task isEqualToString:@"work"]) {
        id battery = pw[@"batteryPercent"];
        BOOL charged = [battery isKindOfClass:NSNumber.class] && [battery doubleValue] > kReadyBatteryPercent;
        if (![pw[@"onAC"] boolValue] && !charged)
            [why addObject:[NSString stringWithFormat:@"The Mac runs on its battery at %@, and work needs the charger or more than 30%%.",
                            [battery isKindOfClass:NSNumber.class] ? [NSString stringWithFormat:@"%@%%", battery] : @"an unknown level"]];
        NSString *thermal = pw[@"thermal"];
        if (![@[@"nominal", @"fair"] containsObject:thermal ?: @""])
            [why addObject:[NSString stringWithFormat:@"The Mac runs hot, its thermal state is %@, and work needs nominal or fair.", thermal ?: @"unknown"]];
        NSString *pressure = load[@"memoryPressure"];
        if (![pressure isEqual:@"normal"])
            [why addObject:[NSString stringWithFormat:@"Memory pressure is %@, and work needs it normal.", pressure ?: @"unknown"]];
        uint64_t diskFree = [load[@"diskFreeBytes"] unsignedLongLongValue];
        if (diskFree < kReadyDiskBytes)
            [why addObject:[NSString stringWithFormat:@"Only %@ is free on disk, and work needs 10 GB.", MMBytes(diskFree)]];
    }
    if ([report[@"quiet"][@"active"] boolValue])
        [why addObject:@"Another task holds this Mac quiet until its process ends."];
    return why;
}

int MMDeviceReady(MMArgs *a) {
    NSString *task = [a word:1];
    if (a.words.count != 2 || !([task isEqualToString:@"screen"] || [task isEqualToString:@"work"])) return [a usageError];
    NSArray<NSString *> *why = ReadyReasons(MMDeviceReport(a.inApp), task);
    BOOL ready = why.count == 0;
    if (a.json) [a printJSON:@{@"task": task, @"ready": @(ready), @"reasons": why}];
    else {
        [a print:ready ? @"Ready for a %@ task." : @"Not ready for a %@ task.", task];
        for (NSString *r in why) [a print:@"%@", r];
    }
    return ready ? MMExitOK : MMExitFailed;
}
