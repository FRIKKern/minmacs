#include "MMActor.h"
#include <sys/event.h>
#include <sys/sysctl.h>

bool MMStudioStop(const MMActor *a) {
#ifdef MM_TEST_MODE
    if (a->stop) return true;
#else
    char host[256],model[128];
    size_t n=sizeof model;
    if (gethostname(host,sizeof host) || strcasestr(host,"studio") ||
        sysctlbyname("hw.model",model,&n,NULL,0)) return true;
    const char *models[]={"Mac13,1","Mac13,2","Mac14,13","Mac14,14","Mac15,14","Mac16,9"};
    for (unsigned i=0; i<sizeof models/sizeof *models; i++) if (!strcmp(model,models[i])) return true;
#endif
    return (a->dir>=0 && !MMAbsent(a->dir,"DELETE_STOP")) || !MMAbsent(a->supportFD,"DELETE_STOP");
}

void MMEndFacts(MMActFacts *f) {
    for (unsigned i=0; i<3; i++) {
        if (f->watches[i]>=0) close(f->watches[i]);
        f->watches[i]=-1;
    }
    if (f->queue>=0) close(f->queue);
    f->queue=-1;
}

bool MMUnchanged(MMActFacts *f) {
    struct kevent event;
    struct timespec zero={0};
    // Darwin emits NOTE_ATTRIB for reads of the Git administration
    // files. Compare identity and metadata explicitly, ignoring atime.
    for (unsigned i=0;i<3;i++) {
        struct stat st,*before=f->watched+i;
        if (fstat(f->watches[i],&st) || st.st_ino!=before->st_ino || st.st_dev!=before->st_dev ||
            st.st_mode!=before->st_mode || st.st_size!=before->st_size ||
            memcmp(&st.st_mtimespec,&before->st_mtimespec,sizeof st.st_mtimespec)) return false;
    }
    return kevent(f->queue,NULL,0,&event,1,&zero)==0;
}

static bool watchTree(MMActFacts *f, int tree, int admin) {
    f->queue=kqueue();
    if (f->queue<0 || fcntl(f->queue,F_SETFD,FD_CLOEXEC)) return false;
    const char *names[]={".","HEAD","index"};
    for (unsigned i=0; i<3; i++) {
        int fd=openat(i ? admin : tree,names[i],O_EVTONLY|O_CLOEXEC|O_NOFOLLOW);
        f->watches[i]=fd;
        struct kevent event;
        EV_SET(&event,fd,EVFILT_VNODE,EV_ADD|EV_CLEAR,
            NOTE_WRITE|NOTE_DELETE|NOTE_RENAME|NOTE_REVOKE|NOTE_EXTEND,0,NULL);
        if (fd<0 || fstat(fd,f->watched+i) || kevent(f->queue,&event,1,NULL,0,NULL)) return false;
    }
    return true;
}

bool MMRecheckTree(MMActor *a,const MMTarget *t,MMActFacts *f,const MMGitProof *original) {
    memset(f,0,sizeof *f);
    f->queue=-1;
    for (unsigned i=0; i<3; i++) f->watches[i]=-1;
    if (MMStudioStop(a) || t->row.expires<=(uint64_t)time(NULL)) return true;
    MMProbe *p=&f->probe;
    p->dev=a->dev; p->homeFD=a->homeFD; p->supportFD=a->supportFD;
    p->removed=a->removed;
    p->removedCount=a->removedCount;
    p->foreground=true; p->outputTargets=true;
    strcpy(p->home,a->home);
    strcpy(p->support,a->root);
    strcpy(p->host,a->host);
    if (!MMExecutable(p->registry,"probe-registry") || !MMGitBinary(p)) return true;
    char path[PATH_MAX],admin[PATH_MAX],common[PATH_MAX],id[65];
    strcpy(path,t->path);
    if (!MMHomePath(p,path)) return true;
    const char *relative=path+strlen(p->home)+1;
    if (strncmp(relative,"pilot-worktrees/",16) && strncmp(relative,".t3/worktrees/",14)) return true;
    if (*t->row.rid) {
        char *leaf=strrchr(path,'/');
        if (!leaf) return true;
        *leaf++=0;
        char key[PATH_MAX+65];
        int n=snprintf(key,sizeof key,"%s/%s",t->row.rid,leaf);
        MMHash(key,n,id);
        if (strncmp(id,t->row.id,32)) return true;
    }
    MMHash(path,strlen(path),id);
    id[32]=0;
    if (strcmp(id,*t->row.rid ? t->row.rid : t->row.id)) return true;
    int tree=MMStartupDir(path), git=MMStartupDir(t->admin);
    struct stat st;
    bool ok=tree>=0 && git>=0 && !fstat(tree,&st) && st.st_dev==a->dev &&
        MMGitPathsForTree(p,tree,admin,common) && !strcmp(admin,t->admin) &&
        !strcmp(common,t->common) && watchTree(f,tree,git);
    if (git>=0) close(git);
    if (ok) {
        MMRow *r=MMAdd(p,"trees",id,t->row.owner);
        r->dev=(uint32_t)st.st_dev; r->ino=st.st_ino;
        MMGitCheck(p,r,tree,path);
    }
    if (tree>=0) close(tree);
    for (unsigned i=0; i<p->reply.count; i++) {
        MMRow *r=p->reply.rows+i;
        if (strcmp(r->id,t->row.id) || strcmp(r->grade,t->row.grade) ||
            r->dev!=t->row.dev || r->ino!=t->row.ino || r->expires!=t->row.expires ||
            p->reply.partial || !MMUnchanged(f)) continue;
        if (original) {
            // The root timestamp and size changed when we removed the approved output.
            // The caller independently checks every remaining inventory entry.
            return *t->row.rid || *p->outputDir || strcmp(r->grade,"P") ||
                memcmp(&p->proof,original,sizeof *original);
        }
        if (!strcmp(r->fingerprint,t->row.fingerprint) && r->bytes==t->row.bytes) return false;
    }
    return true;
}

bool MMMustKeep(MMActor *a,const MMTarget *t,MMActFacts *f) {
    return MMRecheckTree(a,t,f,NULL);
}
