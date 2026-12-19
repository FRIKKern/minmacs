#include "MMInventory.h"
#include "Actor/MMPreview.h"
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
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

static char paths[MMMaxRows][PATH_MAX];
static const MMReply *indexRows;

static void observe(const char *id,const char *path) {
    for (unsigned i=0;i<indexRows->count;i++) {
        const MMRow *r=indexRows->rows+i;
        if (strcmp(r->kind,"trees")) continue;
        if (!strcmp(r->id,id)) strcpy(paths[i],path);
        if (strcmp(r->rid,id)) continue;
        const char *names[]={".env",".env.local","node_modules","target"};
        for (unsigned k=0;k<4;k++) {
            char key[96],hash[65];
            int n=snprintf(key,sizeof key,"%s/%s",id,names[k]);
            MMHash(key,n,hash);
            if (!strncmp(hash,r->id,32) && snprintf(paths[i],PATH_MAX,"%s/%s",path,names[k])>=PATH_MAX)
                *paths[i]=0;
        }
    }
}

// Only path names are reusable. An event, coverage loss or index merge
// advances generation. Never reuse a partial walk or a Git registration.
static bool indexPaths(MMProbe *p,const MMInventory *inv) {
    static bool valid;
    static uint64_t generation;
    if (valid && generation==inv->generation) return true;
    valid=false;
    indexRows=&inv->index;
    for (unsigned i=0;i<indexRows->count;i++) *paths[i]=0;
    p->reply.count=p->reply.partial=0;
    p->observePath=observe;
    MMDiscover(p,NULL);
    indexRows=NULL;
    if (p->reply.partial) return false;
    generation=inv->generation;
    valid=true;
    return true;
}

static bool resolve(MMProbe *p,const MMInventory *inv,const MMRow *row,MMTarget *t) {
    const char *path=paths[row-inv->index.rows];
    if (!MMHomePath(p,path)) return false;
    strcpy(t->path,path);
    char tree[PATH_MAX],id[65];
    strcpy(tree,path);
    if (*row->rid) {
        char *leaf=strrchr(tree,'/');
        if (!leaf) return false;
        *leaf=0;
    }
    MMHash(tree,strlen(tree),id);
    id[32]=0;
    if (strcmp(id,*row->rid ? row->rid : row->id) || !MMHomePath(p,tree)) return false;
    int fd=MMDir(p->homeFD,tree+strlen(p->home)+1,p->dev);
    if (fd<0) return false;
    bool ok=MMGitPathsForTree(p,fd,t->admin,t->common);
    close(fd);
    return ok;
}

static int byID(const void *a,const void *b) {
    const MMRow *const *left=a,*const *right=b;
    return strcmp((*left)->id,(*right)->id);
}

// Serial socket thread only. Resolve before taking the final generation lock.
// No path ever comes from the caller. Fail closed on an incomplete preview.
MMPreviewResult MMPreparePreview(const MMInventory *inv,const MMRow **rows,unsigned count,const char *const *why,
                      char targets[8192],char preview[64000],char exclusions[64000]) {
    memset(&delivery,0,MMDeliveryHeader);
    delivery.count=count;
    for (unsigned i=0;i<count;i++) delivery.targets[i]=(MMTarget){.row=*rows[i]};
    static MMProbe p;
    strcpy(p.home,MMInventoryHome());
    if (!MMStartupVolumes() || (p.homeFD=MMStartupDir(p.home))<0) return MMPreviewInvalid;
    struct stat st;
    bool ok=!fstat(p.homeFD,&st);
    if (ok) {
        p.dev=st.st_dev;
        ok=indexPaths(&p,inv);
        for (unsigned i=0;ok && i<count;i++) ok=resolve(&p,inv,rows[i],delivery.targets+i);
    }
    close(p.homeFD);
    if (!ok) return MMPreviewInvalid;
    size_t used=1;
    exclusions[0]='[';
    const MMRow *kept[MMMaxRows];
    unsigned keptCount=0;
    for (unsigned i=0;i<inv->index.count;i++)
        if (why[i]) kept[keptCount++]=inv->index.rows+i;
    qsort(kept,keptCount,sizeof *kept,byID);
    for (unsigned k=0;k<keptCount;k++) {
        const MMRow *r=kept[k];
        size_t i=r-inv->index.rows;
        char path[2*PATH_MAX]="",size[32]="null";
        if (*paths[i] && !MMPreviewPath(paths[i],path)) return MMPreviewInvalid;
        if (r->bytes!=MMUnknownSize) snprintf(size,sizeof size,"%llu",r->bytes);
        int n=snprintf(exclusions+used,64000-used,
            "%s{\"bytes\":%s,\"id\":\"%s\",\"path\":\"%s\",\"reason\":\"%s\"}",
            used==1 ? "" : ",",size,r->id,path,why[i]);
        if (n<0) return MMPreviewInvalid;
        if (n>=(int)(64000-used)-2) return MMPreviewTooLarge;
        used+=n;
    }
    strcpy(exclusions+used,"]");
    MMHash(exclusions,used+1,delivery.exclusionsHash);
    *targets=*preview=0;
    for (unsigned i=0;i<count;i++) {
        MMTarget *t=delivery.targets+i;
        if (!*t->admin || !*t->path) return MMPreviewInvalid;
        for (unsigned j=0;j<inv->index.count;j++) {
            const MMRow *child=inv->index.rows+j;
            if (strcmp(child->kind,"trees") || strcmp(child->rid,t->row.id)) continue;
            if (*t->output || strcmp(child->grade,"P") || strcmp(child->reason,"verified") ||
                !*paths[j] || !strrchr(paths[j],'/')) return MMPreviewInvalid;
            strcpy(t->output,strrchr(paths[j],'/')+1);
            strcpy(t->outputId,child->id);
            strcpy(t->outputHash,child->fingerprint);
            t->outputBytes=child->bytes;
        }
        char json[MMPreviewCapacity],hash[65],item[144];
        if (!MMPreviewTarget(t,delivery.exclusionsHash,json,hash)) return MMPreviewInvalid;
        snprintf(item,sizeof item,"%s{\"fingerprint\":\"%s\",\"id\":\"%s\"}",i ? "," : "",hash,t->row.id);
        if (strlcat(targets,item,8192)>=8192 || (i && strlcat(preview,",",64000)>=64000) ||
            strlcat(preview,json,64000)>=64000) return MMPreviewTooLarge;
    }
    return MMPreviewComplete;
}

bool MMBridge(const MMState *s,const MMRequest *q,const char *canonical,uint64_t expires,
              unsigned count,char *jobs) {
    if (!count) memset(&delivery,0,MMDeliveryHeader);
    if (count!=delivery.count) return false;
    strcpy(delivery.host,s->host);
    strcpy(delivery.run,s->run);
    delivery.uid = getuid();
    strcpy(delivery.filter,q->filter);
    delivery.cursor = q->cursor;
    delivery.limit = q->limit;
    if (!count && !strcmp(q->domain,"returns")) strcpy(delivery.mode,"returns");
    if (!launch()) return false;
    if (count) {
        delivery.count = count;
        delivery.expires = expires;
        strcpy(delivery.canonical,canonical);
        strcpy(delivery.mode,q->mode);
        MMHash(canonical,strlen(canonical),delivery.hash);
        strlcpy(delivery.id,delivery.hash,sizeof delivery.id);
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
