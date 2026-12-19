#include "MMInventory.h"
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <pwd.h>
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
static char home[PATH_MAX];
static char support[PATH_MAX], machine[33], binding[96] = "GIT_BIN=none";
enum { MMProofLimit = 64 };
static char requested[MMProofLimit][33], checking[33];
static unsigned queued;
static uint64_t nextCheck, nextCycle, nextSprint, generation, settleAt;
static bool watchNeedsRestart = true;
static bool normal, sprint, sprintJob, resetCycle;
static bool needsScan = true;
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

// proc_listpgrppids returns a PID count, unlike proc_listpids (bytes).
// Count reaped descendants through their live parent, including grandchildren.
static bool withinBudget(pid_t group, uint64_t limit) {
    pid_t ids[256];
    int n = proc_listpgrppids(group,ids,sizeof ids);
    if (n < 0 || n >= (int)(sizeof ids/sizeof *ids)) return false;
    uint64_t ticks = 0, rss = 0;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.denom) return false;
    for (int i = 0; i < n; i++) {
        struct rusage_info_v4 u;
        if (ids[i] <= 1 || getpgid(ids[i]) != group) continue;
        if (proc_pid_rusage(ids[i],RUSAGE_INFO_V4,(rusage_info_t *)&u)) {
            if (errno == ESRCH) continue;
            return false;
        }
        rss += u.ri_resident_size;
        ticks += u.ri_user_time + u.ri_system_time + u.ri_child_user_time + u.ri_child_system_time;
    }
    return rss <= 32*1024*1024 && ticks <= limit*timebase.denom/timebase.numer;
}

// Only this thread creates or reaps a probe. Hold its leader through group
// cancellation, even if stdout closed early or a grandchild kept it open.
bool MMProbeRun(const char *root, const char *host, const char *job, const char *id, MMReply *result) {
    // Reaping the leader and draining its group are independent. Keep both
    // obligations across calls, even when only a descendant outlives the deadline.
    static pid_t waiting, waiting_pgid;
    if (waiting) {
        pid_t got = waitpid(waiting,NULL,WNOHANG);
        if (got != waiting && !(got < 0 && errno == ECHILD)) return false;
        waiting = 0;
    }
    if (waiting_pgid) {
        // Once reaped, the leader no longer pins this number. Even an
        // unrelated group blocks a new probe, but must never be signalled.
        if (killpg(waiting_pgid,0) != -1 || errno != ESRCH) return false;
        waiting_pgid = 0;
    }
    char path[PATH_MAX];
#if MM_TEST_MODE
    if (!MMExecutable(path,"minmacs-probe-test")) return false;
#else
    (void)root;
    if (!MMExecutable(path,"minmacs-probe")) return false;
#endif
    char *args[8] = {path,(char *)host,(char *)job}, *env[] = {binding,NULL};
    bool light = !strcmp(job,"sprint") || !strcmp(job,"sprint-roots");
    uint64_t sampleAt = 0;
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
    // SETPGROUP with zero creates a new group named for this child before
    // exec. An immediate exit can already hide its pgid from Darwin.
    pid_t owned_pgid = 0;
    if (launched && pid > 1) {
        pid_t group = getpgid(pid);
        if (group == pid || (group < 0 && errno == ESRCH)) owned_pgid = pid;
    }
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(pair[1]);
    if (!launched) { close(pair[0]); return false; }
    size_t used = 0;
    bool eof = false, exited = false;
    struct pollfd fd = {.fd=pair[0],.events=POLLIN};
    while (!cancelled && owned_pgid) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) break;
        if (now >= sampleAt || eof) {
            if (!withinBudget(owned_pgid,light ? 50000000 : 1000000000)) break;
            sampleAt = now+(light ? 5000000 : 100000000);
        }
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
        int interval = light ? 5 : 20;
        int ready = poll(&fd,1,ms > interval ? interval : ms);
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
    if (owned_pgid) killpg(owned_pgid,SIGKILL);
    else if (pid > 1) kill(pid,SIGKILL);
    int status = 0;
    waiting = pid;
    waiting_pgid = owned_pgid;
    for (unsigned i = 0; i <= 50; i++) {
        if (waiting) {
            pid_t got = waitpid(pid,&status,WNOHANG);
            if (got < 0 && errno != EINTR) return false;
            if (got == pid) waiting = 0;
        }
        if (!waiting && (!waiting_pgid || (killpg(waiting_pgid,0) == -1 && errno == ESRCH))) {
            waiting_pgid = 0;
            return exited && !cancelled && WIFEXITED(status) && !WEXITSTATUS(status) && valid(result,used);
        }
        if (i < 50) usleep(10000);
    }
    fprintf(stderr,"minmacsd: probe group %d did not drain within 500 ms\n",owned_pgid);
    return false;
}

static bool treeRow(const MMRow *r) {
    return !strcmp(r->kind,"trees");
}

static void pending(MMRow *r) {
    strcpy(r->grade,"V");
    strcpy(r->reason,"pending");
    r->expires = 0;
    *r->fingerprint = 0;
}

static void invalidate(void) {
    generation++;
    needsScan = current.dirty = true;
    resetCycle = true;
    nextCycle = 0;
    for (unsigned i = 0; i < current.index.count; i++) {
        MMRow *r = &current.index.rows[i];
        if (treeRow(r)) pending(r);
    }
}

void MMCoverage(char event) {
    pthread_mutex_lock(&guard);
    if (event == 'S') watchNeedsRestart = false;
    if (event == 'C' || event == 'L') {
        if (event == 'L') watchNeedsRestart = true;
        invalidate();
        // Revoke immediately, then coalesce bursts before starting a walk.
        settleAt = clock_gettime_nsec_np(CLOCK_MONOTONIC)+250000000;
    }
    if (!watchNeedsRestart && (event == 'C' || event == 'S') && needsScan && normal && !stopping) {
        scheduled = true;
        pthread_cond_signal(&wake);
    }
    pthread_mutex_unlock(&guard);
}

static bool replaces(const MMRow *old, const char *job, const char *id, const MMReply *batch) {
    if (!strcmp(job,"discover") && treeRow(old)) return true;
    if (id && (!strcmp(id,old->id) || (treeRow(old) && !strcmp(id,old->rid)))) return true;
    if ((!strcmp(job,"staged") || !strcmp(job,"ports")) && !strcmp(old->kind,job)) return true;
    for (unsigned j = 0; j < batch->count; j++)
        if (!strcmp(old->id,batch->rows[j].id)) return true;
    return false;
}

// Commit complete batches atomically. A directory match may carry forward
// the display measurement, never the verdict, expiry or fingerprint.
static bool merge(const char *job, const char *id, MMReply *batch, uint64_t now) {
    MMReply *index = &current.index;
    bool discovery = !strcmp(job,"discover");
    if (batch->quota) nextCheck = now+900;
    if (watchNeedsRestart || batch->partial) return false;
    unsigned kept = 0;
    bool drop[MMMaxRows];
    for (unsigned i = 0; i < index->count; i++) {
        MMRow *old = &index->rows[i];
        drop[i] = replaces(old,job,id,batch);
        if (!drop[i]) { kept++; continue; }
        for (unsigned j = 0; j < batch->count; j++) {
            MMRow *v = &batch->rows[j];
            if (strcmp(v->id,old->id) || old->dev != v->dev || old->ino != v->ino) continue;
            if (treeRow(v) && v->bytes == MMUnknownSize && old->bytes != MMUnknownSize) {
                v->bytes = old->bytes;
                v->observed = old->observed;
                v->measuredWall = old->measuredWall;
            }
        }
    }
    if (kept+batch->count > MMMaxRows) return false;
    generation++;
    kept = 0;
    for (unsigned i = 0; i < index->count; i++)
        if (!drop[i]) index->rows[kept++] = index->rows[i];
    index->count = kept;
    for (unsigned i = 0; i < batch->count; i++) {
        MMRow v = batch->rows[i];
        if (!v.observed) v.observed = now;
        index->rows[index->count++] = v;
    }
    if (discovery) {
        current.measured = now;
        current.discoveryWall = time(NULL);
        current.dirty = current.incomplete = needsScan = false;
    }
    return true;
}

static void *run(void *unused) {
    (void)unused;
    uint64_t errors[3] = {0};
    unsigned step = 0, cursor = 0, count = 0;
    char trees[MMMaxRows][33];
    bool caches = false, resolved = false;
    static const char *jobs[] = {"discover","staged","disk5","ports","disk2","disk3","disk4","disk1"};
    MMReply *batch = calloc(1,sizeof *batch);
    if (!batch) return NULL;
    pthread_mutex_lock(&guard);
    while (!stopping) {
        uint64_t now = MMSeconds();
        bool proof = normal && !watchNeedsRestart && queued && now >= nextCheck && !needsScan;
        if ((!scheduled && !proof) || now < current.pauseUntil || (!normal && !sprint) || watchNeedsRestart) {
            if (queued && normal && !watchNeedsRestart && !needsScan && now < nextCheck && now >= current.pauseUntil) {
                struct timespec delay = {.tv_sec=nextCheck-now};
                pthread_cond_timedwait_relative_np(&wake,&guard,&delay);
            } else pthread_cond_wait(&wake,&guard);
            continue;
        }
        uint64_t nanos = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (settleAt > nanos) {
            struct timespec delay = {.tv_nsec=(long)(settleAt-nanos)};
            pthread_cond_timedwait_relative_np(&wake,&guard,&delay);
            continue;
        }
        if (resetCycle) {
            step = count = cursor = 0;
            caches = resetCycle = false;
        }
        char selected[33] = "";
        const char *job;
        sprintJob = sprint;
        if (sprint) {
            scheduled = false;
            if (now < nextSprint) continue;
            nextSprint = now+600;
            job = needsScan ? "sprint-roots" : "sprint";
        } else if (!resolved) {
            job = "resolve";
        } else if (proof) {
            strcpy(selected,requested[0]);
            strcpy(checking,selected);
            memmove(requested,requested+1,--queued*sizeof *requested);
            job = "github";
            current.lastCheck = now;
            nextCheck = now+10;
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
            nextCycle = now+60;
            continue;
        }
        current.busy = true;
        cancelled = false;
        uint64_t epoch = generation;
        pthread_mutex_unlock(&guard);
        memset(batch,0,sizeof *batch);
        bool ok = MMProbeRun(support,machine,job,*selected ? selected : NULL,batch);
        pthread_mutex_lock(&guard);
        current.busy = false;
        *checking = 0;
        now = MMSeconds();
        if (cancelled) { resetCycle = true; nextCycle = 0; continue; }
        if (!strcmp(job,"resolve")) {
            resolved = true;
            if (ok && batch->count == 1) {
                MMRow *r = batch->rows;
                snprintf(binding,sizeof binding,"GIT_BIN=%u:%llu:%llu",!strcmp(r->id,"xcode"),r->dev,r->ino);
            }
            if (ok) continue;
        }
        if (watchNeedsRestart || epoch != generation) continue;
        bool discovery = !strcmp(job,"discover");
        if (ok && merge(job,*selected ? selected : NULL,batch,now)) {
            if (discovery) {
                count = cursor = 0;
                for (unsigned i = 0; i < batch->count; i++) {
                    MMRow *r = &batch->rows[i];
                    if (!strcmp(r->reason,"pending")) strcpy(trees[count++],r->id);
                }
            }
            continue;
        }
        current.dirty = current.incomplete = true;
        if (discovery) {
            needsScan = true;
            count = cursor = 0;
        }
        if (*selected || discovery) {
            generation++;
            for (unsigned i = 0; i < current.index.count; i++) {
                MMRow *r = &current.index.rows[i];
                if (treeRow(r) && (discovery || !strcmp(r->id,selected) || !strcmp(r->rid,selected))) pending(r);
            }
        }
        if (!ok) {
            current.failures++;
            errors[0] = errors[1]; errors[1] = errors[2]; errors[2] = now;
            if (errors[0] && now-errors[0] <= 600) {
                current.pauseUntil = now+900;
                scheduled = false;
                resetCycle = true;
            }
        }
    }
    pthread_mutex_unlock(&guard);
    free(batch);
    return NULL;
}

void MMInventoryStart(const char *root, const char *host, int dir) {
#if MM_TEST_MODE
    strlcpy(home,root,sizeof home);
#else
    struct passwd *user = getpwuid(getuid());
    if (user && strlen(user->pw_dir) < sizeof home) strcpy(home,user->pw_dir);
#endif
    strlcpy(support,root,sizeof support);
    strlcpy(machine,host,sizeof machine);
    MMWatchStart(support,dir);
    started = !pthread_create(&worker,NULL,run,NULL);
}

void MMInventoryStop(void) {
    pthread_mutex_lock(&guard);
    stopping = cancelled = true;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&guard);
    MMWatchStop();
    if (started) pthread_join(worker,NULL);
}

void MMInventoryTick(bool allowed, MMKernelSample sample, MMDecision decision, bool stayQuiet) {
    pthread_mutex_lock(&guard);
    kernel = sample;
    uint64_t now = MMSeconds();
    if (allowed && sample.observation.capacity) {
        MMRow *point = &history[samples++ % 60];
        *point = (MMRow){.bytes=sample.observation.freeBytes,.observed=now,.kind="history",
                         .owner="home",.reason="free_bytes"};
        snprintf(point->id,sizeof point->id,"sample-%u",samples);
    }
    bool live = allowed && !stayQuiet && sample.observation.activityKnown;
    normal = live && decision.background && (decision.phase == MMNormal || decision.phase == MMIdle);
    sprint = live && decision.phase == MMSprint && !sample.observation.builds;
    if (current.busy && !(sprintJob ? sprint : normal)) {
        cancelled = true;
        nextCycle = 0;
    }
    if (!normal) scheduled = false;
    if (!allowed) {
        queued = samples = 0;
        memset(&current.index,0,sizeof current.index);
        current.measured = 0;
        invalidate();
    }
    if (now >= current.pauseUntil && ((normal && now >= nextCycle) ||
        (sprint && !current.busy && now >= nextSprint))) scheduled = true;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&guard);
}

void MMRequestProof(const char *id) {
    pthread_mutex_lock(&guard);
    unsigned i = 0;
    while (i < queued && strcmp(requested[i],id)) i++;
    if (i == queued && queued < MMProofLimit && strcmp(checking,id) && MMToken(id,32)) {
        strcpy(requested[queued++],id);
        pthread_cond_signal(&wake);
    }
    pthread_mutex_unlock(&guard);
}

const char *MMInventoryHome(void) { return home; }

bool MMInventoryLockTargets(const MMInventory *snapshot, const MMRow *const targets[], unsigned count,
                            uint64_t expiry) {
    pthread_mutex_lock(&guard);
    uint64_t now = MMSeconds(), wall = time(NULL);
    if (watchNeedsRestart || needsScan || generation != snapshot->generation || expiry <= now) goto stale;
    for (unsigned i = 0; i < count; i++) {
        const MMRow *old = targets[i];
        // Every merge advances the generation, so the path-derived ID must
        // still occupy the same slot, including a config file's parent ID.
        size_t slot = old-snapshot->index.rows;
        if (slot >= current.index.count) goto stale;
        const MMRow *r = &current.index.rows[slot];
        if (!treeRow(r) || strcmp(r->id,old->id) || strcmp(r->rid,old->rid) ||
            r->dev != old->dev || r->ino != old->ino || strcmp(r->grade,old->grade) ||
            !((!strcmp(r->grade,"P") && !strcmp(r->reason,"verified")) ||
              (!strcmp(r->grade,"R") && !strcmp(r->reason,"local_config"))) ||
            strcmp(r->reason,old->reason) || strcmp(r->owner,old->owner) || r->bytes != old->bytes ||
            !*r->fingerprint || strcmp(r->fingerprint,old->fingerprint) ||
            r->expires != old->expires || r->expires <= wall || r->observed != old->observed ||
            r->observed > now || now-r->observed >= 299) goto stale;
    }
    return true;
stale:
    pthread_mutex_unlock(&guard);
    return false;
}

void MMInventoryUnlockTargets(void) {
    pthread_mutex_unlock(&guard);
}

void MMInventoryCopy(MMInventory *out) {
    pthread_mutex_lock(&guard);
    *out = current;
    out->generation = generation;
    out->incomplete |= watchNeedsRestart || needsScan;
    for (unsigned i = 0; i < current.index.count; i++) {
        MMRow *r = &current.index.rows[i];
        if (treeRow(r) && (!strcmp(r->reason,"pending") || !strcmp(r->reason,"activity_unknown")))
            out->incomplete = true;
    }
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
            if (*tree->rid || strcmp(tree->owner,roots[i])) continue;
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
    s.dirty = current.dirty || !s.known || needsScan || watchNeedsRestart;
    s.age = now-current.measured;
    s.ownerWall[0] = current.discoveryWall;
    for (unsigned i = 1; i < MMOwnerClasses; i++) s.owners[i] = MMUnknownSize;
    for (unsigned i = 0; i < current.index.count; i++) {
        MMRow *r = &current.index.rows[i];
        if (!strcmp(r->kind,"trees")) {
            if (*r->rid) continue;
            if (!strcmp(r->reason,"pending") || !strcmp(r->reason,"activity_unknown")) s.dirty = true;
            // A sum spanning distinct observations has no single endpoint.
            if (!s.trees) s.ownerWall[0] = r->measuredWall;
            else if (s.ownerWall[0] != r->measuredWall) s.ownerWall[0] = 0;
            s.trees++;
            if (r->bytes == MMUnknownSize) { s.dirty = true; s.owners[0] = MMUnknownSize; }
            else if (s.owners[0] != MMUnknownSize) s.owners[0] += r->bytes;
            if (*r->grade != 'P' || r->expires <= wall || now-r->observed >= 300) s.protectedCount++;
            else s.reclaim += r->bytes;
            if (now-r->observed > s.age) s.age = now-r->observed;
        } else if (!strcmp(r->kind,"disk")) {
            for (unsigned k = 1; k < 5; k++)
                if (!strcmp(r->owner,k == 1 ? "caches" : owners[k])) {
                    s.owners[k] = r->bytes;
                    s.ownerWall[k] = r->measuredWall;
                }
        }
    }
    pthread_mutex_unlock(&guard);
    if (s.age >= 300) s.dirty = true;
    return s;
}

void MMAttribution(MMSummary s, const MMRing *ring, uint64_t wall, char by[256], char retention[160], int64_t *rest) {
    if (!s.known) return;
    MMDrift drift;
    bool aligned = ring->fd >= 0 && ring->last <= wall && MMRingDrift(ring,1,&drift) && !drift.gap;
    for (unsigned i = 0; i < 5; i++) {
        uint64_t old, recent;
        char item[64], amount[32] = "null";
        bool known = aligned && !s.dirty && s.owners[i] <= INT64_MAX &&
            MMRingOwnerAt(ring,i,ring->last,&recent) && recent <= INT64_MAX &&
            MMRingOwnerAt(ring,i,ring->last-drift.span,&old) && old <= INT64_MAX;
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
                     !known ? "unknown" : recent>old ? "warn" : "ok");
            strlcat(retention,item,160);
        }
    }
}
