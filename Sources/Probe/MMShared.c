#include "MMProbe.h"
#include <CommonCrypto/CommonDigest.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <string.h>

const char *const MMGitPaths[MMGitCount] = {
    "/Library/Developer/CommandLineTools/usr/bin/git",
    "/Applications/Xcode.app/Contents/Developer/usr/bin/git"
};

void MMHash(const void *data, size_t size, char hex[65]) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data, (CC_LONG)size, digest);
    const char digits[] = "0123456789abcdef";
    for (unsigned i = 0; i < sizeof digest; i++) {
        hex[2*i] = digits[digest[i] >> 4];
        hex[2*i+1] = digits[digest[i] & 15];
    }
    hex[64] = 0;
}

bool MMToken(const char *s, size_t max) {
    size_t n = strnlen(s, max + 1);
    return n && n <= max && strspn(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-") == n;
}

bool MMExecutable(char *path, const char *name) {
    uint32_t size = PATH_MAX;
    if (_NSGetExecutablePath(path, &size) || !strrchr(path, '/')) return false;
    strrchr(path, '/')[1] = 0;
    // The bundle signs registry data under Resources. Standalone tools use
    // the sibling registry. Neither path follows a symlink or takes '..'.
    static const char suffix[]="/Contents/Helpers/";
    size_t n=strlen(path);
    if (!strcmp(name,"probe-registry") && n>=sizeof suffix-1 &&
        !strcmp(path+n-(sizeof suffix-1),suffix)) {
        path[n-strlen("Helpers/")]=0;
        name="Resources/registry";
    }
    return strlcat(path, name, PATH_MAX) < PATH_MAX;
}
