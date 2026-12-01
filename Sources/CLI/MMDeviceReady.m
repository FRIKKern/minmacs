// `minmacs device ready screen|work`, issue #157: whether this Mac can take a task now, as an exit code, so a remote
// orchestrator does not rebuild the same judgement from device --json's fields. It reads MMDeviceReport and nothing
// else, and writes nothing. Each reason is a sentence for a person, never a JSON key.
#import "CLI/MMCLI.h"
#import "UI/MMFormat.h"

/// Under this much free disk a work task does not start: 10 GB, as MMBytes counts.
static const uint64_t MMReadyDiskFree = 10ull * 1024 * 1024 * 1024;
/// On battery, a work task needs more charge than this, in percent.
static const NSInteger MMReadyBattery = 30;

static NSArray<NSString *> *QuietReasons(NSDictionary *j) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSDictionary *h in j[@"quiet"][@"holders"]) {
        NSString *why = [h[@"reason"] isKindOfClass:NSString.class] && [h[@"reason"] length] ? h[@"reason"] : @"a task";
        [out addObject:[NSString stringWithFormat:@"Another task keeps this Mac quiet: %@, pid %@.", why, h[@"pid"]]];
    }
    if (!out.count && [j[@"quiet"][@"active"] boolValue]) [out addObject:@"Another task keeps this Mac quiet."];
    return out;
}

/// Why this Mac cannot take the task now, empty when it can. task is screen or work.
static NSArray<NSString *> *ReadyReasons(NSDictionary *j, NSString *task) {
    NSMutableArray *out = [NSMutableArray new];
    if ([task isEqualToString:@"screen"]) {
        NSString *active = j[@"display"][@"active"];
        NSString *why = [active isEqual:@"none"] ? @"no display is lit" : [active isEqual:@"asleep"] ? @"the display sleeps"
                                                                         : [NSString stringWithFormat:@"the display is %@", active];
        if (![j[@"display"][@"canCaptureScreen"] boolValue])
            [out addObject:[NSString stringWithFormat:@"No screen can be captured: %@.", why]];
    } else {
        NSDictionary *pw = j[@"power"], *load = j[@"load"];
        id battery = pw[@"batteryPercent"];
        if (![pw[@"onAC"] boolValue]) {
            if (battery == NSNull.null) [out addObject:@"It runs on battery, and the charge cannot be read."];
            else if ([battery integerValue] <= MMReadyBattery)
                [out addObject:[NSString stringWithFormat:@"It runs on battery at %@ %%, and needs the charger or over %ld %%.", battery, (long)MMReadyBattery]];
        }
        NSString *thermal = pw[@"thermal"];
        if (!([thermal isEqual:@"nominal"] || [thermal isEqual:@"fair"]))
            [out addObject:[NSString stringWithFormat:@"It runs hot: the thermal state is %@.", thermal]];
        NSString *pressure = load[@"memoryPressure"];
        if (![pressure isEqual:@"normal"])
            [out addObject:[NSString stringWithFormat:@"Memory is short: the pressure is %@.", [pressure isEqual:@"warn"] ? @"raised" : pressure]];
        uint64_t diskFree = [load[@"diskFreeBytes"] unsignedLongLongValue];
        if (diskFree < MMReadyDiskFree)
            [out addObject:[NSString stringWithFormat:@"Only %@ is free on disk, under %@.", MMBytes(diskFree), MMBytes(MMReadyDiskFree)]];
    }
    [out addObjectsFromArray:QuietReasons(j)];
    return out;
}

int MMDeviceReady(MMArgs *a) {
    NSString *task = [a word:1];
    if (a.words.count != 2 || !([task isEqualToString:@"screen"] || [task isEqualToString:@"work"])) {
        if (task.length) [a error:@"device ready takes screen or work, not %@", task];
        return [a usageError];
    }
    NSArray<NSString *> *reasons = ReadyReasons(MMDeviceReport(a.inApp), task);
    BOOL ready = reasons.count == 0;
    if (a.json) [a printJSON:@{@"task": task, @"ready": @(ready), @"reasons": reasons}];
    else if (ready) [a print:@"Ready for a %@ task.", task];
    else {
        [a print:@"Not ready for a %@ task:", task];
        for (NSString *r in reasons) [a print:@"  %@", r];
    }
    return ready ? MMExitOK : MMExitFailed;
}
