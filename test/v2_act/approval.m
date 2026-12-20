#define __STDC_WANT_LIB_EXT1__ 1
#include "Actor/MMAuth.h"
#include <assert.h>

// MMApprove only. A session here is one evaluation on one binding, bounded
// by both its expiry and 300 monotonic seconds from start. Only an unchanged
// binding, an affirmative decision inside both limits and Studio STOP clear
// at entry and return may pass. Evaluation spends even a refused attempt.
// A preflight refusal skips evaluation.
//
// This does not test real LocalAuthentication, peer verification, plan creation,
// HUD confirmation, actor restart/disconnect, dispatch or filesystem effects.
// No actor process or target is needed. Paths below are display strings only.
static MMApproval pending;
static MMActor *actor;
static unsigned reads;
static bool reviewed,lateCopy,stopOnReturn;
static uint64_t before,after;

enum Change { Same, OtherHash, OtherRequest, OtherPeer, OtherMode, OtherReturn, OtherTarget, OtherChallenge, DuringReview };
static enum Change change;

// In test mode evaluate() checks MMFault after building the permanent
// pages, before reading the simulated decision. Intercept just that probe
// in this translation unit, without a worker, a sleep or a review file.
static const char *reviewProbe(const MMApproval *snapshot) {
    if (change==DuringReview) {
        reviewed=true;
        pending.hash[63]='b';
        // Only the mutant refreshes MMApprove's writable local copy through
        // evaluate's read-only view, as if it were first taken this late.
        if (lateCopy) *(MMApproval *)snapshot=pending;
    }
    return NULL;
}
#define MMFault reviewProbe(b)
#include "Actor/MMAuth.m"
#undef MMFault

static void changeBinding(enum Change field) {
    switch (field) {
        case Same:
        case DuringReview: break;
        case OtherHash: pending.hash[63]='b'; break;
        case OtherRequest: strcpy(pending.request,"two"); break;
        case OtherPeer: pending.peer.cdhash[0]='b'; break;
        case OtherMode:
            strcpy(pending.mode,!strcmp(pending.mode,"reversible") ? "permanent" : "reversible");
            break;
        case OtherReturn: strcpy(pending.rid,"return-b"); break;
        case OtherTarget: strcpy(pending.targets[1].path,"/fixture/changed"); break;
        case OtherChallenge: pending.challenge[0]^=1; break;
    }
}

// The second read is after the reply but before the final binding and
// STOP checks. Both directory descriptors point into the fixture.
static uint64_t instant(void) {
    if (!reads++) return before;
    if (stopOnReturn) actor->stop=true;
    changeBinding(change);
    return after;
}

// A stale consumer applies an approval to a different binding by deferring
// exactly one change until after the gate has compared its private copy.
static bool attempt(MMActor *a,const char *fault) {
    const struct { const char *name; enum Change field; } swaps[]={
        {"other-action",OtherHash}, {"other-peer",OtherPeer}, {"other-request",OtherRequest},
        {"other-return",OtherReturn}, {"other-mode",OtherMode}
    };
    enum Change deferred=Same;
    for (unsigned i=0;i<sizeof swaps/sizeof *swaps;i++) {
        if (change!=swaps[i].field || strcmp(fault,swaps[i].name)) continue;
        if (change==OtherReturn && !*pending.rid) continue; // swap two Undo IDs
        deferred=change;
        change=Same;
        break;
    }
    if (!strcmp(fault,"expired") && after>=pending.expires) after=before;
    if (!strcmp(fault,"missing") && !a->decision) a->decision="approve";
    bool approved=MMApprove(a,&pending);
    changeBinding(deferred);
    if (!strcmp(fault,"accept-all")) return true;
    if (!strcmp(fault,"reject-all")) return false;
    return approved;
}

static int contract(MMActor *a,const MMApproval *plan,const char *fault) {
    const char *modes[]={"reversible","permanent","undo"};
    const char *decisions[]={"approve","cancel","unavailable",NULL};
    const char *changes[]={"same","hash","request","peer","mode","rid","target","challenge","during-review"};
    const char *stops[]={"clear","entry","return"};
    actor=a;
    lateCopy=!strcmp(fault,"late-copy");
    // Expected clock reads and eligibility are data, independent of the gate.
    // Expiry 1301 deliberately isolates the age cap from the plan deadline.
    const struct { unsigned in,out,end,calls; bool live; } windows[]={
        {1000,1299,1300,2,true}, {1299,1299,1300,2,true},
        {1000,1300,1300,2,false}, {1300,1300,1300,1,false},
        {1000,1050,1050,2,false}, {1050,1050,1050,1,false},
        {1000,1300,1301,2,false}, {1300,1300,1301,1,false},
        {1001,1000,1300,2,false}, {999,1000,1300,1,false}
    };
    unsigned cases=0,allowed=0,retries=0;
    enum { Clear, StopAtEntry, StopAtReturn } stop;
    for (stop=Clear;stop<=StopAtReturn;stop++)
    for (unsigned m=0;m<sizeof modes/sizeof *modes;m++)
    for (unsigned d=0;d<sizeof decisions/sizeof *decisions;d++)
    for (unsigned c=0;c<sizeof changes/sizeof *changes;c++)
    for (unsigned w=0;w<sizeof windows/sizeof *windows;w++) @autoreleasepool {
        // Only permanent approval presents review pages.
        if (c==DuringReview && strcmp(modes[m],"permanent")) continue;
        pending=*plan;
        strcpy(pending.mode,modes[m]);
        memset(pending.hash,'a',64);
        strcpy(pending.peer.cdhash,"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
        if (strcmp(pending.mode,"permanent")) {
            pending.count=1;
            memset(pending.targets,0,sizeof pending.targets);
        }
        if (!strcmp(pending.mode,"undo")) strcpy(pending.rid,"return-a");
        pending.expires=windows[w].end;
        before=windows[w].in;
        after=windows[w].out;
        reads=0;
        change=(enum Change)c;
        reviewed=false;
        a->stop=stop==StopAtEntry;
        stopOnReturn=stop==StopAtReturn;
        a->decision=decisions[d];
        bool want=stop==Clear && windows[w].live && c==Same && decisions[d] && !strcmp(decisions[d],"approve");
        bool got=attempt(a,fault);
        if (got!=want) {
            fprintf(stderr,"approval mismatch: STOP=%s %s %s %s %u->%u expiry %u got %d want %d\n",
                    stops[stop],modes[m],decisions[d] ?: "missing",changes[c],windows[w].in,windows[w].out,
                    windows[w].end,got,want);
            return 42;
        }
        cases++;
        allowed+=got;
        assert(reads==(stop==StopAtEntry ? 1 : windows[w].calls));
        assert(reviewed==(c==DuringReview && reads==2));
        assert(pending.monoApprovedAt==(reads==2 ? after : 0));
        const unsigned char zero[32]={0};
        assert(!memcmp(pending.challenge,zero,sizeof zero));
        if (reads==2) {
            // Retry with a yes and valid time, so neither cancellation nor
            // expiry can mask a missing single-use check.
            retries++;
            a->stop=stopOnReturn=false;
            a->decision="approve";
            change=Same;
            before=after=1001;
            reads=0;
            if (!strcmp(fault,"spent")) pending.monoApprovedAt=0;
            if (MMApprove(a,&pending)) {
                fprintf(stderr,"approval mismatch: %s accepted a spent binding\n",modes[m]);
                return 42;
            }
            assert(reads==1);
        }
    }
    assert(cases==3000 && allowed==6 && retries==1200);
    printf("approval: %u cases, %u allowed, %u denied, %u retries\n",cases,allowed,cases-allowed,retries);
    return 0;
}

int main(int argc,char **argv) {
    assert(argc==2 || argc==3);
    bool approve;
    unsigned delay;
    assert(MMApprovalDelay("delay_approve:0",&approve,&delay) && approve && delay==0);
    assert(MMApprovalDelay("delay_cancel:300000",&approve,&delay) && !approve && delay==300000);
    const char *bad[]={"", "approve", "delay_approve", "delay_approve:", "delay_approve:+0",
        "delay_approve:-0", "delay_approve: 1", "delay_cancel:1 ", "delay_cancel:1x",
        "delay_cancel:0x10", "delay_approve:300001", "delay_approve:4294967296",
        "delay_cancel:18446744073709551616"};
    for (unsigned i=0;i<sizeof bad/sizeof *bad;i++)
        assert(!MMApprovalDelay(bad[i],&approve,&delay));
    int fd=open(argv[1],O_DIRECTORY);
    assert(fd>=0);
    MMActor a={.dir=fd,.supportFD=fd,.clock=instant,.decision="approve"};
    // Simulated decisions only. Inspect the same pages the real actor presents
    // before LocalAuthentication, without opening either system dialog.
    MMApproval plan={.mode="permanent",.started=1000,.expires=1300,.count=2,.request="one",
        .hash="0123456789abcdef",.targets={{.path="/fixture/tree",.output="node_modules"},
                                         {.path="/fixture/other/target",.producer=true}}};
    NSArray *pages=MMApprovalPages(&plan);
    assert(pages.count==1);
    assert([pages[0] isEqual:@"permanent · cannot be undone\nPlan 0123456789ab · 1 of 1\n"
        "1. P1 /fixture/tree\n    P2 /fixture/tree/node_modules\n2. P2 /fixture/other/target"]);
    MMApproval invalid=plan;
    invalid.count=1;
    assert(!MMApprovalPages(&invalid));
    invalid.count=2;
    strcpy(invalid.targets[0].path,"/fixture/one\ntwo");
    assert(!MMApprovalPages(&invalid));
    memset(invalid.targets[0].path+1,'x',400);
    invalid.targets[0].path[401]=0;
    assert(!MMApprovalPages(&invalid));
    MMApproval many=plan;
    many.count=64;
    for (unsigned i=2;i<many.count;i++)
        snprintf(many.targets[i].path,PATH_MAX,"/fixture/tree-%u",i);
    pages=MMApprovalPages(&many);
    assert(pages.count>1 && [pages.lastObject hasSuffix:@"64. P1 /fixture/tree-63"]);
    for (NSString *page in pages) assert([page hasPrefix:@"permanent · cannot be undone\n"]);
    int result=contract(&a,&plan,argc==3 ? argv[2] : "");
    close(fd);
    return result;
}
