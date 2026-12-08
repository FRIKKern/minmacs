// The menu's Delete for Good, past its confirm, for test/workforest/forgood.sh. Linked into wfcli, which links every .m
// under Sources but main.m. The confirm itself is an NSAlert, MMAskPerson, which a test never shows: this runs what the
// menu runs once the person chose Delete for Good, and every other caller, to show each one keeps a way back.
// Usage: wfcli _forgood <worktree> <by> confirmed|unconfirmed|menu
//   by is who asks, as MMRunAction takes it: manual for the menu, else cli, window, url, proactive and the rest.
//   menu runs the confirmed menu handler and prints its notice and window-log failure as well.
//   Every path it gets lies in $MINMACS_HOME, and the index walks $MINMACS_ROOTS.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "CLI/MMCLI.h"
#import "Experts/WorkForest/MMWorkForest.h"
#import "Shell/MMWindowLog.h"

@interface MMWorkForestExpert (WFConfirmedMenuTest)
- (void)remove:(NSArray<MMFinding *> *)fs why:(NSString *)why by:(NSString *)by forGood:(BOOL)forGood;
@end

static MMUndoRecord *RunFailingMenuRemoval(MMFinding *f, NSString *by, NSMutableDictionary *result) {
    MMLog *log = MMLog.shared;
    int64_t before = [log lastRow:MMLogNoticeTable];
    [MMWorkForestExpert.shared remove:@[f] why:@"Remove" by:by forGood:YES];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:45];
    while (until.timeIntervalSinceNow > 0) {
        MMLogEntry *notice = [log rows:@[MMLogNoticeTable] before:0 limit:1].firstObject;
        if (notice.row > before) {
            MMLogEntry *undo = [log latest:@"undo" expert:f.expert subject:f.title since:nil limit:1].firstObject;
            if (!undo) return nil;
            result[@"noticeTitle"] = notice.body[@"title"];
            result[@"noticeText"] = notice.body[@"text"];
            MMWindowLog *window = MMWindowLogFrom(@[notice, undo], NSDate.date, 10, 0, 0);
            for (MMWindowLogEntry *entry in window.entries) {
                if ([entry.kind isEqualToString:@"notice"]) result[@"noticeLine"] = entry.sentence;
                if ([entry.kind isEqualToString:@"failed"]) result[@"failureLine"] = entry.sentence;
            }
            return [MMUndo.shared record:undo.rid];
        }
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    fprintf(stderr, "the menu did not write a failure notice\n");
    return nil;
}

int WFForGood(int argc, const char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: wfcli _forgood <worktree> <by> confirmed|unconfirmed|menu\n"); return 2; }
    NSString *tree = @(argv[0]), *by = @(argv[1]);
    BOOL confirmed = !strcmp(argv[2], "confirmed");
    BOOL menu = !strcmp(argv[2], "menu");
    __block MMUndoRecord *r = nil;
    __block NSString *err = nil;
    __block MMFinding *f = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MMWFReadNow = YES;   // the disk facts read now, as a verb with its own snapshot reads them
        MMSnapshot *s = MMCLISnapshot(NO);
        for (MMFinding *x in [s findingsFor:@"workforest"]) if ([x.path isEqualToString:tree]) f = x;
        if (f && !menu) {
            id<MMAction> a = confirmed ? MMWFRemoveActionConfirmedForGood(f) : MMWFRemoveAction(f);
            r = MMRunAction(a, MMWFManualPolicy(), nil, by, @"a check of who may delete for good", &err);
        }
        dispatch_semaphore_signal(done);
    });
    while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW))
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (!f) { fprintf(stderr, "no worktree finding at %s\n", argv[0]); return 2; }
    NSMutableDictionary *j = [NSMutableDictionary new];
    if (menu) r = RunFailingMenuRemoval(f, by, j);
    static NSString *const states[] = {@"pending", @"done", @"failed", @"restored"};
    [j addEntriesFromDictionary:@{@"state": r ? states[r.state] : @"none", @"error": err ?: r.error ?: @"", @"rid": r.rid ?: @""}];
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String);
    return r && r.state == MMUndoDone ? 0 : 1;
}
