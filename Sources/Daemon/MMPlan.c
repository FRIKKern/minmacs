#include "MMInventory.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    uint64_t expires;
    char id[33], hash[65], canonical[9216];
} Plan;

// Owned by the socket thread. Only live plans with a complete binding occupy
// slots. A retry in the same second may reuse an identical plan.
static Plan plans[32];

static Plan *reserve(uint64_t now, const char *canonical) {
    Plan *oldest = NULL;
    for (unsigned i = 0; i < 32; i++) {
        Plan *p = &plans[i];
        if (p->expires > now) {
            if (!strcmp(p->canonical,canonical)) return p;
        } else if (!oldest || oldest->expires > p->expires) oldest = p;
    }
    return oldest;
}

static int compare(const void *left, const void *right) {
    return strcmp((*(const MMRow *const *)left)->id,(*(const MMRow *const *)right)->id);
}

static const char *propose(const MMState *state, const MMRequest *q, const MMInventory *inventory, char *out) {
    const MMRow *rows[64] = {0};
    for (unsigned i = 0; i < q->count; i++) {
        for (unsigned j = 0; j < inventory->index.count; j++) {
            const MMRow *r = &inventory->index.rows[j];
            if (!strcmp(q->ids[i],r->id) && !strcmp(r->kind,"trees")) rows[i] = r;
        }
        if (!rows[i]) return "invalid";
        // A config target cannot overlap its containing tree.
        for (unsigned j = 0; j < i; j++)
            if (rows[j] == rows[i] || !strcmp(rows[j]->id,rows[i]->rid) || !strcmp(rows[i]->id,rows[j]->rid) ||
                (rows[i]->dev == rows[j]->dev && rows[i]->ino == rows[j]->ino))
                return "overlap";
    }
    qsort(rows,q->count,sizeof *rows,compare);
    // CWD and read-only opens leave no filesystem event. Sample once for
    // all candidates, including the containing checkout of a config file.
    bool occupied[64] = {0}, candidate = false;
    for (unsigned i = 0; i < q->count; i++) candidate |= *rows[i]->grade != 'V';
    bool verified = candidate && MMActivity(MMInventoryHome(),rows,q->count,occupied);
    const MMRow *selected[64];
    unsigned count = 0;
    bool permanent = !strcmp(q->mode,"permanent");
    uint64_t now = MMSeconds(), wall = time(NULL), expiry = now+299, bytes = 0;
    static char preview[64000], exclusions[64000];
    *preview=0;
    strcpy(exclusions,"[]");
#ifdef MM_ACT_BRIDGE
    const char *omitted[MMMaxRows]={0};
    if (permanent) for (unsigned i=0;i<inventory->index.count;i++) {
        const MMRow *r=inventory->index.rows+i;
        if (!strcmp(r->kind,"trees") && !*r->rid)
            omitted[i]=*r->grade=='V' ? r->reason : "not_selected";
    }
#endif
    char targets[8192] = "", rejected[8192] = "", pending[8192] = "";
    for (unsigned i = 0; i < q->count; i++) {
        const MMRow *r = rows[i];
        const char *why = r->reason;
        bool veto = *r->grade == 'V';
        bool deny = !strcmp(why,"contains_config") || (*r->grade == 'R' && (permanent || q->count != 1)) ||
                    !strcmp(why,"path_case_drift") || !strcmp(why,"dirty") || !strcmp(why,"unsafe_config") ||
                    !strcmp(why,"locked") || !strcmp(why,"ignored_non_p2") || !strcmp(why,"nested_repo");
        if (!veto && (r->expires <= wall || r->observed > now || now-r->observed >= 299)) {
            veto = true;
            why = "expired";
        }
        if (!veto && !deny && (!verified || occupied[i])) {
            deny = true;
            why = occupied[i] ? "occupied" : "unverified_activity";
        }
        char item[160];
        if (veto || deny) {
            if (!strcmp(why,"github_pending") || !strcmp(why,"offline") || !strcmp(why,"rate_limited") ||
                !strcmp(why,"missing_token")) MMRequestProof(r->id);
            char *list = deny ? rejected : pending;
            snprintf(item,sizeof item,"%s{\"id\":\"%s\",\"reason\":\"%s\"}",*list ? "," : "",r->id,why);
            if (strlcat(list,item,8192)>=8192) return "unavailable";
#ifdef MM_ACT_BRIDGE
            omitted[r-inventory->index.rows]=*r->grade=='R' ? "local_config" : why;
#endif
            continue;
        }
        if (permanent && (strcmp(r->grade,"P") || strcmp(why,"verified"))) return "invalid";
        if (expiry-now > r->expires-wall) expiry = now+(r->expires-wall);
        if (expiry > r->observed+299) expiry = r->observed+299;
        snprintf(item,sizeof item,"%s{\"fingerprint\":\"%s\",\"id\":\"%s\"}",*targets ? "," : "",
                 r->fingerprint,r->id);
        if (strlcat(targets,item,sizeof targets)>=sizeof targets || UINT64_MAX-bytes<r->bytes) return "invalid";
#ifdef MM_ACT_BRIDGE
        omitted[r-inventory->index.rows]=NULL;
#endif
        selected[count++] = r;
        bytes += r->bytes;
    }
#ifdef MM_ACT_BRIDGE
    MMPreviewResult status=MMPreparePreview(inventory,selected,count,omitted,targets,preview,exclusions);
    if (status==MMPreviewInvalid) return "unavailable";
    if (status==MMPreviewTooLarge ||
        strlen(preview)+strlen(exclusions)+strlen(targets)+strlen(rejected)+strlen(pending)>63000) {
        // Never reserve or deliver a plan for a partial review.
        unsigned excluded=0;
        for (unsigned i=0;i<inventory->index.count;i++) excluded+=omitted[i]!=NULL;
        snprintf(out,64000,"{\"planId\":null,\"planHash\":null,\"expiresAtMonoMs\":null,"
                 "\"mode\":\"%s\",\"estimateMiB\":null,\"targets\":[],\"preview\":[],\"exclusions\":[],"
                 "\"pending\":[],\"rejected\":[],\"truncated\":true,\"reason\":\"preview_too_large\","
                 "\"limitBytes\":63000,\"targetCount\":%u,\"exclusionCount\":%u}",q->mode,count,excluded);
        return NULL;
    }
#endif
    char binding[256] = "\"planId\":null,\"planHash\":null,\"expiresAtMonoMs\":null";
    // Preserve diagnostics, but only Fix Everything may mint a permanent plan.
    if (*targets && (!permanent || (count>=2 && count==q->count))) {
        char canonical[9216];
        int length = snprintf(canonical,sizeof canonical,
            "{\"expiresAt\":%llu,\"host\":\"%s\",\"mode\":\"%s\",\"policyVersion\":1,\"run\":\"%s\","
            "\"targets\":[%s],\"uid\":%u}",expiry,state->host,q->mode,state->run,targets,getuid());
        if (length < 0 || length >= (int)sizeof canonical || expiry <= now || expiry-now >= 300) return "invalid";
        if (!MMInventoryLockTargets(inventory,selected,count,expiry)) return "stale";
        Plan *p = reserve(now,canonical);
        if (p) {
            strcpy(p->canonical,canonical);
            MMHash(canonical,length,p->hash);
            strlcpy(p->id,p->hash,sizeof p->id);
            p->expires = expiry;
        }
        MMInventoryUnlockTargets();
        if (!p) return "busy";
#ifdef MM_ACT_BRIDGE
        if (!MMBridge(state,q,canonical,expiry,count,NULL)) return "unavailable";
#endif
        snprintf(binding,sizeof binding,"\"planId\":\"%s\",\"planHash\":\"%s\",\"expiresAtMonoMs\":%llu",
                 p->id,p->hash,expiry*1000);
    }
    int n=snprintf(out,64000,"{%s,\"mode\":\"%s\",\"estimateMiB\":%llu,\"targets\":[%s],"
             "\"rejected\":[%s],\"pending\":[%s],\"preview\":[%s],\"exclusions\":%s}",
             binding,q->mode,bytes>>20,targets,rejected,pending,preview,exclusions);
    return n<0 || n>=64000 ? "unavailable" : NULL;
}

static const char *inspect(const MMRequest *q, const MMInventory *inv, char *out) {
    const char *domains[] = {"disk","trees","ports","agents","history","jobs","staged",NULL};
    unsigned k = 0;
    while (domains[k] && strcmp(domains[k],q->domain)) k++;
    if (!domains[k]) return "invalid";
    uint64_t now = MMSeconds();
    char next[32] = "null", age[32] = "null";
    if (inv->measured) snprintf(age,sizeof age,"%llu",now-inv->measured);
    size_t used = snprintf(out,64000,"{\"rows\":[");
    unsigned count = 0, offset = 0;
    if (k == 5 && !q->cursor && (!*q->filter || !strcmp(q->filter,"probe"))) {
        used += snprintf(out+used,64000-used,"{\"id\":\"probe\",\"busy\":%s,\"failures\":%llu,\"pauseSec\":%llu}",
            inv->busy ? "true" : "false",inv->failures,inv->pauseUntil > now ? inv->pauseUntil-now : 0);
    }
    for (unsigned i = 0; i < inv->index.count; i++) {
        const MMRow *r = &inv->index.rows[i];
        if (strcmp(q->domain,r->kind) || (*q->filter && strcmp(q->filter,r->id) && strcmp(q->filter,r->rid))) continue;
        if (offset++ < q->cursor) continue;
        if (count == q->limit) { snprintf(next,sizeof next,"%llu",q->cursor+count); break; }
        char size[32] = "null";
        if (r->bytes != MMUnknownSize) snprintf(size,sizeof size,"%llu",r->bytes);
        int n = snprintf(out+used,64000-used,"%s{\"id\":\"%s\",\"owner\":\"%s\",\"class\":\"%s\","
            "\"reason\":\"%s\",\"rid\":\"%s\",\"%s\":%s,\"ageSec\":%llu}",count ? "," : "",r->id,
            r->owner,r->grade,r->reason,r->rid,k == 3 ? "count" : k == 2 ? "port" : "bytes",size,now-r->observed);
        if (n < 0 || n >= (int)(64000-used)) return "unavailable";
        used += n;
        count++;
    }
    snprintf(out+used,64000-used,"],\"ageSec\":%s,\"nextCursor\":%s,\"incomplete\":%s}",age,next,
             inv->incomplete ? "true" : "false");
    return NULL;
}

const char *MMQuery(const MMState *state, const MMRequest *q, bool fresh, char result[64000]) {
#ifdef MM_ACT_BRIDGE
    // The actor owns this index. No inventory snapshot or job history is needed.
    if (!strcmp(q->verb,"inspect") && !strcmp(q->domain,"returns"))
        return MMBridge(state,q,NULL,0,0,result) && *result ? NULL : "unavailable";
#endif
    MMInventory snapshot;
    MMInventoryCopy(&snapshot);
    if (!strcmp(q->verb,"inspect")) {
        const char *error = inspect(q,&snapshot,result);
#ifdef MM_ACT_BRIDGE
        if (!error && (!strcmp(q->domain,"jobs") || !strcmp(q->domain,"staged"))) {
            static char jobs[62000];
            if (!MMBridge(state,q,NULL,0,0,jobs)) return "unavailable";
            if (!strcmp(q->domain,"jobs") && *jobs) {
                char *end = strchr(result,']'), tail[256];
                if (!end || strlcpy(tail,end,sizeof tail) >= sizeof tail) return "unavailable";
                snprintf(end,64000-(end-result),"%s%s%s",end[-1]=='[' ? "" : ",",jobs,tail);
            }
        }
#endif
        return error;
    }
    if (!fresh) return "stale";
    return propose(state,q,&snapshot,result);
}
