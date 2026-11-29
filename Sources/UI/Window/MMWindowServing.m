// The switch Server Mode, in "Keep this Mac awake". See MMWindowServerSwitch in MMWindowModel.h.
#import "UI/Window/MMWindowModel.h"

NSString *const MMWindowServerHelp = @"Keeps the Mac always awake so another machine can reach it, and the lid can close. "
                                     @"It pauses while offline, hot or low on battery with the lid closed, or unplugged too long.";

MMWindowSwitch *MMWindowServerSwitch(BOOL on, NSString *note) {
    MMWindowSwitch *s = [MMWindowSwitch new];
    s.switchID = @"server"; s.title = @"Server Mode"; s.card = MMWindowAwakeCard; s.on = on; s.note = note;
    s.help = MMWindowServerHelp;
    return s;
}

NSString *MMWindowServerNote(BOOL on, NSString *pausedBy, BOOL lidCanClose, NSString *available) {
    if (on && pausedBy.length) return [NSString stringWithFormat:@"Paused: %@.", pausedBy];
    if (on) return lidCanClose ? @"Always awake. The lid can close." : @"Always awake.";
    if (available.length) return [NSString stringWithFormat:@"%@ is serving. Turn on to keep it reachable with the lid closed.", available];
    return nil;
}
