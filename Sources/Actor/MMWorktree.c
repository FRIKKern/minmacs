#include "MMActor.h"

// The journal's manifest digest binds all fields, including the precise
// registration (which need not have the checkout's basename).
typedef struct {
    MMRepository repo;
    char rid[65], path[PATH_MAX], registration[NAME_MAX+1], inventoryHash[65];
    char branch[PATH_MAX], head[65], owner[65], release[65], shared[65], metadata[65];
    uint64_t dev, ino, parent;
    uint32_t permanentConsent;
} Worktree;

static bool filename(const MMReceipt *r,char name[64]) {
    if (strlen(r->rid)!=32 || strspn(r->rid,"0123456789abcdef")!=32) return false;
    snprintf(name,64,"%s.p1.manifest",r->rid);
    return true;
}

void MMForgetWorktree(MMActor *a,const MMReceipt *r) {
    char name[64];
    int dir=a->journal.dir;
    if (filename(r,name) && MMPrivateFile(dir,name,S_IFREG,false) && !unlinkat(dir,name,0))
        MMSyncDir(dir);
}

bool MMSaveWorktree(MMActor *a,const MMTarget *t,MMReceipt *r,const MMGitProof *proof,
                    int parent,const char *leaf,const char *registration) {
    Worktree m={.dev=t->row.dev,.ino=t->row.ino,.permanentConsent=r->permanentConsent};
    struct stat st;
    char name[64];
    if (!filename(r,name) || !MMRepositoryBind(a,t->common,&m.repo) || fstat(parent,&st) ||
        !MMInventoryHash(parent,leaf,NULL,m.inventoryHash)) return false;
    strcpy(m.shared,proof->afterRemoval);
    m.parent=st.st_ino;
    strcpy(m.rid,r->rid);
    strcpy(m.path,t->path);
    strcpy(m.registration,registration);
    strcpy(m.branch,proof->branch);
    strcpy(m.head,proof->head);
    strcpy(m.owner,proof->owner);
    strcpy(m.release,proof->release);
    strcpy(m.metadata,proof->metadata);
    MMHash(&m,sizeof m,r->manifest);
    return MMWriteNew(a->journal.dir,name,&m,sizeof m) && MMFullSyncFile(a->journal.dir);
}

static bool load(MMActor *a,const MMReceipt *r,Worktree *m) {
    char name[64],hash[65];
    if (!filename(r,name) || r->permanentConsent!=1 || r->canRestore || r->kind!='W' ||
        strcmp(r->mode,"permanent") || strcmp(r->host,a->host) || strlen(r->planHash)!=64) return false;
    int fd=MMOpenFile(a->journal.dir,name,O_RDONLY);
    if (fd<0) return false;
    struct stat st;
    bool ok=!fstat(fd,&st) && st.st_size==sizeof *m && read(fd,m,sizeof *m)==sizeof *m;
    close(fd);
    if (!ok) return false;
    MMHash(m,sizeof *m,hash);
    return !strcmp(hash,r->manifest) && !memcmp(m->rid,r->rid,sizeof m->rid) &&
        m->permanentConsent==1 && !m->path[PATH_MAX-1] && !m->registration[NAME_MAX] &&
        *m->registration && !strchr(m->registration,'/') && !m->branch[PATH_MAX-1] &&
        !strncmp(m->branch,"refs/heads/",11) && !m->head[64] && !m->owner[64] &&
        !m->release[64] && !m->shared[64] && !m->metadata[64] && m->dev==(uint32_t)a->dev;
}

bool MMWorktreeWitness(MMActor *a,const MMReceipt *r) {
    Worktree m;
    return (r->stage==MMCommitting || r->stage==MMUnknown || r->stage==MMDone ||
            r->stage==MMFailed || r->stage==MMPartial) && load(a,r,&m);
}

static bool registered(MMProbe *p,Worktree *m,bool absent) {
    char data[131072],commit[PATH_MAX+16];
    snprintf(commit,sizeof commit,"%s^{commit}",m->branch);
    char *args[]={p->git,"--no-optional-locks","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
        "-c","protocol.allow=never","--no-replace-objects","--git-dir",m->repo.common,
        NULL,NULL,NULL,NULL,NULL};
    char **verb=args;
    while (*verb) verb++;
    verb[0]="rev-parse"; verb[1]="--verify"; verb[2]=commit;
    if (!MMGitIdentity(p) || MMRun(args,data,sizeof data)<=0) return false;
    data[strcspn(data,"\n")]=0;
    if (strcmp(data,m->head) || !MMGitIdentity(p)) return false;
    verb[0]="worktree"; verb[1]="list"; verb[2]="--porcelain"; verb[3]="-z";
    int n=MMRun(args,data,sizeof data);
    if (n<2 || data[n-1] || data[n-2] || strncmp(data,"worktree ",9)) return false;
    bool here=false,found=false,branch=false,head=false;
    for (char *s=data;s<data+n;s+=strlen(s)+1) {
        if (!strncmp(s,"worktree ",9)) {
            here=!strcmp(s+9,m->path);
            if (here && (found || absent || s==data)) return false;
            found|=here;
        } else if (!strncmp(s,"branch ",7)) {
            bool expected=!strcmp(s+7,m->branch);
            if (expected!=here) return false;
            if (here) branch=true;
        } else if (here && !strncmp(s,"HEAD ",5)) head=!strcmp(s+5,m->head);
        else if (here && *s) return false;
    }
    return absent ? !found : found && branch && head;
}

static bool inspect(MMActor *a,Worktree *m,int parent,const char *leaf,bool absent) {
    MMProbe p={.dev=a->dev,.homeFD=a->homeFD};
    strcpy(p.home,a->home);
    char digest[65],admin[PATH_MAX],common[PATH_MAX],expected[PATH_MAX];
    struct stat st;
    if (fstat(parent,&st) || st.st_ino!=m->parent ||
        !MMGitMetadata(&p,a->repo,NULL,digest,NULL) || strcmp(digest,absent ? m->shared : m->metadata) ||
        !MMGitRecoverySafe(&p,a->repo) || !MMGitBinary(&p)) return false;
    if (absent) {
        int registrations=MMDir(a->repo,"worktrees",a->dev);
        if (registrations<0) {
            if (!MMAbsent(a->repo,"worktrees")) return false;
        } else {
            bool gone=MMAbsent(registrations,m->registration) && MMSyncDir(registrations);
            close(registrations);
            if (!gone) return false;
        }
        if (!MMSyncDir(a->repo) || !MMSyncDir(parent)) return false;
    } else {
        int tree=MMDir(parent,leaf,a->dev);
        if (tree<0) return false;
        bool intact=!fstat(tree,&st) && st.st_ino==m->ino && (uint32_t)st.st_dev==m->dev &&
            MMGitPathsForTree(&p,tree,admin,common) && !strcmp(common,m->repo.common) &&
            snprintf(expected,sizeof expected,"%s/worktrees/%s",common,m->registration)<PATH_MAX &&
            !strcmp(admin,expected);
        close(tree);
        if (!intact) return false;
    }
    if (!registered(&p,m,absent) || !MMRepositoryLock(a,&m->repo)) return false;
    if (!absent) return MMInventoryHash(parent,leaf,NULL,digest) && !strcmp(digest,m->inventoryHash);
    MMHash(m->path,strlen(m->path),digest);
    digest[32]=0;
    // No new removal is authorized here. A later wall-clock expiry alone
    // cannot invalidate evidence of an already completed operation.
    return MMReservation(a,digest,m->owner,m->release) && MMAbsent(parent,leaf) &&
        lstat(m->path,&st)<0 && errno==ENOENT;
}

bool MMRecoverWorktree(MMActor *a,MMReceipt *r) {
    Worktree m;
    bool inherited=a->repo>=0;
    if (MMStudioStop(a) || !load(a,r,&m) || !MMRepositoryLock(a,&m.repo)) return false;
    char leaf[NAME_MAX+1];
    int parent=MMRemovalWallWhyNot(a,m.path,leaf);
    bool absent=parent>=0 && MMAbsent(parent,leaf);
    bool ok=parent>=0 && inspect(a,&m,parent,leaf,absent) && !MMStudioStop(a) &&
        MMFreeBytes(parent,&r->afterBytes) &&
        MMRecord(&a->journal,r,absent ? MMDone : MMFailed,absent ? "deleted" : "interrupted");
    if (ok) MMForgetWorktree(a,r);
    if (parent>=0) close(parent);
    if (!inherited) MMRepositoryUnlock(a);
    return ok;
}
