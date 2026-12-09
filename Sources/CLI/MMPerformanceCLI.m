// `minmacs performance`: the Performance tab's model, Core/MMPerformance.h, as short numbers. It reads the snapshot and
// the gains table, and changes nothing but what every read of that table does. Memory and disk print apart.
// The ring uses the menu window's words for pending worktree walks and sizes unavailable through a permission denial.
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"
#import "UI/MMFormat.h"
#import "UI/Window/MMWindowModel.h"

static NSString *Bytes(uint64_t n, BOOL memory) {
    return [NSByteCountFormatter stringFromByteCount:(long long)n
                                          countStyle:memory ? NSByteCountFormatterCountStyleMemory : NSByteCountFormatterCountStyleFile];
}

/// Disk that comes or came back, as a total or as a sum with a part nobody measured.
static NSString *DiskBack(uint64_t n, BOOL partial) { return MMWindowBackText(Bytes(n, NO), n == 0, partial); }

static NSString *Parts(MMPerformanceSideRing *r, NSArray<MMPerformanceGroup *> *groups, BOOL memory) {
    NSMutableArray *a = [NSMutableArray new];
    for (NSString *k in r.order) {
        NSInteger count = 0, unmeasured = 0;
        BOOL permissionDenied = NO;
        for (MMPerformanceGroup *g in groups) if ([g.key isEqualToString:k]) {
            count = (NSInteger)g.rows.count; unmeasured = g.unmeasured; permissionDenied = g.hasSizePermissionDenied;
            break;
        }
        NSString *size = MMWindowSumText(Bytes([r.parts[k] unsignedLongLongValue], memory), count, unmeasured, permissionDenied);
        [a addObject:[NSString stringWithFormat:@"%@ %@", k, size]];
    }
    return [a componentsJoinedByString:@", "];
}

static BOOL ValidArguments(MMArgs *a) {
    return !a.words.count && [a hasOnlyFlags:nil valueFlags:nil];
}

static int Performance(MMArgs *a) {
    if (!ValidArguments(a)) return [a usageError];
    MMSnapshot *s = a.snapshot;
    MMPerformance *p = [MMPerformance from:s history:a.inApp ? s.history : nil
                                  lookBack:[MMPerformanceLookBack read:MMGains.shared now:NSDate.date]
                               includeTrash:[MMClutterCatalog.shared hasVerifiedTrashMeasurementIn:s.facts.clutter]];
    if (a.json) {
        NSMutableDictionary *j = [p.json mutableCopy];
        j[@"app"] = @(a.inApp);
        [a printJSON:j];
        return 0;
    }
    [a print:@"Memory  %@ used of %@: %@", Bytes(p.memory.used, YES), Bytes(p.memory.total, YES), Parts(p.memory, p.memoryGroups, YES)];
    [a print:@"Disk    %@ used of %@, %@ free: %@", Bytes(p.disk.used, NO), Bytes(p.disk.total, NO),
             Bytes(p.disk.total - p.disk.used, NO), Parts(p.disk, p.diskGroups, NO)];
    if (p.needsYou) [a print:@"Needs you  %ld", (long)p.needsYou];
    NSInteger i = 0;
    for (MMPerformanceFix *f in p.fixes) {
        [a print:@"%2ld  %-7@ memory %@, disk %@, %@%@", (long)++i, f.kind, Bytes(f.memoryBack, YES),
                 DiskBack(f.diskBack, f.diskPartial), MMPlural((NSInteger)f.rows.count, @"row"), f.needsYou ? @", needs you" : @""];
        // What it stops, quits or removes, by name. A row not measured yet says so in the menu window's words.
        NSString *names = [p namesOf:f unmeasured:MMWindowNotMeasured.lowercaseString];
        if (names.length) [a print:@"    %@", names];
    }
    // A removal the gains log could not measure makes the look-back's disk that much or more, issue #83.
    MMPerformanceLookBack *b = p.lookBack;
    [a print:@"Back    this week memory %@, disk %@; today memory %@, disk %@", Bytes(b.weekMemory, YES), DiskBack(b.weekDisk, b.weekDiskPartial),
             Bytes(b.todayMemory, YES), DiskBack(b.todayDisk, b.todayDiskPartial)];
    return 0;
}

MMVerbSpec *MMPerformanceVerbSpec(void) {
    MMVerbSpec *v = [MMVerbSpec verb:@"performance" usage:@"performance [--json]   the Performance tab: memory and disk by holder, the fixes ranked, and what came back"
                             mutates:NO run:^int(MMArgs *a) { return Performance(a); }];
    v.reads = MMVerbReadsCachedGit;
    v.validate = ^BOOL(MMArgs *a) { return ValidArguments(a); };
    return v;
}
