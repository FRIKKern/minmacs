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
    // Only migrate may continue an unsealed inventory. A daemon restart
    // must never turn a prepared migration receipt into a failed action.
    bool inventory=!MMAbsent(a->dir,MMPlanName) || !MMAbsent(a->dir,"migrate-plan.json");
    if (!a->migrating && inventory && MMAbsent(a->dir,"migration.done")) ok=false;
    int fd;
#ifdef MM_TEST_MODE
    if (a->quarantine) fd=MMStartupDir(a->quarantine);
    else
#endif
    fd=MMPrivateDir(a->homeFD,".minmacs-quarantine",false);
    ok=reconcileVolume(a,fd,ok);
    for (unsigned i=0;i<a->volumes;i++) {
        char name[64];
        snprintf(name,sizeof name,"%u",getuid());
        int base=openat(a->extra[i].fd,".minmacs-quarantine",O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        fd=-1;
        if (base>=0) {
            struct stat st;
            if (fstat(base,&st) || st.st_dev!=a->extra[i].dev ||
                (st.st_uid!=0 && st.st_uid!=getuid()) || (st.st_mode&022)) ok=false;
            else fd=MMPrivateDir(base,name,false);
            int saved=errno;
            close(base);
            errno=saved;
        }
        ok=reconcileVolume(a,fd,ok);
    }
    for (unsigned i=0;ok && i<a->journal.count;i++) {
        MMReceipt r=a->journal.records[i];
        if (MMLatest(&a->journal,r.rid)->serial!=r.serial) continue;
        if (a->migrating && inventory && !strcmp(r.mode,"migration")) continue;
        if (r.stage==MMCommitting || r.stage==MMRestoring) ok=MMInterrupted(a,&r);
        if (r.stage==MMUnknown || r.stage==MMPartial) ok=false;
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
