#pragma once
#include "MMActor.h"
#include <mach/message.h>

typedef struct {
    audit_token_t audit;
    char cdhash[41];
} MMPeer;

typedef struct {
    MMPeer peer;
    char hash[65], rid[65], request[65], mode[12];
    unsigned char challenge[32];
    uint64_t started, expires, monoApprovedAt;
    unsigned count;
    // Copied from the verified plan before review. No client-supplied labels.
    struct { char path[PATH_MAX], output[48]; bool producer; } targets[64];
} MMApproval;

#ifdef __OBJC__
#import <Foundation/Foundation.h>
NSArray<NSString *> *MMApprovalPages(const MMApproval *binding);
#endif

#ifdef MM_TEST_MODE
bool MMApprovalDelay(const char *decision, bool *approve, unsigned *milliseconds);
#endif
bool MMVerifiedParent(const MMActor *a,pid_t pid);
bool MMAuthenticate(MMActor *a,int fd,MMPeer *peer);
bool MMApprove(MMActor *a,MMApproval *binding);
