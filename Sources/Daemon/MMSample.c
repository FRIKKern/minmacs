#include "MMDaemon.h"
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int channel = -1;
static pid_t helper;

// This queue is the only reaper. A live, unreaped child still owns its pid.
static void stopInput(int sig) {
    if (helper <= 1) return;
    pid_t result;
    do result = waitpid(helper, NULL, WNOHANG); while (result < 0 && errno == EINTR);
    if (result == helper || (result < 0 && errno == ECHILD)) helper = 0;
    else if (!result) kill(helper, sig);
}

static void startInput(void) {
    // A second request, at least one tick after SIGTERM, handles a wedged helper.
    stopInput(SIGKILL);
    if (helper) return;
    char path[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) || !strrchr(path, '/')) return;
    strrchr(path, '/')[1] = 0;
    if (strlcat(path, "minmacs-input", sizeof path) >= sizeof path) return;
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return;
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    pid_t pid;
    char *args[] = {path, NULL}, *env[] = {NULL};
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    if (!posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&actions, pair[1], STDIN_FILENO) &&
        !posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO) &&
        !fcntl(pair[0], F_SETFD, FD_CLOEXEC) &&
        !posix_spawn(&pid, path, &actions, &attr, args, env)) {
        channel = pair[0];
        helper = pid;
    } else close(pair[0]);
    close(pair[1]);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
}

bool MMReadInput(int fd, MMInput *result, unsigned timeoutMS) {
    uint64_t end = clock_gettime_nsec_np(CLOCK_MONOTONIC) + timeoutMS * 1000000ULL;
    struct pollfd p = {.fd = fd, .events = POLLIN};
    size_t used = 0;
    while (used < sizeof *result) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= end) return false;
        int ready = poll(&p, 1, (int)((end - now + 999999) / 1000000));
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) return false;
        ssize_t n = recv(fd, (char *)result + used, sizeof *result - used, MSG_DONTWAIT);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) return false;
        used += n;
    }
    return true;
}

static MMInput input(double now) {
    static double retry;
    static unsigned backoff = 5;
    MMInput missing = {.idle = -1, .battery = -1};
    if (channel < 0 && now < retry) return missing;
    if (channel < 0) startInput();
    if (channel >= 0) {
        MMInput next;
        if (write(channel, "?", 1) == 1 && MMReadInput(channel, &next, 200)) {
            backoff = 5;
            return next;
        }
        close(channel);
        channel = -1;
        stopInput(SIGTERM);
    }
    retry = now + backoff;
    if (backoff < 60) backoff = backoff > 30 ? 60 : backoff * 2;
    return missing;
}

double MMAgentCPU(uint64_t ticks, uint32_t numer, uint32_t denom, double elapsed) {
    if (!numer || !denom || elapsed <= 0) return -1;
    __uint128_t ns = (__uint128_t)ticks * numer / denom;
    return (double)ns * 100.0 / (elapsed * 1e9);
}

typedef struct {
    pid_t pid;
    uint64_t start, cpu, writes, childTime;
    double turnUntil;
    bool busy, usageKnown;
} Agent;
enum { MaxAgents = 128 };
static Agent *previous;
static unsigned count;
static double last;

// A request can spend most of a turn waiting for a reply. Keep evidence
// of new writes or completed child work through a quiet interval. Lifetime
// totals on first sight, counter resets and idle timer wakeups don't qualify.
static void agentStep(MMKernelSample *sample, unsigned kind, Agent *a, Agent old, double cpu) {
    MMObservation *s = &sample->observation;
    if (cpu > s->agentCPU) s->agentCPU = cpu;
    a->busy = cpu >= 5;
    a->turnUntil = old.turnUntil;
    if (a->usageKnown && old.usageKnown && (a->writes > old.writes || a->childTime > old.childTime))
        a->turnUntil = s->monotonic + 120;
    if (s->monotonic < a->turnUntil || (a->busy && old.busy)) {
        sample->agents[kind]++;
        s->turns++;
    }
}

static void activity(MMKernelSample *sample, bool allowed) {
    MMObservation *s = &sample->observation;
    // The sampling queue is serial.
    static mach_timebase_info_data_t tb;
    if (!tb.denom && mach_timebase_info(&tb) != KERN_SUCCESS) return;
    if (!allowed) {
        free(previous);
        previous = NULL;
        count = 0;
        return;
    }
    if (!previous) previous = calloc(MaxAgents, sizeof *previous);
    pid_t pids[4096];
    int bytes = proc_listpids(PROC_UID_ONLY, getuid(), pids, sizeof pids);
    if (!previous || bytes <= 0 || bytes == sizeof pids) {
        count = 0;
        return;
    }
    Agent next[MaxAgents];
    unsigned used = 0;
    s->activityKnown = true;
    s->agentCPU = 0;
    for (int i = 0; i < bytes / (int)sizeof(pid_t); i++) {
        if (pids[i] <= 1) continue;
        struct proc_taskallinfo info;
        if (proc_pidinfo(pids[i], PROC_PIDTASKALLINFO, 0, &info, sizeof info) != sizeof info) {
            if (errno != ESRCH) {
                s->unknownJobs++;
                s->activityKnown = false;
            }
            continue;
        }
        const struct proc_bsdinfo *b = &info.pbsd;
        const char *name = b->pbi_name[0] ? b->pbi_name : b->pbi_comm;
        if (!strcmp(name, "swift-frontend")) name = "swift";
        for (unsigned k = 0; k < MMBuildKinds; k++) {
            if (strcmp(name, MMBuildTokens[k])) continue;
            sample->builds[k]++;
            s->builds++;
        }
        unsigned kind = 0;
        while (kind < MMAgentKinds && strcmp(name, MMAgentTokens[kind])) kind++;
        if (kind == MMAgentKinds) continue;
        if (used == MaxAgents) {
            s->unknownJobs++;
            s->activityKnown = false;
            continue;
        }
        Agent a = {.pid = pids[i], .start = b->pbi_start_tvsec * 1000000 + b->pbi_start_tvusec,
                   .cpu = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system};
        struct rusage_info_v4 usage;
        if (!proc_pid_rusage(a.pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage)) {
            a.usageKnown = true;
            a.writes = usage.ri_logical_writes;
            a.childTime = usage.ri_child_elapsed_abstime;
        }
        bool found = false;
        for (unsigned j = 0; j < count; j++) {
            Agent old = previous[j];
            if (a.pid != old.pid || a.start != old.start || a.cpu < old.cpu) continue;
            double elapsed = s->monotonic - last;
            if (elapsed <= 0 || elapsed > 7.5) break;
            double cpu = MMAgentCPU(a.cpu - old.cpu, tb.numer, tb.denom, elapsed);
            agentStep(sample, kind, &a, old, cpu);
            found = true;
            break;
        }
        if (!found) {
            s->unknownJobs++;
            s->activityKnown = false;
        }
        next[used++] = a;
    }
    memcpy(previous, next, used * sizeof *next);
    count = used;
    last = s->monotonic;
}

MMKernelSample MMCollect(int dir, double now, uint64_t wall, bool indexAllowed) {
    MMKernelSample result = {.observation = {.monotonic = now, .wall = wall, .cpu = -1, .agentCPU = -1}};
    MMObservation *s = &result.observation;
    struct statfs fs;
    if (!fstatfs(dir, &fs)) {
        s->freeBytes = fs.f_bavail * fs.f_bsize;
        s->capacity = fs.f_blocks * fs.f_bsize;
    }
    mach_port_t host = mach_host_self();
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t size = HOST_CPU_LOAD_INFO_COUNT;
    static host_cpu_load_info_data_t old;
    static bool started;
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &size) == KERN_SUCCESS) {
        uint64_t total = 0, idle = load.cpu_ticks[CPU_STATE_IDLE] - old.cpu_ticks[CPU_STATE_IDLE];
        for (int i = 0; i < CPU_STATE_MAX; i++) total += load.cpu_ticks[i] - old.cpu_ticks[i];
        if (started && total) s->cpu = (total - idle) * 100.0 / total;
        old = load;
        started = true;
    } else started = false;
    vm_statistics64_data_t vm;
    size = HOST_VM_INFO64_COUNT;
    size_t len = sizeof result.total;
    if (!sysctlbyname("hw.memsize", &result.total, &len, NULL, 0) &&
        host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &size) == KERN_SUCCESS) {
        uint64_t available = ((uint64_t)vm.free_count + vm.inactive_count) * vm_kernel_page_size;
        result.used = result.total > available ? result.total - available : 0;
    } else result.total = 0;
    mach_port_deallocate(mach_task_self(), host);
    int level;
    len = sizeof level;
    if (!sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &len, NULL, 0))
        s->memory = level == 4 ? MMCritical : level == 2 ? MMWarning : level == 1 ? MMGreen : MMMissing;
    MMInput signals = input(now);
    s->hidIdle = signals.idle;
    result.battery = signals.battery;
    activity(&result, indexAllowed);
    return result;
}
