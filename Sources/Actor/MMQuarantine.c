#include "MMActor.h"
#include <dirent.h>
#include <sys/mount.h>

// Sorted preorder. Removing from the end leaves a prefix with the same
// parent indices. Only directories that lost children can have new mtimes.
typedef struct {
    uint64_t ino, size;
    struct timespec modified;
    uint32_t parent, mode;
    char name[NAME_MAX+1], digest[65];
} Item;

typedef struct {
    char rid[65], host[33], path[PATH_MAX], planHash[65], volume[37], inventory[65];
    MMRepository repo;
    uint64_t parent, q, dev;
    uint32_t count, permanentConsent;
    Item items[];
} Inventory;

enum { MaxItems=16384 };
static size_t length(unsigned count) { return sizeof(Inventory)+count*sizeof(Item); }

bool MMFreeBytes(int fd,uint64_t *bytes) {
    struct statfs fs;
    if (fstatfs(fd,&fs) || !fs.f_bsize || fs.f_bavail>UINT64_MAX/fs.f_bsize) return false;
    *bytes=(uint64_t)fs.f_bavail*fs.f_bsize;
    return true;
}

int MMQuarantineRoot(MMActor *a,dev_t dev,bool create) {
    if (dev==a->dev) {
#ifdef MM_TEST_MODE
        if (a->quarantine) {
            int fd=MMStartupDir(a->quarantine);
            struct stat st;
            if (fd<0) return -1;
            if (!fstat(fd,&st) && st.st_uid==getuid() && (st.st_mode&07777)==0700) return fd;
            close(fd);
            errno=EACCES;
            return -1;
        }
#endif
        return MMPrivateDir(a->homeFD,".minmacs-quarantine",create);
    }
    for (unsigned i=0;i<a->volumes;i++) {
        MMAllowedVolume *v=a->extra+i;
        if (v->dev!=dev) continue;
        const char *name=".minmacs-quarantine";
        if (create && !mkdirat(v->fd,name,0700)) {
            if (!MMSyncDir(v->fd)) return -1;
        } else if (create && errno!=EEXIST) return -1;
        int base=openat(v->fd,name,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if (base<0) return -1;
        struct stat st;
        char uid[32];
        snprintf(uid,sizeof uid,"%u",getuid());
        int fd=-1;
        if (!fstat(base,&st) && st.st_dev==dev && (!st.st_uid || st.st_uid==getuid()) &&
            !(st.st_mode&022)) fd=MMPrivateDir(base,uid,create);
        else errno=EACCES;
        int saved=errno;
        close(base);
        errno=saved;
        return fd;
    }
    errno=EXDEV;
    return -1;
}

static bool same(int fd,uint64_t ino,uint64_t dev) {
    struct stat st;
    return fd>=0 && !fstat(fd,&st) && st.st_ino==ino && (uint32_t)st.st_dev==dev;
}

static int compare(const void *a,const void *b) {
    return strcmp(*(const char *const *)a,*(const char *const *)b);
}

static bool capture(Inventory *m,int parent,const char *name,unsigned index,unsigned depth) {
    struct stat st;
    if (depth>48 || m->count>=MaxItems || fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) ||
        (uint32_t)st.st_dev!=m->dev || st.st_uid!=getuid() ||
        !(S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink==1))) return false;
    unsigned slot=m->count++;
    Item *item=m->items+slot;
    item->ino=st.st_ino;
    item->mode=st.st_mode;
    item->modified=st.st_mtimespec;
    item->parent=index;
    item->size=st.st_size;
    if (depth && strlcpy(item->name,name,sizeof item->name)>=sizeof item->name) return false;
    if (!strcasecmp(name,".env") || !strcasecmp(name,".env.local") || !strcasecmp(name,".git")) return false;
    if (S_ISREG(st.st_mode)) return MMDigest(parent,name,item->digest,NULL,NULL,false);
    int fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    DIR *dir=same(fd,item->ino,m->dev) ? fdopendir(fd) : NULL;
    if (!dir) { if (fd>=0) close(fd); return false; }
    char **names=NULL;
    unsigned n=0;
    bool ok=true;
    for (;;) {
        errno=0;
        struct dirent *e=readdir(dir);
        if (!e) { ok=!errno; break; }
        if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
        if (n>=MaxItems-m->count) { ok=false; break; }
        char **more=realloc(names,(n+1)*sizeof *names);
        if (!more) { ok=false; break; }
        names=more;
        if (!(names[n]=strdup(e->d_name))) { ok=false; break; }
        n++;
    }
    if (n) qsort(names,n,sizeof *names,compare);
    for (unsigned i=0;i<n;i++) {
        if (ok) ok=capture(m,fd,names[i],slot,depth+1);
        free(names[i]);
    }
    free(names);
    struct stat end;
    ok=ok && !fstat(fd,&end) && !memcmp(&end.st_ctimespec,&st.st_ctimespec,sizeof st.st_ctimespec);
    closedir(dir);
    return ok;
}

static bool verify(const Inventory *m,int dir,const char *name,bool partial,unsigned *remaining) {
    if (partial && MMAbsent(dir,name)) { *remaining=0; return true; }
    Inventory *live=calloc(1,length(MaxItems));
    if (!live) return false;
    live->dev=m->dev;
    bool ok=capture(live,dir,name,0,0) && live->count<=m->count;
    if (ok && live->count<m->count) {
        ok=partial;
        for (unsigned i=live->count;ok && i<m->count;i++) {
            unsigned k=m->items[i].parent;
            if (k>=live->count) continue;
            live->items[k].modified=m->items[k].modified;
            live->items[k].size=m->items[k].size;
        }
    }
    ok=ok && !memcmp(live->items,m->items,live->count*sizeof(Item));
    *remaining=live->count;
    free(live);
    return ok;
}

static Inventory *readManifest(int dir,const MMReceipt *r) {
    int fd=MMOpenFile(dir,"manifest",O_RDONLY);
    if (fd<0) return NULL;
    struct stat st;
    Inventory *m=NULL;
    if (!fstat(fd,&st) && st.st_size>=(off_t)length(1) && st.st_size<=(off_t)length(MaxItems))
        m=malloc(st.st_size);
    char hash[65];
    bool ok=m && read(fd,m,st.st_size)==st.st_size;
    close(fd);
    if (ok) {
        MMHash(m,st.st_size,hash);
        ok=!strcmp(hash,r->manifest) && m->count && m->count<=MaxItems &&
            length(m->count)==(size_t)st.st_size && m->permanentConsent==1 &&
            !memcmp(m->rid,r->rid,sizeof m->rid) && !memcmp(m->host,r->host,sizeof m->host) &&
            !memcmp(m->planHash,r->planHash,sizeof m->planHash) && !m->volume[36] && !m->path[PATH_MAX-1];
    }
    if (ok) {
        MMHash(m->items,sizeof(Item)*m->count,hash);
        ok=!memcmp(hash,m->inventory,sizeof hash) && S_ISDIR(m->items[0].mode);
    }
    if (!ok) { free(m); return NULL; }
    return m;
}

// Open only the named chain of approved directories. Re-check each name
// against its pinned descriptor before descending. No path from readdir
// is ever handed to unlinkat during recovery.
static int container(int dir,const Inventory *m,unsigned slot) {
    if (!slot) return dup(dir);
    unsigned path[50],n=0;
    do {
        unsigned next=m->items[slot].parent;
        if (next>=slot || n>=50) return -1;
        path[n++]=slot=next;
    } while (slot);
    int fd=dup(dir);
    while (fd>=0 && n) {
        unsigned k=path[--n];
        const Item *item=m->items+k;
        int next=openat(fd,k ? item->name : "payload",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        close(fd);
        if (next<0) return -1;
        if (!same(next,item->ino,m->dev)) { close(next); return -1; }
        fd=next;
    }
    return fd;
}

static bool erase(MMActor *a,int dir,const Inventory *m,unsigned count) {
    while (count) {
        const Item *item=m->items+--count;
        int fd=container(dir,m,count);
        if (fd<0) return false;
        const char *name=count ? item->name : "payload";
        struct stat st;
        char digest[65];
        bool folder=S_ISDIR(item->mode);
        bool ok=(folder || (MMDigest(fd,name,digest,NULL,NULL,false) && !strcmp(digest,item->digest))) &&
            !MMStudioStop(a) && !fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) &&
            st.st_uid==getuid() && st.st_ino==item->ino && (uint32_t)st.st_dev==m->dev &&
            st.st_mode==item->mode && (folder || st.st_nlink==1) &&
            !unlinkat(fd,name,folder ? AT_REMOVEDIR : 0);
        if (ok) MMCrash("mid-delete");
        if (ok && folder) ok=MMSyncDir(fd);
        close(fd);
        if (!ok) return false;
    }
    return MMAbsent(dir,"payload") && MMSyncDir(dir);
}

// Only a successful, synced and read-back MMRecord reaches this point.
// Bind the entire receipt (including serial, consent, rid and manifest).
static bool seal(int dir,const MMReceipt *r) {
    if (!MMWriteNew(dir,"commit.tmp",r,sizeof *r)) return false;
    if (renameatx_np(dir,"commit.tmp",dir,"commit",RENAME_EXCL)) return false;
#ifdef MM_TEST_MODE
    if (MMFault && !strcmp(MMFault,"commit-directory-sync")) { errno=EIO; return false; }
#endif
    return MMSyncDir(dir) && MMFullSyncFile(dir);
}

static bool sealed(int dir,const MMReceipt *r) {
    int fd=MMOpenFile(dir,"commit",O_RDONLY);
    if (fd<0) return false;
    MMReceipt proof;
    struct stat st;
    bool ok=!fstat(fd,&st) && st.st_size==sizeof proof &&
        read(fd,&proof,sizeof proof)==sizeof proof && !memcmp(&proof,r,sizeof proof) &&
        MMFullSyncFile(fd) && MMFullSyncFile(dir);
    close(fd);
    return ok;
}

// The absence checkpoint has a new serial. Compare its remaining seal
// with the original consented receipt before retiring either witness.
static bool retireSeal(MMActor *a,int dir,const MMReceipt *checkpoint) {
    for (unsigned i=a->journal.count;i;i--) {
        const MMReceipt *r=a->journal.records+i-1;
        if (r->serial>=checkpoint->serial || strcmp(r->rid,checkpoint->rid)) continue;
        return r->stage==MMCommitting && r->permanentConsent==1 && r->kind=='Q' &&
            !strcmp(r->reason,"committing") && !strcmp(r->manifest,checkpoint->manifest) &&
            !strcmp(r->planHash,checkpoint->planHash) && sealed(dir,r) && !MMStudioStop(a) &&
            !unlinkat(dir,"commit",0) && MMSyncDir(dir);
    }
    return false;
}

static bool tidy(MMActor *a,MMReceipt *r,int q,int dir,bool deleted) {
    if (MMStudioStop(a)) return false;
    if (dir>=0) {
        struct stat st,entry;
        if (fstat(dir,&st) || fstatat(q,r->rid,&entry,AT_SYMLINK_NOFOLLOW) ||
            st.st_dev!=entry.st_dev || st.st_ino!=entry.st_ino || !MMAbsent(dir,"payload")) return false;
        if (!MMAbsent(dir,"commit") && (!deleted || !retireSeal(a,dir,r))) return false;
        if (!MMAbsent(dir,"manifest")) {
            Inventory *m=readManifest(dir,r);
            if (!m) return false;
            free(m);
            if (unlinkat(dir,"manifest",0) || !MMSyncDir(dir)) return false;
        }
        if (unlinkat(q,r->rid,AT_REMOVEDIR)) return false;
    }
    if (!MMSyncDir(q) || !MMAbsent(q,r->rid) || !MMFreeBytes(q,&r->afterBytes)) return false;
    return MMRecord(&a->journal,r,deleted ? MMDone : MMRestored,deleted ? "deleted" : "put_back");
}

static bool knownEntries(int dir) {
    int fd=openat(dir,".",O_DIRECTORY|O_CLOEXEC);
    if (fd<0) return false;
    DIR *list=fdopendir(fd);
    if (!list) { close(fd); return false; }
    bool ok=true;
    while (ok) {
        errno=0;
        struct dirent *e=readdir(list);
        if (!e) { ok=!errno; break; }
        const char *s=e->d_name;
        ok=!strcmp(s,".") || !strcmp(s,"..") || !strcmp(s,"manifest") || !strcmp(s,"payload") || !strcmp(s,"commit");
    }
    closedir(list);
    return ok;
}

static bool finish(MMActor *a,MMReceipt *r,int q,int dir,int parent,const char *leaf,
                   const Inventory *m,bool resume) {
    unsigned count;
    if (!knownEntries(dir) || !same(parent,m->parent,m->dev) || !same(q,m->q,m->dev) || MMStudioStop(a)) return false;
    bool deleted=r->stage==MMCommitting;
    struct stat st;
    if (!MMRepositoryLock(a,&m->repo)) return false;
    if (deleted) {
        if (!sealed(dir,r) || !MMAbsent(parent,leaf) || !verify(m,dir,"payload",resume,&count) ||
            !erase(a,dir,m,count) || !MMAbsent(parent,leaf) ||
            !lstat(m->path,&st) || errno!=ENOENT) return false;
    } else {
        if (!MMAbsent(dir,"commit")) return false;
        if (!MMAbsent(dir,"payload") &&
            (!MMAbsent(parent,leaf) || !verify(m,dir,"payload",false,&count) || MMStudioStop(a) ||
             renameatx_np(dir,"payload",parent,leaf,RENAME_EXCL))) return false;
        if (!verify(m,parent,leaf,false,&count) || !MMSyncDir(dir) || !MMSyncDir(parent)) return false;
    }
    if (!MMFreeBytes(q,&r->afterBytes)) return false;
    // Checkpoint the verified absence before discarding the last witness.
    return MMRecord(&a->journal,r,r->stage,deleted ? "payload_absent" : "original_intact") &&
        tidy(a,r,q,dir,deleted);
}

bool MMQuarantineRecover(MMActor *a,MMReceipt *r,int q) {
    if (MMStudioStop(a) || a->journal.blocked || strcmp(r->mode,"permanent") ||
        r->kind!='Q' || r->permanentConsent!=1 || r->canRestore || strcmp(r->host,a->host) ||
        strlen(r->planHash)!=64 || (r->stage!=MMPrepared && r->stage!=MMIsolated &&
        r->stage!=MMCommitting)) return false;
    int dir=MMPrivateDir(q,r->rid,false);
    bool deleted=r->stage==MMCommitting;
    bool checkpoint=!strcmp(r->reason,deleted ? "payload_absent" : "original_intact");
    bool inherited=a->repo>=0,ok=false;
    Inventory *m=dir>=0 ? readManifest(dir,r) : NULL;
    if (m && MMRepositoryLock(a,&m->repo)) {
        char leaf[NAME_MAX+1],uuid[37];
        int parent=MMRemovalWallWhyNot(a,m->path,leaf);
        ok=parent>=0 && knownEntries(dir) && MMVolume(q,uuid) && !strcmp(uuid,m->volume) &&
            same(q,m->q,m->dev) && same(parent,m->parent,m->dev) &&
            (checkpoint ? tidy(a,r,q,dir,deleted) : finish(a,r,q,dir,parent,leaf,m,true));
        if (parent>=0) close(parent);
        if (!inherited) MMRepositoryUnlock(a);
    } else if (checkpoint && dir>=0 && MMAbsent(dir,"manifest") && MMAbsent(dir,"commit")) {
        // Only the empty private directory can remain after witness cleanup.
        ok=tidy(a,r,q,dir,deleted);
    }
    free(m);
    if (dir>=0) close(dir);
    return ok;
}

bool MMQuarantine(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                  MMActFacts *f,int parent,const char *leaf) {
    struct stat st;
    int dir=-1,q=-1;
    bool ok=false,created=false;
    Inventory *m=calloc(1,length(MaxItems)),*saved=NULL;
    unsigned count;
    char uuid[37];
    const MMRow *row=&t->row;
    bool occupied=false;
    r->kind='Q';
    if (!m || !MMRepositoryBind(a,t->common,&m->repo) || !*row->rid ||
        strcmp(f->probe.outputDir,leaf) || !MMCurrent(a,t,expires) ||
        fstat(parent,&st) || (uint32_t)st.st_dev!=row->dev) goto end;
    m->parent=st.st_ino;
    m->dev=row->dev;
    q=MMQuarantineRoot(a,st.st_dev,true);
    if (q<0 || fstat(q,&st)) goto end;
#ifdef MM_TEST_MODE
    if (MMFault && !strcmp(MMFault,"foreign-volume")) st.st_dev^=1;
#endif
    if ((uint32_t)st.st_dev!=m->dev || !MMVolume(q,uuid) ||
        !MMVolume(parent,m->volume) || strcmp(uuid,m->volume) || !MMAbsent(q,r->rid)) goto end;
    m->q=st.st_ino;
    m->permanentConsent=1;
    strcpy(m->host,a->host);
    strcpy(m->path,t->path);
    strcpy(m->rid,r->rid);
    strcpy(m->planHash,r->planHash);
    if (!capture(m,parent,leaf,0,0) || m->items[0].ino!=row->ino ||
        !S_ISDIR(m->items[0].mode) || !MMFreeBytes(parent,&r->beforeBytes)) goto end;
    MMHash(m->items,m->count*sizeof(Item),m->inventory);
    MMHash(m,length(m->count),r->manifest);
    if (!MMRecord(&a->journal,r,MMPrepared,"prepared") || mkdirat(q,r->rid,0700)) goto end;
    created=true;
    dir=MMPrivateDir(q,r->rid,false);
    if (dir<0 || !MMSyncDir(q) || !MMWriteNew(dir,"manifest",m,length(m->count)) ||
        !(saved=readManifest(dir,r))) goto end;
    MMCrash("q-manifest");
    MMEndFacts(f);
    if (MMMustKeep(a,t,f) || !verify(saved,parent,leaf,false,&count) ||
        !MMActivity(a->home,&row,1,&occupied) || occupied || !MMUnchanged(f) ||
        !MMRepositoryLock(a,&saved->repo) || !MMCurrent(a,t,expires) || fstatat(parent,leaf,&st,AT_SYMLINK_NOFOLLOW) ||
        st.st_ino!=row->ino || (uint32_t)st.st_dev!=m->dev ||
        renameatx_np(parent,leaf,dir,"payload",RENAME_EXCL)) goto end;
    MMCrash("q-renamed");
    if (fstatat(dir,"payload",&st,AT_SYMLINK_NOFOLLOW) || st.st_ino!=row->ino ||
        (uint32_t)st.st_dev!=m->dev || !MMSyncDir(parent) || !MMSyncDir(dir) ||
        !MMRecord(&a->journal,r,MMIsolated,"isolated")) goto end;
    free(saved);
    saved=readManifest(dir,r);
    if (!saved || !verify(saved,dir,"payload",false,&count) || !MMAbsent(parent,leaf) ||
        !MMCurrent(a,t,expires) || !MMRecord(&a->journal,r,MMCommitting,"committing") ||
        !seal(dir,r)) goto end;
    MMCrash("committing");
    ok=finish(a,r,q,dir,parent,leaf,saved,false);
end:
    if (!ok && created) {
        if (r->stage==MMCommitting || !MMRemovalPutBack(a,r,q,r->rid)) {
            a->journal.blocked=true;
            r->stage=MMUnknown;
            strcpy(r->reason,"reconcile_blocked");
        }
    } else if (!ok) MMRecord(&a->journal,r,MMFailed,"quarantine_refused");
    if (dir>=0) close(dir);
    if (q>=0) close(q);
    free(saved);
    free(m);
    return ok;
}
