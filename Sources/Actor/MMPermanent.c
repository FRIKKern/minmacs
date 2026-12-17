#include "MMActor.h"
#include <sys/file.h>
#ifdef MM_TEST_MODE
#include <sys/resource.h>
#include <signal.h>
#endif

bool MMCurrent(MMActor *a,const MMTarget *t,uint64_t expires) {
    // A fresh pulse may outlive the daemon. Its actor must stop with it.
    return getppid()>1 && !a->journal.blocked && !MMStudioStop(a) && MMNow()<expires &&
        t->row.expires>(uint64_t)time(NULL) &&
        MMPulseReadFile(a->dir,a->host,time(NULL),&a->approvalPulse)==MMFreshPulse &&
        !strcmp(a->approvalPulse.run,a->run);
}

bool MMReservation(MMActor *a,const char *id,const char *owner,const char *release) {
    char file[64],buf[4096],hash[65];
    int releases=MMDir(a->dir,"releases",a->dev),owners=MMDir(a->dir,"owners",a->dev);
    snprintf(file,sizeof file,"%s.json",id);
    bool ok=MMRead(owners,file,buf,sizeof buf);
    if (ok) {
        MMHash(buf,strlen(buf),hash);
        ok=!strcmp(hash,owner) && MMRead(releases,file,buf,sizeof buf);
    }
    if (ok) {
        MMHash(buf,strlen(buf),hash);
        snprintf(file,sizeof file,"%s.lock",id);
        ok=!strcmp(hash,release) && MMAbsent(releases,file);
    }
    if (releases>=0) close(releases);
    if (owners>=0) close(owners);
    return ok;
}

typedef struct {
    MMActor *actor;
    MMReceipt *receipt;
} Observation;

static void overtime(void *context) {
    Observation *o=context;
    MMReceipt *r=o->receipt;
    if (!MMRecord(&o->actor->journal,r,MMUnknown,"git_overtime")) {
        o->actor->journal.blocked=true;
        r->stage=MMUnknown;
        strcpy(r->reason,"git_overtime");
    }
    if (o->actor->publish) o->actor->publish(r);
#ifdef MM_TEST_MODE
    // Only the fixture actor signals itself, after the child has entered
    // the barrier. The driver never needs to signal a pid read from disk.
    if (MMFault && !strcmp(MMFault,"orphan-git")) {
        for (int i=0;i<500 && MMAbsent(o->actor->dir,"git-pid");i++) usleep(10000);
        if (MMAbsent(o->actor->dir,"git-pid") || !MMWriteNew(o->actor->dir,"fault-hit",MMFault,strlen(MMFault))) abort();
        raise(SIGKILL);
    }
#endif
}

// Only the live, approved path supplies an observation. Recovery can
// query refs and registrations but never enters the removal path.
static bool git(MMProbe *p,const MMTarget *t,Observation *o,uint64_t expires) {
    char buf[4096],commit[PATH_MAX+16];
    snprintf(commit,sizeof commit,"%s^{commit}",p->proof.branch);
    char *args[]={p->git,"--no-optional-locks","-c","core.fsmonitor=false","-c","core.untrackedCache=false",
        "-c","gc.auto=0","-c","core.hooksPath=/dev/null","-c","protocol.allow=never","--no-replace-objects",
        "--git-dir",(char *)t->common,o ? "worktree" : "rev-parse",o ? "remove" : "--verify",
        o ? "--" : commit,o ? (char *)t->path : NULL,NULL};
    if (!MMGitIdentity(p)) return false;
    if (o) {
        uint64_t deadline=expires*1000000000ULL;
#ifdef MM_TEST_MODE
        if (MMFault && (!strcmp(MMFault,"slow-git") || !strcmp(MMFault,"orphan-git"))) {
            char helper[PATH_MAX];
            if (!MMExecutable(helper,"slow-git")) return false;
            char *slow[sizeof args/sizeof *args+1];
            slow[0]=helper;
            memcpy(slow+1,args,sizeof args);
            return MMRunObserved(slow,o->actor->lock,o->actor->repo,
                clock_gettime_nsec_np(CLOCK_MONOTONIC)+300000000,overtime,o);
        }
#endif
        return MMRunObserved(args,o->actor->lock,o->actor->repo,deadline,overtime,o);
    }
    if (MMRun(args,buf,sizeof buf)<0) return false;
    buf[strcspn(buf,"\n")]=0;
    return !strcmp(buf,p->proof.head);
}

static bool pinned(int fd,const char *path) {
    char actual[PATH_MAX];
    struct stat a,b;
    return !fcntl(fd,F_GETPATH,actual) && !strcmp(actual,path) && !fstat(fd,&a) &&
        !lstat(path,&b) && a.st_ino==b.st_ino && a.st_dev==b.st_dev;
}

static bool metadata(MMProbe *p,const MMTarget *t,int common,int registrations) {
    char path[PATH_MAX],hash[65];
    return MMGitMetadata(p,common,NULL,hash,NULL) && !strcmp(hash,p->proof.metadata) &&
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
    part.serial=part.stage=0;
    part.kind=0;
    char key[65],hash[65];
    int n=snprintf(key,sizeof key,"%s%s",r->rid,child.row.id);
    if (n!=64) return false;
    MMHash(key,n,hash);
    memset(part.rid,0,sizeof part.rid);
    strlcpy(part.rid,hash,33);
    bool ok=MMRunAction(a,&child,&part,expires);
    if (a->publish && part.stage) a->publish(&part);
    return ok;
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
        if (!MMRecord(&a->journal,r,MMPrepared,"nested")) goto end;
        if (!output(a,t,r,expires,f)) { why="output_refused"; goto end; }
        MMCrash("nested-done");
        changed=true;
    }
    MMEndFacts(f);
    if (MMRecheckTree(a,t,f,*skip ? &proof : NULL) || *f->probe.outputDir ||
        !MMFreeBytes(parent,&r->beforeBytes)) goto end;
    if ((!*skip && !MMRecord(&a->journal,r,MMPrepared,"prepared")) ||
        !MMSaveWorktree(a,t,r,&proof,parent,leaf,admin) ||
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
    if (MMFault && !strcmp(MMFault,"watch-event")) {
        int fd=MMStartupDir(t->path);
        if (fd<0 || !MMWriteNew(fd,"transient","",0) || unlinkat(fd,"transient",0)) abort();
        // Restore stat values so the veto must come from EVFILT_VNODE.
        struct timespec times[2]={f->watched[0].st_atimespec,f->watched[0].st_mtimespec};
        if (futimens(fd,times)) abort();
        close(fd);
    }
    if (MMFault && !strcmp(MMFault,"lost-watch")) { close(f->queue); f->queue=-1; }
#endif
    why="active";
    if (!MMActivity(a->home,&row,1,&occupied) || occupied) goto end;
    why="late_change";
    if (!pinned(repo,t->common) || !pinned(f->watches[0],t->path) ||
        !metadata(&f->probe,t,repo,registrations) || !git(&f->probe,t,NULL,expires) ||
        !MMInventoryHash(parent,leaf,*skip ? skip : NULL,digest) || strcmp(fingerprint,digest) ||
        (*skip && !MMAbsent(f->watches[0],skip)) ||
        !MMReservation(a,row->id,proof.owner,proof.release) || !MMCurrent(a,t,expires) ||
        fstatat(parent,leaf,&st,AT_SYMLINK_NOFOLLOW) || st.st_ino!=row->ino ||
        (uint32_t)st.st_dev!=row->dev || !MMUnchanged(f)) goto end;
    started=true;
    MMCrash("p1-before");
    Observation observation={a,r};
    bool removed=git(&f->probe,t,&observation,expires);
    MMCrash("p1-after");
#ifdef MM_TEST_MODE
    if (MMFault && !strcmp(MMFault,"post-reservation")) {
        char name[48];
        snprintf(name,sizeof name,"%s.lock",row->id);
        int releases=MMDir(a->dir,"releases",a->dev);
        if (releases<0 || !MMWriteNew(releases,name,"",0)) abort();
        close(releases);
    }
#endif
    bool synced=MMSyncDir(parent) && MMSyncDir(registrations) && MMSyncDir(repo);
    ok=removed && synced && MMAbsent(parent,leaf) && MMAbsent(registrations,admin) &&
        lstat(t->path,&st)<0 && errno==ENOENT && MMFreeBytes(parent,&r->afterBytes) &&
        MMReservation(a,row->id,proof.owner,proof.release) && row->expires>(uint64_t)time(NULL) &&
        git(&f->probe,t,NULL,expires) && !MMStudioStop(a);
end:
    close(registrations);
    if (started && r->stage==MMUnknown) {
        if (!a->journal.blocked && MMRecoverWorktree(a,r)) return r->stage==MMDone;
        ok=false;
    }
    if (started && !ok) {
        MMRecord(&a->journal,r,MMUnknown,"reconcile_blocked");
        a->journal.blocked=true;
        return false;
    }
    if (!ok) {
        if (MMRecord(&a->journal,r,changed ? MMPartial : MMFailed,why)) MMForgetWorktree(a,r);
        return false;
    }
    if (!MMRecord(&a->journal,r,MMDone,"deleted")) return false;
    MMForgetWorktree(a,r);
    return true;
}

static bool MMRemovalDecide(const MMTarget *t,const MMReceipt *r) {
    return r->permanentConsent==1 && !r->canRestore && !strcmp(r->mode,"permanent") &&
        strlen(r->planHash)==64 && !strcmp(t->row.grade,"P") && !strcmp(t->row.reason,"verified");
}

bool MMRepositoryBind(MMActor *a,const char *common,MMRepository *binding) {
    struct stat st;
    if (!pinned(a->repo,common) || fstat(a->repo,&st) || st.st_uid!=getuid()) return false;
    strcpy(binding->common,common);
    binding->dev=(uint32_t)st.st_dev;
    binding->ino=st.st_ino;
    return true;
}

// The host lock covers the actor lifetime. A nested operation borrows the
// worker's open file description and must prove it names the same directory.
bool MMRepositoryLock(MMActor *a,const MMRepository *binding) {
    if (binding->common[PATH_MAX-1] || !binding->ino) return false;
    bool inherited=a->repo>=0;
    if (!inherited) {
        a->repo=MMStartupDir(binding->common);
        if (a->repo<0) return false;
        if (flock(a->repo,LOCK_EX|LOCK_NB)) { MMRepositoryUnlock(a); return false; }
    }
    MMRepository live;
    if (MMRepositoryBind(a,binding->common,&live) && live.dev==binding->dev &&
        live.ino==binding->ino) return true;
    if (!inherited) MMRepositoryUnlock(a);
    return false;
}

void MMRepositoryUnlock(MMActor *a) {
    close(a->repo);
    a->repo=-1;
}

bool MMRemovalApply(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                    MMActFacts *f,int parent,const char *leaf) {
    if (!MMRemovalDecide(t,r) || !MMCurrent(a,t,expires)) return false;
    bool inherited=a->repo>=0;
    if (!inherited) {
        a->repo=MMStartupDir(t->common);
        if (a->repo<0) return false;
        if (flock(a->repo,LOCK_EX|LOCK_NB)) {
            MMRepositoryUnlock(a);
            MMRecord(&a->journal,r,MMFailed,"repository_busy");
            return false;
        }
    }
    bool ok=pinned(a->repo,t->common) && (*t->row.rid ?
        MMQuarantine(a,t,r,expires,f,parent,leaf) :
        worktree(a,t,r,expires,f,parent,leaf,a->repo));
    if (!inherited && !a->journal.blocked) MMRepositoryUnlock(a);
    return ok;
}
