// Exercise the actual worker cancellation flag and group supervisor while
// controlling the phase and monotonic quota without waiting ten minutes.
#include "Daemon/MMInventory.c"
#include <assert.h>

static MMReply batch;
static void *slow(void *root) {
    assert(!MMProbeRun(root,"fixture","hang",NULL,&batch));
    return NULL;
}

int main(int argc, char **argv) {
    assert(argc == 2);
    uint64_t now = MMSeconds();
    MMKernelSample sample = {.observation={.activityKnown=true}};
    MMDecision normalDecision = {.phase=MMNormal,.background=true};
    MMPhase phases[] = {MMPressure,MMSprint,MMUnknown,MMNormal,MMSprint};
    current.measured = now-7;
    current.index.count = 1;
    MMRow *r = current.index.rows;
    *r = (MMRow){.id="aa",.kind="trees",.bytes=123456,.observed=now-7,.measuredWall=1234,.grade="P",.expires=time(NULL)+600};
    MMCoverage('S');
    needsScan = false;
    for (unsigned i = 0; i < 5; i++) {
        sample.observation.activityKnown = true;
        sample.observation.builds = 0;
        MMInventoryTick(true,sample,normalDecision,false);
        assert(scheduled);
        current.busy = true;
        sprintJob = i == 4;
        cancelled = false;
        pthread_t job;
        assert(!pthread_create(&job,NULL,slow,argv[1]));
        usleep(100000);
        sample.observation.activityKnown = i != 2;
        sample.observation.builds = i == 1 || i == 4;
        MMDecision decision = {.phase=phases[i],.background=i == 3};
        MMInventoryTick(true,sample,decision,i == 3);
        assert(cancelled && !scheduled && !normal && !sprint);
        assert(!pthread_join(job,NULL));
        current.busy = false;
        assert(r->bytes == 123456 && r->observed == now-7 && current.measured == now-7);
    }
    sample.observation.builds = 0;
    MMDecision light = {.phase=MMSprint};
    MMInventoryTick(true,sample,light,false);
    assert(sprint && scheduled && !normal);
    cancelled = false;
    assert(MMProbeRun(argv[1],"fixture","sprint-roots",NULL,&batch) && batch.count == 5);
    nextSprint = now+600;
    MMInventoryTick(true,sample,light,false);
    assert(!scheduled);
    assert(MMInventorySummary().reclaim == 123456);
    MMCoverage('L');
    assert(MMInventorySummary().dirty && !MMInventorySummary().reclaim && !strcmp(r->reason,"pending"));
    MMCoverage('R');
    assert(watchNeedsRestart && !merge("discover",NULL,&batch,now));
    assert(MMInventorySummary().dirty && !MMInventorySummary().reclaim);
    MMCoverage('S');
    assert(!watchNeedsRestart && needsScan && MMInventorySummary().dirty && !MMInventorySummary().reclaim);
    batch.partial = 1;
    assert(!merge("discover",NULL,&batch,now));
    assert(current.index.count == 1 && r->observed == now-7 && r->bytes == 123456 && current.measured == now-7);
    batch.partial = 0;
    batch.count = 1;
    batch.rows[0] = (MMRow){.id="aa",.kind="trees",.bytes=MMUnknownSize,.reason="pending",.grade="V"};
    assert(merge("discover",NULL,&batch,now));
    assert(r->observed == now-7 && r->bytes == 123456 && MMInventorySummary().dirty);
    assert(MMInventorySummary().ownerWall[0] == 1234);
    batch.rows[0] = (MMRow){.id="aa",.kind="trees",.bytes=10,.grade="P",.expires=time(NULL)+600};
    batch.rows[1] = (MMRow){.id="bb",.kind="trees",.rid="cc",.bytes=3000000,.grade="R",.expires=time(NULL)+600};
    batch.count = 2;
    assert(merge("tree","aa",&batch,now));
    assert(!MMInventorySummary().dirty && MMInventorySummary().reclaim == 10);
    const char *domains[] = {"ports","staged","disk2"};
    for (unsigned i = 0; i < 3; i++) {
        batch.count = 1;
        batch.rows[0] = (MMRow){.bytes=777,.measuredWall=456};
        strcpy(batch.rows[0].id,domains[i]);
        strcpy(batch.rows[0].kind,i == 2 ? "disk" : domains[i]);
        if (i == 2) strcpy(batch.rows[0].owner,"t3db");
        assert(merge(domains[i],NULL,&batch,now-7));
        batch.partial = 1;
        batch.rows[0].bytes = 0;
        assert(!merge(domains[i],NULL,&batch,now));
        MMRow *old = &current.index.rows[current.index.count-1];
        assert(old->bytes == 777 && old->observed == now-7 && old->measuredWall == 456);
        batch.partial = 0;
    }
    MMSummary summary = MMInventorySummary();
    assert(summary.owners[2] == 777 && summary.ownerWall[2] == 456);
    MMRequestProof("aa");
    MMRequestProof("aa");
    MMRequestProof("bb");
    assert(queued == 2);
    return 0;
}
