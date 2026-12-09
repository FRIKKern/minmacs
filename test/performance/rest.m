// Included by performance.m. Only fake processes and paths are used.
#import "Core/MMRest.h"
#import <math.h>

static MMRestCategory *RestCategory(NSArray<MMRestCategory *> *categories, NSString *key) {
    for (MMRestCategory *c in categories) if ([c.kind.key isEqualToString:key]) return c;
    return nil;
}

static void RestEdges(void) {
    MMRestAnswer network = MMRestClassify(@"com.apple.WebKi", @"/fixture/com.apple.WebKit.Networking", nil, YES);
    T(@"rest: a full executable path disambiguates a truncated WebKit name", @"Web networking", network.human);
    T(@"rest: the name-only WebKit fallback still works", @"Web page", MMRestByName(@"com.apple.WebKi").human);

    Reset(); MMRestForget();
    Proc(100001, 12);
    Proc(100002, 1);
    TProc *proc = gProcs[@100001], *parent = gProcs[@100002];
    proc.name = @"fixture-task"; proc.ppid = parent.pid;
    parent.name = @"node";
    MMSample *sample = Snapshot(0, 0, 0).facts.sample;
    NSSet *claimed = [NSSet setWithObject:@(parent.pid)];
    __block NSString *fixturePath = @"/fixture/fixture-task";
    MMRestPathReader reader = ^NSString *(pid_t pid) { return pid == proc.pid ? fixturePath : nil; };
    NSArray *categories = MMRestBuild(sample, claimed, 0, reader);
    T(@"rest: the first classification uses the sampled parent's name", @(proc.pid), @(RestCategory(categories, MMRestDeveloper).procs.firstObject.pid));
    (void)MMRestBuild(sample, claimed, 0, reader);
    T(@"rest: the same classification inputs reuse the cached path", @1, @(MMRestCountsNow().pathsRead));

    parent.name = @"fixture-parent";
    categories = MMRestBuild(sample, claimed, 0, reader);
    T(@"rest: an exec in the parent invalidates a classification that depended on it", @(proc.pid), @(RestCategory(categories, MMRestElse).procs.firstObject.pid));

    proc.name = @"mds";
    fixturePath = @"/fixture/mds";
    T(@"rest: process details cannot use a path cached before exec", fixturePath, MMRestDetails(sample, proc.pid, reader)[@"path"]);
    categories = MMRestBuild(sample, claimed, 0, reader);
    T(@"rest: exec can change a process category without changing its pid or start", @"Spotlight server",
      RestCategory(categories, MMRestSpotlight).procs.firstObject.shownName);

    proc.name = @"fixture-task";
    fixturePath = nil;
    (void)MMRestBuild(sample, claimed, 0, reader);
    proc.uid = getuid() == 0 ? 1 : 0;
    categories = MMRestBuild(sample, claimed, 0, reader);
    MMRestCategory *system = RestCategory(categories, MMRestMacOS);
    T(@"rest: a uid change can move an unnamed process to macOS", @1, @(system.unmeasured));

    Reset(); MMRestForget();
    Proc(96101, UINT64_MAX - 7); gProcs[@96101].name = @"mds"; gProcs[@96101].cpuPercent = NAN;
    Proc(96102, 12); gProcs[@96102].name = @"mdworker"; gProcs[@96102].cpuPercent = INFINITY;
    Proc(96103, 4); gProcs[@96103].name = @"Spotlight"; gProcs[@96103].cpuPercent = 2.5;
    Proc(96104, 8); gProcs[@96104].name = @"Dock"; gProcs[@96104].cpuPercent = -0.5;
    categories = MMRestBuild(Snapshot(0, 0, 0).facts.sample, [NSSet set], UINT64_MAX, reader);
    MMRestCategory *spotlight = RestCategory(categories, MMRestSpotlight);
    T(@"rest: overflowing footprints saturate within a category", @(UINT64_MAX), @(spotlight.bytes));
    T(@"rest: overflow across categories does not invent unheld memory", @0, @(RestCategory(categories, MMRestMacOS).unheld));
    T(@"rest: non-finite CPU readings do not distort the total", @2.5, @(spotlight.cpuPercent));
    T(@"rest: invalid per-process CPU readings use the unknown marker", @"-1,-1,2.5",
      [[spotlight.procs valueForKey:@"cpuPercent"] componentsJoinedByString:@","]);
    T(@"rest: a category without usable CPU readings stays unknown", @(-1), @(RestCategory(categories, MMRestDesktop).cpuPercent));
}
