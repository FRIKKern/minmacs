// The one confirm, MMConfirm.h. The only NSAlert in MinMacs: it guards a press a person made, while that person is
// plainly there, and is never shown for anything else.
#import <stdatomic.h>
#import "UI/MMConfirm.h"

#ifdef MM_TESTS
static atomic_uint gCalls;
NSUInteger MMAskPersonCalls(void) { return atomic_load(&gCalls); }
#endif

static NSInteger Ask(NSString *title, NSString *text, NSString *yes, NSString *other, NSView *accessory, BOOL destructive);

BOOL MMAskPerson(NSString *title, NSString *text, NSString *yes, NSView *accessory) { return Ask(title, text, yes, nil, accessory, NO) == 1; }
NSInteger MMAskPersonDestructive(NSString *title, NSString *text, NSString *yes, NSString *other) { return Ask(title, text, yes, other, nil, YES); }

static NSInteger Ask(NSString *title, NSString *text, NSString *yes, NSString *other, NSView *accessory, BOOL destructive) {
#ifdef MM_TESTS
    atomic_fetch_add(&gCalls, 1);
#endif
    if (!NSThread.isMainThread || !NSApp) return 0;
    NSAlert *a = [NSAlert new];
    a.messageText = title ?: @"";
    a.informativeText = text ?: @"";
    [a addButtonWithTitle:yes ?: @"OK"]; [a addButtonWithTitle:@"Cancel"];
    if (other.length) [a addButtonWithTitle:other];
    if (destructive) {
        // No key confirms a delete with no way back: it has no key equivalent and never takes the keyboard focus, so
        // only a click presses it. Return does nothing and Escape cancels.
        a.buttons[0].keyEquivalent = @""; a.buttons[0].hasDestructiveAction = YES; a.buttons[0].refusesFirstResponder = YES;
        a.buttons[1].keyEquivalent = @"\033";
        a.window.initialFirstResponder = a.buttons[1];
    }
    if (accessory) { a.accessoryView = accessory; a.window.initialFirstResponder = accessory; }
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse r = [a runModal];
    return r == NSAlertFirstButtonReturn ? 1 : r == NSAlertThirdButtonReturn ? 2 : 0;
}
