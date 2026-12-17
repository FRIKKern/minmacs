#include "Actor/MMAuth.h"
#include <assert.h>

static uint64_t before,after;
static unsigned reads;
static uint64_t instant(void) { return reads++ ? after : before; }

int main(int argc,char **argv) {
    assert(argc==2);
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
    for (unsigned i=0;i<6;i++) {
        a.decision=i==4 ? "cancel" : i==5 ? "unavailable" : "approve";
        reads=0;
        before=1000+(i==1 ? 300 : i==0 ? 299 : 0);
        after=1000+(i==2 ? 300 : 299);
        MMApproval b=plan;
        assert(MMApprove(&a,&b)==(i==0 || i==3));
        if (i==1) assert(reads==1);
        else {
            assert(b.monoApprovedAt==after && reads==2);
            unsigned char zero[32]={0};
            assert(!memcmp(b.challenge,zero,sizeof zero));
            assert(!MMApprove(&a,&b));
        }
    }
    close(fd);
}
