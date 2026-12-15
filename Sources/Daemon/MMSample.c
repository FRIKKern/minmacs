#include "MMDaemon.h"
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <unistd.h>

static int channel = -1;

void MMStartInput(void) {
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
        !posix_spawn(&pid, path, &actions, &attr, args, env)) channel = pair[0];
    else close(pair[0]);
    close(pair[1]);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
}

static MMInput input(void) {
    MMInput result = {.idle = -1, .battery = -1};
    struct pollfd p = {.fd = channel, .events = POLLIN};
    if (channel >= 0) {
        MMInput next;
        if (write(channel, "?", 1) == 1 && poll(&p, 1, 200) == 1 &&
            recv(channel, &next, sizeof next, MSG_DONTWAIT) == sizeof next) return next;
        close(channel);
        channel = -1;
    }
    return result;
}

typedef struct { pid_t pid; uint64_t start, cpu; } Agent;
enum { MaxAgents = 128 };
static Agent *previous;
static unsigned count;
static double last;

static void activity(MMObservation *s, bool allowed) {
    if (!allowed) {
        free(previous);
        previous = NULL;
        count = 0;
        s->unknownJobs = true;
        return;
    }
    if (!previous) previous = calloc(MaxAgents, sizeof *previous);
    pid_t pids[4096];
    int bytes = proc_listpids(PROC_UID_ONLY, getuid(), pids, sizeof pids);
    if (!previous || bytes <= 0 || bytes == sizeof pids) {
        s->unknownJobs = true;
        return;
    }
    Agent next[MaxAgents];
    unsigned used = 0;
    s->agentCPU = 0;
    for (int i = 0; i < bytes / (int)sizeof(pid_t); i++) {
        if (pids[i] <= 1) continue;
        struct proc_taskallinfo info;
        if (proc_pidinfo(pids[i], PROC_PIDTASKALLINFO, 0, &info, sizeof info) != sizeof info) continue;
        const struct proc_bsdinfo *b = &info.pbsd;
        const char *name = b->pbi_name[0] ? b->pbi_name : b->pbi_comm;
        if (!strcmp(name, "clang") || !strcmp(name, "swift-frontend") || !strcmp(name, "xcodebuild") ||
            !strcmp(name, "rustc") || !strcmp(name, "ninja") || !strcmp(name, "make")) s->builds++;
        if (strcmp(name, "claude") && strcmp(name, "codex") && strcmp(name, "gemini")) continue;
        if (used == MaxAgents) { s->unknownJobs = true; continue; }
        Agent a = {pids[i], b->pbi_start_tvsec * 1000000 + b->pbi_start_tvusec,
                   info.ptinfo.pti_total_user + info.ptinfo.pti_total_system};
        next[used++] = a;
        bool found = false;
        for (unsigned j = 0; j < count; j++) {
            Agent old = previous[j];
            if (a.pid != old.pid || a.start != old.start) continue;
            if (s->monotonic > last && a.cpu >= old.cpu) {
                s->agentCPU += (a.cpu - old.cpu) / 1e7 / (s->monotonic - last);
                found = true;
            }
        }
        if (!found) s->unknownJobs = true;
        if (info.ptinfo.pti_numrunning > 0) s->turns++;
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
    MMInput signals = input();
    s->hidIdle = signals.idle;
    result.battery = signals.battery;
    activity(s, indexAllowed);
    return result;
}
