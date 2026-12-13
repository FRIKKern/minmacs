#import "CLI/MMCLI.h"
#include <math.h>
#include <stdio.h>

// This fixture exercises output only, with neither Core nor the shell linked in.
MMSnapshot *MMCLISnapshot(BOOL inApp) { return nil; }
MMSnapshot *MMCLISettledSnapshot(BOOL inApp) { return nil; }

int main(int argc, const char *argv[]) {
    if (argc != 2) return 2;
    @autoreleasepool {
        unichar controls[32];
        for (NSUInteger i = 0; i < 32; i++) controls[i] = (unichar)i;
        NSString *text = [@"quote \" slash / backslash \\ emoji 😀 \u2028\u2029 "
                          stringByAppendingString:[NSString stringWithCharacters:controls length:32]];
        MMArgs *args = [MMArgs verb:@"fixture" words:@[@"--json"] usage:@"fixture [--json]"];
        if ([@(argv[1]) isEqual:@"buffer"]) args.outBuffer = [NSMutableString new];
        if ([@(argv[1]) isEqual:@"fragment"]) {
            [args printJSON:text];
        } else {
            [args printJSON:@{text: @[@"ok", @(NAN), @(INFINITY), @(-INFINITY), @YES, @0.25],
                              @"nested": @{@"text": text, @"invalid": @(NAN)}}];
        }
        if (args.outBuffer) fputs(args.outBuffer.UTF8String, stdout);
    }
    return 0;
}
