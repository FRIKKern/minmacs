#include "Actor/MMActor.h"
#include <assert.h>

// No production Trash or migration adapter is reachable from put-back.
bool MMTrash(MMActor *a,const char *path,char result[PATH_MAX]) {
    (void)a; (void)path; (void)result; abort();
}
bool MMLegacyRestore(MMActor *a,MMReceipt *r) { (void)a; (void)r; abort(); }

bool MMLegacyInterrupted(MMActor *a,MMReceipt *r) { (void)a; (void)r; abort(); }

int main(int argc,char **argv) {
    assert(argc==2);
    for (unsigned k=0;k<18;k++) {
        unsigned i=k%9;
        MMActor a={.host="fixture"};
        assert(snprintf(a.root,PATH_MAX,"%s/%u",argv[1],k)<PATH_MAX);
        assert(!mkdir(a.root,0700));
        int root=open(a.root,O_DIRECTORY);
        assert(root>=0 && !mkdirat(root,"v2",0700) && MMActorOpen(&a));
        a.returns=MMPrivateDir(a.dir,"returns",true);
        int q=MMPrivateDir(a.homeFD,".minmacs-quarantine",true),dest=MMPrivateDir(root,"dest",true);
        if (k>=9) {
            close(q);
            int mount=MMPrivateDir(root,"mount",true);
            int base=MMPrivateDir(mount,".minmacs-quarantine",true);
            char uid[32];
            snprintf(uid,sizeof uid,"%u",getuid());
            q=MMPrivateDir(base,uid,true);
            close(base);
            a.volumes=1;
            a.extra[0].fd=mount;
            a.extra[0].dev=a.dev;
        }
        assert(a.returns>=0 && q>=0 && dest>=0 && MMJournalOpen(&a.journal,a.dir));
        MMReceipt r={.rid="item",.host="fixture"};
        MMManifest m={.rid="item",.host="fixture",.dev=(uint32_t)a.dev};
        assert(snprintf(m.path,PATH_MAX,"%s/dest/file",a.root)<PATH_MAX);
        assert(MMWriteNew(dest,"file","payload",7));
        char leaf[NAME_MAX+1],path[PATH_MAX];
        assert(MMRemovalWallWhyNot(&a,a.home,leaf)<0);
        assert(snprintf(path,PATH_MAX,"%s/dest",a.home)<PATH_MAX);
        assert(MMRemovalWallWhyNot(&a,path,leaf)<0);
        assert(!linkat(dest,"file",dest,"other",0));
        assert(MMRemovalWallWhyNot(&a,m.path,leaf)<0);
        assert(!unlinkat(dest,"other",0));
        assert(!symlinkat("file",dest,"link"));
        assert(snprintf(path,PATH_MAX,"%s/dest/link",a.home)<PATH_MAX);
        assert(MMRemovalWallWhyNot(&a,path,leaf)<0);
        assert(snprintf(path,PATH_MAX,"%s/v2/core.lock",a.home)<PATH_MAX);
        assert(MMRemovalWallWhyNot(&a,path,leaf)<0);
        struct stat st;
        assert(!fstat(dest,&st));
        m.parent=st.st_ino;
        assert(!fstatat(dest,"file",&st,AT_SYMLINK_NOFOLLOW));
        m.ino=st.st_ino+(i==4);
        assert(MMDigest(dest,"file",m.digest,&m.files,&m.bytes,false));
        int dir=MMPrivateDir(a.returns,r.rid,true);
        assert(dir>=0 && MMWriteNew(dir,"manifest",&m,sizeof m));
        MMHash(&m,sizeof m,r.manifest);
        if (i!=3) assert(MMRecord(&a.journal,&r,i==0 ? MMPrepared : i==2 ? MMCommitting : MMIsolated,"boundary"));
        assert(!renameatx_np(dest,"file",q,r.rid,RENAME_EXCL));
        if (i==8) assert(!unlinkat(dir,"manifest",0));
        if (i==5) a.stop=true;
        if (i==6) assert(MMWriteNew(dest,"file","occupied",8));
        if (i==7) a.journal.blocked=true;
        assert(MMReconcile(&a)==(i<2));
        assert(MMAbsent(q,r.rid)==(i<2));
        char bytes[16];
        if (i<2 || i==6) {
            assert(MMRead(dest,"file",bytes,sizeof bytes));
            assert(!strcmp(bytes,i==6 ? "occupied" : "payload"));
        } else assert(MMAbsent(dest,"file"));
        if (a.volumes) close(a.extra[0].fd);
        free(a.journal.records);
        close(dir); close(q); close(dest); close(root); close(a.journal.dir);
        close(a.dir); close(a.returns); close(a.homeFD); close(a.supportFD); close(a.lock);
    }
}
