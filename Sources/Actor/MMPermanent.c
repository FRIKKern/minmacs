#include "MMActor.h"
#include <sys/file.h>
#ifdef MM_TEST_MODE
#include <sys/resource.h>
#endif

bool MMCurrent(MMActor *a,const MMTarget *t,uint64_t expires) {
    return !a->journal.blocked && !MMStudioStop(a) && MMNow()<expires &&
        t->row.expires>(uint64_t)time(NULL) &&
        MMPulseReadFile(a->dir,a->host,time(NULL),&a->approvalPulse)==MMFreshPulse &&
        !strcmp(a->approvalPulse.run,a->run);
}

static bool reservation(MMActor *a,const MMTarget *t,const MMGitProof *proof) {
    char file[64],buf[4096],hash[65];
    int releases=MMDir(a->dir,"releases",a->dev),owners=MMDir(a->dir,"owners",a->dev);
    snprintf(file,sizeof file,"%s.json",t->row.id);
    bool ok=MMRead(owners,file,buf,sizeof buf);
    if (ok) {
        MMHash(buf,strlen(buf),hash);
        ok=!strcmp(hash,proof->owner) && MMRead(releases,file,buf,sizeof buf);
    }
    if (ok) {
        MMHash(buf,strlen(buf),hash);
        snprintf(file,sizeof file,"%s.lock",t->row.id);
        ok=!strcmp(hash,proof->release) && MMAbsent(releases,file) && t->row.expires>(uint64_t)time(NULL);
    }
    if (releases>=0) close(releases);
    if (owners>=0) close(owners);
    return ok;
}

static bool git(MMProbe *p,const MMTarget *t,bool remove,uint64_t expires) {
    char buf[4096];
    char *args[]={p->git,"--no-optional-locks","-c","core.fsmonitor=false","-c","core.untrackedCache=false",
        "-c","gc.auto=0","-c","core.hooksPath=/dev/null","-c","protocol.allow=never","--no-replace-objects",
        "--git-dir",(char *)t->common,remove ? "worktree" : "rev-parse",remove ? "remove" : "--verify",
        remove ? "--" : p->proof.branch,remove ? (char *)t->path : NULL,NULL};
    if (!MMGitIdentity(p) || (remove && MMNow()>=expires) || MMRun(args,buf,sizeof buf)<0) return false;
    if (remove) return true;
    buf[strcspn(buf,"\n")]=0;
    return !strcmp(buf,p->proof.head);
}

static bool pinned(int fd,const char *path) {
    char actual[PATH_MAX];
    struct stat a,b;
    return !fcntl(fd,F_GETPATH,actual) && !strcmp(actual,path) && !fstat(fd,&a) &&
        !lstat(path,&b) && a.st_ino==b.st_ino && a.st_dev==b.st_dev;
}

static bool metadata(MMProbe *p,const MMTarget *t,int registrations) {
    char path[PATH_MAX],hash[65];
    int common=MMStartupDir(t->common);
    if (common<0) return false;
    MMRow row={.bytes=MMUnknownSize};
    MMMeasure(p,common,&row,hash);
    close(common);
    return row.bytes!=MMUnknownSize && !strcmp(hash,p->proof.metadata) &&
        snprintf(path,sizeof path,"%s/worktrees",t->common)<PATH_MAX && pinned(registrations,path);
}

// A producer's one verified output set is bound into the tree fingerprint.
// Give it an independent rid so a crash can finish only that operation.
static bool output(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,MMActFacts *f) {
    MMProbe *p=&f->probe;
    if (p->reply.count!=2 || strcmp(p->reply.rows[1].rid,t->row.id) ||
        strcmp(p->reply.rows[1].grade,"P")) return false;
    MMTarget child=*t;
    child.row=p->reply.rows[1];
    if (snprintf(child.path,PATH_MAX,"%s/%s",t->path,p->outputDir)>=PATH_MAX) return false;
    MMReceipt part=*r;
    char key[65],hash[65];
    int n=snprintf(key,sizeof key,"%s%s",r->rid,child.row.id);
    if (n!=64) return false;
    MMHash(key,n,hash);
    memset(part.rid,0,sizeof part.rid);
    strlcpy(part.rid,hash,33);
    return MMRunAction(a,&child,&part,expires);
}

static bool worktree(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                     MMActFacts *f,int parent,const char *leaf,int repo) {
    char fingerprint[65],skip[48],admin[NAME_MAX+1],digest[65];
    MMGitProof proof=f->probe.proof;
    strcpy(skip,f->probe.outputDir);
    int registrations=MMRemovalWallWhyNot(a,t->admin,admin);
    if (registrations<0) return false;
    struct stat st;
    const MMRow *row=&t->row;
    bool ok=false,started=false,changed=false,occupied=false;
    const char *why="identity_changed";
    r->kind='W';
    if (!MMInventoryHash(parent,leaf,*skip ? skip : NULL,fingerprint) ||
        !MMCurrent(a,t,expires) || !MMUnchanged(f)) goto end;
    if (*skip) {
        // Close the first watch before starting the child's four-fd watch.
        MMEndFacts(f);
        if (!output(a,t,r,expires,f)) { why="output_refused"; goto end; }
        changed=true;
    }
    MMEndFacts(f);
    if (MMRecheckTree(a,t,f,*skip ? &proof : NULL) || *f->probe.outputDir ||
        !MMFreeBytes(parent,&r->beforeBytes)) goto end;
    strcpy(r->manifest,fingerprint);
    if (!MMRecord(&a->journal,r,MMPrepared,"prepared") ||
        !MMRecord(&a->journal,r,MMCommitting,"committing")) goto end;
#ifdef MM_TEST_MODE
    if (MMFault && !strcmp(MMFault,"check-watch")) {
        struct rlimit limit;
        if (getrlimit(RLIMIT_NOFILE,&limit) || limit.rlim_cur!=256 || f->queue<0) abort();
        for (unsigned i=0;i<3;i++) {
            if (f->watches[i]<0 || f->watches[i]==f->queue) abort();
            for (unsigned j=0;j<i;j++) if (f->watches[i]==f->watches[j]) abort();
        }
        if (!MMWriteNew(a->dir,"watch-ok","4",1)) abort();
    }
    if (MMFault && !strcmp(MMFault,"late-env")) {
        int sub=MMDir(f->watches[0],"Sources",a->dev);
        if (sub<0 || !MMWriteNew(sub,".env","late",4)) abort();
        close(sub);
    }
    if (MMFault && !strcmp(MMFault,"lost-watch")) { close(f->queue); f->queue=-1; }
#endif
    why="active";
    if (!MMActivity(a->home,&row,1,&occupied) || occupied) goto end;
    why="late_change";
    if (!pinned(repo,t->common) || !pinned(f->watches[0],t->path) ||
        !metadata(&f->probe,t,registrations) || !git(&f->probe,t,false,expires) ||
        !MMInventoryHash(parent,leaf,*skip ? skip : NULL,digest) || strcmp(fingerprint,digest) ||
        (*skip && !MMAbsent(f->watches[0],skip)) ||
        !reservation(a,t,&proof) || !MMCurrent(a,t,expires) ||
        fstatat(parent,leaf,&st,AT_SYMLINK_NOFOLLOW) || st.st_ino!=row->ino ||
        (uint32_t)st.st_dev!=row->dev || !MMUnchanged(f)) goto end;
    started=true;
    // The actor build waits for Git even on overtime. Never signal the child.
    bool removed=git(&f->probe,t,true,expires);
    bool synced=MMSyncDir(parent) && MMSyncDir(registrations) && MMSyncDir(repo);
    ok=removed && synced && MMAbsent(parent,leaf) && MMAbsent(registrations,admin) &&
        lstat(t->path,&st)<0 && errno==ENOENT && MMFreeBytes(parent,&r->afterBytes) &&
        reservation(a,t,&proof) && git(&f->probe,t,false,expires) && MMNow()<expires;
end:
    close(registrations);
    if (started && !ok) {
        MMRecord(&a->journal,r,MMUnknown,"reconcile_blocked");
        a->journal.blocked=true;
        return false;
    }
    if (!ok) {
        MMRecord(&a->journal,r,changed ? MMPartial : MMFailed,why);
        return false;
    }
    return MMRecord(&a->journal,r,MMDone,"deleted");
}

static bool MMRemovalDecide(const MMTarget *t,const MMReceipt *r) {
    return r->permanentConsent==1 && !r->canRestore && !strcmp(r->mode,"permanent") &&
        strlen(r->planHash)==64 && !strcmp(t->row.grade,"P") && !strcmp(t->row.reason,"verified");
}

bool MMRemovalApply(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                    MMActFacts *f,int parent,const char *leaf) {
    if (!MMRemovalDecide(t,r) || !MMCurrent(a,t,expires)) return false;
    if (*t->row.rid) return MMQuarantine(a,t,r,expires,f,parent,leaf);
    int repo=MMStartupDir(t->common);
    if (repo<0) return false;
    bool ok=!flock(repo,LOCK_EX|LOCK_NB) && pinned(repo,t->common) &&
        worktree(a,t,r,expires,f,parent,leaf,repo);
    // Hold both locks on an uncertain Git outcome until the actor exits.
    if (!a->journal.blocked) close(repo);
    return ok;
}
