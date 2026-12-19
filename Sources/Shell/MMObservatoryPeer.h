#pragma once
#include "Actor/MMVerifiedPeer.h"

// Use the connected peer's audit token before writing any review or job data.
static inline bool MMObservatoryVerifyPeer(int fd,bool actor,const char *fixture) {
    audit_token_t audit;
    char hash[41];
    NSString *expected=actor ? @"no.guerrilla.minmacs.act" : @"no.guerrilla.minmacs.daemon";
    return MMVerifyPeer(fd,expected,fixture,&audit,hash);
}
