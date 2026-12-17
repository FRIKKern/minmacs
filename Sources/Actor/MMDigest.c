#include "MMMigration.h"
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <sys/xattr.h>

typedef struct {
    CC_SHA256_CTX ctx;
    uint64_t files, bytes;
    dev_t dev;
    bool sync, identities;
    const char *skip;
    MMAliasCheck check;
    void *context;
} Digest;

static int compare(const void *a,const void *b) {
    return strcmp(*(char *const *)a,*(char *const *)b);
}

static bool hashItem(Digest *d, int parent, const char *name, unsigned depth);

static bool children(Digest *d,int fd,unsigned depth) {
    DIR *dir=fdopendir(dup(fd));
    if (!dir) return false;
    char **list=NULL;
    size_t n=0;
    bool ok=true;
    for (;;) {
        errno=0;
        struct dirent *e=readdir(dir);
        if (!e) { ok=!errno; break; }
        if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
        char **more=realloc(list,(n+1)*sizeof *more);
        if (!more) { ok=false; break; }
        list=more;
        if (!(list[n]=strdup(e->d_name))) { ok=false; break; }
        n++;
    }
    closedir(dir);
    if (n) qsort(list,n,sizeof *list,compare);
    for (size_t i=0;i<n;i++) {
        if (!depth && d->skip && !strcmp(list[i],d->skip)) { free(list[i]); continue; }
        if (ok) ok=hashItem(d,fd,list[i],depth+1);
        free(list[i]);
    }
    free(list);
    CC_SHA256_Update(&d->ctx,"",1);
    return ok;
}

static bool contents(Digest *d,int fd,off_t size) {
    char buf[32768];
    off_t total=0;
    for (;;) {
        ssize_t n=read(fd,buf,sizeof buf);
        if (!n) break;
        if (n<0 || (total+=n)>size) return false;
        CC_SHA256_Update(&d->ctx,buf,(CC_LONG)n);
    }
    d->files++;
    d->bytes+=total;
    return total==size;
}

static bool hashItem(Digest *d,int parent,const char *name,unsigned depth) {
    struct stat st,end;
    if (depth>64 || fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) ||
        st.st_uid!=getuid() || st.st_dev!=d->dev ||
        !(S_ISDIR(st.st_mode) || S_ISREG(st.st_mode))) return false;
    if (S_ISREG(st.st_mode) && st.st_nlink!=1 && (!d->check || !d->check(d->context,&st))) return false;
    int fd=openat(parent,name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if (fd<0) return false;
    if (depth) CC_SHA256_Update(&d->ctx,name,(CC_LONG)strlen(name)+1);
#define ADD(field) CC_SHA256_Update(&d->ctx,&st.field,sizeof st.field)
    ADD(st_mode); ADD(st_uid); ADD(st_gid);
    if (depth || !d->skip) ADD(st_mtimespec);
    ADD(st_flags);
    if (d->identities) { ADD(st_dev); ADD(st_ino); }
    if (S_ISREG(st.st_mode)) ADD(st_size);
#undef ADD
    bool ok=!fstat(fd,&end) && end.st_ino==st.st_ino && end.st_dev==st.st_dev;
    char attrs[16384];
    ssize_t n=flistxattr(fd,attrs,sizeof attrs,0);
    if (n<0) ok=false;
    for (char *p=attrs;ok && p<attrs+n;p+=strlen(p)+1) {
        ssize_t len=fgetxattr(fd,p,NULL,0,0,0);
        void *value=len>=0 ? malloc(len+1) : NULL;
        ok=value && fgetxattr(fd,p,value,len,0,0)==len;
        if (ok) {
            CC_SHA256_Update(&d->ctx,p,(CC_LONG)strlen(p)+1);
            CC_SHA256_Update(&d->ctx,&len,sizeof len);
            CC_SHA256_Update(&d->ctx,value,(CC_LONG)len);
        }
        free(value);
    }
    ok=ok && (S_ISDIR(st.st_mode) ? children(d,fd,depth) : contents(d,fd,st.st_size)) &&
        !fstat(fd,&end) && !memcmp(&st.st_ctimespec,&end.st_ctimespec,sizeof st.st_ctimespec) && (!d->sync || (S_ISDIR(st.st_mode) ? MMSyncDir(fd) : MMFullSyncFile(fd)));
    close(fd);
    return ok;
}

bool MMTrackedDigest(int parent,const char *name,char digest[65],uint64_t *files,uint64_t *bytes,
                     bool sync,MMAliasCheck check,void *context) {
    struct stat st;
    if (fstat(parent,&st) || strchr(name,'/')) return false;
    Digest d={.dev=st.st_dev,.sync=sync,.check=check,.context=context};
    CC_SHA256_Init(&d.ctx);
    if (!hashItem(&d,parent,name,0)) return false;
    unsigned char hash[32];
    CC_SHA256_Final(hash,&d.ctx);
    for (unsigned i=0;i<32;i++) snprintf(digest+2*i,3,"%02x",hash[i]);
    if (files) *files=d.files;
    if (bytes) *bytes=d.bytes;
    return true;
}

bool MMDigest(int parent,const char *name,char digest[65],uint64_t *files,uint64_t *bytes,bool sync) {
    return MMTrackedDigest(parent,name,digest,files,bytes,sync,NULL,NULL);
}

bool MMInventoryHash(int parent,const char *leaf,const char *skip,char digest[65]) {
    struct stat st;
    if (fstat(parent,&st) || strchr(leaf,'/')) return false;
    Digest d={.dev=st.st_dev,.identities=true,.skip=skip};
    CC_SHA256_Init(&d.ctx);
    if (!hashItem(&d,parent,leaf,0)) return false;
    unsigned char hash[32];
    CC_SHA256_Final(hash,&d.ctx);
    MMHash(hash,sizeof hash,digest);
    return true;
}
