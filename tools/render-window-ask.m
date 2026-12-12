// Ask MinMacs in the menu window's middle, slice 4 of the center, tier 0: the field empty and being typed in, an
// answer with entries, one with its action button, one whose button was pressed, the plan and the honest fallback.
// tools/render.m includes this file after render-window-pulls.m and uses its Check, PolishHost, PolishView,
// WordViews and LogDraw. It is not built on its own.
#import "../test/window/welcome-animation.h"

/// fixture, state, the row the pointer rests on.
static NSArray<NSArray *> *WindowAskShots(void) {
    return @[@[@"ask-empty", @"main", @""], @[@"ask-typing", @"typing", @""], @[@"ask-why", @"main", @""], @[@"ask-keep", @"main", @""],
             @[@"ask-undo", @"main", @""], @[@"ask-undone", @"main", @""], @[@"ask-plan", @"main", @""], @[@"ask-fallback", @"main", @""],
             @[@"ask-asking", @"main", @""], @[@"ask-claude", @"main", @""], @[@"ask-unreachable", @"main", @""]];
}

static MMWindowMiddleView *AskMiddle(MMWindowView *v) { return WordViews(v, MMWindowMiddleView.class).firstObject; }

static void AskShotState(MMWindowView *v, NSString *state) {
    if ([state isEqualToString:@"typing"]) AskMiddle(v).askBar.field.stringValue = @"why did you stop 43";
}

/// A host that counts what the answer's presses ask for. Nothing it is told acts.
@interface AskHost : PolishHost
@property NSInteger asks, backs, keeps, askStops;
@property (copy) NSString *lastAsk, *lastKeep, *lastRow;
@end
@implementation AskHost
- (void)windowAsk:(NSString *)question row:(NSString *)rowKey { self.asks++; self.lastAsk = question; self.lastRow = rowKey; }
- (void)windowAskBack { self.backs++; }
- (void)windowKeep:(NSString *)rowKey { self.keeps++; self.lastKeep = rowKey; }
- (void)windowAskStop { self.askStops++; }
@end

/// The views of the middle in the order Tab reaches them, from the first that can take the keyboard.
static NSArray<NSView *> *AskKeyOrder(NSView *from, NSInteger most) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSView *k = from; k && out.count < (NSUInteger)most; k = k.nextValidKeyView) { if ([out containsObject:k]) break; [out addObject:k]; }
    return out;
}

/// A key as a person types it: its characters with the modifiers and without them.
static NSEvent *AskKey(unsigned short code, NSEventModifierFlags flags, NSString *chars, NSString *bare) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:0
                             context:nil characters:chars charactersIgnoringModifiers:bare isARepeat:NO keyCode:code];
}

/// Whether the key, typed with the keyboard on no field, went into Ask MinMacs: taken, and the field has the keyboard.
static BOOL AskTypes(NSEvent *key) {
    MMWindowView *v = PolishView(@"ask-empty");
    NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO;
    w.contentView = v;
    [w makeFirstResponder:v];
    BOOL before = AskMiddle(v).askBar.focused, took = [v typeIntoAsk:key], focused = AskMiddle(v).askBar.focused;
    [w close];
    return !before && took && focused;
}

static void AskCellCopyCheck(void) {
    MMWindowAskBar *bar = [[MMWindowAskBar alloc] initWithFrame:NSMakeRect(0, 0, 300, 40)];
    NSTextField *field = bar.field;
    __weak NSCell *originalCell;
    __weak NSCell *copiedCell;
    __weak NSTextView *editor;
    BOOL sharedEditor;
    @autoreleasepool {
        NSCell *cell = field.cell;
        originalCell = cell;
        editor = [cell fieldEditorForView:field];
        NSCell *copy = [cell copy];
        copiedCell = copy;
        sharedEditor = copy != cell && editor.isFieldEditor && [copy fieldEditorForView:field] == editor;
        field.cell = [[cell.class alloc] initTextCell:@""];
    }
    BOOL released = originalCell == nil && copiedCell == nil;
    BOOL keptEditor = editor != nil && [field.cell fieldEditorForView:field] == editor;
    Check(sharedEditor && released && keptEditor,
          @"ask cell: copying and releasing both cells keeps the field's editor alive",
          [NSString stringWithFormat:@"shared %d released %d kept %d", sharedEditor, released, keptEditor]);
}

static void WindowAskChecks(void) {
    AskCellCopyCheck();
    // Every string of every answer, in both looks: no ellipsis, none past its box, none leaves its view.
    NSMutableArray<NSString *> *faults = [NSMutableArray new];
    __block NSMutableArray<NSString *> *seen = [NSMutableArray new];
    MMWindowWatchDraws(^(NSString *text, NSRect used, NSRect allowed, NSRect bounds) {
        [seen addObject:text];
        NSString *fault = nil;
        if ([text containsString:@"…"] || [text containsString:@"..."]) fault = @"ellipsis";
        else if (!NSIsEmptyRect(allowed) && (NSWidth(used) > NSWidth(allowed) + 1 || NSMaxY(used) > NSMaxY(allowed) + 1)) fault = @"past its box";
        else if (!NSIsEmptyRect(bounds) && (NSMinX(used) < NSMinX(bounds) - 1 || NSMaxX(used) > NSMaxX(bounds) + 1 || NSMinY(used) < NSMinY(bounds) - 1 || NSMaxY(used) > NSMaxY(bounds) + 1)) fault = @"past its view";
        if (fault && faults.count < 10) [faults addObject:[NSString stringWithFormat:@"%@: %@", fault, text]];
    });
    NSArray<NSString *> *names = @[@"ask-why", @"ask-keep", @"ask-undo", @"ask-undone", @"ask-plan", @"ask-fallback", @"ask-asking", @"ask-claude", @"ask-unreachable"];
    NSInteger drawn = 0;
    for (NSNumber *contrast in @[@NO, @YES]) {
        MMWindowForceContrast(contrast.boolValue);
        for (NSString *name in names) { LogDraw(PolishView(name)); drawn++; }
    }
    MMWindowForceContrast(NO);
    Check(faults.count == 0 && drawn == 18, @"window ask: in every answer, in both looks, no drawn string holds an ellipsis, none is past its box and none leaves its view",
          [faults componentsJoinedByString:@" | "]);
    NSArray<NSString *> *banned = @[@"LocoHost", @"WorkForest", @"Noo-Noo", @"NooNoo", @"Insomnia", @"for good", @"forever", @"permanently", @"is clean", @"all clean", @"(", @")", @"!"];
    NSMutableArray *bad = [NSMutableArray new];
    for (NSString *name in names) for (NSString *s in [MMWindowView shownStrings:MMWindowFixture(name)])
        for (NSString *b in banned) if ([s rangeOfString:b options:NSCaseInsensitiveSearch].location != NSNotFound) [bad addObject:s];
    Check(bad.count == 0, @"window ask: no answer holds a banned phrase, an old app name, an aside or an exclamation mark", [bad componentsJoinedByString:@" | "]);

    // The field empty: it stands at the foot of the middle, over the dock, with its placeholder, and the log shows.
    MMWindowView *empty = PolishView(@"ask-empty");
    MMWindowMiddleView *mid = AskMiddle(empty);
    NSRect bar = mid.askBar.frame;
    Check(!mid.askBar.hidden && [mid.askBar.field.placeholderAttributedString.string isEqualToString:@"Ask MinMacs"] && NSMaxY(bar) == mid.bounds.size.height
          && NSMaxY(mid.logView.frame) <= NSMinY(bar) && !mid.logView.hidden && mid.answerView.hidden && [mid.askBar.field.accessibilityLabel isEqualToString:@"Ask MinMacs"],
          @"window ask: the field Ask MinMacs stands at the foot of the middle, under the log, which shows while no answer does", NSStringFromRect(bar));
    // A pointed row's story stands over the middle but the field, which stays where it is.
    empty.pointedRow = @"server:6006";
    Check(!mid.askBar.hidden && mid.logView.hidden && NSEqualRects(mid.askBar.frame, bar), @"window ask: a row's story replaces the log, and the field stays", @"");
    empty.pointedRow = nil;
    // The field's VoiceOver help names Claude only while the Settings switch Ask uses Claude is on.
    MMWindowModel *helpModel = MMWindowFixture(@"main");
    if (!helpModel.settings) helpModel.settings = [MMWindowSettings new];
    helpModel.settings.switches = @[MMWindowAskClaudeSwitch(YES)];
    mid.model = helpModel;
    BOOL helpOn = [mid.askBar.field.accessibilityHelp containsString:@"Claude"];
    helpModel.settings.switches = @[MMWindowAskClaudeSwitch(NO)];
    mid.model = helpModel;
    BOOL helpOff = [mid.askBar.field.accessibilityHelp containsString:@"Claude"];
    Check(helpOn && !helpOff, @"window ask: the field's help says it asks Claude with Ask uses Claude on, and not with it off", mid.askBar.field.accessibilityHelp);

    // An answer with entries: in the log's place, with Back to the log, each entry a press to its row or its log entry.
    AskHost *host = [AskHost new];
    MMWindowView *why = PolishView(@"ask-why");
    why.host = host;
    MMWindowMiddleView *wm = AskMiddle(why);
    MMWindowAnswerView *av = wm.answerView;
    LogDraw(why);
    NSInteger entryPresses = 0;
    for (MMWindowButton *b in av.presses) if (b.kind == MMWindowButtonClear) entryPresses++;
    Check(!av.hidden && wm.logView.hidden && av.backButton && [av.backButton.title isEqualToString:@"Back to the log"] && entryPresses == 2 && av.drawnLines.count == 3
          && [av.drawnLines.firstObject hasPrefix:@"The log holds 2 actions"] && !av.suggestButton,
          @"window ask: an answer stands in the log's place with Back to the log, and each of its entries is a press", [av.drawnLines componentsJoinedByString:@" | "]);
    MMWindowButton *toRow = nil, *toLog = nil;
    for (MMWindowButton *b in av.presses) if (b.kind == MMWindowButtonClear) { if (!toRow) toRow = b; else toLog = b; }
    [toRow performClick:nil];
    Check([why.activeRow isEqualToString:@"server:4321"] && av.hidden, @"window ask: a press on an entry that names a row makes it the active row, and its story shows", why.activeRow ?: @"none");
    [why escape];
    Check(!why.activeRow && !av.hidden, @"window ask: Escape lets go of the row first, and the answer is back", @"");
    toLog = nil;
    for (MMWindowButton *b in av.presses) if (b.kind == MMWindowButtonClear && b.tag == 1) toLog = b;
    [toLog performClick:nil];
    Check(av.hidden && !wm.logView.hidden && host.backs == 1, @"window ask: a press on an entry of the log puts the answer away and shows the log", @(host.backs).stringValue);
    MMWindowView *why2 = PolishView(@"ask-why");
    why2.host = host;
    [why2 escape];
    Check(AskMiddle(why2).answerView.hidden && host.backs == 2, @"window ask: Escape over an answer puts it away, before it would close the window", @(host.backs).stringValue);
    MMWindowView *why3 = PolishView(@"ask-why");
    why3.host = host;
    [AskMiddle(why3).answerView.backButton performClick:nil];
    Check(AskMiddle(why3).answerView.hidden && !AskMiddle(why3).logView.hidden && host.backs == 3, @"window ask: Back to the log shows the log again", @"");

    // The action button: the one that exists already, and nothing acts until it is pressed.
    for (NSArray *t in @[@[@"ask-keep", @"Keep for 7 days", @"worktree:fix-auth-redirect"], @[@"ask-undo", @"Undo", @"rid-0"]]) {
        AskHost *h = [AskHost new];
        MMWindowView *v = PolishView(t[0]);
        v.host = h;
        MMWindowAnswerView *a = AskMiddle(v).answerView;
        LogDraw(v);
        MMWindowButton *s = a.suggestButton;
        BOOL before = h.keeps == 0 && h.undos == 0;
        [s performClick:nil];
        BOOL pressed = [t[0] isEqualToString:@"ask-keep"] ? (h.keeps == 1 && [h.lastKeep isEqualToString:t[2]] && h.undos == 0) : (h.undos == 1 && [h.lastUndo isEqualToString:t[2]] && h.keeps == 0);
        Check(s && [s.title isEqualToString:t[1]] && s.toolTip.length && before && pressed && NSContainsRect(a.bounds, s.frame),
              [NSString stringWithFormat:@"window ask: %@ shows the button %@, nothing acts before it is pressed, and its press goes to the host once", t[0], t[1]],
              [NSString stringWithFormat:@"%@ %ld keeps %ld undos", s.title, (long)h.keeps, (long)h.undos]);
    }
    MMWindowView *undone = PolishView(@"ask-undone");
    MMWindowAnswerView *ua = AskMiddle(undone).answerView;
    [seen removeAllObjects];
    LogDraw(undone);
    Check(!ua.suggestButton && [seen containsObject:@"Taking it back."], @"window ask: once pressed, the button gives way to a line that says what happens", @"");

    // The fallback: the honest sentence, and three questions it can answer, each a press that asks it.
    AskHost *fh = [AskHost new];
    MMWindowView *fb = PolishView(@"ask-fallback");
    fb.host = fh;
    MMWindowAnswerView *fa = AskMiddle(fb).answerView;
    [seen removeAllObjects];
    LogDraw(fb);
    NSMutableArray<MMWindowButton *> *examples = [NSMutableArray new];
    for (MMWindowButton *b in fa.presses) if ([b.accessibilityLabel hasPrefix:@"Ask: "]) [examples addObject:b];
    [examples.firstObject performClick:nil];
    Check([seen containsObject:@"I can't answer that without the model yet."] && examples.count == 3 && fh.asks == 1 && [fh.lastAsk isEqualToString:@"Why did you stop :4321 Astro?"],
          @"window ask: the fallback says it cannot answer without the model, and offers three questions, each a press that asks it", [NSString stringWithFormat:@"%lu examples, %@", (unsigned long)examples.count, fh.lastAsk]);

    // Tier 1: Asking Claude with Stop, whose press goes to the host and acts on nothing; Claude's answer with its quiet
    // line and the rules' own Keep; and Claude out of reach, said so, with the rules' examples.
    AskHost *sh = [AskHost new];
    MMWindowView *asking = PolishView(@"ask-asking");
    asking.host = sh;
    MMWindowAnswerView *sa = AskMiddle(asking).answerView;
    [seen removeAllObjects];
    LogDraw(asking);
    MMWindowButton *stopButton = sa.suggestButton;
    [stopButton performClick:nil];
    Check([seen containsObject:@"Asking Claude"] && [stopButton.title isEqualToString:@"Stop"] && sh.askStops == 1 && sh.keeps == 0 && sh.undos == 0 && sh.asks == 0,
          @"window ask: while Claude is asked the answer says Asking Claude, with Stop, whose press goes to the host once and acts on nothing",
          [NSString stringWithFormat:@"%@ %ld stops", stopButton.title, (long)sh.askStops]);
    AskHost *ch = [AskHost new];
    MMWindowView *claude = PolishView(@"ask-claude");
    claude.host = ch;
    MMWindowAnswerView *ca = AskMiddle(claude).answerView;
    [seen removeAllObjects];
    LogDraw(claude);
    BOOL beforePress = ch.keeps == 0;
    [ca.suggestButton performClick:nil];
    Check([seen containsObject:@"Answered by Claude · 1,240 tokens"] && [ca.suggestButton.title isEqualToString:@"Keep for 4 hours"] && beforePress && ch.keeps == 1
          && [ch.lastKeep isEqualToString:@"server:6006"] && NSContainsRect(ca.bounds, ca.suggestButton.frame),
          @"window ask: Claude's answer stands in the middle with Answered by Claude and its tokens, and its suggestion is the rules' Keep, which acts only on its press",
          [NSString stringWithFormat:@"%@ %ld keeps", ca.suggestButton.title, (long)ch.keeps]);
    MMWindowView *gone = PolishView(@"ask-unreachable");
    MMWindowAnswerView *ga = AskMiddle(gone).answerView;
    [seen removeAllObjects];
    LogDraw(gone);
    NSInteger gex = 0;
    for (MMWindowButton *b in ga.presses) if ([b.accessibilityLabel hasPrefix:@"Ask: "]) gex++;
    BOOL saidWhy = NO;
    for (NSString *x in seen) if ([x hasPrefix:@"Claude isn't reachable: "]) saidWhy = YES;
    Check(saidWhy && gex == 3 && !ga.suggestButton, @"window ask: Claude out of reach says so and why, with the rules' three questions, and no button", @(gex).stringValue);

    // The field: Return asks with the row whose story shows, Escape clears it first and then does the window's Escape.
    AskHost *kh = [AskHost new];
    MMWindowView *typed = PolishView(@"ask-empty");
    typed.host = kh;
    MMWindowAskBar *ab = AskMiddle(typed).askBar;
    id<NSTextFieldDelegate> d = ab.field.delegate;
    ab.field.stringValue = @"  what is :6006  ";
    typed.activeRow = @"server:6006";
    [d control:ab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    BOOL asked = kh.asks == 1 && [kh.lastAsk isEqualToString:@"what is :6006"] && [kh.lastRow isEqualToString:@"server:6006"] && ab.field.stringValue.length == 0;
    [d control:ab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    ab.field.stringValue = @"keep";
    [d control:ab.field textView:[NSTextView new] doCommandBySelector:@selector(cancelOperation:)];
    BOOL cleared = ab.field.stringValue.length == 0 && [typed.activeRow isEqualToString:@"server:6006"];
    [d control:ab.field textView:[NSTextView new] doCommandBySelector:@selector(cancelOperation:)];
    Check(asked && kh.asks == 1 && cleared && typed.activeRow == nil, @"window ask: Return asks once with the row whose story shows; an empty field asks nothing; Escape clears the field, then lets go of the row",
          [NSString stringWithFormat:@"%ld asks, %@, row %@", (long)kh.asks, kh.lastAsk, typed.activeRow]);

    // A new answer that names a row makes it the active one, so its story shows; the same answer again does not.
    MMWindowModel *m = MMWindowFixture(@"ask-empty");
    MMWindowAnswer *about = [MMWindowAnswer new];
    about.serial = 7; about.kind = @"about"; about.question = @"what is :6006"; about.answer = @":6006 Storybook, in servers."; about.row = @"server:6006";
    m.answer = about;
    MMWindowView *ab2 = PolishView(@"ask-empty");
    ab2.model = m;
    BOOL made = [ab2.activeRow isEqualToString:@"server:6006"];
    ab2.activeRow = nil;
    ab2.model = m;
    Check(made && ab2.activeRow == nil && !AskMiddle(ab2).answerView.hidden, @"window ask: what is :6006 makes that row active once, and the answer shows once it is let go", @"");

    // An answer is no row's story: a new one lets go of the active row and shows, a row the pointer rests on peeks
    // over it, and when the pointer leaves the answer is back, not the row.
    MMWindowView *act = PolishView(@"ask-empty");
    act.activeRow = @"server:6006";
    act.model = MMWindowFixture(@"ask-why");
    BOOL shows = act.activeRow == nil && !AskMiddle(act).answerView.hidden;
    act.pointedRow = @"server:3001";
    BOOL peeks = AskMiddle(act).answerView.hidden;
    act.pointedRow = nil;
    Check(shows && peeks && !AskMiddle(act).answerView.hidden && act.activeRow == nil,
          @"window ask: a new answer lets go of the active row and shows, a pointed row peeks over it, and the answer comes back after", @"");

    // The keyboard: Tab reaches the field after the answer's presses and before the dock's Fix Everything.
    MMWindowView *kv = PolishView(@"ask-keep");
    NSWindow *win = [[NSWindow alloc] initWithContentRect:kv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    win.releasedWhenClosed = NO;
    win.contentView = kv;
    [win recalculateKeyViewLoop];
    MMWindowAnswerView *ka = AskMiddle(kv).answerView;
    NSTextField *field = AskMiddle(kv).askBar.field;
    NSArray<NSView *> *order = AskKeyOrder(ka.backButton, 60);
    NSUInteger back = [order indexOfObject:ka.backButton], keep = [order indexOfObject:ka.suggestButton], at = [order indexOfObject:field];
    NSUInteger fix = NSNotFound;
    for (NSUInteger i = 0; i < order.count; i++) if ([order[i] isKindOfClass:MMWindowButton.class] && [[(MMWindowButton *)order[i] title] hasPrefix:@"Fix Everything"]) { fix = i; break; }
    if (fix == NSNotFound) for (NSUInteger i = 0; i < order.count; i++) if ([order[i] isDescendantOf:PolishDock(kv)]) { fix = i; break; }
    Check(field.canBecomeKeyView && back == 0 && keep != NSNotFound && keep > back && at != NSNotFound && at > keep && fix != NSNotFound && fix > at,
          @"window ask: Tab goes from Back to the log to the answer's button and its entries, then to the field, then to the dock",
          [NSString stringWithFormat:@"back %lu keep %lu field %lu dock %lu of %lu", (unsigned long)back, (unsigned long)keep, (unsigned long)at, (unsigned long)fix, (unsigned long)order.count]);
    [win close];

    // A key typed with the keyboard on no field: Option-L's @ and the dead key Option-E go into the field, with
    // Shift too; Command-L, Control-L and Option with an arrow keep their own work.
    NSEventModifierFlags opt = NSEventModifierFlagOption, arrow = NSEventModifierFlagFunction | NSEventModifierFlagNumericPad;
    unichar left = NSLeftArrowFunctionKey;
    NSString *leftArrow = [NSString stringWithCharacters:&left length:1];
    BOOL atSign = AskTypes(AskKey(37, opt, @"@", @"l")), dead = AskTypes(AskKey(14, opt, @"", @"e")), shifted = AskTypes(AskKey(37, opt | NSEventModifierFlagShift, @"|", @"L"));
    BOOL command = AskTypes(AskKey(37, NSEventModifierFlagCommand, @"l", @"l")), control = AskTypes(AskKey(37, NSEventModifierFlagControl, @"\f", @"l"));
    BOOL optArrow = AskTypes(AskKey(123, opt | arrow, leftArrow, leftArrow)), optSpace = AskTypes(AskKey(49, opt, @"\u00a0", @" "));
    Check(atSign && dead && shifted && !command && !control && !optArrow && !optSpace,
          @"window ask: an Option key and a dead key go into the field from anywhere, and Command or Control keys do not",
          [NSString stringWithFormat:@"@ %d dead %d shift %d command %d control %d option-arrow %d option-space %d", atSign, dead, shifted, command, control, optArrow, optSpace]);

    // Link fill while Settings is open: Settings leaves cleanly to reveal Ask, and a hidden Ask field never steals
    // keyboard focus or submits on Return.
    AskHost *sh2 = [AskHost new];
    MMWindowView *sv = PolishView(@"ask-empty");
    sv.host = sh2;
    NSWindow *sw = [[NSWindow alloc] initWithContentRect:sv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    sw.releasedWhenClosed = NO;
    sw.contentView = sv;
    [sw makeFirstResponder:sv];
    sv.showsSettings = YES;
    MMWindowAskBar *sab = AskMiddle(sv).askBar;
    [sab fill:@"hidden prompt"];
    BOOL hiddenBlocked = !sab.focused && sab.field.stringValue.length == 0;
    sab.field.stringValue = @"hidden draft";
    [sab.field.delegate control:sab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    BOOL hiddenNoSubmit = sh2.asks == 0 && [sab.field.stringValue isEqualToString:@"hidden draft"];
    sab.field.stringValue = @"";
    MMWindowModel *sm = MMWindowFixture(@"ask-empty");
    sm.askFill = @"what is :6006";
    sv.model = sm;
    BOOL leftSettings = !sv.showsSettings && [sab.field.stringValue isEqualToString:@"what is :6006"] && sab.focused && sh2.asks == 0;
    sv.showsSettings = YES;
    BOOL resignedOnSettings = !sab.focused;
    [sab.field.delegate control:sab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    BOOL noSubmitAfterSettings = sh2.asks == 0;
    Check(hiddenBlocked && hiddenNoSubmit && leftSettings && resignedOnSettings && noSubmitAfterSettings,
          @"window ask: a link leaves Settings to show Ask, and a hidden field never takes focus or submits on Return",
          [NSString stringWithFormat:@"hiddenBlocked %d hiddenNoSubmit %d leftSettings %d resigned %d noSubmit %d (showsSettings %d focused %d asks %ld text '%@')",
           hiddenBlocked, hiddenNoSubmit, leftSettings, resignedOnSettings, noSubmitAfterSettings, sv.showsSettings, sab.focused, (long)sh2.asks, sab.field.stringValue]);
    [sw close];

    // Unfinished draft in Ask: moving focus elsewhere in the panel still protects the draft from a later link fill,
    // while an empty field takes a subsequent link fill.
    MMWindowView *dv = PolishView(@"ask-empty");
    NSWindow *dw = [[NSWindow alloc] initWithContentRect:dv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    dw.releasedWhenClosed = NO;
    dw.contentView = dv;
    MMWindowAskBar *dab = AskMiddle(dv).askBar;
    [dw makeFirstResponder:dab.field];
    dab.field.stringValue = @"my unfinished draft";
    [dw makeFirstResponder:dv];
    BOOL unfocusedDraft = !dab.focused && [dab.field.stringValue isEqualToString:@"my unfinished draft"];
    MMWindowModel *dm1 = MMWindowFixture(@"ask-empty");
    dm1.askFill = @"from a web page";
    dv.model = dm1;
    BOOL draftKept = !dab.focused && [dab.field.stringValue isEqualToString:@"my unfinished draft"];
    dab.field.stringValue = @"";
    MMWindowModel *dm2 = MMWindowFixture(@"ask-empty");
    dm2.askFill = @"after clear";
    dv.model = dm2;
    BOOL filledWhenEmpty = [dab.field.stringValue isEqualToString:@"after clear"] && dab.focused;
    Check(unfocusedDraft && draftKept && filledWhenEmpty,
          @"window ask: a link never overwrites an unfinished draft after focus moved, and fills once the field is empty",
          [NSString stringWithFormat:@"unfocused %d kept %d filledEmpty %d text '%@'", unfocusedDraft, draftKept, filledWhenEmpty, dab.field.stringValue]);
    [dw close];

    // Closed panel recreated via MMWindowHolder: a one-shot link fill delivered before close is never replayed.
    MMWindowHolder *holder = [[MMWindowHolder alloc] initWithHost:nil];
    holder.rest = 0.05;
    MMWindowPanel *p1 = holder.panel;
    [p1 openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    MMWindowModel *hm = MMWindowFixture(@"ask-empty");
    hm.askFill = @"one shot from link";
    [holder show:hm];
    BOOL firstFilled = [AskMiddle(p1.view).askBar.field.stringValue isEqualToString:@"one shot from link"];
    [p1 close];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:2];
    while (holder.madePanel && until.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    BOOL letGo = holder.madePanel == nil;
    MMWindowPanel *p2 = holder.panel;
    BOOL recreated = holder.made == 2 && p2 != p1;
    NSString *replayed = AskMiddle(p2.view).askBar.field.stringValue;
    Check(firstFilled && letGo && recreated && replayed.length == 0,
          @"window ask: closing and recreating the panel via MMWindowHolder never replays an old link prompt",
          [NSString stringWithFormat:@"first %d letGo %d recreated %d replayed '%@'", firstFilled, letGo, recreated, replayed]);
    [p2 close];

    // First-launch Welcome visible: an Ask link prompt is deferred without focusing or submitting the hidden field,
    // a newer link replaces it, a subsequent snapshot with askFill == nil preserves it, clicking Start fills and
    // focuses Ask without auto-sending, and later snapshots never overwrite user edits.
    AskHost *wh = [AskHost new];
    MMWindowView *wv = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
    wv.host = wh;
    NSWindow *ww = [[NSWindow alloc] initWithContentRect:wv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    ww.releasedWhenClosed = NO;
    ww.contentView = wv;
    [ww makeFirstResponder:wv];
    MMWindowAskBar *wab = AskMiddle(wv).askBar;
    MMWindowModel *wm1 = MMWindowFixture(@"welcome");
    wm1.generation = 1;
    wm1.askFill = @"first welcome prompt";
    wv.model = wm1;
    BOOL deferred1 = wv.showsWelcome && wm1.askFill == nil && wab.field.stringValue.length == 0 && !wab.focused && wh.asks == 0;
    MMWindowModel *wm2 = MMWindowFixture(@"welcome");
    wm2.generation = 2;
    wm2.askFill = @"why did you stop :3000";
    wv.model = wm2;
    BOOL replaced = wv.showsWelcome && wm2.askFill == nil && wab.field.stringValue.length == 0 && !wab.focused && wh.asks == 0;
    MMWindowModel *wm3 = MMWindowFixture(@"welcome");
    wm3.generation = 3;
    wm3.askFill = nil;
    wv.model = wm3;
    BOOL survivedNil = wv.showsWelcome && wab.field.stringValue.length == 0 && !wab.focused && wh.asks == 0;
    MMFixtureStartWelcome(^{ [wv.welcomeView.controls.lastObject performClick:nil]; });
    BOOL heldDuringGuard = !wv.showsWelcome && !MMWindowTakesPresses(wab.field) && wab.field.stringValue.length == 0 && !wab.focused && wh.asks == 0;
    BOOL guardEnded = SpinUntil(^BOOL { return MMWindowTakesPresses(wab.field); });
    BOOL focusedAfterGuard = guardEnded && wab.focused && [wab.field.stringValue isEqualToString:@"why did you stop :3000"] && wh.asks == 0;
    wab.field.stringValue = @"user edited prompt";
    MMWindowModel *wm4 = MMWindowFixture(@"ask-empty");
    wm4.generation = 4;
    wm4.askFill = nil;
    wv.model = wm4;
    BOOL editPreserved = [wab.field.stringValue isEqualToString:@"user edited prompt"] && wh.asks == 0;
    wab.field.stringValue = @"";
    MMWindowModel *wm5 = MMWindowFixture(@"ask-empty");
    wm5.generation = 5;
    wm5.askFill = nil;
    wv.model = wm5;
    BOOL noReplayAfterClear = wab.field.stringValue.length == 0 && wh.asks == 0;
    Check(deferred1 && replaced && survivedNil && heldDuringGuard && focusedAfterGuard && editPreserved && noReplayAfterClear,
          @"window ask: a link prompt over Welcome survives nil snapshots, replaces an older deferred prompt, waits for the Start guard before filling and focusing without auto-sending, and never overwrites user edits",
          [NSString stringWithFormat:@"def1 %d repl %d surv %d hold %d focus %d edit %d noRep %d (text '%@' focused %d asks %ld)",
           deferred1, replaced, survivedNil, heldDuringGuard, focusedAfterGuard, editPreserved, noReplayAfterClear, wab.field.stringValue, wab.focused, (long)wh.asks]);
    [ww close];

    // Welcome visible -> Ask link arrives -> panel closes before Start -> panel reopens -> click Start -> Ask is empty.
    AskHost *ch2 = [AskHost new];
    MMWindowPanel *wp = [[MMWindowPanel alloc] initWithHost:ch2];
    [wp openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    MMWindowModel *cm1 = MMWindowFixture(@"welcome");
    cm1.generation = 1;
    cm1.askFill = @"stale before close";
    [wp show:cm1];
    MMWindowAskBar *cab = AskMiddle(wp.view).askBar;
    BOOL heldBeforeClose = wp.view.showsWelcome && cm1.askFill == nil && cab.field.stringValue.length == 0 && !cab.focused;
    [wp close];
    [wp openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    MMWindowModel *cm2 = MMWindowFixture(@"welcome");
    cm2.generation = 2;
    cm2.askFill = nil;
    [wp show:cm2];
    wp.view.welcomeView.arrival = 1;
    MMFixtureStartWelcome(^{ [wp.view.welcomeView.controls.lastObject performClick:nil]; });
    BOOL startSettled = SpinUntil(^BOOL { return !wp.view.showsWelcome && MMWindowTakesPresses(cab.field); });
    BOOL noStaleReplay = cab.field.stringValue.length == 0 && !cab.focused && ch2.asks == 0;
    Check(heldBeforeClose && startSettled && noStaleReplay,
          @"window ask: closing the panel before Start clears a deferred link prompt so reopening and clicking Start never replays it",
          [NSString stringWithFormat:@"held %d settled %d noStale %d (text '%@' focused %d asks %ld)",
           heldBeforeClose, startSettled, noStaleReplay, cab.field.stringValue, cab.focused, (long)ch2.asks]);
    [wp close];

    // Welcome visible -> Link A arrives -> Start pressed -> Link B arrives during Start guard (_quiet) -> guard ends
    // -> Ask holds Link B, is focused, and Return submits Link B (not Link A).
    AskHost *qh = [AskHost new];
    MMWindowView *qv = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
    qv.host = qh;
    NSWindow *qw = [[NSWindow alloc] initWithContentRect:qv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    qw.releasedWhenClosed = NO;
    qw.contentView = qv;
    [qw makeFirstResponder:qv];
    MMWindowAskBar *qab = AskMiddle(qv).askBar;
    MMWindowModel *qm1 = MMWindowFixture(@"welcome");
    qm1.generation = 1;
    qm1.askFill = @"link A during welcome";
    qv.model = qm1;
    MMFixtureStartWelcome(^{ [qv.welcomeView.controls.lastObject performClick:nil]; });
    BOOL heldAfterStart = !qv.showsWelcome && !MMWindowTakesPresses(qab.field) && qab.field.stringValue.length == 0 && !qab.focused && qh.asks == 0;
    MMWindowModel *qm2 = MMWindowFixture(@"ask-empty");
    qm2.generation = 2;
    qm2.askFill = @"link B during guard";
    qv.model = qm2;
    BOOL heldAfterB = !MMWindowTakesPresses(qab.field) && qm2.askFill == nil && qab.field.stringValue.length == 0 && !qab.focused && qh.asks == 0;
    BOOL qGuardEnded = SpinUntil(^BOOL { return MMWindowTakesPresses(qab.field); });
    BOOL gotB = qGuardEnded && qab.focused && [qab.field.stringValue isEqualToString:@"link B during guard"] && qh.asks == 0;
    [qab.field.delegate control:qab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    BOOL submittedB = qh.asks == 1 && [qh.lastAsk isEqualToString:@"link B during guard"] && qab.field.stringValue.length == 0;
    Check(heldAfterStart && heldAfterB && gotB && submittedB,
          @"window ask: a second link arriving during the Start guard replaces the first once the guard ends and Return submits it",
          [NSString stringWithFormat:@"heldStart %d heldB %d gotB %d subB %d (text '%@' lastAsk '%@' asks %ld focused %d)",
           heldAfterStart, heldAfterB, gotB, submittedB, qab.field.stringValue, qh.lastAsk ?: @"", (long)qh.asks, qab.focused]);
    [qw close];

    // Animated Settings fade (_flips > 0): Link A closes Settings and defers filling while the fade runs, Link B
    // arriving during the fade (or immediately under Reduce Motion, replacing unedited Link A) wins once Ask takes
    // input, and Return submits Link B; a pre-existing user draft typed before Settings opened is never overwritten.
    BOOL askMotion = !MMWindowReduceMotion();
    AskHost *sfh = [AskHost new];
    MMWindowView *sfv = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
    sfv.host = sfh;
    NSWindow *sfw = ShownWindow(sfv);
    sfv.model = MMWindowFixture(@"ask-empty");
    MMWindowAskBar *sfab = AskMiddle(sfv).askBar;
    sfv.showsSettings = YES;
    SpinUntil(^BOOL { return sfv.showsSettings && (!askMotion || MMWindowTakesPresses(WordViews(sfv, MMWindowSettingsView.class).firstObject)); });
    MMWindowModel *sfm1 = MMWindowFixture(@"ask-empty");
    sfm1.askFill = @"link A from settings";
    sfv.model = sfm1;
    BOOL sfHeldA = !sfv.showsSettings && sfm1.askFill == nil && (!askMotion ? [sfab.field.stringValue isEqualToString:@"link A from settings"] : (!MMWindowTakesPresses(sfab.field) && sfab.field.stringValue.length == 0 && !sfab.focused));
    MMWindowModel *sfm2 = MMWindowFixture(@"ask-empty");
    sfm2.askFill = @"link B during settings fade";
    sfv.model = sfm2;
    BOOL sfSettled = SpinUntil(^BOOL { return MMWindowTakesPresses(sfab.field); });
    NSString *sfWant = @"link B during settings fade";
    BOOL sfGot = sfSettled && sfab.focused && [sfab.field.stringValue isEqualToString:sfWant] && sfh.asks == 0;
    [sfab.field.delegate control:sfab.field textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    BOOL sfSubmitted = sfh.asks == 1 && [sfh.lastAsk isEqualToString:sfWant] && sfab.field.stringValue.length == 0;
    sfab.field.stringValue = @"my draft before settings";
    sfv.showsSettings = YES;
    SpinUntil(^BOOL { return sfv.showsSettings && (!askMotion || MMWindowTakesPresses(WordViews(sfv, MMWindowSettingsView.class).firstObject)); });
    MMWindowModel *sfm3 = MMWindowFixture(@"ask-empty");
    sfm3.askFill = @"link must not overwrite draft";
    sfv.model = sfm3;
    BOOL sfDraftSettled = SpinUntil(^BOOL { return !sfv.showsSettings && MMWindowTakesPresses(sfab.field); });
    BOOL sfDraftKept = sfDraftSettled && [sfab.field.stringValue isEqualToString:@"my draft before settings"] && sfh.asks == 1;
    Check(sfHeldA && sfGot && sfSubmitted && sfDraftKept,
          @"window ask: links arriving while Settings fades out defer until Ask takes input so the newest link wins, while a pre-existing user draft stays protected",
          [NSString stringWithFormat:@"motion %d heldA %d got %d sub %d draft %d (text '%@' lastAsk '%@' asks %ld focused %d)",
           askMotion, sfHeldA, sfGot, sfSubmitted, sfDraftKept, sfab.field.stringValue, sfh.lastAsk ?: @"", (long)sfh.asks, sfab.focused]);
    [sfw close];

    // Welcome visible -> Link A arrives -> Start pressed -> Link B arrives during _quiet -> panel closes during _quiet
    // -> panel reopens and guard finishes -> Ask is empty (no stale replay).
    AskHost *qch = [AskHost new];
    MMWindowPanel *qcp = [[MMWindowPanel alloc] initWithHost:qch];
    [qcp openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    MMWindowModel *qcm1 = MMWindowFixture(@"welcome");
    qcm1.generation = 1;
    qcm1.askFill = @"link A before close";
    [qcp show:qcm1];
    qcp.view.welcomeView.arrival = 1;
    MMFixtureStartWelcome(^{ [qcp.view.welcomeView.controls.lastObject performClick:nil]; });
    BOOL welcomeHid = !qcp.view.showsWelcome;
    MMWindowModel *qcm2 = MMWindowFixture(@"ask-empty");
    qcm2.generation = 2;
    qcm2.askFill = @"link B during quiet before close";
    [qcp show:qcm2];
    MMWindowAskBar *qcab = AskMiddle(qcp.view).askBar;
    BOOL quietBeforeClose = welcomeHid && !qcp.view.showsWelcome && !MMWindowTakesPresses(qcab.field) && qcab.field.stringValue.length == 0;
    [qcp close];
    [qcp openInFrame:NSMakeRect(-30000, -30000, MMWindowSize.width, MMWindowSize.height) key:NO];
    BOOL qcpSettled = SpinUntil(^BOOL { return !qcp.view.showsWelcome && MMWindowTakesPresses(qcab.field); });
    BOOL qcpClean = qcpSettled && qcab.field.stringValue.length == 0 && !qcab.focused && qch.asks == 0;
    Check(quietBeforeClose && qcpClean,
          @"window ask: closing the panel during the Start guard clears any deferred link prompt so reopening never replays it",
          [NSString stringWithFormat:@"welcomeHid %d quietBefore %d settled %d clean %d (text '%@' focused %d asks %ld)",
           welcomeHid, quietBeforeClose, qcpSettled, qcpClean, qcab.field.stringValue, qcab.focused, (long)qch.asks]);
    [qcp close];

    // Already-focused field replacement: Link A fills & focuses Ask, then Link B arrives while focused -> BOTH
    // field.stringValue and field.currentEditor.string become "B" with caret at end, and Return submits "B".
    AskHost *frh = [AskHost new];
    MMWindowView *frv = PolishView(@"ask-empty");
    frv.host = frh;
    NSWindow *frw = [[NSWindow alloc] initWithContentRect:frv.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    frw.releasedWhenClosed = NO;
    frw.contentView = frv;
    [frw makeFirstResponder:frv];
    MMWindowAskBar *frab = AskMiddle(frv).askBar;
    MMWindowModel *frm1 = MMWindowFixture(@"ask-empty");
    frm1.askFill = @"A";
    frv.model = frm1;
    NSText *frEd1 = frab.field.currentEditor;
    BOOL frGotA = frab.focused && frEd1 != nil && [frab.field.stringValue isEqualToString:@"A"] && [frEd1.string isEqualToString:@"A"]
                  && NSEqualRanges(frEd1.selectedRange, NSMakeRange(1, 0)) && frh.asks == 0;
    MMWindowModel *frm2 = MMWindowFixture(@"ask-empty");
    frm2.askFill = @"B";
    frv.model = frm2;
    NSText *frEd2 = frab.field.currentEditor;
    BOOL frGotB = frab.focused && frEd2 != nil && [frab.field.stringValue isEqualToString:@"B"] && [frEd2.string isEqualToString:@"B"]
                  && NSEqualRanges(frEd2.selectedRange, NSMakeRange(1, 0)) && frh.asks == 0;
    NSEvent *repeatedReturn = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                         windowNumber:0 context:nil characters:@"\r" charactersIgnoringModifiers:@"\r"
                                            isARepeat:YES keyCode:36];
    [frEd2 keyDown:repeatedReturn];
    BOOL frIgnoredRepeat = frh.asks == 0 && [frEd2.string isEqualToString:@"B"];
    [frEd2 keyDown:AskKey(36, 0, @"\r", @"\r")];
    BOOL frSubB = frh.asks == 1 && [frh.lastAsk isEqualToString:@"B"] && frab.field.stringValue.length == 0
                  && (!frab.field.currentEditor || frab.field.currentEditor.string.length == 0);
    Check(frGotA && frGotB && frIgnoredRepeat && frSubB,
          @"window ask: a newer link replaces an unedited link prompt while focused, and only a fresh Return submits it",
          [NSString stringWithFormat:@"gotA %d gotB %d ignoredRepeat %d subB %d (field '%@' editor '%@' sel %@ lastAsk '%@' asks %ld focused %d)",
           frGotA, frGotB, frIgnoredRepeat, frSubB, frab.field.stringValue, frab.field.currentEditor.string ?: @"(nil)",
           NSStringFromRange(frab.field.currentEditor.selectedRange), frh.lastAsk ?: @"", (long)frh.asks, frab.focused]);
    [frw close];

    // User edit protection after Link A: once a person edits the filled text (via controlTextDidChange:, even if
    // reverted to the exact same string, or via typeKey: while unfocused), a later link never overwrites it.
    AskHost *ueh = [AskHost new];
    MMWindowView *uev = PolishView(@"ask-empty");
    uev.host = ueh;
    NSWindow *uew = [[NSWindow alloc] initWithContentRect:uev.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    uew.releasedWhenClosed = NO;
    uew.contentView = uev;
    [uew makeFirstResponder:uev];
    MMWindowAskBar *ueab = AskMiddle(uev).askBar;
    MMWindowModel *uem1 = MMWindowFixture(@"ask-empty");
    uem1.askFill = @"link A";
    uev.model = uem1;
    NSTextView *ueEd = (NSTextView *)ueab.field.currentEditor;
    BOOL ueFilledA = ueab.focused && ueEd != nil && [ueEd.string isEqualToString:@"link A"];
    // Edit and revert to the exact same string through the field editor so controlTextDidChange: fires.
    [ueEd insertText:@"!" replacementRange:NSMakeRange(ueEd.string.length, 0)];
    [ueEd deleteBackward:nil];
    BOOL ueReverted = [ueab.field.stringValue isEqualToString:@"link A"] && [ueEd.string isEqualToString:@"link A"];
    MMWindowModel *uem2 = MMWindowFixture(@"ask-empty");
    uem2.askFill = @"link B after edit";
    uev.model = uem2;
    BOOL ueKeptAfterEdit = [ueab.field.stringValue isEqualToString:@"link A"] && [ueab.field.currentEditor.string isEqualToString:@"link A"] && ueh.asks == 0;
    // Unfocused typeKey: path after Link A (even a dead key before a character lands) also protects against Link B.
    [ueab rest];
    MMWindowModel *uem3 = MMWindowFixture(@"ask-empty");
    uem3.askFill = @"link A unfocused";
    uev.model = uem3;
    [uew makeFirstResponder:uev];
    BOOL ueUnfocused = !ueab.focused && [ueab.field.stringValue isEqualToString:@"link A unfocused"];
    BOOL ueTyped = [uev typeIntoAsk:AskKey(14, NSEventModifierFlagOption, @"", @"e")];
    MMWindowModel *uem4 = MMWindowFixture(@"ask-empty");
    uem4.askFill = @"link B after typeKey";
    uev.model = uem4;
    BOOL ueKeptAfterTypeKey = ueTyped && ueab.focused && [ueab.field.stringValue isEqualToString:@"link A unfocused"]
                              && [ueab.field.currentEditor.string isEqualToString:@"link A unfocused"] && ueh.asks == 0;
    Check(ueFilledA && ueReverted && ueKeptAfterEdit && ueUnfocused && ueKeptAfterTypeKey,
          @"window ask: editing a link prompt or typing into an unfocused link prompt protects it from later links, even if reverted to the same string",
          [NSString stringWithFormat:@"fillA %d rev %d keptEdit %d unfocus %d keptType %d (field '%@' editor '%@' focused %d)",
           ueFilledA, ueReverted, ueKeptAfterEdit, ueUnfocused, ueKeptAfterTypeKey,
           ueab.field.stringValue, ueab.field.currentEditor.string ?: @"(nil)", ueab.focused]);
    [uew close];
    MMWindowWatchDraws(nil);
}
