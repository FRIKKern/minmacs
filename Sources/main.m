// MinMacs 2.0. One binary: the menu bar app, or the CLI when a verb is given.
// The compatibility CLI needs the expert verb registry. The release HUD does not.
#import <Foundation/Foundation.h>
#import "Shell/MMShell.h"
#import "CLI/MMCLI.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
#ifdef MM_APP_PULSE_OBJECT
        if (MMWantsCLI(argc, argv)) MMRegisterBuiltInExperts();
#else
        MMRegisterBuiltInExperts();
#endif
        return MMMain(argc, argv);
    }
}
