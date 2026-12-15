#include "Actor/MMActor.h"
#include <assert.h>
#include <sys/wait.h>

// Use the production writer, syncs and restart reader with shorter
// segments so we can exercise several full rotations in a fixture.
enum { Slots=MM_TEST_SLOTS, Returns=5*Slots };

static void restart(MMJournal *j,int root) {
    uint64_t serial=j->serial;
    close(j->dir);
    free(j->records);
    *j=(MMJournal){0};
    assert(MMJournalOpen(j,root) && j->serial==serial);
}

// The fixture starts with an already witnessed Trash return.
bool MMTrash(MMActor *a,const char *path,char result[PATH_MAX]) {
    (void)a; (void)path; (void)result; abort();
}
bool MMLegacyRestore(MMActor *a,MMReceipt *r) { (void)a; (void)r; abort(); }
bool MMLegacyInterrupted(MMActor *a,MMReceipt *r) { (void)a; (void)r; abort(); }

static void interrupted(const char *path) {
    MMActor a={.host="fixture"};
    assert(snprintf(a.root,PATH_MAX,"%s/retries",path)<PATH_MAX);
    assert(!mkdir(a.root,0700));
    a.migrating=true;
    assert(MMActorOpen(&a));
    a.migrating=false;
    int dest=MMPrivateDir(a.homeFD,"dest",true),trash=MMPrivateDir(a.homeFD,".Trash",true);
    a.returns=MMPrivateDir(a.dir,"returns",true);
    int dir=MMPrivateDir(a.returns,"retry",true);
    MMManifest m={.kind='T',.rid="retry",.host="fixture",.dev=(uint32_t)a.dev};
    MMReceipt r={.host="fixture",.mode="reversible",.canRestore=true};
    MMJournal *j=&a.journal;
    struct stat st;
    assert(dest>=0 && trash>=0 && dir>=0 && MMJournalOpen(j,a.dir) && !fstat(dest,&st));
    m.parent=st.st_ino;
    assert(MMWriteNew(trash,"file","saved",5) && !fstatat(trash,"file",&st,AT_SYMLINK_NOFOLLOW));
    m.ino=st.st_ino;
    assert(!linkat(trash,"file",trash,"stray",0));
    assert(!MMDigest(trash,"file",m.digest,NULL,NULL,false));
    assert(!unlinkat(trash,"stray",0));
    assert(MMDigest(trash,"file",m.digest,&m.files,&m.bytes,false));
    assert(snprintf(m.path,PATH_MAX,"%s/dest/file",a.root)<PATH_MAX);
    assert(MMWriteNew(dir,"trash-list",&m,sizeof m));
    assert(snprintf(m.source,PATH_MAX,"%s/.Trash/file",a.root)<PATH_MAX);
    assert(MMWriteNew(dir,"manifest",&m,sizeof m));
    for (unsigned i=0;i<Returns;i++) {
        snprintf(r.rid,sizeof r.rid,"pinned-%u",i);
        assert(MMRecord(j,&r,MMDone,"verified"));
    }
    memcpy(r.rid,m.rid,sizeof r.rid);
    MMHash(&m,sizeof m,r.manifest);
    assert(MMRecord(j,&r,MMDone,"verified"));
    for (unsigned i=0;i<48;i++) {
        assert(MMJournalCheck(j,0));
        for (unsigned k=0;k<5;k++) assert(j->sizes[k]==Slots);
        r=*MMLatest(j,m.rid);
        assert(r.canRestore && r.stage==MMDone);
        r.canRestore=false;
        strcpy(r.mode,"undo");
        assert(MMRecord(j,&r,MMRestoring,"restoring"));
        restart(j,a.dir);
        assert(MMReconcile(&a) && j->serial==Returns+1+2*(i+1));
        assert(!MMJournalCheck(j,6) && !j->blocked);
        assert(j->sizes[5]==1+2*((i+1)%(Slots/2-1)));
        assert(MMAbsent(dest,"file"));
    }
    restart(j,a.dir);
    r=*MMLatest(j,m.rid);
    assert(MMRestore(&a,&r) && MMAbsent(trash,"file"));
    assert(!fstatat(dest,"file",&st,AT_SYMLINK_NOFOLLOW) && st.st_ino==m.ino);
    restart(j,a.dir);
    assert(MMLatest(j,m.rid)->stage==MMRestored);
    free(j->records);
    close(j->dir); close(dir); close(dest); close(trash); close(a.returns);
    close(a.lock); close(a.dir); close(a.homeFD); close(a.supportFD);
    printf("  48 interrupted undos reconciled, original inode restored with %u closing slots\n",Slots);
}

int main(int argc,char **argv) {
    assert(argc==2 && MMStartupVolumes());
    interrupted(argv[1]);
    int root=open(argv[1],O_DIRECTORY);
    MMJournal j={0};
    assert(root>=0 && MMJournalOpen(&j,root));
    MMReceipt live[Returns]={0};
    for (unsigned i=0;i<Returns;i++) {
        snprintf(live[i].rid,sizeof live[i].rid,"return-%u",i);
        live[i].canRestore=true;
        assert(MMRecord(&j,live+i,MMDone,"verified"));
    }
    for (unsigned i=0;i<5;i++) assert(j.sizes[i]==Slots);
    assert(!MMJournalCheck(&j,1));
    MMReceipt refused={.mode="undo",.rid="refused"};
    for (unsigned i=0;i<64;i++) assert(!MMRecord(&j,&refused,MMFailed,"restore_refused"));
    assert(j.serial==Returns && !j.sizes[5]);
    // Round robin leaves the last return in every ordinary segment live
    // until after 5*(Slots-1) successful undos.
    for (unsigned k=0;k<Returns;k++) {
        unsigned i=k%5*Slots+k/5;
        if (k==Slots/2) {
            assert(j.sizes[5]==Slots);
            pid_t pid=fork();
            assert(pid>=0);
            if (!pid) {
                MMFault="compact-synced";
                MMJournalCheck(&j,0);
                _exit(1);
            }
            int status;
            assert(waitpid(pid,&status,0)==pid && WIFEXITED(status) && WEXITSTATUS(status)==86);
            restart(&j,root);
        }
        assert(MMJournalCheck(&j,0));
        MMReceipt *r=MMLatest(&j,live[i].rid);
        assert(r && r->stage==MMDone && r->canRestore);
        MMReceipt undo=*r;
        undo.canRestore=false;
        strcpy(undo.mode,"undo");
        assert(MMRecord(&j,&undo,MMRestoring,"restoring"));
        assert(MMRecord(&j,&undo,MMRestored,"restored"));
        assert(j.serial==Returns+2*(k+1));
        if (!(k%Slots)) restart(&j,root);
        for (unsigned n=0;n<Returns;n++) {
            unsigned id=n%5*Slots+n/5;
            MMReceipt *last=MMLatest(&j,live[id].rid);
            if (n>k) assert(last && last->canRestore);
            else assert(!last || (last->stage==MMRestored && !last->canRestore));
        }
    }
    restart(&j,root);
    assert(MMJournalCheck(&j,6));
    for (unsigned i=0;i<Returns;i++) {
        MMReceipt *last=MMLatest(&j,live[i].rid);
        assert(!last || !last->canRestore);
    }
    printf("  %u refused, %u restored with %u closing slots, serial %llu\n",64,Returns,Slots,j.serial);
    close(j.dir);
    free(j.records);
    close(root);
}
