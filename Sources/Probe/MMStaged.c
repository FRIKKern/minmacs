#include "MMRead.h"
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

void MMStaged(MMProbe *p) {
    int fd = MMDir(p->supportFD,"staged",p->dev);
    if (fd < 0) { if (errno != ENOENT) p->reply.partial = 1; return; }
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); p->reply.partial = 1; return; }
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        const char *rid = entry->d_name;
        if (*rid == '.' || !MMToken(rid,64)) continue;
        int sub = MMDir(fd,rid,p->dev);
        if (sub < 0) { p->reply.partial = 1; continue; }
        char hash[65], marker[128];
        MMHash(rid,strlen(rid),hash);
        MMRow *r = MMAdd(p,"staged",hash,"legacy");
        if (!r) { close(sub); break; }
        strcpy(r->rid,rid);
        if (MMRead(sub,".minmacs",marker,sizeof marker) && !strcmp(marker,rid)) {
            MMMeasure(p,sub,r,NULL);
            strcpy(r->reason,"unknown");
            char helper[PATH_MAX], state[48];
            if (MMExecutable(helper,"minmacs-chain")) {
                char *args[] = {helper,p->support,r->rid,NULL};
                if (MMRun(args,state,sizeof state) > 0 && MMToken(state,47)) strcpy(r->reason,state);
            }
        } else strcpy(r->reason,"unverified");
        close(sub);
    }
    closedir(dir);
}
