#include "Actor/MMActor.h"
#include <assert.h>

extern int MMJournalFault;
static void finish(MMJournal *j) { close(j->dir); free(j->records); }

static void stamp(MMReceipt *r,uint64_t serial) {
    r->serial=serial;
    r->crc=MMCRC(&r->stage,sizeof *r - offsetof(MMReceipt,stage));
}

static void saturation(const char *path,const char *rid) {
    int dir=open(path,O_DIRECTORY);
    MMJournal j={0};
    assert(dir>=0 && MMJournalOpen(&j,dir));
    MMReceipt *saved=MMLatest(&j,rid);
    assert(saved && saved->canRestore && saved->stage==MMDone);
    enum { slots=1000000/sizeof(MMReceipt) };
    MMReceipt *batch=calloc(slots,sizeof *batch);
    assert(batch);
    for (unsigned i=0;i<5;i++) {
        char name[]={(char)('0'+i),0};
        int fd=MMOpenFile(j.dir,name,O_RDWR|O_CREAT);
        for (unsigned k=0;k<slots;k++) {
            batch[k]=*saved;
            // Pin each slot with a distinct return, keeping the real one behind newer jobs.
            if (i || k) snprintf(batch[k].rid,sizeof batch[k].rid,"%016x%016x",i,k);
            stamp(batch+k,++j.serial);
        }
        assert(fd>=0 && pwrite(fd,batch,slots*sizeof *batch,0)==slots*sizeof *batch && MMFullSyncFile(fd));
        close(fd);
    }
    free(batch);
    assert(!MMJournalCheck(&j,6) && MMJournalCheck(&j,0));
    finish(&j);
    close(dir);
}

static void mixed(int root) {
    int dir=MMPrivateDir(root,"mixed",true);
    MMJournal j={0};
    assert(dir>=0 && MMJournalOpen(&j,dir));
    MMReceipt rows[]={{.stage=MMDone,.rid="A",.canRestore=true},
                      {.stage=MMDone,.rid="B",.canRestore=true},
                      {.stage=MMRestored,.rid="B"},{.stage=MMDone,.rid="C",.canRestore=true}};
    for (unsigned i=0;i<4;i++) stamp(rows+i,i+1);
    // The closing receipt is scanned before the segment with its live prefix.
    assert(MMWriteNew(j.dir,"1",rows,2*sizeof *rows) && MMWriteNew(j.dir,"0",rows+2,sizeof *rows) &&
           MMWriteNew(j.dir,"2",rows+3,sizeof *rows));
    assert(MMJournalCheck(&j,6));
    finish(&j);
    MMJournal restart={0};
    assert(MMJournalOpen(&restart,dir) && MMLatest(&restart,"A")->canRestore);
    assert(MMLatest(&restart,"B")->stage==MMRestored && !MMLatest(&restart,"B")->canRestore);
    finish(&restart);
    close(dir);
}

int main(int argc,char **argv) {
    if (argc==3) { assert(MMStartupVolumes()); saturation(argv[1],argv[2]); return 0; }
    assert(argc==2 && MMStartupVolumes());
    int root=open(argv[1],O_DIRECTORY);
    assert(root>=0);
    mixed(root);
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
            snprintf(r->rid,sizeof r->rid,"ref-%u-%u",i,k);
            r->crc=MMCRC(&r->stage,sizeof *r-offsetof(MMReceipt,stage));
        }
        assert(MMWriteNew(j.dir,name,batch,sizeof(*batch)*(slots-2*(i==5))));
    }
    free(batch);
    assert(MMJournalCheck(&j,slots));
    assert(j.sizes[2]==0 && j.sizes[5]==slots-2);
    for (unsigned i=0;i<5;i++) if (i!=2) assert(j.sizes[i]==slots);
    assert(MMLatest(&j,"ref-1-0")->canRestore);
    assert(!MMJournalCheck(&j,slots+1));
    finish(&j);
}
