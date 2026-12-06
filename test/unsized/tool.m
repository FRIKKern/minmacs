// The unsized tool for test/unsized.sh, issue #100. It links every .m under Sources except main.m and registers
// WorkForest. It reads the fixture cold, as the CLI does, so the worktree's first size walk has not ended. Then it
// prints what the menu's Wrap Up action says for that worktree, and, once it removed the worktree as a person's
// Remove does, what the removal record holds for its sizes. Each line is a name, a tab and a value.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Experts/WorkForest/MMWFTree.h"

static NSString *Word(id v) { return !v ? @"missing" : v == NSNull.null ? @"null" : [v description]; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();   // the worker child is this same binary
        if (argc < 2) { fputs("usage: tool <worktree>\n", stderr); return 2; }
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
