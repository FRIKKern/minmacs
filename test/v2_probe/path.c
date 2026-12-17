#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int links, foreign;
static int checkedStat(int fd, const char *name, struct stat *st, int flags) {
    assert(flags & AT_SYMLINK_NOFOLLOW);
    assert(strcmp(name,"beyond") && strcmp(name,"git"));
    if (!strcmp(name,"candidate")) links++;
    int rc = fstatat(fd,name,st,flags);
    if (!rc && !strcmp(name,"synthetic-volume")) { foreign++; st->st_dev = -1; }
    return rc;
}
static int checkedOpen(int fd, const char *name, int flags) {
    assert(strcmp(name,"synthetic-volume") && strcmp(name,"candidate") && strcmp(name,"beyond"));
    return openat(fd,name,flags);
}

#define fstatat checkedStat
#define openat checkedOpen
#define realpath(path, out) (abort(), (char *)NULL)
#include "Probe/MMRead.c"
#include "Probe/MMGit.c"
#undef realpath
#undef openat
#undef fstatat

int main(int argc, char **argv) {
    assert(argc == 2 && MMStartupVolumes());
    int dir = open(argv[1],O_DIRECTORY | O_CLOEXEC);
    assert(dir >= 0 && !mkdirat(dir,"synthetic-volume",0700));
    assert(!symlinkat("synthetic-volume",dir,"candidate"));
    char path[PATH_MAX];
    assert(snprintf(path,sizeof path,"%s/candidate/beyond/git",argv[1]) < (int)sizeof path);
    struct stat st;
    assert(!candidate(path,&st) && links == 1);
    assert(snprintf(path,sizeof path,"%s/synthetic-volume/beyond/git",argv[1]) < (int)sizeof path);
    assert(!candidate(path,&st) && foreign == 1);
    close(dir);
    return 0;
}
