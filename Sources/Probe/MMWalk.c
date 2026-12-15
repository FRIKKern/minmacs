#include "MMRead.h"
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/mount.h>
#include <sys/snapshot.h>
#include <sys/vnode.h>
#include <time.h>
#include <unistd.h>

MMRow *MMAdd(MMProbe *p, const char *kind, const char *id, const char *owner) {
    if (p->reply.count == MMMaxRows) {
        p->reply.partial = 1;
        return NULL;
    }
    MMRow *r = &p->reply.rows[p->reply.count++];
    strlcpy(r->id, id, sizeof r->id);
    strlcpy(r->kind, kind, sizeof r->kind);
    strlcpy(r->owner, owner, sizeof r->owner);
    strcpy(r->grade, "V");
    strcpy(r->reason, "unknown");
    r->bytes = MMUnknownSize;
    return r;
}

typedef struct __attribute__((packed,aligned(4))) {
    uint32_t length;
    attribute_set_t got;
    attrreference_t name;
    dev_t dev;
    fsobj_type_t type;
    struct timespec mtime;
    uint32_t mode;
    uint64_t ino;
    uint32_t links;
    off_t size, allocated;
} Entry;

enum { Slots = 1 << 19 };
typedef struct {
    uint64_t *seen, total;
    unsigned count;
    bool tree;
    const char *registration;
    dev_t dev;
    CC_SHA256_CTX digest;
} Walk;

// One device per walk, so inode alone completes the key. Refuse a partial
// traversal as a source of eligibility, even when some bytes were measurable.
static const char *walk(Walk *w,int dir,unsigned depth,bool registrations,bool refs) {
    if (depth > 48) return "depth_limit";
    struct attrlist attrs = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID |
                      ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCESSMASK | ATTR_CMN_FILEID,
        .fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE
    };
    _Alignas(4) char buf[32768];
    for (;;) {
        int n = getattrlistbulk(dir, &attrs, buf, sizeof buf, FSOPT_PACK_INVAL_ATTRS);
        if (n <= 0) return n ? "unreadable" : NULL;
        const char *at = buf;
        for (int i = 0; i < n; i++) {
            const Entry *e = (const Entry *)at;
            if (e->length < offsetof(Entry,links) || e->length > (size_t)(buf+sizeof buf-at) ||
                (e->got.commonattr & attrs.commonattr) != attrs.commonattr) return "incomplete";
            at += e->length;
            const char *name = (const char *)&e->name + e->name.attr_dataoffset;
            if (e->dev != w->dev) return "volume";
            if (++w->count > Slots/2) return "entry_limit";
            if (w->tree && ((!strcasecmp(name, ".git") && depth) || !strcasecmp(name, ".gitmodules")))
                return "nested_repo";
            if (e->type != VREG && e->type != VDIR) {
                if (w->tree) return "link_or_special";
                continue;
            }
            // Still validate every registration before invoking Git. Only
            // this checkout contributes to the hash, and sibling removal
            // changes the container mtime even when our admin is unchanged.
            bool container=w->registration && !depth && !strcmp(name,"worktrees");
            bool exclude=(registrations && strcmp(name,w->registration)) ||
                (container && !*w->registration);
            CC_SHA256_CTX saved;
            if (exclude) saved=w->digest;
            CC_SHA256_Update(&w->digest, name, (CC_LONG)strlen(name)+1);
            CC_SHA256_Update(&w->digest, &e->type, sizeof e->type);
            if (!container) CC_SHA256_Update(&w->digest, &e->mtime, sizeof e->mtime);
            CC_SHA256_Update(&w->digest, &e->mode, sizeof e->mode);
            CC_SHA256_Update(&w->digest, &e->ino, sizeof e->ino);
            if (e->type == VDIR) {
                int child = MMDir(dir, name, w->dev);
                if (child < 0) return "volume";
                const char *why = walk(w,child,depth+1,container,refs || !strcmp(name,"refs"));
                close(child);
                if (why) return why;
                CC_SHA256_Update(&w->digest, "\0", 1);
                if (exclude) w->digest=saved;
                continue;
            }
            if (exclude) return "incomplete";
            if (e->length < sizeof *e || (e->got.fileattr & attrs.fileattr) != attrs.fileattr || !e->ino || e->allocated < 0)
                return "incomplete";
            if (w->tree && e->links != 1) return "hardlink";
            CC_SHA256_Update(&w->digest, &e->size, sizeof e->size);
            if (w->registration && (refs || !strcmp(name,"HEAD") || !strcmp(name,"packed-refs") ||
                !strcmp(name,"config") || !strcmp(name,"config.worktree"))) {
                int fd=MMRegular(dir,name,w->dev);
                if (fd<0) return "unreadable";
                char data[8192];
                off_t left=e->size;
                while (left>0) {
                    ssize_t got=read(fd,data,sizeof data);
                    if (got<=0 || got>left) break;
                    CC_SHA256_Update(&w->digest,data,(CC_LONG)got);
                    left-=got;
                }
                close(fd);
                if (left) return "incomplete";
            }
            unsigned slot = (e->ino * 2654435761u) & (Slots-1);
            while (w->seen[slot] && w->seen[slot] != e->ino) slot = (slot+1) & (Slots-1);
            if (!w->seen[slot]) {
                w->seen[slot] = e->ino;
                w->total += e->allocated;
            }
        }
    }
}

static void measure(MMProbe *p,int dir,MMRow *row,char hash[65],const char *registration) {
    Walk w = {.registration=registration, .dev=p->dev, .tree=hash != NULL, .seen=calloc(Slots, sizeof(uint64_t))};
    CC_SHA256_Init(&w.digest);
    const char *why = w.seen ? walk(&w,dir,0,false,false) : "memory";
    free(w.seen);
    if (why) { strcpy(row->reason, why); return; }
    row->bytes = w.total;
    row->measuredWall = time(NULL);
    if (hash) {
        unsigned char sum[32];
        CC_SHA256_Final(sum, &w.digest);
        MMHash(sum, sizeof sum, hash);
    } else strcpy(row->reason, "metadata_only");
}

void MMMeasure(MMProbe *p,int dir,MMRow *row,char hash[65]) {
    measure(p,dir,row,hash,NULL);
}

bool MMGitMetadata(MMProbe *p,int common,const char *registration,char hash[65]) {
    MMRow row={.bytes=MMUnknownSize};
    int fd=openat(common,".",O_DIRECTORY|O_CLOEXEC);
    if (fd<0) return false;
    measure(p,fd,&row,hash,registration);
    close(fd);
    return row.bytes!=MMUnknownSize;
}

static bool group(MMProbe *p, int fd) {
    int copy = fcntl(fd,F_DUPFD_CLOEXEC,0);
    if (copy < 0) { p->reply.partial = 1; return false; }
    DIR *dir = fdopendir(copy);
    if (!dir) { close(copy); p->reply.partial = 1; return false; }
    bool children = false;
    struct dirent *entry;
    for (;;) {
        errno = 0;
        entry = readdir(dir);
        if (!entry) {
            if (errno) p->reply.partial = 1;
            break;
        }
        if (entry->d_type == DT_UNKNOWN) p->reply.partial = 1;
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        if (entry->d_type == DT_DIR) { children = true; break; }
    }
    rewinddir(dir);
    closedir(dir);
    return children;
}

static void scan(MMProbe *p, int fd, const char *root, const char *owner, unsigned depth, MMVisit visit) {
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); p->reply.partial = 1; return; }
    struct dirent *entry;
    for (;;) {
        errno = 0;
        entry = readdir(dir);
        if (!entry) {
            if (errno) p->reply.partial = 1;
            break;
        }
        const char *name = entry->d_name;
        if (!strcmp(name,".") || !strcmp(name,"..")) continue;
        struct stat st;
        if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW)) { p->reply.partial = 1; continue; }
        if (!S_ISDIR(st.st_mode) && !S_ISLNK(st.st_mode)) continue;
        char path[PATH_MAX], hash[65];
        if (snprintf(path,sizeof path,"%s/%s",root,name) >= (int)sizeof path) {
            p->reply.partial = 1;
            continue;
        }
        int sub = MMDir(fd,name,p->dev);
        if (sub < 0 && S_ISDIR(st.st_mode)) p->reply.partial = 1;
        if (sub >= 0 && !depth && MMAbsent(sub,".git") && group(p,sub)) {
            scan(p,sub,path,owner,1,visit);
            continue;
        }
        MMHash(path,strlen(path),hash);
        hash[32] = 0;
        if (!*p->select || !strcmp(p->select,hash)) {
            MMRow *r = MMAdd(p,"trees",hash,owner);
            if (!r) { if (sub >= 0) close(sub); break; }
            r->dev = (uint32_t)st.st_dev;
            r->ino = st.st_ino;
            if (sub < 0) strcpy(r->reason,"volume_or_link");
            else if (MMAbsent(sub,".git")) strcpy(r->reason,"unregistered");
            else if (visit) visit(p,r,sub,path);
            else strcpy(r->reason,"pending");
        }
        if (sub >= 0) close(sub);
    }
    closedir(dir);
}

void MMDiscover(MMProbe *p, MMVisit visit) {
    const char *roots[] = {"pilot-worktrees",".t3/worktrees"};
    for (int i = 0; i < 2; i++) {
        int fd = MMDir(p->homeFD,roots[i],p->dev);
        if (fd < 0) {
            if (errno != ENOENT) p->reply.partial = 1;
            continue;
        }
        char path[PATH_MAX];
        if (snprintf(path,sizeof path,"%s/%s",p->home,roots[i]) >= (int)sizeof path) { close(fd); p->reply.partial = 1; continue; }
        scan(p,fd,path,i ? "t3-worktrees" : "pilot-worktrees",0,visit);
    }
}

void MMOwners(MMProbe *p, unsigned slice) {
    const char *paths[] = {"Library/Caches","actions-runners",".t3/userdata",".claude",".codex"};
    const char *owners[] = {"caches","actions-runners","t3db","claude","codex"};
    if (slice < 5) {
        MMRow *r = MMAdd(p,"disk",owners[slice],owners[slice]);
        int fd = MMDir(p->homeFD,paths[slice],p->dev);
        if (fd >= 0) {
            MMMeasure(p,fd,r,NULL);
            if (r->bytes == MMUnknownSize) p->reply.partial = 1;
            if (slice == 1) strcpy(r->reason,"protected_workspace");
            if (slice >= 3 && !MMRegistryHas(p,"agents",slice == 3 ? "claude-code" : "codex"))
                strcpy(r->reason,"unknown_agent");
            close(fd);
        } else if (errno != ENOENT) p->reply.partial = 1;
        return;
    }
    MMRow *preboot = MMAdd(p,"disk","preboot","preboot");
    MMRow *snap = MMAdd(p,"disk","snapshot","snapshot");
#if !MM_TEST_MODE
    struct statfs *mounts;
    int n = getmntinfo(&mounts, MNT_NOWAIT);
    for (int i = 0; i < n; i++) {
        struct statfs m = mounts[i];
        if (!(m.f_flags & MNT_LOCAL) || (m.f_flags & MNT_REMOVABLE) || strcmp(m.f_fstypename,"apfs")) continue;
        if (!strcmp(m.f_mntonname,"/System/Volumes/Preboot"))
            snprintf(preboot->reason,sizeof preboot->reason,"blocks_%llu",m.f_blocks-m.f_bfree);
        if (strcmp(m.f_mntonname,"/System/Volumes/Data")) continue;
        int fd = open(m.f_mntonname,O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        struct attrlist a = {.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_NAME};
        char buf[32768];
        int count = fs_snapshot_list(fd,&a,buf,sizeof buf,0);
        if (count >= 0) snprintf(snap->reason,sizeof snap->reason,"count_%d",count);
        close(fd);
    }
#else
    (void)preboot; (void)snap;
#endif
}
