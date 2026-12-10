#import "Experts/WorkForest/MMWorkForest.h"
#import "Core/Store/MMMigrate.h"

NSString *MMWFLegacyHome(void) {
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    if (env[@"WORKFOREST_HOME"].length) return env[@"WORKFOREST_HOME"];
    if (env[@"MINMACS_HOME"].length) return nil;   // a test never reads the person's WorkForest folder
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/WorkForest"];
}

NSInteger MMWFImportLegacy(void) {
    NSString *home = MMWFLegacyHome();
    return home.length ? MMImportLegacyWorkForestRemoved(home) : 0;
}
