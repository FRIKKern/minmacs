#include "MMInventory.h"
#include "Actor/MMChannel.h"
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>

static MMDelivery delivery;
static int channel = -1;
static pid_t child;
#ifdef MM_TEST_MODE
extern const char *MMActorOptions[12];
#endif

static bool launch(void) {
    if (channel >= 0) return true;
    if (child > 1 && !waitpid(child,NULL,WNOHANG)) return false;
    char exe[PATH_MAX];
#ifdef MM_TEST_MODE
    if (!MMExecutable(exe,"minmacs-act-test")) return false;
    char *args[20] = {exe,"serve","--root",(char *)MMInventoryHome()};
    for (int i = 0; MMActorOptions[i]; i++) args[4+i] = (char *)MMActorOptions[i];
#else
    if (!MMExecutable(exe,"minmacs-act")) return false;
    char *args[] = {exe,"serve",NULL};
#endif
    int pair[2];
    if (socketpair(AF_UNIX,SOCK_STREAM,0,pair)) return false;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t files;
    posix_spawnattr_init(&attr);
    posix_spawn_file_actions_init(&files);
    char *env[] = {"LC_ALL=C",NULL};
    struct timeval timeout = {3,0};
    bool ok = !fcntl(pair[0],F_SETFD,FD_CLOEXEC) && !fcntl(pair[1],F_SETFD,FD_CLOEXEC) &&
        !setsockopt(pair[0],SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout) &&
        !setsockopt(pair[0],SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof timeout) &&
        !posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&files,pair[1],3) &&
        !posix_spawn_file_actions_addopen(&files,0,"/dev/null",O_RDONLY,0) &&
        !posix_spawn_file_actions_addopen(&files,1,"/dev/null",O_WRONLY,0) &&
        !posix_spawn_file_actions_addinherit_np(&files,2) &&
        !posix_spawn(&child,exe,&files,&attr,args,env);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attr);
    close(pair[1]);
    if (ok) channel = pair[0];
    else close(pair[0]);
    return ok;
}

static void resolve(MMProbe *p, MMRow *tree, int fd, const char *path) {
    for (unsigned i=0; i<delivery.count; i++) {
        MMTarget *t = delivery.targets+i;
        MMRow *r = &t->row;
        if (strcmp(*r->rid ? r->rid : r->id,tree->id)) continue;
        if (!MMGitPathsForTree(p,fd,t->admin,t->common)) continue;
        if (!*r->rid) strcpy(t->path,path);
        else {
            const char *names[] = {".env",".env.local","node_modules","target"};
            for (unsigned k=0; k<4; k++) {
                char key[96], hash[65];
                int n = snprintf(key,sizeof key,"%s/%s",tree->id,names[k]);
                MMHash(key,n,hash);
                if (!strncmp(hash,r->id,32) &&
                    snprintf(t->path,sizeof t->path,"%s/%s",path,names[k]) >= PATH_MAX) *t->path = 0;
            }
        }
    }
}

// Called only by the serial core socket thread, outside the inventory lock.
bool MMBridge(const MMState *s, const MMRequest *q, const char *canonical, uint64_t expires,
              const MMRow **rows, unsigned count, char *jobs) {
    // Repeating exactly one live proposal does not require another
    // discovery walk. Never skip delivery after a channel failure.
    if (count && channel>=0 && delivery.count && !strcmp(canonical,delivery.canonical)) {
        char byte;
        if (recv(channel,&byte,1,MSG_PEEK|MSG_DONTWAIT)<0 && errno==EAGAIN) return true;
        close(channel);
        channel=-1;
    }
    memset(&delivery,0,MMDeliveryHeader);
    strcpy(delivery.host,s->host);
    strcpy(delivery.run,s->run);
    delivery.uid = getuid();
    strcpy(delivery.filter,q->filter);
    delivery.cursor = q->cursor;
    delivery.limit = q->limit;
    if (!launch()) return false;
    if (count) {
        delivery.count = count;
        delivery.expires = expires;
        strcpy(delivery.canonical,canonical);
        strcpy(delivery.mode,q->mode);
        MMHash(canonical,strlen(canonical),delivery.hash);
        strlcpy(delivery.id,delivery.hash,sizeof delivery.id);
        for (unsigned i=0; i<count; i++) delivery.targets[i] = (MMTarget){.row=*rows[i]};
        static MMProbe p;
        p.reply.count = 0;
        strcpy(p.home,MMInventoryHome());
        struct stat st;
        if (!MMStartupVolumes() || (p.homeFD=MMStartupDir(p.home)) < 0) {
            delivery.count=0;
            return false;
        }
        if (!fstat(p.homeFD,&st)) {
            p.dev = st.st_dev;
            MMDiscover(&p,resolve);
        }
        close(p.homeFD);
        for (unsigned i=0; i<count; i++) if (!*delivery.targets[i].path) {
            delivery.count=0;
            return false;
        }
    }
    uint32_t length;
    static char reply[62000];
    if (!MMTransfer(channel,&delivery,MMDeliveryHeader+count*sizeof(MMTarget),true) ||
        !MMTransfer(channel,&length,sizeof length,false) || length >= sizeof reply ||
        !MMTransfer(channel,reply,length,false)) {
        close(channel);
        channel = -1;
        return false;
    }
    reply[length] = 0;
    if (jobs) strcpy(jobs,reply);
    return true;
}
