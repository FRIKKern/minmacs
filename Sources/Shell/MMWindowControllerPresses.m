// The presses on a story, cut from MMWindowController.m: an answer's Keep, a story that shows and its pull request,
// Go to and a pick in a row's menu. Each reads the snapshot shown on the window queue, as the controller does.
#import "Core/MMStabilization.h"
#import "Shell/MMWindowController.h"
#import "Shell/MMWindowControllerInsides.h"
#import "Shell/MMWindowControllerParts.h"
#import "Shell/MMFixRunner.h"
#import "Shell/MMWindowLog.h"
#import "Shell/MMAsk.h"
#import "Core/MMCore.h"

static dispatch_queue_t Queue(void) { return MMQueue(@"core", @"window", QOS_CLASS_USER_INITIATED); }

@implementation MMWindowController (Presses)

/// A press on an answer's Keep. The keep its row's own menu gives: MMKeep, by the expert's stable key, for 4 hours or
/// 7 days, with its row in the log, then a rebuild so the rows say it. Read fresh from the snapshot at the press.
- (void)windowKeep:(NSString *)rowKey {
    if (!MMLegacyEffectsAllowed()) return;
    if (![rowKey isKindOfClass:NSString.class] || !rowKey.length) return;
    dispatch_async(Queue(), ^{
        MMAskTarget *t = MMAskTargetOf([self->_s finding:rowKey]);
        if (!t) return;
        NSTimeInterval span = MMAskKeepFor(t.expert);
        [MMKeep keep:t.stableKey expert:t.expert until:[NSDate dateWithTimeIntervalSinceNow:span] by:@"window" name:t.name];
        [self noteAnswer:@"keep" target:rowKey note:[NSString stringWithFormat:@"Kept for %@. No rule acts on it until then.", span < 86400 ? @"4 hours" : @"7 days"]];
        [self send];
        [MMGraph.shared rebuild:@"window keep"];
    });
}

/// The story of a row shows in the window. For a linked worktree on a branch, MMPulls asks the person's gh for its pull
/// request: on demand only, never for a tick or a snapshot, and never while the window is closed. A look that began is
/// shown at once, and once more past the time gh may take, so a look that got no answer leaves the story.
- (void)windowShowsStory:(NSString *)key {
    if (self.open) dispatch_async(Queue(), ^{
        if (MMWindowRestStoryNow(key) && self.open) { [self send]; return; }   // a category of the rest: its details while it shows
        if (!self.open || !self->_p || ![key isKindOfClass:NSString.class] || !key.length || [self insidesStory:key]) return;
        MMPerformanceRow *r = [self->_p row:key];
        MMFinding *f = r.finding ?: [self->_s finding:r.findingID];
        if (![f.expert isEqualToString:@"workforest"] || ![f.kind isEqualToString:@"worktree"]) return;
        NSDictionary *x = f.facts;
        NSString *repo = [x[@"repo"] isKindOfClass:NSString.class] ? x[@"repo"] : nil, *branch = [x[@"branch"] isKindOfClass:NSString.class] ? x[@"branch"] : nil;
        NSString *head = [x[@"head"] isKindOfClass:NSString.class] ? x[@"head"] : nil, *folder = f.path ?: x[@"path"];
        if (!repo.length || !branch.length || [x[@"main"] boolValue] || [x[@"protected"] boolValue] || [x[@"missing"] boolValue]) return;
        if (![self->_selectedTree isEqual:folder] && folder.length) {
            self->_selectedTree = [folder copy];
            self->_p = nil;
            [self send];
        }
        if (![MMPulls.shared want:folder repo:repo branch:branch head:head]) return;
        [self send];
        __weak MMWindowController *weak = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((MMPulls.shared.timeout + 1.2) * NSEC_PER_SEC)), Queue(), ^{ [weak send]; });
    });
}

/// A press on Go to in an agent's story. Know's last answer for where the agent runs, with no wait, and MMGoTo off
/// main, since cmux, tmux and AppleScript can take seconds. A place that is gone or a refusal is a notice, D3.
- (void)windowGoTo:(NSString *)rowKey {
    if (![rowKey isKindOfClass:NSString.class] || !rowKey.length || [self insidesGoTo:rowKey]) return;
    dispatch_async(Queue(), ^{
        MMFinding *f = [self->_s finding:rowKey];
        MMSample *sample = self->_s.facts.sample;
        if (![f.kind isEqualToString:@"agent"] || !f.procs.count || !sample) return;
        MMProcKey k = {0, 0};
        [f.procs.firstObject getValue:&k size:sizeof k];
        MMPlace *place = MMWhereIs(k, sample, NO);
        if (!place || !MMPlaceGoable(place)) return;
        dispatch_async(MMQueue(@"core", @"go", QOS_CLASS_USER_INITIATED), ^{
            NSString *err = nil;
            if (!MMGoTo(place, &err) && err) MMNotice(@"minmacs", [NSString stringWithFormat:@"Could Not Go to %@", place.app.length ? place.app : @"It"], err);
        });
    });
}

/// A pick in a row's menu: read from the snapshot shown, and run off the window queue, since a quit waits for its app.
/// The log is read again once the record is written, so its entry and its Undo show at once. Go to is the story's.
- (void)windowRow:(NSString *)rowKey item:(NSString *)action {
    if (![rowKey isKindOfClass:NSString.class] || ![action isKindOfClass:NSString.class]) return;
    if ([action isEqualToString:@"go-to"]) { [self windowGoTo:rowKey]; return; }
    id<MMWindowDesk> desk = self.desk;
    dispatch_async(Queue(), ^{
        MMSnapshot *s = self->_s; MMPerformance *p = self->_p;
        if (s && p) dispatch_async(MMQueue(@"core", @"window-act", QOS_CLASS_USER_INITIATED), ^{
            (void)MMWindowRowAct(action, rowKey, s, p, desk, NULL);
            dispatch_async(Queue(), ^{ [self send]; });
        });
    });
}

@end
