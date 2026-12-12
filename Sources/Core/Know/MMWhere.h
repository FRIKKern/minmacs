// Where a process lives on screen, so a menu can jump there. Listed under Know in PLAN.md section 3.
// SYNTHESIS.md gives Where no number of its own. It starts from LH Where.h and Where.m, and uses P9 and P23.
#import <Foundation/Foundation.h>
#import "Core/Senses/MMSenses.h"

/// The kind of place a process runs in.
typedef NS_ENUM(NSInteger, MMPlaceKind) { MMPlaceUnknown, MMPlaceCmux, MMPlaceTmux, MMPlaceTerminal, MMPlaceITerm, MMPlaceApp };

/// The terminal tab, multiplexer pane or app that runs a process. Every field may be empty.
@interface MMPlace : NSObject
@property (readonly) MMPlaceKind kind;
@property (readonly, copy) NSString *app;               // "cmux", "Terminal", "Ghostty", "Claude"
@property (readonly, copy) NSString *label;             // one line for people, such as "cmux, LocoHost, repo check"
@property (readonly, copy) NSString *tab;               // the tab, pane or window title when the app tells us
@property (readonly, copy) NSString *window, *workspace, *surface;   // cmux UUIDs
@property (readonly, copy) NSString *target, *tty;      // a tmux pane id, a terminal device such as ttys003
@property (readonly) pid_t appPid;
@end

/// Where pid runs. cmux and tmux are asked through their own CLIs with MMRun and a time limit.
/// Terminal and iTerm2 are matched by the tty of the shell above pid. Anything else is the responsible app of P9.
/// wait NO returns the last answer, or nil, and refreshes on MMQueue(@"core", @"where"), at most once a minute per
/// process, or every 9 seconds while it has no answer. wait YES looks now, for the CLI.
MMPlace *MMWhereIs(MMProcKey key, MMSample *s, BOOL wait);
/// The last answer for key, or nil. Memory only: it asks nothing, so a view can read it on any queue.
MMPlace *MMWhereKnown(MMProcKey key);
/// Brings the place forward. Terminal and iTerm2 need the person's permission the first time, and then only with a
/// person at this Mac to answer, MMGoToTabWhyNot. It runs cmux, tmux or osascript and can block for seconds, so call it
/// off the main thread.
BOOL MMGoTo(MMPlace *place, NSString **error);
/// D3. nil when MMGoTo may ask Terminal or iTerm2 by AppleScript to select a tab. automation is macOS's answer for that
/// app, asked with askUserIfNeeded off: noErr granted, errAEEventNotPermitted denied, errAEEventWouldRequireUserConsent
/// not asked yet. Only that last one makes the script wait on macOS's prompt, up to a minute, so then it runs only when
/// promptWhyNot, MMPromptWhyNot's answer, is nil. Else the app is brought forward without its tab, and this says why.
NSString *MMGoToTabWhyNot(int automation, NSString *promptWhyNot);
/// A cmux tab named by cmux's own handles, as an app's insides give them: "window:1", "workspace:2", "surface:4".
/// MMGoTo selects that workspace and focuses that tab. label is how the story names it.
MMPlace *MMPlaceInCmux(NSString *window, NSString *workspace, NSString *surface, NSString *label);
/// YES when MMGoTo has something to go to: a cmux surface, a tmux pane, a Terminal or iTerm2 tab by its tty, or a
/// running app. It looks at the place only and runs nothing.
BOOL MMPlaceGoable(MMPlace *place);
