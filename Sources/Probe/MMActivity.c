#include "MMRead.h"
#include <libproc.h>
#include <string.h>
#include <unistd.h>

// One snapshot for both roots. Record both direct and repo-grouped prefixes
// without retaining filenames or inspecting a process's arguments.
typedef struct {
    char ids[MMMaxRows][33];
    unsigned count;
    uint64_t generation;
} Activity;

static bool observe(Activity *a, const MMProbe *p, const char *path) {
    size_t n = strlen(p->home);
    if (*path != '/' || strnlen(path,PATH_MAX) >= PATH_MAX-1) return false;
    if (strncasecmp(path,p->home,n) || path[n] != '/') return true;
    const char *part = path+n+1;
    if (!strncasecmp(part,"pilot-worktrees/",16)) part += 16;
    else if (!strncasecmp(part,".t3/worktrees/",14)) part += 14;
    else return true;
    for (unsigned depth = 0; depth < 2 && *part; depth++) {
        part += strcspn(part,"/");
        char hash[65];
        MMHash(path,part-path,hash);
        hash[32] = 0;
        unsigned i = 0;
        while (i < a->count && strcmp(a->ids[i],hash)) i++;
        if (i == a->count) {
            if (i == MMMaxRows) return false;
            strcpy(a->ids[a->count++],hash);
        }
        if (!*part) break;
        part++;
    }
    return true;
}

static bool process(Activity *a, MMProbe *p, pid_t pid) {
    struct proc_bsdinfo before, after;
    struct proc_vnodepathinfo cwd;
    struct proc_fdinfo fds[4096];
    if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&before,sizeof before) != sizeof before ||
        proc_pidinfo(pid,PROC_PIDVNODEPATHINFO,0,&cwd,sizeof cwd) != sizeof cwd ||
        !observe(a,p,cwd.pvi_cdir.vip_path)) return false;
    int n = proc_pidinfo(pid,PROC_PIDLISTFDS,0,fds,sizeof fds);
    if (n <= 0 || n == sizeof fds || n % sizeof *fds) return false;
    for (unsigned j = 0; j < n/sizeof *fds; j++) {
        if (fds[j].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath v;
        if (proc_pidfdinfo(pid,fds[j].proc_fd,PROC_PIDFDVNODEPATHINFO,&v,sizeof v) != sizeof v ||
            !observe(a,p,v.pvip.vip_path)) return false;
    }
    return proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&after,sizeof after) == sizeof after &&
        before.pbi_start_tvsec == after.pbi_start_tvsec && before.pbi_start_tvusec == after.pbi_start_tvusec;
}

const char *MMActivity(MMProbe *p, const MMRow *row, uint64_t generation) {
    Activity a = {.generation=generation};
    pid_t ids[4096];
#if MM_TEST_MODE
    // Only the fixture driver's children can be subjects in a test.
    int n = proc_listpids(PROC_PPID_ONLY,getppid(),ids,sizeof ids);
#else
    int n = proc_listpids(PROC_UID_ONLY,getuid(),ids,sizeof ids);
#endif
    if (n <= 0 || n == sizeof ids || n % sizeof *ids) return "activity_unknown";
    for (unsigned i = 0; i < n/sizeof *ids; i++) {
        if (ids[i] <= 1 || ids[i] == getpid()) continue;
        if (!process(&a,p,ids[i])) return "activity_unknown";
    }
    if (!a.generation) return "activity_unknown";
    for (unsigned i = 0; i < a.count; i++)
        if (!strcmp(a.ids[i],row->id)) return "active";
    return NULL;
}
