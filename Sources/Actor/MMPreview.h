#pragma once
#include "MMChannel.h"
#include <stdio.h>
#include <string.h>

// Compact UTF-8 JSON, sorted keys, literal slashes. Reject ambiguous names
// rather than showing a truncated or multi-line path in a confirmation.
static inline bool MMPreviewPath(const char *path,char out[2*PATH_MAX]) {
    if (*path!='/' || strnlen(path,PATH_MAX)>=PATH_MAX) return false;
    for (; *path; path++) {
        if ((unsigned char)*path<32 || *path==127) return false;
        if (*path=='"' || *path=='\\') *out++='\\';
        *out++=*path;
    }
    *out=0;
    return true;
}

// Keep the plan.v1 envelope. Each public fingerprint commits to the
// original probe fingerprint, the displayed target and the exclusion list.
enum { MMPreviewCapacity=5*PATH_MAX+1024 };
static inline bool MMPreviewTarget(const MMTarget *t,const char excluded[65],
                                   char json[MMPreviewCapacity],char fingerprint[65]) {
    char path[2*PATH_MAX],nested[2*PATH_MAX+256]="";
    const MMRow *r=&t->row;
    if (!MMPreviewPath(t->path,path) || strnlen(excluded,65)!=64 || t->output[47]) return false;
    if (*t->output) {
        if (*r->rid || (strcmp(t->output,"node_modules") && strcmp(t->output,"target")) ||
            !MMToken(t->outputHash,64) || !MMToken(t->outputId,32)) return false;
        int n=snprintf(nested,sizeof nested,
            "{\"bytes\":%llu,\"fingerprint\":\"%s\",\"id\":\"%s\",\"path\":\"%s/%s\"}",
            t->outputBytes,t->outputHash,t->outputId,path,t->output);
        if (n<0 || n>=(int)sizeof nested) return false;
    }
    char input[MMPreviewCapacity+65];
    memcpy(input,excluded,64);
    int n=snprintf(input+64,MMPreviewCapacity,
        "{\"bytes\":%llu,\"class\":\"%s\",\"fingerprint\":\"%s\",\"id\":\"%s\",\"path\":\"%s\",\"subtargets\":[%s]}",
        r->bytes,*r->grade=='R' ? "R" : *r->rid ? "P2" : "P1",r->fingerprint,r->id,path,nested);
    if (n<0 || n>=MMPreviewCapacity) return false;
    memcpy(json,input+64,n+1);
    MMHash(input,n+64,fingerprint);
    return true;
}
