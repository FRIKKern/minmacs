#include "Actor/MMActor.h"
#include <assert.h>

extern int MMJournalFault;
static void finish(MMJournal *j) { close(j->dir); free(j->records); }

int main(int argc,char **argv) {
    assert(argc==2 && MMStartupVolumes());
    int root=open(argv[1],O_DIRECTORY);
    assert(root>=0);
    for (int fault=1;fault<=4;fault++) {
        char name[]={(char)('0'+fault),0};
        int dir=MMPrivateDir(root,name,true);
        assert(dir>=0 && MMWriteNew(dir,"target","abc",3));
        MMJournal j={0};
        MMReceipt r={.rid="record"};
        assert(MMJournalOpen(&j,dir));
        if (fault<4) {
            MMJournalFault=fault;
            assert(!MMRecord(&j,&r,MMPrepared,"prepared") && j.blocked);
            MMJournalFault=0;
        } else {
            assert(MMRecord(&j,&r,MMPrepared,"prepared"));
            int fd=MMOpenFile(j.dir,"0",O_RDWR);
            assert(fd>=0 && pwrite(fd,"broken",6,4)==6);
            close(fd);
            assert(!MMJournalCheck(&j,4) && j.blocked);
        }
        assert(!MMRecord(&j,&r,MMCommitting,"invalid"));
        char value[8];
        assert(MMRead(dir,"target",value,sizeof value) && !strcmp(value,"abc"));
        finish(&j);
        close(dir);
    }
    MMJournal j={0};
    assert(MMJournalOpen(&j,root));
    enum { slots=1000000/sizeof(MMReceipt) };
    assert(!MMJournalCheck(&j,slots*5+1));
    // Seed six full-sized segments without issuing 13,000 hardware flushes.
    MMReceipt *batch=calloc(slots,sizeof *batch);
    assert(batch);
    for (unsigned i=0;i<6;i++) {
        char name[]={(char)('0'+i),0};
        for (unsigned k=0;k<slots;k++) {
            MMReceipt *r=batch+k;
            r->serial=i*slots+k+1;
            r->stage=MMDone;
            r->canRestore=i!=2;
            snprintf(r->rid,sizeof r->rid,"ref-%u",i);
            r->crc=MMCRC(&r->stage,sizeof *r-offsetof(MMReceipt,stage));
        }
        assert(MMWriteNew(j.dir,name,batch,sizeof(*batch)*(slots-(i==5))));
    }
    free(batch);
    assert(MMJournalCheck(&j,slots));
    assert(j.sizes[2]==0 && j.sizes[5]==slots-1);
    for (unsigned i=0;i<5;i++) if (i!=2) assert(j.sizes[i]==slots);
    assert(MMLatest(&j,"ref-1")->canRestore);
    assert(!MMJournalCheck(&j,slots+1));
    finish(&j);
}
