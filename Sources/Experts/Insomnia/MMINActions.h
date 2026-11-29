// Insomnia's actions, each run through MMRunAction: the lid write, a hold a script asks for, and a change of setting.
// Private to the expert. Split from MMInsomniaExpert.m.
#import "Experts/Insomnia/MMInsomnia.h"

/// Writes the lid override. The finding names the value it wants.
@interface MMINLidAction : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property BOOL want;
@end

/// Holds the Mac awake until one process exits, for `insomnia hold <pid>`. The hold ends on that exit, so the
/// record cannot be restored: it holds the pid, its start time and the reason, for the history.
@interface MMINHoldAction : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property MMProcKey key;
@property (copy) NSString *why;
@end

/// Changes one pref, the person's own switch or number.
@interface MMINSetting : NSObject <MMAction>
@property (strong) MMFinding *finding;
@property (copy) NSString *key;
@property (strong) id value, old;
@end

/// MinMacs's own process, for the holds Keep Mac Awake and Server Mode take. Read once from the kernel.
MMProcKey MMINSelfKey(void);
/// "4123:1761578400" back to a key.
MMProcKey MMINKeyFrom(NSString *s);
