// A card's status fitted off main, Sources/UI/MMCardFit.h: the first show measures nothing on main, a result lands only
// in the card that asked and only while that card still shows what was measured, and each content is measured once.
// Built with MM_TESTS, whose gate holds each measurement on the queue until a check lets it go, so no check depends on
// timing. Prints one line per check as name<TAB>want<TAB>got, for test/ui/ui.sh to pass to check.
#import <Cocoa/Cocoa.h>
#import "UI/MMUI.h"

// statusString is private to MMCard.m; under ARC an undeclared selector is a hard error, so name it for this test.
@interface MMCard (CardFitTest)
- (NSAttributedString *)statusString;
@end

static void Out(NSString *name, NSString *want, NSString *got) { printf("%s\t%s\t%s\n", name.UTF8String, want.UTF8String, (got ?: @"nil").UTF8String); }
static NSString *N(NSUInteger n) { return [NSString stringWithFormat:@"%lu", (unsigned long)n]; }
static NSString *YN(BOOL b) { return b ? @"yes" : @"no"; }

static dispatch_semaphore_t gGo;

/// Lets n held measurements run.
static void Release(NSUInteger n) { for (NSUInteger k = 0; k < n; k++) dispatch_semaphore_signal(gGo); }

/// Runs main until every block queued on it before this call has run, at most 5 seconds.
static BOOL Drain(void) {
    __block BOOL reached = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ reached = YES; });
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!reached && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return reached;
}

/// Runs main until key was measured and its answers delivered, at most 5 seconds.
static BOOL Settle(NSString *key) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!MMCardFitKept(key) && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return MMCardFitKept(key) && Drain();
}

static MMCard *Card(NSString *text) {
    MMCard *c = [MMCard new];
    c.title = @"Spotify"; c.statusWord = @"Goes on Quit Apps."; c.mark = MMMarkGoes; c.statusText = text;
    return c;
}
static NSString *Key(MMCard *c) { return MMCardFitKey(c.mark, c.statusWord, c.statusText); }
/// The status as a card's view shows it: the second view of its stack, after the title.
static NSString *Shown(NSMenuItem *i) {
    NSStackView *s = (NSStackView *)i.view;
    return s.arrangedSubviews.count > 1 ? ((NSTextField *)s.arrangedSubviews[1]).attributedStringValue.string : nil;
}
/// What the status reads when it shows the whole text, as the stand-in does before the measurement.
static NSString *Whole(MMCard *c) { return [NSString stringWithFormat:@"%@ %@ %@", MMMarkGlyph(c.mark), c.statusWord, c.statusText]; }

/// Sentences that run past two lines at the card's width, each set with its own tail so each is a content of its own.
static NSString *Long(NSString *tail) {
    return [NSString stringWithFormat:@"It is on the close list, and nothing on this Mac uses it now. Restore opens it again after the quit. "
            "The agent that started it ran an hour ago and has been idle since then. It holds 905 MB in three processes. %@", tail];
}

int main(void) { @autoreleasepool {
    [NSApplication sharedApplication];
    gGo = dispatch_semaphore_create(0);
    MMCardFitSetGate(^(NSString *key) { dispatch_semaphore_wait(gGo, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)); });

    // What the inline path fits, the render's and the checks' way, as the answer for the queue's result.
    MMCardMeasureOffMain(NO);
    MMCard *inl = Card(Long(@"One."));
    NSString *fittedOne = [inl statusString].string;
    Out(@"card fit: the fixture's status runs past two lines, so fitting drops a sentence", @"yes", YN(![fittedOne isEqualToString:Whole(inl)]));
    MMCardFitReset();
    MMCardMeasureOffMain(YES);

    // The first show: main measures nothing, keeps nothing and shows the whole text, which its field cuts.
    MMCard *a = Card(Long(@"One."));
    NSMenuItem *av = [a cardItem];
    Out(@"card fit: the first show measures nothing on main", @"nil", MMCardFitKept(Key(a)) ? @"kept" : @"nil");
    Out(@"card fit: the first show shows the whole status for now", @"yes", YN([Shown(av) isEqualToString:Whole(a)]));
    Release(1);
    Out(@"card fit: the measurement ends", @"yes", YN(Settle(Key(a))));
    Out(@"card fit: the result replaces the stand-in, as the inline path fits it", fittedOne, Shown(av));
    Out(@"card fit: one swap", @"1", N(MMCardStatusSwaps()));

    // (d) One result for each content: two cards that show it while it is measured, and a third after, cost one measurement.
    MMCardFitReset();
    NSUInteger swaps = MMCardStatusSwaps();
    MMCard *d1 = Card(Long(@"Two.")), *d2 = Card(Long(@"Two."));
    NSMenuItem *d1v = [d1 cardItem], *d2v = [d2 cardItem];
    Release(2);   // a second measurement, if one were asked for, would run too
    Settle(Key(d1));
    Drain();
    Out(@"card fit (d): two cards with one content measure it once", @"1", N(MMCardFitMeasured()));
    Out(@"card fit (d): both cards get the one result", @"yes yes", [NSString stringWithFormat:@"%@ %@",
        YN(![Shown(d1v) isEqualToString:Whole(d1)]), YN([Shown(d1v) isEqualToString:Shown(d2v)])]);
    MMCard *d3 = Card(Long(@"Two."));
    NSMenuItem *d3v = [d3 cardItem];
    Drain();
    Out(@"card fit (d): a content measured before is not measured again, and shows fitted at once", @"1 yes",
        [NSString stringWithFormat:@"%@ %@", N(MMCardFitMeasured()), YN([Shown(d3v) isEqualToString:Shown(d1v)])]);
    Out(@"card fit (d): two swaps, one for each card that waited", @"2", N(MMCardStatusSwaps() - swaps));
    // The second Release above may still be pending on the semaphore; take it back so the next checks hold again.
    dispatch_semaphore_wait(gGo, DISPATCH_TIME_NOW);

    // (e) The content changes while it is measured: the result for the old content is dropped.
    swaps = MMCardStatusSwaps();
    MMCard *e = Card(Long(@"Three."));
    NSMenuItem *ev = [e cardItem];
    NSString *eWhole = Whole(e), *eKey = Key(e);
    e.statusText = Long(@"Three, changed.");
    Release(1);
    Settle(eKey);
    Out(@"card fit (e): a result for content the card no longer has is ignored", @"yes 0",
        [NSString stringWithFormat:@"%@ %@", YN([Shown(ev) isEqualToString:eWhole]), N(MMCardStatusSwaps() - swaps)]);

    // (b) An old result never overwrites newer content: the card shows new content in a new view, and the old content's
    // result, held back until then, comes in first.
    swaps = MMCardStatusSwaps();
    MMCard *b = Card(Long(@"Four."));
    NSMenuItem *bOld = [b cardItem];
    NSString *bOldWhole = Whole(b), *bOldKey = Key(b);
    b.statusText = Long(@"Five.");
    NSMenuItem *bNew = [b cardItem];
    Release(1); Settle(bOldKey);
    Out(@"card fit (b): the old content's result leaves both views alone", @"yes yes 0",
        [NSString stringWithFormat:@"%@ %@ %@", YN([Shown(bOld) isEqualToString:bOldWhole]), YN([Shown(bNew) isEqualToString:Whole(b)]), N(MMCardStatusSwaps() - swaps)]);
    Release(1); Settle(Key(b));
    Out(@"card fit (b): the new content's result lands in the new view only", @"yes yes 1",
        [NSString stringWithFormat:@"%@ %@ %@", YN(![Shown(bNew) isEqualToString:Whole(b)]), YN([Shown(bOld) isEqualToString:bOldWhole]), N(MMCardStatusSwaps() - swaps)]);

    // (c) No write to a card whose view is gone: the menu closed while it was measured.
    swaps = MMCardStatusSwaps();
    MMCard *c = Card(Long(@"Six."));
    __weak NSView *gone = nil;
    @autoreleasepool { NSMenuItem *cv = [c cardItem]; gone = cv.view; }
    Out(@"card fit (c): the closed card's view is gone", @"yes", YN(gone == nil));
    Release(1); Settle(Key(c));
    Out(@"card fit (c): nothing is written for a view that is gone", @"0", N(MMCardStatusSwaps() - swaps));
    // And the card gone with its view: the result finds nothing and writes nothing.
    __weak MMCard *goneCard = nil;
    NSString *goneKey = nil;
    @autoreleasepool { MMCard *g = Card(Long(@"Seven.")); goneKey = Key(g); (void)[g cardItem]; goneCard = g; }
    Out(@"card fit (c): the closed card is gone with its view", @"yes", YN(goneCard == nil));
    Release(1); Settle(goneKey);
    Out(@"card fit (c): nothing is written for a card that is gone", @"0", N(MMCardStatusSwaps() - swaps));

    MMCardFitSetGate(nil);
    MMCardMeasureOffMain(NO);
    return 0;
} }
