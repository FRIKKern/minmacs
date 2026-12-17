#include "MMMigration.h"
#include <sys/clonefile.h>
#include <sys/file.h>

// A published name is immutable. A retry must prove byte-for-byte equality.
// Only the mover's own unfinished temporary file can be replaced.
bool MMPublish(int dir,const char *name,const void *data,size_t size) {
    if (!MMAbsent(dir,name)) {
        int fd=MMOpenFile(dir,name,O_RDONLY);
        if (fd<0) return false;
        struct stat st;
        bool ok=!fstat(fd,&st) && st.st_size==(off_t)size;
        char buf[16384];
        for (size_t off=0;ok && off<size;) {
            size_t n=size-off<sizeof buf ? size-off : sizeof buf;
            ok=read(fd,buf,n)==(ssize_t)n && !memcmp(buf,(const char *)data+off,n);
            off+=n;
        }
        close(fd);
        return ok && MMSyncDir(dir);
    }
    char tmp[NAME_MAX+1];
    if (snprintf(tmp,sizeof tmp,".%s.pending",name)>NAME_MAX ||
        !MMPrivateFile(dir,tmp,S_IFREG,true) || (unlinkat(dir,tmp,0) && errno!=ENOENT)) return false;
    return MMWriteNew(dir,tmp,data,size) && !renameatx_np(dir,tmp,dir,name,RENAME_EXCL) && MMSyncDir(dir);
}

bool MMSQL(char *uri,char *query,char *out,size_t size,bool readonly) {
    char *args[]={"/usr/bin/sqlite3","-batch","-bail","-init","/dev/null","-noheader",
                  readonly ? "-readonly" : "-list",uri,query,NULL};
    return MMRun(args,out,size)>=0;
}

// Only this deterministic, separately accounted archive copy is checkpointed.
static bool snapshot(MMActor *a,int archive,char uri[PATH_MAX],char before[3][65]) {
    char path[PATH_MAX],out[256];
    int dir=MMPrivateDir(archive,"legacy-staging",true);
    if (dir<0) return false;
    const char *files[]={"minmacs.sqlite","minmacs.sqlite-wal","minmacs.sqlite-shm"};
    bool ok=true;
    for (unsigned i=0;i<3 && ok;i++) {
        struct stat st;
        if (!MMAbsent(dir,files[i]) && (fstatat(dir,files[i],&st,AT_SYMLINK_NOFOLLOW) ||
            !S_ISREG(st.st_mode) || st.st_uid!=getuid() || st.st_nlink!=1 || unlinkat(dir,files[i],0))) {
            ok=false;
            break;
        }
        if (i && MMAbsent(a->supportFD,files[i])) continue;
        char copy[65];
        ok=MMDigest(a->supportFD,files[i],before[i],NULL,NULL,false) &&
            !clonefileat(a->supportFD,files[i],dir,files[i],CLONE_NOFOLLOW|CLONE_ACL) &&
            MMDigest(dir,files[i],copy,NULL,NULL,true) && !strcmp(copy,before[i]);
    }
    close(dir);
    if (!ok || snprintf(path,PATH_MAX,"%s/v2/archive/legacy-staging/minmacs.sqlite",a->root)>=PATH_MAX ||
        strpbrk(path,"?#%") || !MMSQL(path,"PRAGMA wal_checkpoint(TRUNCATE);",out,sizeof out,false) ||
        strncmp(out,"0|",2)) return false;
    for (unsigned i=0;i<3;i++) {
        char after[65];
        if (*before[i] ? (!MMDigest(a->supportFD,files[i],after,NULL,NULL,false) ||
            strcmp(after,before[i])) : !MMAbsent(a->supportFD,files[i])) return false;
    }
    char hash[65];
    return MMDigest(archive,"legacy-staging",hash,NULL,NULL,true) &&
        snprintf(uri,PATH_MAX,"file:%s?immutable=1",path)<PATH_MAX;
}

static uint32_t crc(const MMEntry *e) {
    return MMCRC(e->rid,sizeof *e-sizeof e->crc);
}

static int compare(const void *x,const void *y) {
    return strcmp(((const MMEntry *)x)->rid,((const MMEntry *)y)->rid);
}

static MMEntry *entry(const MMActor *a,const char *rid) {
    MMEntry key={0};
    if (!a->legacyCount || !MMName(rid)) return NULL;
    strcpy(key.rid,rid);
    return bsearch(&key,a->legacy,a->legacyCount,sizeof key,compare);
}

// The immutable index is the authority for imported returns. Only the
// in-memory root changes when its durable .restored marker is written.
bool MMLegacyReceipt(const MMActor *a,const char *rid,MMReceipt *r) {
    MMEntry *e=entry(a,rid);
    if (!e || !e->open) return false;
    e=entry(a,e->root);
    if (!e || !e->open) return false;
    *r=(MMReceipt){.mode="migration",.canRestore=true,.stage=MMDone,.reason="migrated"};
    strcpy(r->rid,e->root);
    strcpy(r->host,e->host);
    strcpy(r->manifest,e->digest);
    strlcpy(r->job,e->digest,sizeof r->job);
    return true;
}

bool MMLegacyLookup(const MMActor *a,const MMReceipt *r) {
    MMReceipt current;
    return MMLegacyReceipt(a,r->rid,&current) && !strcmp(current.rid,r->rid) &&
        !strcmp(current.manifest,r->manifest) && !strcmp(current.host,r->host);
}

void MMLegacyClosed(MMActor *a,const MMReceipt *r) {
    if (MMLegacyLookup(a,r)) entry(a,r->rid)->open=false;
}

bool MMLegacyCheck(MMActor *a) {
    if (MMAbsent(a->dir,"legacy-undo.idx")) {
        for (unsigned i=0;i<a->journal.count;i++)
            if (!strcmp(a->journal.records[i].mode,"migration")) return false;
        return MMAbsent(a->dir,"migration.done") && MMAbsent(a->dir,MMPlanName) && MMAbsent(a->dir,"migrate-plan.json");
    }
    int fd=MMOpenFile(a->dir,"legacy-undo.idx",O_RDONLY);
    if (fd<0) return false;
    struct stat st;
    bool ok=!fstat(fd,&st) && st.st_size>=0 && (uint64_t)st.st_size<SIZE_MAX && !(st.st_size%sizeof(MMEntry));
    MMEntry *entries=ok ? malloc(st.st_size+1) : NULL;
    ok=entries && read(fd,entries,st.st_size)==st.st_size;
    close(fd);
    char hash[65],expected[66];
    if (ok) {
        MMHash(entries,st.st_size,hash);
        ok=MMRead(a->dir,"migration.done",expected,sizeof expected) && !strcmp(hash,expected);
    }
    for (size_t i=0;ok && i<st.st_size/sizeof *entries;i++) {
        MMEntry *e=entries+i;
        ok=e->crc==crc(e) && MMName(e->rid) && MMName(e->root) && e->open<=1 &&
            !e->host[32] && !e->digest[64] && !strcmp(e->host,a->host) &&
            (!i || compare(e-1,e)<0);
        if (!ok || !e->open || strcmp(e->rid,e->root)) continue;
        MMReceipt *latest=MMLatest(&a->journal,e->rid);
        int dir=MMPrivateDir(a->returns,e->rid,false);
        if (dir<0) { ok=false; break; }
        ok=strlen(e->digest)==64 && (!latest || (!strcmp(latest->manifest,e->digest) &&
            !strcmp(latest->host,e->host)));
        if (MMAbsent(dir,".restored"))
            ok=ok && (!latest || (latest->stage==MMDone && latest->canRestore && !strcmp(latest->mode,"migration")));
        else {
            char restored[65];
            ok=ok && MMRead(dir,".restored",restored,sizeof restored) && !strcmp(restored,e->digest) &&
                (!latest || latest->stage==MMRestored);
            e->open=false;
        }
        close(dir);
    }
    if (!ok) { free(entries); return false; }
    free(a->legacy);
    a->legacy=entries;
    a->legacyCount=st.st_size/sizeof *entries;
    return true;
}

bool MMSeal(MMActor *a,MMEntry *entries,size_t count) {
    qsort(entries,count,sizeof *entries,compare);
    for (size_t i=0;i<count;i++) entries[i].crc=crc(entries+i);
    char hash[65];
    MMHash(entries,count*sizeof *entries,hash);
    if (!MMPublish(a->dir,"legacy-undo.idx",entries,count*sizeof *entries)) return false;
    MMCrash("post-index");
    return MMPublish(a->dir,"migration.done",hash,64) && MMLegacyCheck(a);
}

static bool report(int archive) {
    char digest[65];
    uint64_t bytes;
    if (!MMDigest(archive,"legacy-staging",digest,NULL,&bytes,false)) return false;
    printf("{\"archiveReclaimedBytes\":0,\"archiveSnapshotBytes\":%llu}\n",bytes);
    return true;
}

bool MMMigrateV2(MMActor *a) {
    if (MMStudioStop(a)) return false;
    if (MMAbsent(a->dir,"core.lock")) {
        char hash[65];
        unsigned char seed[32];
        arc4random_buf(seed,sizeof seed);
        MMHash(seed,sizeof seed,hash);
        if (!MMPublish(a->dir,"core.lock",hash,32)) return false;
    }
    int lock=MMOpenFile(a->dir,"core.lock",O_RDWR);
    if (lock<0 || flock(lock,LOCK_EX|LOCK_NB) || read(lock,a->host,33)!=32 ||
        strspn(a->host,"0123456789abcdef")!=32) return false;
    a->returns=MMPrivateDir(a->dir,"returns",true);
    if (a->returns<0 || !MMJournalOpen(&a->journal,a->dir) || !MMReconcile(a)) return false;
    int archive=MMPrivateDir(a->dir,"archive",true);
    if (archive<0) return false;
    if (!MMAbsent(a->dir,"migration.done")) return MMLegacyCheck(a) && report(archive);
    int db=openat(a->supportFD,"minmacs.sqlite",O_RDWR|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    struct flock guard={.l_type=F_WRLCK,.l_whence=SEEK_SET};
    char uri[PATH_MAX],before[3][65]={{0}};
    if (db<0 || fcntl(db,F_OFD_SETLK,&guard) || !snapshot(a,archive,uri,before) ||
        !MMImportPlan(a,uri,archive,before[0],before[1])) {
        fputs("Migration incomplete. Verify the inventory, return sources and destination digests.\n",stderr);
        return false;
    }
    return report(archive);
}
