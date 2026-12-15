#include "Probe/MMRead.h"
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <libproc.h>
#include <unistd.h>

static bool failList;
static int listSockets(struct proc_fdinfo *fds) {
    if (failList) return -1;
    *fds = (struct proc_fdinfo){.proc_fdtype=PROX_FDTYPE_SOCKET};
    return sizeof *fds;
}
static struct dirent *failRead(void) {
    errno = EIO;
    return NULL;
}

#define proc_pidinfo(pid,kind,arg,fds,size) listSockets(fds)
#define proc_pidfdinfo(pid,fd,kind,info,size) 0
#include "Probe/MMPorts.c"
#define readdir(dir) failRead()
#include "Probe/MMStaged.c"

int main(int argc, char **argv) {
    assert(argc == 2 && MMStartupVolumes());
    static MMProbe p;
    failList = true;
    MMPorts(&p);
    assert(p.reply.partial);
    p.reply.partial = 0;
    failList = false;
    MMPorts(&p);
    assert(p.reply.partial);
    p.reply.partial = 0;
    p.supportFD = MMStartupDir(argv[1]);
    struct stat st;
    assert(p.supportFD >= 0 && !fstat(p.supportFD,&st));
    p.dev = st.st_dev;
    MMStaged(&p);
    assert(p.reply.partial);
    close(p.supportFD);
    return 0;
}
