#include "MMActor.h"
#include <sys/attr.h>
#include <sys/mount.h>
#include <uuid/uuid.h>
#include <pwd.h>
#include <sys/file.h>

bool MMVolume(int fd, char uuid[37]) {
    struct statfs fs;
    struct attrlist attrs={.bitmapcount=ATTR_BIT_MAP_COUNT,.volattr=ATTR_VOL_INFO|ATTR_VOL_UUID};
    struct { uint32_t length; uuid_t id; } out;
    if (fstatfs(fd,&fs) || !(fs.f_flags&MNT_LOCAL) || (fs.f_flags&MNT_REMOVABLE) ||
        strcmp(fs.f_fstypename,"apfs") || fgetattrlist(fd,&attrs,&out,sizeof out,0) ||
        out.length!=sizeof out || uuid_is_null(out.id)) return false;
    uuid_unparse_upper(out.id,uuid);
    return true;
}

bool MMActorOpen(MMActor *a) {
    a->repo=-1;
#ifndef MM_TEST_MODE
    struct passwd *user=getpwuid(getuid());
    if (!user || strlcpy(a->home,user->pw_dir,PATH_MAX)>=PATH_MAX ||
        snprintf(a->root,PATH_MAX,"%s/Library/Application Support/MinMacs",a->home)>=PATH_MAX) return false;
#else
    if (!*a->root) return false;
    strcpy(a->home,a->root);
#endif
    if (!MMStartupVolumes()) return false;
    a->homeFD=MMStartupDir(a->home);
    a->supportFD=MMStartupDir(a->root);
    struct stat st,home;
    if (a->homeFD<0 || a->supportFD<0 || fstat(a->homeFD,&home) || fstat(a->supportFD,&st) ||
        st.st_uid!=getuid() || home.st_uid!=getuid() || st.st_dev!=home.st_dev || (st.st_mode&022) ||
        !MMVolume(a->homeFD,a->volume)) return false;
    a->dev=st.st_dev;
#ifndef MM_TEST_MODE
    if (!MMVolumePolicy(a)) return false;
#endif
    a->dir=-1;
    if (a->migrating && MMStudioStop(a)) return false;
    a->dir=MMPrivateDir(a->supportFD,"v2",a->migrating);
    if (a->dir<0) return false;
    a->lock=fcntl(a->dir,F_DUPFD_CLOEXEC,0);
    return a->lock>=0 && !flock(a->lock,LOCK_EX|LOCK_NB);
}

static int onVolume(int base,const char *relative,dev_t dev) {
    char path[PATH_MAX];
    if (strlcpy(path,relative,sizeof path)>=sizeof path) return -1;
    int fd=fcntl(base,F_DUPFD_CLOEXEC,0);
    char *cursor=path,*part;
    while (fd>=0 && (part=strsep(&cursor,"/"))) {
        struct stat st,opened;
        int next=-1;
        if (*part && strcmp(part,".") && strcmp(part,"..") &&
            !fstatat(fd,part,&st,AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode) && st.st_dev==dev)
            next=openat(fd,part,O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC);
        close(fd);
        if (next>=0 && (fstat(next,&opened) || opened.st_ino!=st.st_ino || opened.st_dev!=dev)) {
            close(next);
            return -1;
        }
        fd=next;
    }
    return fd;
}

// A nonnegative result is a pinned parent. MMStartupDir walks every
// component with no-follow and refuses non-startup devices before open.
int MMRemovalWallWhyNot(const MMActor *a, const char *path, char leaf[NAME_MAX+1]) {
    size_t n=strlen(a->home);
    dev_t dev=a->dev;
    const char *allowed=a->volume;
    int base=-1;
    if (!n || strncmp(a->home,path,n) || path[n]!='/') {
        for (unsigned i=0;i<a->volumes;i++) {
            const MMAllowedVolume *v=a->extra+i;
            n=strlen(v->root);
            if (strncmp(path,v->root,n) || path[n]!='/') continue;
            base=v->fd;
            dev=v->dev;
            allowed=v->uuid;
            break;
        }
        if (base<0) return -1;
    }
    if (!strchr(path+n+1,'/') || !strncasecmp(path+n+1,".Trash/",7) ||
        !strncasecmp(path+n+1,".Trashes/",9) || !strncasecmp(path+n+1,".minmacs-quarantine/",20)) return -1;
#ifdef MM_TEST_MODE
    if (!strncasecmp(path+n+1,"v2/",3) || !strncasecmp(path+n+1,"staged/",7)) return -1;
#else
    if (!strncasecmp(path,a->root,strlen(a->root)) || !strncasecmp(a->root,path,strlen(path))) return -1;
#endif
    char parent[PATH_MAX],uuid[37];
    if (strlcpy(parent,path,sizeof parent)>=sizeof parent) return -1;
    char *slash=strrchr(parent,'/');
    *slash++=0;
    if (!*slash || !strcmp(slash,".") || !strcmp(slash,"..") ||
        strlcpy(leaf,slash,NAME_MAX+1)>NAME_MAX) return -1;
    int fd=base<0 ? MMStartupDir(parent) : onVolume(base,parent+n+1,dev);
    if (fd<0) return -1;
    char actual[PATH_MAX];
    struct stat st;
    if (!fstat(fd,&st) && st.st_uid==getuid() && st.st_dev==dev && MMVolume(fd,uuid) &&
        !strcmp(uuid,allowed) && !fcntl(fd,F_GETPATH,actual) && !strcmp(actual,parent) &&
        (MMAbsent(fd,leaf) || (!fstatat(fd,leaf,&st,AT_SYMLINK_NOFOLLOW) &&
        st.st_dev==dev && st.st_uid==getuid() &&
        ((S_ISREG(st.st_mode) && st.st_nlink==1) || S_ISDIR(st.st_mode))))) return fd;
    close(fd);
    return -1;
}
