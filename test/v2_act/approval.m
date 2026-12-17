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
    for (unsigned i=0;i<4;i++) {
        reads=0;
        before=1000+(i==1 ? 300 : i==0 ? 299 : 0);
        after=1000+(i==2 ? 300 : 299);
        MMApproval b={.mode="permanent",.started=1000,.expires=1300,.count=1,.request="one",.hash="fingerprint"};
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
