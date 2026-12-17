// SQLite must never create a journal or touch the shared-memory file. Give
// its WAL reader private memory and only two already-opened read descriptors.
// Discard the result if either source changed during the read.
#include "MMRead.h"
#include <fcntl.h>
#include <sqlite3.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef struct { sqlite3_file base; int fd; } File;
static int files[2];
static struct stat original[2];
static unsigned char pages[32][32768];

static int finish(sqlite3_file *f) { (void)f; return SQLITE_OK; }
static int lock(sqlite3_file *f, int level) { (void)f; (void)level; return SQLITE_OK; }
static int reserved(sqlite3_file *f, int *out) { (void)f; *out = 0; return SQLITE_OK; }
static int control(sqlite3_file *f, int op, void *data) {
    (void)f; (void)op; (void)data;
    return SQLITE_NOTFOUND;
}
static int sector(sqlite3_file *f) { (void)f; return 4096; }
// A clean close can leave a WAL-mode header but no WAL. SQLite would
// otherwise try to open/create a sidecar our read-only VFS cannot supply.
// Only the solitary database gets this flag. A live WAL must be replayed,
// and we recheck both names and the database generation before publishing.
static int characteristics(sqlite3_file *f) {
    return ((File *)f)->fd == files[0] && files[1] < 0 ? SQLITE_IOCAP_IMMUTABLE : 0;
}
static int size(sqlite3_file *f, sqlite3_int64 *out) {
    struct stat st;
    if (fstat(((File *)f)->fd,&st)) return SQLITE_IOERR;
    *out = st.st_size;
    return SQLITE_OK;
}
static int readAt(sqlite3_file *f, void *data, int n, sqlite3_int64 offset) {
    ssize_t got = pread(((File *)f)->fd,data,n,offset);
    if (got < 0) return SQLITE_IOERR_READ;
    if (got == n) return SQLITE_OK;
    memset((char *)data+got,0,n-got);
    return SQLITE_IOERR_SHORT_READ;
}
static int refuse(sqlite3_file *f, const void *data, int n, sqlite3_int64 offset) {
    (void)f; (void)data; (void)n; (void)offset;
    return SQLITE_READONLY;
}
static int truncateFile(sqlite3_file *f, sqlite3_int64 n) {
    (void)f; (void)n;
    return SQLITE_READONLY;
}
static int map(sqlite3_file *f, int i, int n, int extend, void volatile **out) {
    (void)f; (void)extend;
    if (n != 32768 || (unsigned)i >= 32) return SQLITE_IOERR;
    *out = pages[i];
    return SQLITE_OK;
}
static int shmLock(sqlite3_file *f, int i, int n, int flags) {
    (void)f; (void)i; (void)n; (void)flags;
    return SQLITE_OK;
}
static void barrier(sqlite3_file *f) { (void)f; }
static const sqlite3_io_methods methods = {
    .iVersion=2,.xClose=finish,.xRead=readAt,.xWrite=refuse,.xTruncate=truncateFile,
    .xSync=lock,.xFileSize=size,.xLock=lock,.xUnlock=lock,.xCheckReservedLock=reserved,
    .xFileControl=control,.xSectorSize=sector,.xDeviceCharacteristics=characteristics,
    .xShmMap=map,.xShmLock=shmLock,.xShmBarrier=barrier,.xShmUnmap=lock
};
static int accessFile(sqlite3_vfs *v, const char *name, int flags, int *exists) {
    (void)v; (void)flags;
    *exists = !strcmp(name,"/chain") || (!strcmp(name,"/chain-wal") && files[1] >= 0);
    return SQLITE_OK;
}
static int openFile(sqlite3_vfs *v, const char *name, sqlite3_file *f, int flags, int *actual) {
    (void)v; (void)flags;
    if (!name || (strcmp(name,"/chain") && strcmp(name,"/chain-wal"))) return SQLITE_CANTOPEN;
    int fd = files[!!strcmp(name,"/chain")];
    if (fd < 0) return SQLITE_CANTOPEN;
    ((File *)f)->fd = fd;
    f->pMethods = &methods;
    if (actual) *actual = SQLITE_OPEN_READONLY;
    return SQLITE_OK;
}
static int noDelete(sqlite3_vfs *v, const char *name, int sync) {
    (void)v; (void)name; (void)sync;
    return SQLITE_READONLY;
}
static int fullPath(sqlite3_vfs *v, const char *name, int n, char *out) {
    (void)v;
    return strlcpy(out,name,n) < (size_t)n ? SQLITE_OK : SQLITE_CANTOPEN;
}

int main(int argc, char **argv) {
    if (argc != 3 || argv[1][0] != '/' || !MMToken(argv[2],64)) return 64;
    if (!MMStartupVolumes()) return 1;
    int dir = MMStartupDir(argv[1]);
    const char *names[] = {"minmacs.sqlite","minmacs.sqlite-wal"};
    if (dir < 0 || !MMAbsent(dir,"minmacs.sqlite-journal")) return 1;
    struct stat parent;
    if (fstat(dir,&parent)) return 1;
    for (int i = 0; i < 2; i++) {
        files[i] = MMRegular(dir,names[i],parent.st_dev);
        if (i && files[i] < 0 && MMAbsent(dir,names[i])) continue;
        struct stat *s = &original[i];
        if (fstat(files[i],s) || !S_ISREG(s->st_mode) || s->st_nlink != 1 || s->st_uid != getuid() ||
            s->st_dev != parent.st_dev) return 1;
    }
    sqlite3_vfs v = *sqlite3_vfs_find(NULL);
    v.zName = "mm_read";
    v.szOsFile = sizeof(File);
    v.xOpen = openFile;
    v.xAccess = accessFile;
    v.xFullPathname = fullPath;
    v.xDelete = noDelete;
    sqlite3_vfs_register(&v,0);
    sqlite3 *db;
    if (sqlite3_open_v2("/chain",&db,SQLITE_OPEN_READONLY,v.zName)) return 1;
    sqlite3_db_config(db,SQLITE_DBCONFIG_TRUSTED_SCHEMA,0,NULL);
    sqlite3_stmt *q;
    if (sqlite3_prepare_v3(db,"SELECT state FROM rows WHERE rid=? AND tbl='undo' ORDER BY row DESC LIMIT 1",
        -1,SQLITE_PREPARE_NO_VTAB,&q,NULL) || sqlite3_bind_text(q,1,argv[2],-1,SQLITE_STATIC) ||
        sqlite3_step(q) != SQLITE_ROW) return 1;
    const char *state = (const char *)sqlite3_column_text(q,0);
    if (!state || !MMToken(state,47) || (size_t)sqlite3_column_bytes(q,0) != strlen(state)) return 1;
    for (int i = 0; i < 2; i++) {
        if (files[i] < 0) {
            if (!MMAbsent(dir,names[i])) return 1;
            continue;
        }
        struct stat s, before = original[i];
        if (fstatat(dir,names[i],&s,AT_SYMLINK_NOFOLLOW) || s.st_ino != before.st_ino ||
            s.st_size != before.st_size || memcmp(&s.st_ctimespec,&before.st_ctimespec,sizeof s.st_ctimespec)) return 1;
    }
    if (!MMAbsent(dir,"minmacs.sqlite-journal")) return 1;
    fputs(state,stdout);
    sqlite3_finalize(q);
    sqlite3_close(db);
    return 0;
}
