#include "MMProbe.h"
#include <limits.h>
#include <libproc.h>
#include <string.h>
#include <unistd.h>

// One snapshot for both roots. Record both direct and repo-grouped prefixes
// without retaining filenames or inspecting a process's arguments.
static bool observe(const char *home, const MMRow *const rows[], unsigned count, bool occupied[], const char *path) {
    size_t n = strlen(home);
    if (*path != '/' || strnlen(path,PATH_MAX) >= PATH_MAX-1) return false;
    if (strncasecmp(path,home,n) || path[n] != '/') return true;
    const char *part = path+n+1;
    if (!strncasecmp(part,"pilot-worktrees/",16)) part += 16;
    else if (!strncasecmp(part,".t3/worktrees/",14)) part += 14;
    else return true;
    for (unsigned depth = 0; depth < 2 && *part; depth++) {
        part += strcspn(part,"/");
        char hash[65];
        MMHash(path,part-path,hash);
        hash[32] = 0;
        for (unsigned i = 0; i < count; i++) {
            const MMRow *r = rows[i];
            if (!strcmp(*r->rid ? r->rid : r->id,hash)) occupied[i] = true;
        }
        if (!*part) break;
        part++;
    }
    return true;
}

static bool process(const char *home, const MMRow *const rows[], unsigned count, bool occupied[], pid_t pid) {
    struct proc_bsdinfo before, after;
    struct proc_vnodepathinfo cwd;
    struct proc_fdinfo fds[4096];
    if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&before,sizeof before) != sizeof before ||
        proc_pidinfo(pid,PROC_PIDVNODEPATHINFO,0,&cwd,sizeof cwd) != sizeof cwd ||
        !observe(home,rows,count,occupied,cwd.pvi_cdir.vip_path)) return false;
    int n = proc_pidinfo(pid,PROC_PIDLISTFDS,0,fds,sizeof fds);
    if (n <= 0 || n >= (int)sizeof fds || n % sizeof *fds) return false;
    for (unsigned j = 0; j < n/sizeof *fds; j++) {
        if (fds[j].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath v;
        if (proc_pidfdinfo(pid,fds[j].proc_fd,PROC_PIDFDVNODEPATHINFO,&v,sizeof v) != sizeof v ||
            !observe(home,rows,count,occupied,v.pvip.vip_path)) return false;
    }
    return proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&after,sizeof after) == sizeof after &&
        before.pbi_start_tvsec == after.pbi_start_tvsec && before.pbi_start_tvusec == after.pbi_start_tvusec;
}

bool MMActivity(const char *home, const MMRow *const rows[], unsigned count, bool occupied[]) {
    if (!*home) return false;
    pid_t ids[4096];
#if MM_TEST_MODE
    // Only the fixture driver's children can be subjects in a test.
    pid_t driver=getppid();
#ifdef MM_ACTOR_BUILD
    // The actor is a child of the fixture daemon, one level below the driver.
    struct proc_bsdinfo daemon;
    if (proc_pidinfo(driver,PROC_PIDTBSDINFO,0,&daemon,sizeof daemon)!=sizeof daemon ||
        daemon.pbi_ppid<=1) return false;
    driver=daemon.pbi_ppid;
#endif
    int n = proc_listpids(PROC_PPID_ONLY,driver,ids,sizeof ids);
#else
    int n = proc_listpids(PROC_UID_ONLY,getuid(),ids,sizeof ids);
#endif
    if (n <= 0 || n >= (int)sizeof ids || n % sizeof *ids) return false;
    for (unsigned i = 0; i < n/sizeof *ids; i++) {
        if (ids[i] <= 1 || ids[i] == getpid()) continue;
        if (!process(home,rows,count,occupied,ids[i])) return false;
    }
    return true;
}
