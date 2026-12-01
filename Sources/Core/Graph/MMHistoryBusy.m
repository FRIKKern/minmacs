// The agents and servers that cost the most over the hour, from the tree rings of one MMHistoryView. Reads only the copy.
#import "Core/Graph/MMHistory.h"

NSDictionary *MMHistoryBusiest(MMHistoryView *view, NSUInteger limit) {
    NSMutableArray<NSDictionary *> *ranked = [NSMutableArray new];
    for (MMHistoryRing *r in view.trees) {
        NSUInteger filled = 0, withCPU = 0;
        double cpu = 0, peak = 0;
        for (NSUInteger i = 0; i < MMHistoryMinutes; i++) {
            MMHistoryMinute m = [r minuteAt:i];
            if (!m.passes) continue;
            filled++;
            if (m.cpuPercent >= 0) { cpu += m.cpuPercent; withCPU++; }
            if (m.megabytes > peak) peak = m.megabytes;
        }
        if (filled < 2) continue;   // one minute is a glimpse, not an hour's cost
        double mean = withCPU ? cpu / withCPU : 0;
        [ranked addObject:@{@"kind": MMHistoryKindName(r.kind), @"label": r.label ?: @"", @"key": MMProcKeyString(r.key),
                            @"minutes": @(filled), @"cpuPercent": @(round(mean * 10) / 10), @"footprintMB": @(round(peak))}];
    }
    NSArray *(^top)(NSString *) = ^NSArray *(NSString *field) {
        // Stable, so equal values keep the view's order: agents, then servers, each oldest first.
        NSArray *s = [ranked sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[field] compare:a[field]];
        }];
        return s.count > limit ? [s subarrayWithRange:NSMakeRange(0, limit)] : s;
    };
    return @{@"cpu": top(@"cpuPercent"), @"memory": top(@"footprintMB")};
}
