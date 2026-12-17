// M0 has no spending authorization and no legacy actions. Only fixture executables
// compiled with MM_TESTS and running in an isolated home may exercise the old paths.
#import <Foundation/Foundation.h>

static inline BOOL MMLegacyEffectsAllowed(void) {
#ifdef MM_TESTS
    return NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length > 0;
#else
    return NO;
#endif
}

static inline BOOL MMModelExecutionAllowed(void) {
    return MMLegacyEffectsAllowed();
}

#define MMM0ReadOnlyReason @"MinMacs is read-only during M0 stabilization."
