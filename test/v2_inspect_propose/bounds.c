#include "Daemon/MMPlan.c"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>

int main(int argc, char **argv) {
    assert(argc == 2);
    // Partial and oversized replies must never populate the RAM index.
    static MMReply result;
    assert(!MMProbeRun(argv[1],"fixture","short",NULL,&result));
    assert(!MMProbeRun(argv[1],"fixture","large",NULL,&result));
    assert(MMProbeRun(argv[1],"fixture","discover",NULL,&result));
    assert(result.count == 3);
    assert(MMProbeRun(argv[1],"fixture","early-exit",NULL,&result));
    char record[1024];
    assert(snprintf(record,sizeof record,"%s/early-group",argv[1]) < (int)sizeof record);
    FILE *file = fopen(record,"r");
    pid_t group, grandchild;
    assert(file && fscanf(file,"%d %d",&group,&grandchild) == 2);
    fclose(file);
    assert(group > 1 && grandchild > 1 && group != grandchild);
    assert(killpg(group,0) == -1 && errno == ESRCH);
    assert(kill(grandchild,0) == -1 && errno == ESRCH);
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    assert(!MMProbeRun(argv[1],"fixture","childrss",NULL,&result));
    assert(clock_gettime_nsec_np(CLOCK_MONOTONIC)-start < 600000000);
    start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    assert(!MMProbeRun(argv[1],"fixture","childcpu",NULL,&result));
    assert(clock_gettime_nsec_np(CLOCK_MONOTONIC)-start < 1950000000);
    uint64_t now = MMSeconds();
    for (unsigned i = 0; i < 32; i++) plans[i].expires = now+1;
    assert(!reserve(now,"new"));
    plans[7].expires = now;
    assert(reserve(now,"new") == &plans[7]);
    plans[8].expires = now-1;
    assert(reserve(now,"new") == &plans[8]);
    // An expired inventory or owner release cannot mint a new live plan.
    static MMInventory inventory;
    inventory.index.count = 1;
    MMRow *r = &inventory.index.rows[0];
    *r = (MMRow){.id="aa",.kind="trees",.grade="P",.expires=time(NULL)+600,.observed=now-300};
    MMRequest q = {.count=1,.ids={"aa"},.mode="permanent"};
    MMState state = {.host="host",.run="run"};
    char out[64000];
    assert(!propose(&state,&q,&inventory,out) && strstr(out,"\"planId\":null") && strstr(out,"expired"));
    r->observed = now;
    r->expires = time(NULL);
    assert(!propose(&state,&q,&inventory,out) && strstr(out,"\"planId\":null") && strstr(out,"expired"));
    // No inventory worker initialized a home in this fixture. Without a
    // process snapshot even a current release cannot authorize a target.
    r->expires = time(NULL)+600;
    assert(!propose(&state,&q,&inventory,out) && strstr(out,"\"planId\":null") &&
           strstr(out,"unverified_activity"));
    // A daily pulse can precede its first owner slice. A missing owner
    // must not be persisted as zero or block a later successful reading.
    int root = open(argv[1],O_DIRECTORY | O_CLOEXEC);
    assert(root >= 0 && !mkdirat(root,"owner-ring",0700));
    int dir = openat(root,"owner-ring",O_DIRECTORY | O_CLOEXEC);
    MMRing ring;
    assert(dir >= 0 && MMRingOpen(&ring,dir));
    MMSummary s = {.known=true};
    for (unsigned i = 0; i < MMOwnerClasses; i++) s.owners[i] = MMUnknownSize;
    assert(MMRingAppend(&ring,(MMPoint){.time=86400},NULL));
    s.owners[2] = 10 << 20;
    s.owners[3] = 1 << 20;
    s.ownerWall[3] = 86460;
    s.owners[4] = 8 << 20;
    s.ownerWall[2] = 86460;
    s.ownerWall[4] = 86413;
    assert(MMRingAppendMeasured(&ring,(MMPoint){.time=86460},s.owners,s.ownerWall));
    close(ring.fd);
    assert(MMRingOpen(&ring,dir) && ring.last == 86460);
    uint64_t bytes;
    assert(MMRingOwner(&ring,2,86460,&bytes) && bytes == s.owners[2]);
    assert(!MMRingOwner(&ring,1,86460,&bytes));
    assert(MMRingOwner(&ring,3,86460,&bytes) && bytes == s.owners[3]);
    assert(MMRingOwnerAt(&ring,4,86413,&bytes) && bytes == s.owners[4]);
    assert(!MMRingOwnerAt(&ring,4,86460,&bytes));
    s.owners[2] += 3 << 20;
    for (uint64_t t = 86520; t <= 172860; t += 60)
        assert(MMRingAppend(&ring,(MMPoint){.time=t},t == 172860 ? s.owners : NULL));
    char by[256] = "", retention[160] = "";
    int64_t rest = 7;
    MMAttribution(s,&ring,172860,by,retention,&rest);
    assert(!strcmp(by,"[\"t3db\",3],[\"claude\",0]") && rest == 4);
    assert(strstr(retention,"[\"t3db\",3,\"warn\"]") && strstr(retention,"[\"claude\",0,\"ok\"]"));
    assert(strstr(retention,"[\"codex\",null,\"unknown\"]"));
    assert(MMRingAppend(&ring,(MMPoint){.time=172920},s.owners));
    *by = *retention = 0;
    rest = 7;
    MMAttribution(s,&ring,172920,by,retention,&rest);
    assert(!*by && rest == 7);
    assert(strstr(retention,"[\"t3db\",null,\"unknown\"]") && strstr(retention,"[\"claude\",null,\"unknown\"]"));
    close(ring.fd);
    close(dir);
    close(root);
    MMInventoryTick(true,(MMKernelSample){.observation={.capacity=1}},(MMDecision){0},false);
    MMInventoryCopy(&inventory);
    unsigned previous = inventory.index.count;
    MMInventoryTick(false,(MMKernelSample){0},(MMDecision){0},false);
    MMInventoryCopy(&inventory);
    assert(!inventory.measured && inventory.index.count+1 == previous);
    return 0;
}
