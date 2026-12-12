// `minmacs trees explain`: one worktree's card in words, or its JSON, with the pull request the window last heard of.
// Moved out of MMWFCLI.m, which finds the worktree and calls MMWFExplain. Like every verb it prints through MMArgs,
// and it never asks gh: MMPulls knownFor: reads memory and the kept answers alone.
#import "Experts/WorkForest/MMWorkForest.h"
#import "CLI/MMArgs.h"
#import "UI/MMFormat.h"

/// Card specs are main thread only, and a verb in the app runs on the socket queue. Links without Sources/CLI.
static void OnMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block(); else dispatch_sync(dispatch_get_main_queue(), block);
}

NSString *MMWFPad(NSString *s, NSUInteger n) {
    s = s ?: @"";
    if (s.length > n) s = MMCut(s, n);
    return [s stringByPaddingToLength:n + 1 withString:@" " startingAtIndex:0];
}

NSDictionary *MMWFTreeJSON(MMFinding *f, MMSnapshot *s, MMReview *r) {
    MMWFTree *t = MMWFTreeOf(f);
    NSMutableDictionary *j = [MMWFTreeShownJSON(t) mutableCopy];   // a size not measured yet is null, never 0, issue #100
    MMVerdict *v = r.verdicts[f.findingID];
    if (v) j[@"review"] = @{@"verdict": v.word ?: @"unsure", @"confidence": @(v.confidence), @"about": v.about ?: @"", @"reason": v.reason ?: @"",
                            @"keep_evidence": v.keepEvidence ?: @"", @"judged": @(v.judged), @"decidedBy": v.decidedBy ?: @"",
                            @"at": @(r.at.timeIntervalSince1970)};
    j[@"category"] = MMWFCategory(t, v.word);
    j[@"keep"] = MMMustKeep(f, s.facts, r, MMWFModePolicy()) ?: NSNull.null;
    j[@"id"] = f.findingID;
    j[@"project"] = t.repoName;
    return j;
}

NSString *MMWFPullLine(MMPullAnswer *answer) {
    if (answer.known == MMPullNone) return @"No pull request";
    MMPull *p = answer.known == MMPullFound ? answer.pull : nil;
    if (p.number <= 0) return nil;
    NSMutableArray<NSString *> *w = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"Pull request #%ld", (long)p.number]];
    BOOL open = !p.stateWord.length || [p.stateWord isEqualToString:@"open"];
    [w addObject:open && p.draft ? @"draft" : p.stateWord.length ? p.stateWord : @"open"];
    if (open) {
        if (p.checksFailing > 0) [w addObject:[MMPlural(p.checksFailing, @"check") stringByAppendingString:@" failing"]];
        else if (p.checksPending > 0) [w addObject:[MMPlural(p.checksPending, @"check") stringByAppendingString:@" running"]];
        else if (p.checksPassing > 0) [w addObject:[MMPlural(p.checksPassing, @"check") stringByAppendingString:@" passing"]];
        NSString *review = [p.review stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (review.length) [w addObject:review];
    }
    return [w componentsJoinedByString:@", "];
}

int MMWFExplain(MMArgs *a, MMFinding *f, MMSnapshot *s) {
    MMReview *r = [s reviewFor:@"workforest"];
    MMWFTree *t = MMWFTreeOf(f);
    // What the window last heard from gh about its branch, when that is known. The CLI never asks gh itself.
    MMPullAnswer *pr = t.isMain || !t.branch.length || !t.head.length ? nil : [MMPulls.shared knownFor:t.repo branch:t.branch head:t.head];
    if (![pr.head isEqualToString:t.head]) pr = nil;
    if (a.json) {
        NSMutableDictionary *j = [MMWFTreeJSON(f, s, r) mutableCopy];
        j[@"sentToModel"] = [MMWorkForestExpert.shared reviewFactsFor:f];
        if (pr.known == MMPullFound || pr.known == MMPullNone) j[@"pullRequest"] = pr.json;
        [a printJSON:j];
        return 0;
    }
    __block MMCardSpec *c;
    OnMain(^{ c = [MMWorkForestExpert.shared cardFor:f snapshot:s]; });
    [a print:@"%@  %@  %@", t.path.stringByAbbreviatingWithTildeInPath, t.branch ?: @"detached", t.isMain ? @"main checkout" : @"linked worktree"];
    [a print:@""];
    [a print:@"  %@", c.title];
    [a print:@"  %@ %@", c.statusWord, c.statusText];
    for (MMCardFact *x in c.facts) [a print:@"  %@%@", MMWFPad(x.label, 10), x.value];
    if (c.note.length) [a print:@"  %@: %@", c.noteBy, c.note];
    NSString *pull = pr ? MMWFPullLine(pr) : nil;
    if (pull) [a print:@"  %@", pull];
    MMVerdict *v = r.verdicts[f.findingID];
    if (!v) [a print:@"  Not in a review yet. Run %@ review.", [a.program isEqualToString:@"workforest"] ? @"workforest" : @"minmacs trees"];
    return 0;
}
