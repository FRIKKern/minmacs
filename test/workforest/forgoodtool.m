// The menu's Delete for Good, past its confirm, for test/workforest/forgood.sh. Linked into wfcli, which links every .m
// under Sources but main.m. The confirm itself is an NSAlert, MMAskPerson, which a test never shows: this runs what the
// menu runs once the person chose Delete for Good, and every other caller, to show each one keeps a way back.
// Usage: wfcli _forgood <worktree> <by> confirmed|unconfirmed
//   by is who asks, as MMRunAction takes it: manual for the menu, else cli, window, url, proactive and the rest.
//   Prints JSON {state, error, rid}. Every path it gets lies in $MINMACS_HOME, and the index walks $MINMACS_ROOTS.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"

int WFForGood(int argc, const char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: wfcli _forgood <worktree> <by> confirmed|unconfirmed\n"); return 2; }
    NSString *tree = @(argv[0]), *by = @(argv[1]);
    BOOL confirmed = !strcmp(argv[2], "confirmed");
    __block MMUndoRecord *r = nil;
    __block NSString *err = nil;
    __block BOOL found = NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMWFReadNow = YES;   // the disk facts read now, as a verb with its own snapshot reads them
        MMSnapshot *s = MMCLISnapshot(NO);
        MMFinding *f = nil;
        for (MMFinding *x in [s findingsFor:@"workforest"]) if ([x.path isEqualToString:tree]) f = x;
        if (f) {
            found = YES;
            id<MMAction> a = confirmed ? MMWFRemoveActionConfirmedForGood(f) : MMWFRemoveAction(f);
            r = MMRunAction(a, MMWFManualPolicy(), nil, by, @"a check of who may delete for good", &err);
        }
        dispatch_semaphore_signal(done);
    });
    while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW))
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (!found) { fprintf(stderr, "no worktree finding at %s\n", argv[0]); return 2; }
    static NSString *const states[] = {@"pending", @"done", @"failed", @"restored"};
    NSDictionary *j = @{@"state": r ? states[r.state] : @"none", @"error": err ?: r.error ?: @"", @"rid": r.rid ?: @""};
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
    return r && r.state == MMUndoDone ? 0 : 1;
}
