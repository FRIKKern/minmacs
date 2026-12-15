#include "MMActor.h"
#include <dirent.h>

// List even when the journal is unavailable. A remnant with no
// matching record is never interpreted as permission to clean up.
static bool reconcileVolume(MMActor *a,int fd,bool ok) {
    if (fd<0 && errno!=ENOENT) return false;
    if (fd>=0) {
        DIR *dir=fdopendir(fd);
        if (!dir) { close(fd); return false; }
        for (;;) {
            errno=0;
            struct dirent *e=readdir(dir);
            if (!e) { if (errno) ok=false; break; }
            if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
            MMReceipt *r=ok ? MMLatest(&a->journal,e->d_name) : NULL;
            if (!r || (r->stage!=MMPrepared && r->stage!=MMIsolated)) { ok=false; continue; }
            MMReceipt record=*r;
            if (!MMRemovalPutBack(a,&record,fd,e->d_name)) ok=false;
        }
        closedir(dir);
    }
    return ok;
}

bool MMReconcile(MMActor *a) {
    bool ok=!a->journal.blocked && !MMStudioStop(a);
    int fd;
#ifdef MM_TEST_MODE
    if (a->quarantine) fd=MMStartupDir(a->quarantine);
    else
#endif
    fd=MMPrivateDir(a->dir,"quarantine",false);
    ok=reconcileVolume(a,fd,ok);
    for (unsigned i=0;i<a->volumes;i++) {
        char name[64];
        snprintf(name,sizeof name,".minmacs-quarantine-%u",getuid());
        fd=MMPrivateDir(a->extra[i].fd,name,false);
        ok=reconcileVolume(a,fd,ok);
    }
    for (unsigned i=0;ok && i<a->journal.count;i++) {
        MMReceipt r=a->journal.records[i];
        if (MMLatest(&a->journal,r.rid)->serial!=r.serial) continue;
        if (r.stage==MMCommitting || r.stage==MMUnknown || r.stage==MMPartial || r.stage==MMRestoring)
            ok=false;
        if (r.stage==MMPrepared || r.stage==MMIsolated) {
            if (r.stage==MMIsolated) {
                MMManifest m;
                char leaf[NAME_MAX+1];
                if (!MMReadManifest(a,&r,&m)) return false;
                int parent=MMRemovalWallWhyNot(a,m.path,leaf);
                struct stat st;
                ok=parent>=0 && !fstatat(parent,leaf,&st,AT_SYMLINK_NOFOLLOW) && st.st_ino==m.ino;
                if (parent>=0) close(parent);
            }
            if (ok) ok=MMRecord(&a->journal,&r,MMFailed,"interrupted");
        }
    }
    return ok;
}
