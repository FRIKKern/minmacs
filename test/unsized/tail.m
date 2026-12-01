// The Wrap Up tail of WorkForest's menu for test/unsized.sh, issue #100. It registers WorkForest, builds the cold
// CLI's snapshot and prepares it off main as the graph queue does, then prints the tail of the worktree it is given,
// or "none" when the menu has no Wrap Up for it. Usage: tail <worktree>.
#import <Cocoa/Cocoa.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Experts/WorkForest/MMWFTree.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();   // the worker child is this same binary
        if (argc < 2) { fprintf(stderr, "usage: tail <worktree>\n"); return 2; }
        [NSApplication sharedApplication];
        MMRegisterExpert(MMWorkForestExpert.shared);
        NSString *tree = @(argv[1]).stringByResolvingSymlinksInPath;
        MMSnapshot *s = MMCLISettledSnapshot(NO);
        dispatch_semaphore_t prepared = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [s prepareFor:MMExperts()]; dispatch_semaphore_signal(prepared); });
        dispatch_semaphore_wait(prepared, DISPATCH_TIME_FOREVER);
        MMWFView *v = [s preparedFor:@"workforest"];
        NSString *tail = nil;
        for (MMFinding *f in [s findingsFor:@"workforest"])
            if ([f.path.stringByResolvingSymlinksInPath isEqualToString:tree] && [v isKindOfClass:MMWFView.class]) tail = v.wrapUps[f.findingID][@"tail"];
        printf("%s\n", tail.length ? tail.UTF8String : "none");
        return 0;
    }
}
