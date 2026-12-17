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
            if (r && r->stage==MMCommitting && !strcmp(r->mode,"permanent")) {
                MMReceipt copy=*r;
                ok=MMQuarantineRecover(a,&copy,fd);
                continue;
            }
            if (!r || (r->stage!=MMPrepared && r->stage!=MMIsolated)) { ok=false; continue; }
            MMReceipt record=*r;
            if (!MMRemovalPutBack(a,&record,fd,e->d_name)) ok=false;
        }
        closedir(dir);
    }
    return ok;
}

// Scan independently of the numbered segments. A prepared receipt alone
// has no manifest hash and cannot explain a surviving removal witness.
static bool worktreeWitnesses(MMActor *a) {
    int fd=openat(a->journal.dir,".",O_DIRECTORY|O_CLOEXEC);
    if (fd<0) return false;
    DIR *dir=fdopendir(fd);
    if (!dir) { close(fd); return false; }
    bool ok=true;
    for (;;) {
        errno=0;
        struct dirent *e=readdir(dir);
        if (!e) { if (errno) ok=false; break; }
        const char *name=e->d_name;
        size_t n=strlen(name),suffix=sizeof ".p1.manifest"-1;
        if (n<suffix || strcmp(name+n-suffix,".p1.manifest")) continue;
        char rid[33];
        strlcpy(rid,name,sizeof rid);
        MMReceipt *r=MMLatest(&a->journal,rid);
        if (n!=32+suffix || !r || !MMWorktreeWitness(a,r)) ok=false;
    }
    closedir(dir);
    return ok;
}

bool MMReconcile(MMActor *a) {
    bool ok=!a->journal.blocked && !MMStudioStop(a) && worktreeWitnesses(a);
    // Only migrate may continue an unsealed inventory. A daemon restart
    // must never turn a prepared migration receipt into a failed action.
    bool inventory=!MMAbsent(a->dir,MMPlanName) || !MMAbsent(a->dir,"migrate-plan.json");
    if (!a->migrating && inventory && MMAbsent(a->dir,"migration.done")) ok=false;
    int fd=MMQuarantineRoot(a,a->dev,false);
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
        // Aggregate rows own no payload. Close interrupted jobs only
        // after their individual targets have been reconciled.
        if (r.kind=='J') {
            if (r.canRestore || strcmp(r.rid,r.job) ||
                (r.stage!=MMPrepared && r.stage!=MMFailed && r.stage!=MMPartial && r.stage!=MMDone)) ok=false;
            continue;
        }
        if (!strcmp(r.mode,"permanent")) {
            if (r.kind=='Q' && (!strcmp(r.reason,"payload_absent") || !strcmp(r.reason,"original_intact"))) {
                // All enrolled roots were scanned. A crash after rmdir left
                // only the durable, verified terminal checkpoint.
                bool deleted=r.stage==MMCommitting;
                ok=r.permanentConsent==1 && !strcmp(r.host,a->host) &&
                    MMRecord(&a->journal,&r,deleted ? MMDone : MMRestored,deleted ? "deleted" : "put_back");
            } else if (r.kind=='W' && (r.stage==MMCommitting || r.stage==MMUnknown)) {
                ok=MMRecoverWorktree(a,&r);
            } else if (r.kind=='W' && r.stage==MMPrepared && !strcmp(r.reason,"nested")) {
                continue;
            } else if (r.stage==MMPrepared) {
                ok=MMRecord(&a->journal,&r,MMFailed,"interrupted");
                if (ok && r.kind=='W') MMForgetWorktree(a,&r);
            } else if (r.stage==MMCommitting || r.stage==MMIsolated || r.stage==MMUnknown) ok=false;
            continue;
        }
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
    for (unsigned i=0;ok && i<a->journal.count;i++) {
        MMReceipt r=a->journal.records[i];
        if (r.stage!=MMPrepared || MMLatest(&a->journal,r.rid)->serial!=r.serial ||
            (r.kind!='J' && (r.kind!='W' || strcmp(r.reason,"nested")))) continue;
        bool changed=false;
        for (unsigned k=i+1;k<a->journal.count;k++) {
            MMReceipt *part=a->journal.records+k;
            if (!strcmp(part->job,r.job) && part->stage==MMDone) changed=true;
        }
        ok=MMRecord(&a->journal,&r,changed ? MMPartial : MMFailed,"interrupted");
    }
    return ok;
}
