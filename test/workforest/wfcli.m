// The WorkForest CLI for test/workforest.sh. It links every .m under Sources except main.m, registers WorkForest,
// and runs each verb the way the app runs a verb handed over core.sock, so a verb that changes things runs too.
// The facts are the cold CLI's own, from Sources/CLI: Core's repo index walks $MINMACS_ROOTS in the worker and
// reads the git facts of the fixture repos itself. Processes come from Senses and sessions from Know.
// Nothing here runs git or hands facts over by hand.
// The name it runs under picks the program, so a symlink named workforest gets WorkForest 0.1's syntax.
#import <Foundation/Foundation.h>
#import "Core/MMCore.h"
#import "Core/Act/MMWorktreeAct.h"
#import "CLI/MMCLI.h"
#import "Shell/MMWindowLog.h"
#import "Experts/WorkForest/MMWorkForest.h"

int WFFreshKeep(int argc, const char **argv);   // test/workforest/freshkeep.m, issue #125
int WFForGood(int argc, const char **argv);     // test/workforest/forgoodtool.m, the menu's Delete for Good

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "_walk")) return MMWorkerChildMain();   // the worker child is this same binary
        if (argc > 1 && !strcmp(argv[1], "_freshkeep")) return WFFreshKeep(argc - 2, argv + 2);
        MMRegisterExpert(MMWorkForestExpert.shared);
        if (argc > 1 && !strcmp(argv[1], "_forgood")) return WFForGood(argc - 2, argv + 2);
        if (argc > 1 && !strcmp(argv[1], "_recover-forgood")) {
            NSInteger settled = MMWorktreeRecoverStagedDeletes();
            if (argc == 2) printf("%ld\n", (long)settled);
            else if (argc == 3 && !strcmp(argv[2], "--notice-json")) {
                MMLogEntry *notice = [MMLog.shared rows:@[MMLogNoticeTable] before:0 limit:1].firstObject;
                MMWindowLog *window = MMWindowLogFrom(notice ? @[notice] : @[], NSDate.date, 10, 0, 0);
                NSDictionary *row = @{@"settled": @(settled), @"text": notice.body[@"text"] ?: @"",
                                      @"line": window.entries.firstObject.sentence ?: @""};
                NSData *data = [NSJSONSerialization dataWithJSONObject:row options:NSJSONWritingSortedKeys error:nil];
                printf("%s\n", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
            } else return 2;
            return 0;
        }
        if (argc > 1 && !strcmp(argv[1], "_verbs")) {
            for (MMVerbSpec *v in MMWorkForestExpert.shared.verbs) printf("%s\t%d\n", v.verb.UTF8String, v.mutates);
            printf("legacyName\t%s\n", MMWorkForestExpert.shared.legacyName.UTF8String);
            printf("registered\t%s\n", MMExpertNamed(@"workforest") == MMWorkForestExpert.shared ? "yes" : "no");
            NSArray *w = MMLegacyWords(@"workforest", @[@"remove", @"/x", @"--yes"]);
            printf("shim\t%s\n", [w componentsJoinedByString:@" "].UTF8String);
            return 0;
        }
        NSMutableArray *words = [NSMutableArray new];
        for (int i = 1; i < argc; i++) [words addObject:@(argv[i])];
        if (!words.count) [words addObject:@"list"];
        NSDictionary *req = @{@"cli": words, @"program": MMProgramName(argv[0]), @"cwd": NSFileManager.defaultManager.currentDirectoryPath,
                              // D3: as the CLI does, it says whether a person sits at this terminal.
                              @"noPerson": @(MMNoPersonAtTerminal())};
        __block NSDictionary *reply;
        // As in the app: the verb runs off main, where MMRunAction may gather fresh facts.
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ reply = MMCLIReply(req); dispatch_semaphore_signal(done); });
        while (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW)) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        fputs([reply[@"out"] description].UTF8String ?: "", stdout);
        fputs([reply[@"err"] description].UTF8String ?: "", stderr);
        fflush(stdout);
        return [reply[@"status"] intValue];
    }
}
