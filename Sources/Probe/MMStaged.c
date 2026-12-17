#include "MMRead.h"
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static bool chainState(MMProbe *p, MMRow *r) {
    char helper[PATH_MAX], state[48];
    if (!MMExecutable(helper,"minmacs-chain")) return false;
    char *args[] = {helper,p->support,r->rid,NULL};
    int n = MMRunTimed(args,state,sizeof state,500);
    if (n <= 0 || (size_t)n != strlen(state)) return false;
    // Both legacy staging states and the current undo states are complete
    // replies. A truncated word or an unknown token is not evidence.
    if (strcmp(state,"started") && strcmp(state,"waiting") && strcmp(state,"pending") &&
        strcmp(state,"done") && strcmp(state,"failed") && strcmp(state,"restored")) return false;
    strcpy(r->reason,state);
    return true;
}

void MMStaged(MMProbe *p) {
    int fd = MMDir(p->supportFD,"staged",p->dev);
    if (fd < 0) { if (errno != ENOENT) p->reply.partial = 1; return; }
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); p->reply.partial = 1; return; }
    struct dirent *entry;
    for (;;) {
        errno = 0;
        entry = readdir(dir);
        if (!entry) {
            if (errno) p->reply.partial = 1;
            break;
        }
        const char *rid = entry->d_name;
        if (*rid == '.' || !MMToken(rid,64)) continue;
        int sub = MMDir(fd,rid,p->dev);
        if (sub < 0) { p->reply.partial = 1; continue; }
        char hash[65], marker[128];
        MMHash(rid,strlen(rid),hash);
        MMRow *r = MMAdd(p,"staged",hash,"legacy");
        if (!r) { close(sub); break; }
        strcpy(r->rid,rid);
        bool readable = MMRead(sub,".minmacs",marker,sizeof marker);
        if (!readable && !MMAbsent(sub,".minmacs")) p->reply.partial = 1;
        if (readable && !strcmp(marker,rid)) {
            MMMeasure(p,sub,r,NULL);
            if (r->bytes == MMUnknownSize) p->reply.partial = 1;
            strcpy(r->reason,"unknown");
            if (!chainState(p,r)) p->reply.partial = 1;
        } else strcpy(r->reason,"unverified");
        close(sub);
    }
    if (closedir(dir)) p->reply.partial = 1;
}
