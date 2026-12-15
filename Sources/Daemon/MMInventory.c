#include "MMInventory.h"
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static pthread_t worker;
static atomic_bool cancelled;
static bool stopping, started, scheduled;
static MMInventory current;
static char support[PATH_MAX], machine[33], requested[33];
static uint64_t nextCheck, nextCycle;
static MMKernelSample kernel;
static MMRow history[60];
static unsigned samples;
#if MM_TEST_MODE
bool MMSlowProbe;
#endif

uint64_t MMSeconds(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1000000000;
}

static bool valid(const MMReply *r, size_t n) {
    if (r->version != 1 || r->count > MMMaxRows || n != MMReplyBytes(r->count)) return false;
    for (unsigned i = 0; i < r->count; i++) {
        const MMRow *v = &r->rows[i];
        if (!MMToken(v->id,32) || !MMToken(v->owner,23) || !MMToken(v->kind,11) ||
            !MMToken(v->reason,47) || (*v->rid && !MMToken(v->rid,64)) ||
            v->grade[1] || !*v->grade || !strchr("PRV",*v->grade)) return false;
        if (*v->grade != 'V' && (strcmp(v->kind,"trees") || !v->expires || !v->ino ||
            v->bytes == MMUnknownSize || strnlen(v->fingerprint,65) != 64 ||
            strspn(v->fingerprint,"0123456789abcdef") != 64)) return false;
        for (unsigned j = 0; j < i; j++) if (!strcmp(v->id,r->rows[j].id)) return false;
    }
    return true;
}

// Only this thread creates or reaps a probe. Hold its leader through group
// cancellation, even if stdout closed early or a grandchild kept it open.
bool MMProbeRun(const char *root, const char *host, const char *job, const char *id, MMReply *result) {
    char path[PATH_MAX];
#if MM_TEST_MODE
    if (!MMExecutable(path,"minmacs-probe-test")) return false;
#else
    (void)root;
    if (!MMExecutable(path,"minmacs-probe")) return false;
#endif
    char *args[8] = {path,(char *)host,(char *)job}, *env[] = {NULL};
    int count = 3;
    if (id) args[count++] = (char *)id;
#if MM_TEST_MODE
    args[count++] = "--root";
    args[count++] = (char *)root;
#endif
    args[count] = NULL;
    int pair[2];
    if (pipe(pair)) return false;
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    pid_t pid = 0;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) +
        (!strcmp(job,"github") ? 5000000000ULL : 2000000000ULL);
    bool launched = !posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP) &&
        !posix_spawnattr_setpgroup(&attr,0) && !fcntl(pair[0],F_SETFD,FD_CLOEXEC) &&
        !posix_spawn_file_actions_adddup2(&actions,pair[1],STDOUT_FILENO) &&
        !posix_spawn_file_actions_addopen(&actions,STDIN_FILENO,"/dev/null",O_RDONLY,0) &&
        !posix_spawn_file_actions_addopen(&actions,STDERR_FILENO,"/dev/null",O_WRONLY,0) &&
        !posix_spawn(&pid,path,&actions,&attr,args,env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(pair[1]);
    if (!launched) { close(pair[0]); return false; }
    pid_t group = getpgid(pid);
    size_t used = 0;
    bool eof = false, exited = false;
    struct pollfd fd = {.fd=pair[0],.events=POLLIN};
    while (!cancelled && group == pid && pid > 1) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) break;
        struct rusage_info_v4 usage;
        if (!proc_pid_rusage(pid,RUSAGE_INFO_V4,(rusage_info_t *)&usage) &&
            usage.ri_resident_size > 32*1024*1024) break;
        if (eof) {
            siginfo_t info = {0};
            if (waitid(P_PID,pid,&info,WNOHANG | WEXITED | WNOWAIT)) {
                if (errno == EINTR) continue;
                break;
            }
            if (info.si_pid == pid) { exited = true; break; }
            usleep(1000);
            continue;
        }
        int ms = (int)((deadline-now+999999)/1000000);
        int ready = poll(&fd,1,ms > 20 ? 20 : ms);
        if (!ready || (ready < 0 && errno == EINTR)) continue;
        if (ready < 0) break;
        char extra;
        ssize_t n = used < sizeof *result ? read(pair[0],(char *)result+used,sizeof *result-used) :
                                          read(pair[0],&extra,1);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 || (n && used == sizeof *result)) break;
        if (!n) eof = true;
        used += n;
    }
    close(pair[0]);
    // The unreaped spawn is our ownership token. Kill any remaining descendants
    // before releasing it, including after an early leader exit.
    if (pid > 1 && group == pid && getpgid(pid) == group) killpg(group,SIGKILL);
    int status;
    pid_t got;
    do got = waitpid(pid,&status,0); while (got < 0 && errno == EINTR);
    if (group == pid && pid > 1)
        while (killpg(group,0) != -1 || errno != ESRCH) usleep(10000);
    return exited && !cancelled && got == pid && WIFEXITED(status) && !WEXITSTATUS(status) && valid(result,used);
}

static void merge(const char *job, const char *id, MMReply *batch, uint64_t now) {
    MMReply *index = &current.index;
    bool discovery = !strcmp(job,"discover");
    if (discovery) current.dirty = batch->partial;
    unsigned kept = 0;
    for (unsigned i = 0; i < index->count; i++) {
        MMRow *old = &index->rows[i];
        if ((!strcmp(job,"staged") || !strcmp(job,"ports")) && !strcmp(old->kind,job)) continue;
        if (id && !strcmp(id,old->id)) continue;
        bool replace = discovery && !strcmp(old->kind,"trees");
        for (unsigned j = 0; j < batch->count; j++) {
            MMRow *v = &batch->rows[j];
            if (strcmp(v->id,old->id)) continue;
            if (discovery && old->dev == v->dev && old->ino == v->ino && !strcmp(v->reason,"pending"))
                *v = *old;
            replace = true;
            break;
        }
        if (!replace) index->rows[kept++] = *old;
    }
    index->count = kept;
    for (unsigned i = 0; i < batch->count; i++) {
        MMRow v = batch->rows[i];
        if (index->count == MMMaxRows) { current.dirty = true; break; }
        if (!v.observed) v.observed = now;
        index->rows[index->count++] = v;
    }
    if (batch->partial) current.dirty = true;
    if (discovery) current.measured = now;
    if (batch->quota) nextCheck = now+900;
}

static void *run(void *unused) {
    (void)unused;
    uint64_t errors[3] = {0};
    unsigned step = 0, cursor = 0, count = 0;
    char trees[MMMaxRows][33];
    bool caches = false;
    static const char *jobs[] = {"discover","staged","disk5","ports","disk2","disk3","disk4","disk1"};
    MMReply *batch = calloc(1,sizeof *batch);
    if (!batch) return NULL;
    pthread_mutex_lock(&guard);
    while (!stopping) {
        while (!stopping && !scheduled && !*requested) pthread_cond_wait(&wake,&guard);
        if (stopping) break;
        if (cancelled || current.pauseUntil > MMSeconds()) {
            scheduled = false;
            *requested = 0;
            continue;
        }
        char selected[33] = "";
        const char *job;
        if (*requested) {
            strcpy(selected,requested);
            *requested = 0;
            job = "github";
            current.lastCheck = MMSeconds();
            nextCheck = current.lastCheck+10;
        } else if (step < sizeof jobs/sizeof *jobs) job = jobs[step++];
        else if (cursor < count) {
            job = "tree";
            strcpy(selected,trees[cursor++]);
        } else if (!caches) {
            job = "disk0";
            caches = true;
#if MM_TEST_MODE
            if (MMSlowProbe) { job = "hang"; caches = false; }
#endif
        } else {
            cursor = step = count = 0;
            caches = scheduled = false;
            nextCycle = MMSeconds()+60;
            continue;
        }
        current.busy = true;
        pthread_mutex_unlock(&guard);
        memset(batch,0,sizeof *batch);
        bool ok = MMProbeRun(support,machine,job,*selected ? selected : NULL,batch);
        pthread_mutex_lock(&guard);
        current.busy = false;
        uint64_t now = MMSeconds();
        if (cancelled) { step = cursor = count = 0; caches = false; continue; }
        if (ok && !strcmp(job,"discover")) {
            count = cursor = 0;
            for (unsigned i = 0; i < batch->count; i++) {
                MMRow *r = &batch->rows[i];
                if (!strcmp(r->reason,"pending")) strcpy(trees[count++],r->id);
            }
        }
        if (ok) merge(job,*selected ? selected : NULL,batch,now);
        else {
            current.dirty = true;
            current.failures++;
            // Keep the last byte measurement for display, but never issue a
            // plan from a tree whose verification just failed.
            if (*selected || !strcmp(job,"discover")) {
                for (unsigned i = 0; i < current.index.count; i++) {
                    MMRow *r = &current.index.rows[i];
                    if (strcmp(r->kind,"trees") || (*selected && strcmp(r->id,selected))) continue;
                    strcpy(r->grade,"V");
                    strcpy(r->reason,"probe_failed");
                }
            }
            errors[0] = errors[1]; errors[1] = errors[2]; errors[2] = now;
            if (errors[0] && now-errors[0] <= 600) current.pauseUntil = now+900;
        }
    }
    pthread_mutex_unlock(&guard);
    free(batch);
    return NULL;
}

void MMInventoryStart(const char *root, const char *host) {
    strlcpy(support,root,sizeof support);
    strlcpy(machine,host,sizeof machine);
    started = !pthread_create(&worker,NULL,run,NULL);
}

void MMInventoryStop(void) {
    if (!started) return;
    pthread_mutex_lock(&guard);
    stopping = cancelled = true;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&guard);
    pthread_join(worker,NULL);
}

void MMInventoryTick(bool allowed, MMKernelSample sample) {
    pthread_mutex_lock(&guard);
    kernel = sample;
    if (allowed && sample.observation.capacity) {
        MMRow *point = &history[samples++ % 60];
        *point = (MMRow){.bytes=sample.observation.freeBytes,.observed=MMSeconds(),.kind="history",
                         .owner="home",.reason="free_bytes"};
        snprintf(point->id,sizeof point->id,"sample-%u",samples);
    }
    if (!allowed) {
        cancelled = true;
        scheduled = false;
        *requested = 0;
        samples = 0;
        memset(&current.index,0,sizeof current.index);
        current.measured = 0;
    } else if (!current.busy && !scheduled && MMSeconds() >= nextCycle) {
        cancelled = false;
        scheduled = true;
        nextCycle = MMSeconds();
        pthread_cond_signal(&wake);
    }
    pthread_mutex_unlock(&guard);
}

void MMRequestProof(const char *id) {
    pthread_mutex_lock(&guard);
    if (!cancelled && !*requested && MMSeconds() >= nextCheck && MMSeconds() >= current.pauseUntil) {
        strcpy(requested,id);
        pthread_cond_signal(&wake);
    }
    pthread_mutex_unlock(&guard);
}

void MMInventoryCopy(MMInventory *out) {
    pthread_mutex_lock(&guard);
    *out = current;
    for (unsigned i = 0; i < samples && i < 60 && out->index.count < MMMaxRows; i++)
        out->index.rows[out->index.count++] = history[(samples-1-i)%60];
    const char *roots[] = {"pilot-worktrees","t3-worktrees"};
    for (unsigned i = 0; i < 2 && out->index.count < MMMaxRows; i++) {
        MMRow *r = &out->index.rows[out->index.count++];
        *r = (MMRow){.bytes=current.measured ? 0 : MMUnknownSize,.observed=current.measured,
                     .kind="disk",.reason="total"};
        strcpy(r->id,roots[i]);
        strcpy(r->owner,roots[i]);
        for (unsigned j = 0; j < current.index.count; j++) {
            MMRow *tree = &current.index.rows[j];
            if (strcmp(tree->owner,roots[i])) continue;
            if (tree->bytes == MMUnknownSize) { r->bytes = MMUnknownSize; break; }
            r->bytes += tree->bytes;
        }
    }
    for (unsigned i = 0; i < MMAgentKinds && out->index.count < MMMaxRows; i++) {
        MMRow *r = &out->index.rows[out->index.count++];
        *r = (MMRow){.bytes=kernel.agents[i],.observed=MMSeconds()};
        strcpy(r->kind,"agents");
        strcpy(r->id,MMAgentTokens[i]);
    }
    pthread_mutex_unlock(&guard);
}

static const char *const owners[] = {"worktree","cache","t3db","claude","codex"};

MMSummary MMInventorySummary(void) {
    MMSummary s = {0};
    uint64_t now = MMSeconds(), wall = time(NULL);
    pthread_mutex_lock(&guard);
    s.known = current.measured != 0;
    s.dirty = current.dirty || !s.known;
    s.age = now-current.measured;
    for (unsigned i = 1; i < MMOwnerClasses; i++) s.owners[i] = MMUnknownSize;
    for (unsigned i = 0; i < current.index.count; i++) {
        MMRow *r = &current.index.rows[i];
        if (!strcmp(r->kind,"trees")) {
            s.trees++;
            if (r->bytes == MMUnknownSize) { s.dirty = true; s.owners[0] = MMUnknownSize; }
            else if (s.owners[0] != MMUnknownSize) s.owners[0] += r->bytes;
            if (*r->grade == 'V' || r->expires <= wall || now-r->observed >= 300) s.protectedCount++;
            else s.reclaim += r->bytes;
            if (now-r->observed > s.age) s.age = now-r->observed;
        } else if (!strcmp(r->kind,"disk")) {
            for (unsigned k = 1; k < 5; k++)
                if (!strcmp(r->owner,k == 1 ? "caches" : owners[k])) s.owners[k] = r->bytes;
        }
    }
    pthread_mutex_unlock(&guard);
    if (s.age >= 300) s.dirty = true;
    return s;
}

void MMAttribution(MMSummary s, const MMRing *ring, uint64_t wall, char by[256], char retention[160], int64_t *rest) {
    if (!s.known) return;
    for (unsigned i = 0; i < 5; i++) {
        uint64_t old, recent;
        char item[64], amount[32] = "null";
        bool known = wall > 86400 && ring->fd >= 0 && s.owners[i] <= INT64_MAX &&
            MMRingOwner(ring,i,wall,&recent) && recent <= INT64_MAX &&
            MMRingOwner(ring,i,wall-86400,&old) && old <= INT64_MAX;
        if (known) {
            int64_t change = ((int64_t)recent-(int64_t)old)/1048576;
            snprintf(amount,sizeof amount,"%lld",change);
            if (rest) {
                *rest -= change;
                snprintf(item,sizeof item,"%s[\"%s\",%s]",*by ? "," : "",owners[i],amount);
                strlcat(by,item,256);
            }
        }
        if (i >= 2) {
            snprintf(item,sizeof item,"%s[\"%s\",%s,\"%s\"]",*retention ? "," : "",owners[i],amount,
                     known ? "ok" : "unknown");
            strlcat(retention,item,160);
        }
    }
}
