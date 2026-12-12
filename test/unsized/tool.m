// The unsized tool for test/unsized.sh, issue #100. It links every .m under Sources except main.m and registers
// WorkForest. It reads the fixture cold, as the CLI does, so the worktree's first size walk has not ended. Then it
// prints what the menu's Wrap Up action says for that worktree, and, once it removed the worktree as a person's
// Remove does, what the removal record holds for its sizes. With _sums it prints WorkForest's sums over trees made by
// hand instead, some measured and some not. Each line is a name, a tab and a value.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Experts/WorkForest/MMWFTree.h"

static NSString *Word(id v) { return !v ? @"missing" : v == NSNull.null ? @"null" : [v description]; }

/// One fixture tree, by hand: sized with mb megabytes freed, or not measured yet when mb is negative.
static MMWFTree *Tree(NSString *repo, NSString *name, long mb) {
    MMWFTree *t = [MMWFTree new];
    t.repo = [@"/fixture/code" stringByAppendingPathComponent:repo];
    t.path = name ? [t.repo stringByAppendingFormat:@".worktrees/%@", name] : t.repo;
    t.isMain = !name; t.branch = name ?: @"main";
    t.findingID = [@"workforest:worktree:" stringByAppendingString:t.path];
    t.gitKnown = YES; t.merged = name ? @"ancestor" : nil; t.upstream = @"gone"; t.defaultBranch = @"main";
    if (mb >= 0) { t.sized = YES; t.diskBytes = (uint64_t)mb << 20; t.freedBytes = (uint64_t)mb << 20; t.files = 10; }
    return t;
}

/// Issue #100, at the logic level: the sums of the menu and of trees list over trees measured and not measured yet.
/// Each line is a name, a tab and a value; JSON values are printed as Python reads them.
static int Sums(void) {
    MMWFTree *shop = Tree(@"shop", nil, 1), *a = Tree(@"shop", @"a", 3), *b = Tree(@"shop", @"b", -1), *c = Tree(@"blog", @"c", -1);
    NSMutableArray<NSString *> *out = [NSMutableArray new];
    void (^line)(NSString *, NSString *) = ^(NSString *k, NSString *v) { [out addObject:[NSString stringWithFormat:@"%@\t%@", k, v]]; };
    NSDictionary<NSString *, NSArray *> *cases = @{@"mixed": @[shop, a, b, c], @"measured": @[shop, a], @"none": @[shop, b, c]};
    for (NSString *k in @[@"mixed", @"measured", @"none"]) {
        MMWFView *v = [MMWFView new];
        v.trees = cases[k]; v.mode = @"idle";
        NSMutableArray *ids = [NSMutableArray new];
        for (MMWFTree *t in v.trees) if (!t.isMain) [ids addObject:t.findingID];
        v.candidates = ids;
        MMMenuSpec *m = MMWFMenu(v);
        line([@"header." stringByAppendingString:k], [NSString stringWithFormat:@"%@|%@", m.headerBig, m.headerUnit]);
        NSString *tail = nil;
        for (MMActionSpec *x in m.actions) if ([x.title isEqualToString:@"Clean Up"]) tail = x.tail;
        line([@"cleanup." stringByAppendingString:k], Word(tail));
        NSMutableArray *linked = [NSMutableArray new];
        for (MMWFTree *t in v.trees) if (!t.isMain) [linked addObject:t];
        line([@"total." stringByAppendingString:k], MMWFTotalLine(linked));
        NSDictionary *j = MMWFSumJSON(MMWFSumOf(linked, nil));
        line([@"json." stringByAppendingString:k], [NSString stringWithFormat:@"%@ %@", j[@"freedBytes"], [j[@"freedBytesPartial"] boolValue] ? @"True" : @"False"]);
    }
    line(@"project.shop", MMWFProjectLine(@[a, b]));
    line(@"project.blog", MMWFProjectLine(@[c]));
    line(@"project.measured", MMWFProjectLine(@[a]));
    for (MMWFTree *t in @[a, b]) {
        NSDictionary *j = MMWFTreeShownJSON(t);
        line([@"tree." stringByAppendingString:t.name], [NSString stringWithFormat:@"%@ %@ %@ %@", j[@"sized"], Word(j[@"diskBytes"]), Word(j[@"freedBytes"]), Word(j[@"cacheBytes"])]);
    }
    // The finding's own facts keep their numbers, so a tree read back from them is the same tree.
    line(@"facts.b", [NSString stringWithFormat:@"%@ %@", Word(b.json[@"freedBytes"]), [MMWFTree fromJSON:b.json].sized ? @"sized" : @"unsized"]);
    for (NSString *l in out) printf("%s\n", l.UTF8String);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();   // the worker child is this same binary
        if (argc > 1 && !strcmp(argv[1], "_sums")) return Sums();
        if (argc < 2) { fputs("usage: tool <worktree> | _sums\n", stderr); return 2; }
        NSString *path = @(argv[1]);
        MMRegisterExpert(MMWorkForestExpert.shared);
        NSMutableArray<NSString *> *out = [NSMutableArray new];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        // As in the app: the view is prepared and the removal runs off main.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            MMSnapshot *s = MMCLISnapshot(NO);
            MMFinding *f = nil;
            for (MMFinding *x in [s findingsFor:@"workforest"]) if ([MMWFTreeOf(x).path isEqualToString:path]) f = x;
            [out addObject:[NSString stringWithFormat:@"sized\t%@", !f ? @"missing" : MMWFTreeOf(f).sized ? @"yes" : @"no"]];
            if (f) {
                MMWFView *v = [MMWorkForestExpert.shared prepareFor:s];
                [out addObject:[@"tail\t" stringByAppendingString:Word(v.wrapUps[f.findingID][@"tail"])]];
                NSString *err = nil;
                MMUndoRecord *r = MMRunAction(MMWFRemoveAction(f), MMWFManualPolicy(), nil, @"manual", @"unsized test", &err);
                [out addObject:[NSString stringWithFormat:@"removed\t%@", r && r.state == MMUndoDone ? @"yes" : err ?: r.error ?: @"no"]];
                // The record as the log holds it, read back.
                NSDictionary *rm = nil;
                for (MMUndoRecord *x in [MMUndo.shared recent:nil limit:50])
                    if ([x.rid isEqualToString:r.rid] && [x.payload[@"removed"] isKindOfClass:NSDictionary.class]) rm = x.payload[@"removed"];
                [out addObject:[NSString stringWithFormat:@"record\t%@ %@", Word(rm[@"diskBytes"]), Word(rm[@"freedBytes"])]];
            }
            dispatch_semaphore_signal(done);
        });
        while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW)) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        for (NSString *l in out) printf("%s\n", l.UTF8String);
        return 0;
    }
}
