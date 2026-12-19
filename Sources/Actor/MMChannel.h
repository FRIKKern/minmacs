#pragma once
#include "Probe/MMRead.h"
#include <errno.h>
#include <unistd.h>

// Private same-build socketpair only. No pointer or filesystem path is
// accepted on the public socket.
typedef struct {
    MMRow row;
    char output[48], outputId[33], outputHash[65];
    uint64_t outputBytes;
    char path[PATH_MAX], admin[PATH_MAX], common[PATH_MAX];
} MMTarget;

typedef struct {
    char host[33], run[33], id[33], hash[65], mode[12], canonical[9216], filter[65], exclusionsHash[65];
    uint64_t expires, cursor, limit;
    unsigned count;
    uid_t uid;
    MMTarget targets[64];
} MMDelivery;
#define MMDeliveryHeader offsetof(MMDelivery,targets)

static inline bool MMTransfer(int fd, void *bytes, size_t n, bool sending) {
    char *p = bytes;
    while (n) {
        ssize_t m = sending ? write(fd,p,n) : read(fd,p,n);
        if (m < 0 && errno == EINTR) continue;
        if (m <= 0) return false;
        p += m;
        n -= m;
    }
    return true;
}
