#include "MMActor.h"
#include <dirent.h>

enum { SegmentBytes=1000000, Slots=SegmentBytes/sizeof(MMReceipt), Closing=5 };
#ifdef MM_TEST_MODE
int MMJournalFault;
int MMFaultDir=-1;
const char *MMFault;
void MMCrash(const char *step) {
    if (MMFault && !strcmp(MMFault,step)) {
        // Only serve supplies a private fixture directory.
        if (MMFaultDir>=0) (void)MMWriteNew(MMFaultDir,"fault-hit",step,strlen(step));
        _exit(86);
    }
}
#endif

uint32_t MMCRC(const void *data, size_t n) {
    uint32_t crc = ~0U;
    const unsigned char *p = data;
    while (n--) {
        crc ^= *p++;
        for (unsigned bit=0; bit<8; bit++) crc = (crc>>1) ^ ((crc&1) ? 0xedb88320U : 0);
    }
    return ~crc;
}

bool MMFullSyncFile(int fd) {
    return fcntl(fd,F_FULLFSYNC)==0;
}

bool MMSyncDir(int fd) {
    if (fsync(fd)) return false;
    if (!fcntl(fd,F_FULLFSYNC)) return true;
    return (errno==ENOTSUP || errno==EINVAL || errno==ENOTTY);
}

int MMPrivateDir(int parent, const char *name, bool create) {
    if (!MMName(name)) return -1;
    if (create && !mkdirat(parent,name,0700)) {
        if (!MMSyncDir(parent)) return -1;
    } else if (create && errno!=EEXIST) return -1;
    int fd = openat(parent,name,O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    struct stat st, base;
    if (fd>=0 && !fstat(fd,&st) && !fstat(parent,&base) && st.st_dev==base.st_dev &&
        st.st_uid==getuid() && (st.st_mode&07777)==0700) return fd;
    if (fd>=0) { close(fd); errno=EACCES; }
    return -1;
}

static bool durable(int fd, const void *data, size_t n, off_t off) {
#ifdef MM_TEST_MODE
    if (MMJournalFault==1) { errno=ENOSPC; return false; }
    if (MMJournalFault==2) { (void)pwrite(fd,data,n/2,off); return false; }
#endif
    if (pwrite(fd,data,n,off)!=(ssize_t)n) return false;
#ifdef MM_TEST_MODE
    if (MMJournalFault==3) return false;
#endif
    if (!MMFullSyncFile(fd)) return false;
    char buf[8192];
    const char *p=data;
    while (n) {
        size_t size=n>sizeof buf ? sizeof buf : n;
        if (pread(fd,buf,size,off)!=(ssize_t)size || memcmp(buf,p,size)) return false;
        p+=size; n-=size; off+=size;
    }
    return true;
}

bool MMWriteNew(int dir, const char *name, const void *data, size_t n) {
    int fd=MMOpenFile(dir,name,O_CREAT|O_EXCL|O_RDWR);
    if (fd<0) return false;
    bool ok=durable(fd,data,n,0);
    return !close(fd) && ok && MMSyncDir(dir);
}

static uint32_t checksum(const MMReceipt *r) {
    return MMCRC(&r->stage,sizeof(*r)-offsetof(MMReceipt,stage));
}

static int order(const void *a,const void *b) {
    uint64_t x=((const MMReceipt *)a)->serial, y=((const MMReceipt *)b)->serial;
    return (x>y)-(x<y);
}

static int byRid(const void *a,const void *b) {
    const MMReceipt *x=*(MMReceipt *const *)a,*y=*(MMReceipt *const *)b;
    int c=strcmp(x->rid,y->rid);
    return c ? c : order(x,y);
}

static unsigned upper(MMJournal *j,const char *rid) {
    unsigned lo=0,hi=j->count;
    while (lo<hi) {
        unsigned mid=(lo+hi)/2;
        if (strcmp(j->byRid[mid]->rid,rid)<=0) lo=mid+1;
        else hi=mid;
    }
    return lo;
}

MMReceipt *MMLatest(MMJournal *j,const char *rid) {
    unsigned i=upper(j,rid);
    return i && !strcmp(j->byRid[i-1]->rid,rid) ? j->byRid[i-1] : NULL;
}

static bool scan(MMJournal *j) {
    int fd=openat(j->dir,".",O_DIRECTORY|O_CLOEXEC);
    DIR *dir=fdopendir(fd);
    if (!dir) { if (fd>=0) close(fd); return false; }
    memset(j->sizes,0,sizeof j->sizes);
    j->count=0;
    bool ok=true;
    while (ok) {
        errno=0;
        struct dirent *e=readdir(dir);
        if (!e) { ok=!errno; break; }
        const char *name=e->d_name;
        if (!strcmp(name,".") || !strcmp(name,"..")) continue;
        if (strlen(name)!=1 || !strchr("012345",*name)) { ok=false; break; }
        int f=MMOpenFile(fd,name,O_RDONLY);
        if (f<0) { ok=false; break; }
        struct stat st;
        ok=!fstat(f,&st) && st.st_size>=0 && st.st_size<=SegmentBytes && !(st.st_size%sizeof(MMReceipt)) &&
            read(f,j->records+j->count,st.st_size)==st.st_size;
        if (ok) j->count+=(j->sizes[*name-'0']=st.st_size/sizeof(MMReceipt));
        close(f);
    }
    closedir(dir);
    if (!ok) return false;
    qsort(j->records,j->count,sizeof(MMReceipt),order);
    uint64_t last=0;
    for (unsigned i=0; i<j->count; i++) {
        MMReceipt *r=j->records+i;
        if (r->crc!=checksum(r) || !MMName(r->rid) || r->stage<MMPrepared || r->stage>MMRestored ||
            r->serial<=last || r->job[32] || r->reason[47] || r->mode[11] || r->manifest[64] ||
            r->payload[64] || r->request[64] || r->host[32]) return false;
        j->byRid[i]=r;
        last=r->serial;
    }
    if (last<j->serial) return false;
    qsort(j->byRid,j->count,sizeof *j->byRid,byRid);
    j->serial=last;
    return true;
}

bool MMJournalOpen(MMJournal *j, int dir) {
    j->dir=MMPrivateDir(dir,"journal",true);
    j->records=calloc(6*Slots,sizeof(MMReceipt)+sizeof(MMReceipt *));
    if (j->records) j->byRid=(MMReceipt **)(j->records+6*Slots);
    j->blocked=j->dir<0 || !j->records || !scan(j);
    return !j->blocked;
}

// Drop only whole closed chains. All records for a rid must have a
// terminal, non-restorable last state. Never discard the high-water mark.
static bool rotate(MMJournal *j, unsigned i, bool pressure) {
    char name[]={(char)('0'+i),0};
    int f=MMOpenFile(j->dir,name,O_RDWR);
    if (f<0) return false;
    // A segment may lose a prefix, never the last word on a surviving rid.
    MMReceipt *rows=calloc(j->sizes[i],sizeof *rows);
    size_t bytes=j->sizes[i]*sizeof *rows;
    bool safe=rows && read(f,rows,bytes)==(ssize_t)bytes;
    if (safe) qsort(rows,j->sizes[i],sizeof *rows,order);
    for (unsigned k=0; safe && k<j->sizes[i]; k++) {
        MMReceipt r=rows[k];
        safe=r.crc==checksum(&r);
        MMReceipt *last=safe ? MMLatest(j,r.rid) : NULL;
        safe=last && !last->canRestore && (last->stage==MMRestored || last->stage==MMFailed ||
            last->stage==MMDone) && r.serial!=j->serial &&
            (pressure || last->ts+30*86400 < (uint64_t)time(NULL));
        if (safe && last->serial==r.serial) {
            unsigned n=upper(j,r.rid);
            while (safe && n && !strcmp(j->byRid[n-1]->rid,r.rid))
                safe=bsearch(j->byRid[--n],rows,j->sizes[i],sizeof *rows,order)!=NULL;
        }
    }
    free(rows);
    if (safe && (ftruncate(f,0) || !MMFullSyncFile(f) || !MMSyncDir(j->dir) || !scan(j))) j->blocked=true;
    close(f);
    return safe && !j->blocked;
}

bool MMJournalCheck(MMJournal *j, unsigned reserve) {
    if (j->blocked || !scan(j)) { j->blocked=true; return false; }
    unsigned free=Closing*Slots-(j->count-j->sizes[Closing]);
    for (unsigned i=0; i<Closing && !j->blocked; i++) {
        unsigned n=j->sizes[i];
        if (n && (n==Slots || j->count>=5000 || free<reserve ||
                  j->records[0].ts+30*86400<(uint64_t)time(NULL)) &&
            rotate(j,i,j->count>=5000 || free<reserve)) free+=n;
    }
    // The worker is serial. Reserve zero means an undo, which needs both
    // restoring and its terminal receipt even if every ordinary slot is pinned.
    if (j->sizes[Closing] && Slots-j->sizes[Closing]<2)
        (void)rotate(j,Closing,true);
    unsigned closing=Slots-j->sizes[Closing];
    if (!reserve) return !j->blocked && free+closing>=2;
    return !j->blocked && free>=reserve && closing>=2;
}

bool MMRecord(MMJournal *j, MMReceipt *r, MMStage stage, const char *reason) {
    if (j->blocked || !MMName(r->rid)) return false;
    if ((stage==MMPrepared || stage==MMCommitting || stage==MMRestoring) && !scan(j)) {
        j->blocked=true;
        return false;
    }
    unsigned i=0;
    while (i<Closing && j->sizes[i]==Slots) i++;
    if (i==Closing && (stage==MMPrepared || stage==MMIsolated || stage==MMCommitting ||
                       j->sizes[i]==Slots || (stage==MMRestoring && j->sizes[i]+2>Slots) ||
                       (stage==MMFailed && !r->serial && strcmp(r->mode,"undo")))) return false;
    char name[]={(char)('0'+i),0};
    int fd=MMOpenFile(j->dir,name,O_CREAT|O_RDWR);
    MMReceipt next=*r;
    next.serial=j->serial+1;
    next.ts=time(NULL);
    next.stage=stage;
    strlcpy(next.reason,reason,sizeof next.reason);
    next.crc=checksum(&next);
    struct stat st;
#ifdef MM_TEST_MODE
    if (MMFault && !strcmp(MMFault,"journal-write")) MMJournalFault=1;
    if (MMFault && !strcmp(MMFault,"journal-sync")) MMJournalFault=3;
#endif
    bool ok=fd>=0 && !fstat(fd,&st) && st.st_size==(off_t)(j->sizes[i]*sizeof next) &&
        durable(fd,&next,sizeof next,st.st_size) && MMSyncDir(j->dir);
    if (fd>=0 && close(fd)) ok=false;
    if (!ok) { j->blocked=true; return false; }
    unsigned pos=upper(j,next.rid);
    memmove(j->byRid+pos+1,j->byRid+pos,(j->count-pos)*sizeof *j->byRid);
    j->byRid[pos]=j->records+j->count;
    j->records[j->count++]=next;
    j->sizes[i]++;
    j->serial=next.serial;
    *r=next;
    MMCrash(reason);
    return true;
}
