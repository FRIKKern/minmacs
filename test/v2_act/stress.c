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

int main(int argc,char **argv) {
    assert(argc==2 && MMStartupVolumes());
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
