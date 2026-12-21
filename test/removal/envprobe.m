// Issue #132: the Core test switches, built as the app is, with no MM_TESTS. Prints one line for each switch, for the
// process's own environment:
//   rows       the row folders the environment names, MMClutterTestRowDirectories, MINMACS_CLUTTER_ROWS
//              or "-" when it names none
//   used       the disk reading of the Noo-Noo trend, MMClutterVolumeUsed: 0, the  MINMACS_TEST_VOLUME_USED
//              planted 4242, or "disk" for any other reading
//   vol        whether MMFileIdentity of argv[1] names its volume's UUID          MINMACS_TEST_NO_VOLUME_UUID
//   recover    how old a Wrap Up with no owner must be to be put back, OldAfter   MINMACS_STAGE_RECOVER_AFTER
//   staging    where an item at argv[1] would be staged, StagingFolder, with      MINMACS_STAGE_BESIDE
//              MINMACS_HOME set; "-" without it, so the person's support folder is never asked
//   away       whether MMAwaySeconds is the planted 4242, "fake", or a reading    MINMACS_AWAY_SECONDS
//              of the keyboard and mouse, "real"
// Without MINMACS_HOME nothing here calls MMSupportDir, which would make ~/Library/Application Support/MinMacs, and
// nothing reads prefs: the lines come from the environment, statfs, a volume UUID, the HID idle time and the
// clock's constant alone.
// A check runs it with and without each switch and wants one answer. With MM_TESTS the same probe answers otherwise
// for each, so it sees the switches it is meant to. Built with every other file of Sources/Core.
#include "Core/Act/MMRemovalApply.m"
#include "Core/Act/MMRemovalRecover.m"
#import "Core/Know/MMClutter.h"
#import "Core/Act/MMNotice.h"

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: envprobe ITEM\n"); return 2; }
        NSString *item = @(argv[1]);
        NSArray<NSString *> *rows = MMClutterTestRowDirectories();
        printf("rows %s\n", rows ? [rows componentsJoinedByString:@":"].UTF8String : "-");
        uint64_t used = MMClutterVolumeUsed();
        printf("used %s\n", used == 0 ? "0" : used == 4242 ? "4242" : "disk");
        printf("vol %s\n", MMFileIdentity(item)[@"vol"] ? "yes" : "no");
        printf("recover %.0f\n", OldAfter());
        if (MMRemovalTestHome()) {
            MMUndoRecord *r = [MMUndoRecord new];
            [r setValue:@"envprobe" forKey:@"parentRid"];
            NSString *why = nil, *real = MMRemovalRealPath(item);
            NSString *folder = real ? StagingFolder(real, r, &why) : nil;
            printf("staging %s\n", (folder ?: [@"none: " stringByAppendingString:why ?: @"no real path"]).UTF8String);
        } else {
            printf("staging -\n");
        }
        printf("away %s\n", MMAwaySeconds() == 4242 ? "fake" : "real");
    }
    return 0;
}
