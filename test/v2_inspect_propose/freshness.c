// Interleave real worker merges at the activity call, after the socket
// thread has copied its candidates and dropped the inventory lock.
#include "Daemon/MMInventory.c"
#include "Daemon/MMPlan.c"
#include <assert.h>

static MMReply batch;
static unsigned change;

bool MMActivity(const char *root, const MMRow *const rows[], unsigned count, bool occupied[]) {
    (void)root;
    assert(count == 1 && !occupied[0] && !strcmp(rows[0]->grade,"P"));
    if (!change) return true;
    assert(!pthread_mutex_trylock(&guard));
    uint64_t before = generation;
    batch.rows[0] = *rows[0];
    if (change == 1) pending(batch.rows);
    if (change == 2) batch.rows[0].fingerprint[0] = 'b';
    if (change == 3) batch.count = 0;
    assert(merge(change == 1 ? "discover" : "tree","aa",&batch,MMSeconds()));
    assert(generation != before);
    // Simulate a missed generation bump as well, to exercise the independent
    // target checks. Case 4 replaces identical evidence with a new generation.
    if (change != 4) generation = before;
    pthread_mutex_unlock(&guard);
    return true;
}

int main(void) {
    MMState state = {.host="host",.run="run"};
    MMRequest q = {.verb="propose",.count=1,.ids={"aa"},.mode="reversible"};
    char out[64000];
    MMCoverage('S');
    for (change = 4; ; change--) {
        batch.count = 1;
        batch.rows[0] = (MMRow){.kind="trees",.id="aa",.dev=1,.ino=2,.grade="P",.reason="verified",
                                .expires=time(NULL)+600,.observed=MMSeconds()};
        MMHash("a",1,batch.rows[0].fingerprint);
        assert(merge("discover",NULL,&batch,MMSeconds()));
        const char *error = MMQuery(&state,&q,true,out);
        if (!change) {
            assert(!error && plans[0].expires && !strstr(out,"\"planId\":null"));
            break;
        }
        assert(error && !strcmp(error,"stale"));
        for (unsigned i = 0; i < 32; i++) assert(!plans[i].expires);
    }
    return 0;
}
