// Start with the real chain reader and a fixture SQLite database. Replace
// only the private copy beside this probe, then try each incomplete reply.
#include "Daemon/MMInventory.c"
#include <assert.h>

int main(int argc, char **argv) {
    assert(argc == 2);
    static MMReply reply;
    MMCoverage('S');
    uint64_t now = MMSeconds();
    assert(MMProbeRun(argv[1],"fixture","staged",NULL,&reply));
    assert(reply.count == 1 && !strcmp(reply.rows[0].reason,"waiting"));
    assert(merge("staged",NULL,&reply,now-20));
    MMRow old = current.index.rows[0];
    assert(old.observed == now-20);
    char helper[PATH_MAX];
    assert(MMExecutable(helper,"minmacs-chain") && !unlink(helper));
    const char *scripts[] = {NULL,"exit 1","exit 0","printf 'done\\000extra'","printf don",
                             "printf done; exit 1","exec /bin/sleep 5","exec 1>&-; exec /bin/sleep 5"};
    for (unsigned i = 0; i < sizeof scripts/sizeof *scripts; i++) {
        if (scripts[i]) {
            int fd = open(helper,O_CREAT | O_EXCL | O_WRONLY,0700);
            assert(fd >= 0 && dprintf(fd,"#!/bin/sh\n%s\n",scripts[i]) > 0 && !close(fd));
        }
        memset(&reply,0,sizeof reply);
        assert(MMProbeRun(argv[1],"fixture","staged",NULL,&reply));
        assert(reply.partial && !merge("staged",NULL,&reply,now));
        assert(current.index.count == 1 && !memcmp(&old,current.index.rows,sizeof old));
        if (scripts[i]) assert(!unlink(helper));
    }
    return 0;
}
