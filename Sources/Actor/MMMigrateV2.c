#include "MMActor.h"
#include "Core/V2/MMRing.h"
#include <dirent.h>
#include <sys/clonefile.h>
#include <sys/file.h>
#include <CommonCrypto/CommonDigest.h>

// All SQL runs on a private copy. Never let sqlite open the original,
// including for journal recovery. The WAL checkpoint precedes immutable reads.
typedef struct {
    uint32_t crc;
    char rid[65], digest[65], host[33];
    uint64_t bytes;
    bool archive, standalone;
} Entry;

static bool sql(char *uri,char *query,char *out,size_t size,bool readonly) {
    char *args[]={"/usr/bin/sqlite3","-batch","-bail","-init","/dev/null","-noheader",
                  readonly ? "-readonly" : "-list",uri,query,NULL};
    return MMRun(args,out,size)>=0;
}

static bool snapshot(MMActor *a,char uri[PATH_MAX]) {
    char temp[64],path[PATH_MAX],out[256];
    snprintf(temp,sizeof temp,"migration-%08x",arc4random());
    if (!MMAbsent(a->dir,temp)) return false;
    int dir=MMPrivateDir(a->dir,temp,true);
    if (dir<0) return false;
    const char *files[]={"minmacs.sqlite","minmacs.sqlite-wal","minmacs.sqlite-shm"};
    char before[3][65]={{0}};
    bool ok=true;
    for (unsigned i=0;i<3 && ok;i++) {
        if (i && MMAbsent(a->supportFD,files[i])) continue;
        char copy[65];
        ok=MMDigest(a->supportFD,files[i],before[i],NULL,NULL,false) &&
            !clonefileat(a->supportFD,files[i],dir,files[i],CLONE_NOFOLLOW|CLONE_ACL) &&
            MMDigest(dir,files[i],copy,NULL,NULL,true) && !strcmp(copy,before[i]);
    }
    close(dir);
    if (!ok || snprintf(path,PATH_MAX,"%s/v2/%s/minmacs.sqlite",a->root,temp)>=PATH_MAX ||
        strpbrk(path,"?#%") || !sql(path,"PRAGMA wal_checkpoint(TRUNCATE);",out,sizeof out,false) ||
        strncmp(out,"0|",2)) return false;
    for (unsigned i=0;i<3;i++) {
        char after[65];
        if (*before[i] ? (!MMDigest(a->supportFD,files[i],after,NULL,NULL,false) ||
            strcmp(after,before[i])) : !MMAbsent(a->supportFD,files[i])) return false;
    }
    return snprintf(uri,PATH_MAX,"file:%s?immutable=1",path)<PATH_MAX;
}

static bool points(MMActor *a,char *uri) {
    // The first five slots are the live inventory. Keep sorted legacy
    // owner IDs in their own slots. Never invent samples on missing days.
    char *query="WITH owners AS (SELECT series,dense_rank() OVER (ORDER BY series)+4 AS slot FROM "
        "(SELECT DISTINCT series FROM points WHERE series GLOB 'noonoo.disk.*' AND series!='noonoo.disk.-volume')) "
        "SELECT cast(at as integer)/3600*3600,CASE series WHEN 'core.memory.used' THEN 0 "
        "WHEN 'core.disk.free' THEN 1 ELSE slot END,cast(value as integer) FROM points LEFT JOIN owners USING(series) "
        "WHERE slot IS NOT NULL OR series IN ('core.memory.used','core.disk.free') ORDER BY at,series;";
    size_t cap=8*1024*1024;
    char *data=malloc(cap);
    MMRing ring={.fd=-1};
    bool ok=data && sql(uri,query,data,cap,true) && MMRingOpen(&ring,a->dir);
    MMPoint point={0};
    uint64_t owners[MMOwnerClasses];
    memset(owners,255,sizeof owners);
    unsigned mask=0;
    char *cursor=data,*line;
    while (ok) {
        line=strsep(&cursor,"\n");
        uint64_t hour=0,value;
        unsigned slot;
        char extra;
        if (line && *line && (sscanf(line,"%llu|%u|%llu%c",&hour,&slot,&value,&extra)!=3 ||
            !hour || slot>=28 || value>INT64_MAX)) { ok=false; break; }
        if (point.time && point.time!=hour) {
            if (mask!=3 || !MMRingAppend(&ring,point,owners)) { ok=false; break; }
            mask=0;
            memset(owners,255,sizeof owners);
        }
        if (!hour) break;
        point.time=hour;
        if (!slot) { point.usedBytes=value; mask|=1; }
        else if (slot==1) { point.freeBytes=value; mask|=2; }
        else owners[slot]=value;
    }
    free(data);
    if (ring.fd>=0) { ok=ok && MMSync(ring.fd); close(ring.fd); }
    return ok;
}

static bool MMRemovalStagedItemWhyNot(MMActor *a,int dir,const MMLegacyItem *item,bool restore) {
    char name[NAME_MAX+1];
    int parent=MMRemovalWallWhyNot(a,item->path,name);
    if (parent<0) return true;
    struct stat st;
    bool ok=!fstatat(dir,item->name,&st,AT_SYMLINK_NOFOLLOW) && (uint32_t)st.st_dev==item->dev &&
        st.st_dev==a->dev && st.st_ino==item->ino && st.st_uid==getuid() &&
        (S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink==1));
    if (ok && *item->hash) {
        int file=MMRegular(dir,item->name,a->dev);
        CC_SHA256_CTX ctx;
        CC_SHA256_Init(&ctx);
        char buf[16384],hex[65];
        ssize_t n;
        while ((n=read(file,buf,sizeof buf))>0) CC_SHA256_Update(&ctx,buf,(CC_LONG)n);
        if (file>=0) close(file);
        unsigned char digest[32];
        CC_SHA256_Final(digest,&ctx);
        for (unsigned i=0;i<32;i++) snprintf(hex+2*i,3,"%02x",digest[i]);
        ok=!n && !strcmp(hex,item->hash);
    }
    if (ok && restore) ok=MMAbsent(parent,name) && !MMStudioStop(a) &&
        !renameatx_np(dir,item->name,parent,name,RENAME_EXCL) && MMSync(dir) && MMSync(parent);
    close(parent);
    return !ok;
}

static bool chain(MMActor *a,int dir,const char *rid,MMReceipt *restore) {
    char marker[96];
    if (!MMRead(dir,".minmacs",marker,sizeof marker) || strcmp(marker,rid)) return false;
    MMLegacyItem *items=NULL;
    int count=MMLegacyItems(dir,a->volume,&items);
    bool ok=count>0;
    for (int i=0;ok && i<count;i++) {
        ok=!MMRemovalStagedItemWhyNot(a,dir,items+i,false);
        if (restore) {
            char leaf[NAME_MAX+1];
            int dest=MMRemovalWallWhyNot(a,items[i].path,leaf);
            ok=ok && dest>=0 && MMAbsent(dest,leaf);
            if (dest>=0) close(dest);
        }
    }
    if (restore && ok) {
        restore->canRestore=false;
        strcpy(restore->mode,"undo");
        ok=MMRecord(&a->journal,restore,MMRestoring,"restoring");
        for (int i=0;ok && i<count;i++) ok=!MMRemovalStagedItemWhyNot(a,dir,items+i,true);
        if (!ok) a->journal.blocked=true;
    }
    free(items);
    return ok;
}

static uint32_t crc(const Entry *e) {
    return MMCRC(e->rid,sizeof *e-sizeof e->crc);
}

bool MMLegacyCheck(MMActor *a) {
    if (MMAbsent(a->dir,"legacy-undo.idx")) {
        for (unsigned i=0;i<a->journal.count;i++)
            if (!strcmp(a->journal.records[i].mode,"migration")) return false;
        return MMAbsent(a->dir,"migration.done");
    }
    int fd=MMOpenFile(a->dir,"legacy-undo.idx",O_RDONLY);
    if (fd<0) return false;
    struct stat st;
    bool ok=!fstat(fd,&st) && st.st_size>=0 && st.st_size<=5000*(off_t)sizeof(Entry) && !(st.st_size%sizeof(Entry));
    Entry *entries=ok ? malloc(st.st_size+1) : NULL;
    ok=entries && read(fd,entries,st.st_size)==st.st_size;
    close(fd);
    char hash[65],expected[66];
    if (ok) {
        MMHash(entries,st.st_size,hash);
        ok=MMRead(a->dir,"migration.done",expected,sizeof expected) && !strcmp(hash,expected);
    }
    for (unsigned i=0;ok && i<st.st_size/sizeof(Entry);i++) {
        Entry *e=entries+i;
        ok=e->crc==crc(e) && MMName(e->rid) && !e->host[32] && !e->digest[64] &&
            !strcmp(e->host,a->host);
        if (ok && !e->archive) {
            MMReceipt *latest=MMLatest(&a->journal,e->rid);
            int dir=MMPrivateDir(a->returns,e->rid,false);
            if (dir<0) { ok=false; break; }
            if (MMAbsent(dir,".restored")) {
                ok=latest && latest->stage==MMDone && latest->canRestore &&
                    !strcmp(latest->manifest,e->digest);
            } else {
                char restored[65];
                ok=MMRead(dir,".restored",restored,sizeof restored) && !strcmp(restored,e->digest) &&
                    (!latest || latest->stage==MMRestored);
            }
            close(dir);
        }
    }
    free(entries);
    return ok;
}

bool MMLegacyRestore(MMActor *a,MMReceipt *r) {
    if (!MMLegacyCheck(a)) return false;
    int dir=MMPrivateDir(a->returns,r->rid,false);
    if (dir<0) return false;
    char hash[65];
    bool ok=MMAbsent(dir,".restored") && MMDigest(a->returns,r->rid,hash,NULL,NULL,false) &&
        !strcmp(hash,r->manifest) && chain(a,dir,r->rid,r) &&
        MMWriteNew(dir,".restored",r->manifest,64) && MMRecord(&a->journal,r,MMRestored,"restored");
    close(dir);
    return ok;
}

static bool mover(MMActor *a,char *uri) {
    char *query="SELECT rid,state,cast(at AS integer) FROM rows WHERE row IN "
        "(SELECT max(row) FROM rows WHERE tbl='undo' GROUP BY rid) ORDER BY rid";
    size_t cap=4*1024*1024;
    char *rows=malloc(cap);
    Entry *entries=calloc(5000,sizeof *entries);
    if (!rows || !entries || !sql(uri,query,rows,cap,true)) return false;
    int sources[2];
    const char *names[]={"staged","returns"};
    for (unsigned i=0;i<2;i++) {
        sources[i]=MMDir(a->supportFD,names[i],a->dev);
        if (sources[i]<0 && errno!=ENOENT) return false;
    }
    unsigned count=0;
    char *cursor=rows,*line;
    while ((line=strsep(&cursor,"\n")) && *line) {
        char *rid=strsep(&line,"|"),*state=line ? strsep(&line,"|") : NULL;
        if (!MMName(rid) || !state || !line) return false;
        bool open=!strcmp(state,"started") || !strcmp(state,"waiting") || !strcmp(state,"pending");
        bool staged=sources[0]>=0 && !MMAbsent(sources[0],rid);
        bool standalone=sources[1]>=0 && !MMAbsent(sources[1],rid);
        if (staged && standalone) return false;
        if (!staged && !standalone) {
            if (open) return false;
            continue;
        }
        if (count==5000 || (!open && strcmp(state,"done") && strcmp(state,"restored") && strcmp(state,"failed")))
            return false;
        if (!*line || line[strspn(line,"0123456789")]) return false;
        uint64_t ts=strtoull(line,NULL,10);
        if (ts>(uint64_t)time(NULL)) return false;
        Entry *e=entries+count++;
        strcpy(e->rid,rid);
        strcpy(e->host,a->host);
        e->archive=!open && ts+30*86400<(uint64_t)time(NULL);
        e->standalone=standalone;
        int source=sources[standalone];
        int dir=MMPrivateDir(source,rid,false);
        if (!ts || dir<0 || !chain(a,dir,rid,NULL) ||
            !MMDigest(source,rid,e->digest,NULL,&e->bytes,true)) return false;
        close(dir);
        e->crc=crc(e);
    }
    free(rows);
    for (unsigned source=0;source<2;source++) {
        if (sources[source]<0) continue;
        DIR *list=fdopendir(dup(sources[source]));
        if (!list) return false;
        for (;;) {
            errno=0;
            struct dirent *e=readdir(list);
            if (!e) { if (errno) return false; break; }
            if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
            unsigned i=0;
            while (i<count && strcmp(entries[i].rid,e->d_name)) i++;
            if (i==count || entries[i].standalone!=source) return false;
        }
        closedir(list);
    }
    if (!MMJournalCheck(&a->journal,count*4) || MMStudioStop(a)) return false;
    int archive=MMPrivateDir(a->dir,"archive",true);
    if (archive<0) return false;
    for (unsigned i=0;i<count;i++)
        if (!MMAbsent(entries[i].archive ? archive : a->returns,entries[i].rid)) return false;
    if (!points(a,uri)) return false;
    for (unsigned i=0;i<count;i++) {
        Entry *e=entries+i;
        MMReceipt r={.beforeBytes=e->bytes,.afterBytes=e->bytes,.mode="migration"};
        strcpy(r.host,a->host);
        strcpy(r.rid,e->rid);
        strlcpy(r.job,e->digest,sizeof r.job);
        strcpy(r.manifest,e->digest);
        int staged=sources[e->standalone];
        int to=e->archive ? archive : a->returns;
        char hash[65];
        if (!MMRecord(&a->journal,&r,MMPrepared,"migration") ||
            !MMDigest(staged,e->rid,hash,NULL,NULL,false) || strcmp(hash,e->digest) ||
            !MMRecord(&a->journal,&r,MMIsolated,"verified") ||
            !MMRecord(&a->journal,&r,MMCommitting,"moving") || MMStudioStop(a) ||
            renameatx_np(staged,e->rid,to,e->rid,RENAME_EXCL) || !MMSync(staged) || !MMSync(to) ||
            !MMDigest(to,e->rid,hash,NULL,NULL,false) || strcmp(hash,e->digest)) return false;
        r.canRestore=!e->archive;
        if (!MMRecord(&a->journal,&r,MMDone,e->archive ? "archived" : "migrated")) return false;
    }
    for (unsigned i=0;i<2;i++) if (sources[i]>=0) close(sources[i]);
    close(archive);
    char hash[65];
    MMHash(entries,count*sizeof *entries,hash);
    bool ok=MMWriteNew(a->dir,"legacy-undo.idx",entries,count*sizeof *entries) &&
        MMWriteNew(a->dir,"migration.pending",hash,64) &&
        !renameatx_np(a->dir,"migration.pending",a->dir,"migration.done",RENAME_EXCL) && MMSync(a->dir);
    free(entries);
    return ok;
}

bool MMMigrateV2(MMActor *a) {
    if (MMStudioStop(a)) return false;
    if (MMAbsent(a->dir,"core.lock")) {
        char hash[65];
        unsigned char seed[32];
        arc4random_buf(seed,sizeof seed);
        MMHash(seed,sizeof seed,hash);
        if (!MMWriteNew(a->dir,"core.lock",hash,32)) return false;
    }
    int lock=MMOpenFile(a->dir,"core.lock",O_RDWR);
    if (lock<0 || flock(lock,LOCK_EX|LOCK_NB) || read(lock,a->host,33)!=32 || strspn(a->host,"0123456789abcdef")!=32) return false;
    a->returns=MMPrivateDir(a->dir,"returns",true);
    if (a->returns<0 || !MMJournalOpen(&a->journal,a->dir) || !MMReconcile(a)) return false;
    if (!MMAbsent(a->dir,"migration.done")) {
        if (!MMLegacyCheck(a)) return false;
        puts("{\"archiveReclaimedBytes\":0}");
        return true;
    }
    int db=openat(a->supportFD,"minmacs.sqlite",O_RDWR|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    struct flock guard={.l_type=F_WRLCK,.l_whence=SEEK_SET};
    char uri[PATH_MAX];
    if (db<0 || fcntl(db,F_OFD_SETLK,&guard) ||
        !snapshot(a,uri) || !mover(a,uri)) return false;
    puts("{\"archiveReclaimedBytes\":0}");
    return true;
}
