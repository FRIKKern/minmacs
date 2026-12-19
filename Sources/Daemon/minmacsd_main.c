#include "MMInventory.h"
#include "Core/V2/MMPulse.h"
#include "Core/V2/MMRing.h"
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <pwd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef enum { PulseFailure, HUDFailure, RingOpenFailure, RingAppendFailure, MissingMinutes,
               CheckpointFailure, Notices } Notice;

typedef struct {
    MMState state;
    MMPhaseEngine engine;
    MMResourceBudget budget;
    MMRing ring;
    uint64_t seq, changeAt;
    MMDrift change;
    bool quiet, ready, tracking;
    double nextNotice[Notices];
    uint64_t notices[Notices];
#if MM_TEST_MODE
    uint64_t clock;
    bool fixtureIdle;
#endif
} Daemon;

static void notice(Daemon *d, Notice kind, double now) {
    static const char *const messages[] = {
        "pulse publication failed", "HUD publication failed", "ring open failed",
        "ring append failed", "two or more awake minutes missing", "minute checkpoint failed"
    };
    if (now < d->nextNotice[kind]) return;
    d->nextNotice[kind] = now + 300;
    d->notices[kind]++;
    fprintf(stderr, "minmacsd: %s\n", messages[kind]);
}

static bool counts(char buffer[256], const char *const keys[], const unsigned values[], unsigned count) {
    size_t used = 0;
    buffer[0] = 0;
    for (unsigned i = 0; i < count; i++) {
        if (!values[i]) continue;
        int n = snprintf(buffer + used, 256 - used, "%s\"%s\":%u", used ? "," : "", keys[i], values[i]);
        if (n < 0 || (size_t)n >= 256 - used) return false;
        used += n;
    }
    return true;
}

static const char *number(char buffer[24], bool known, uint64_t n) {
    if (!known) return "null";
    snprintf(buffer, 24, "%llu", n);
    return buffer;
}

static bool publish(Daemon *d, MMKernelSample sample, MMDecision decision) {
    const MMObservation s = sample.observation;
    static const char *phases[] = {"null", "\"normal\"", "\"idle\"", "\"sprint\"", "\"pressure\""};
    static const char *levels[] = {"null", "\"normal\"", "\"warning\"", "\"critical\""};
    char common[512], cpu[24], used[24], total[24], freeDisk[24], capacity[24];
    char builds[256], agents[256];
    if (!counts(builds, MMBuildTokens, sample.builds, MMBuildKinds) ||
        !counts(agents, MMAgentTokens, sample.agents, MMAgentKinds)) return false;
    int c = snprintf(common, sizeof common,
        "\"host\":\"%s\",\"epoch\":%llu,\"run\":\"%s\",\"seq\":%llu,\"ts\":%llu,\"staleAfterSec\":15",
        d->state.host, d->state.epoch, d->state.run, ++d->seq, s.wall);
    if (c < 0 || (size_t)c >= sizeof common) return false;
    const char *pct = number(cpu, s.cpu >= 0, s.cpu >= 0 ? (unsigned)(s.cpu + 0.5) : 0);
    const char *available = number(freeDisk, s.capacity, s.freeBytes >> 20);
    char pulse[2049], hud[4096], age[24], span[24], loss[24] = "null";
    bool measured = d->changeAt && d->changeAt <= s.wall && !d->change.gap;
    if (measured) snprintf(loss, sizeof loss, "%lld", d->change.lossBytes / 1048576);

    MMSummary summary = MMInventorySummary();
    char by[256] = "", retention[160] = "", reclaim[24], reclaimAge[24], rest[32] = "null";
    int64_t remainder = d->change.lossBytes / 1048576;
    MMAttribution(summary,&d->ring,s.wall,by,retention,measured ? &remainder : NULL);
    if (measured) snprintf(rest,sizeof rest,"%lld",remainder);
    int n = snprintf(pulse, sizeof pulse,
        "{\"v\":\"system.pulse.v1\",%s,\"phase\":%s,\"cpuPct\":%s,\"indexDrops\":%llu,"
        "\"mem\":{\"pressure\":%s,\"usedMiB\":%s,\"totalMiB\":%s},"
        "\"disk\":{\"vol\":\"home\",\"freeMiB\":%s,\"totalMiB\":%s,\"reclaimMiB\":%s,"
        "\"reclaimAgeSec\":%s,\"reclaimDirty\":%s,\"change\":{\"age\":%s,\"span\":%s,"
        "\"lossMiB\":%s,\"by\":[%s],\"restMiB\":%s},\"retention\":[%s]},"
        "\"work\":{\"age\":%s,\"builds\":{%s},\"agents\":{%s},\"unknown\":%u},"
        "\"tcp\":{\"age\":null,\"listen\":[],\"more\":0},\"t3\":[\"unknown\",null],\"relay\":[\"unknown\",null]}",
        common, phases[decision.phase], pct, d->budget.indexDrops, levels[s.memory],
        number(used, sample.total, sample.used >> 20), number(total, sample.total, sample.total >> 20),
        available, number(capacity, s.capacity, s.capacity >> 20),
        number(reclaim,summary.known,summary.reclaim>>20),number(reclaimAge,summary.known,summary.age),
        summary.dirty ? "true" : "false",
        number(age, measured, s.wall - d->changeAt), number(span, measured, d->change.span),
        loss, by, rest, retention, s.activityKnown ? "0" : "null", builds, agents, s.unknownJobs);
    int h = snprintf(hud, sizeof hud,
        "{\"v\":\"hud.state.v1\",%s,\"summary\":{\"phase\":%s,\"cpuPct\":%s,\"freeMiB\":%s,"
        "\"battery\":%s,\"quiet\":%s},\"rows\":[{\"kind\":\"builds\",\"count\":%u},"
        "{\"kind\":\"agents\",\"count\":%u},{\"kind\":\"trees\",\"count\":%u},{\"kind\":\"protected\",\"count\":%u}]}",
        common, phases[decision.phase], pct, available,
        sample.battery < 0 ? "null" : sample.battery ? "true" : "false",
        decision.notices ? "false" : "true", s.builds, s.turns, summary.trees, summary.protectedCount);
    MMPulse check;
    if (n <= 0 || (size_t)n >= sizeof pulse || !MMPulseValidate(pulse, n, &check) ||
        !MMStatePublish(&d->state, MMPulseFile, pulse, n)) return false;
    MMSetPulse(pulse, n, d->seq);
    if (h <= 0 || (size_t)h >= sizeof hud || !MMStatePublish(&d->state, MMHUDFile, hud, h))
        notice(d, HUDFailure, s.monotonic);
    return true;
}

// An explicit local preference overrides the launch default. Never change
// the phase engine or resume background work on a malformed preference.
static bool stayQuiet(const Daemon *d) {
    int fd = MMOpenFile(d->state.dir, MMStayQuietFile, O_RDONLY);
    if (fd < 0) {
        struct stat st;
        return d->quiet || !fstatat(d->state.dir, MMStayQuietFile, &st, AT_SYMLINK_NOFOLLOW) || errno != ENOENT;
    }
    char bytes[2];
    bool quiet = read(fd, bytes, sizeof bytes) != 1 || bytes[0] != '0';
    close(fd);
    return quiet;
}

static void record(Daemon *d, MMKernelSample sample, double awake) {
    sample.observation.quiet = stayQuiet(d);
    MMObservation s = sample.observation;
    MMDecision decision = MMPhaseStep(&d->engine, s);
    MMInventoryTick(!d->budget.dropped && !d->budget.stopJobs,sample,decision,s.quiet);
    MMMinute current = {.wall = s.wall, .monotonic = s.monotonic, .awake = awake};
    if (!d->tracking) {
        if (!d->state.minute.wall) d->state.minute.awake = awake;
        d->tracking = true;
    }
    if (awake - d->state.minute.awake >= 120) notice(d, MissingMinutes, s.monotonic);
    if (d->ring.fd < 0 && !MMRingOpen(&d->ring, d->state.dir)) {
        notice(d, RingOpenFailure, s.monotonic);
    } else if (s.capacity) {
        MMPoint point = {.time = s.wall, .freeBytes = s.freeBytes, .usedBytes = sample.used,
                         .gap = MMRingSlept(d->state.minute, current),
                         .cpuPct = s.cpu >= 0 ? (unsigned)s.cpu : UINT32_MAX, .phase = decision.phase};
        uint64_t previous = d->ring.generation;
        MMSummary summary = MMInventorySummary();
        if (!MMRingAppendMeasured(&d->ring, point, summary.known ? summary.owners : NULL, summary.ownerWall)) {
            notice(d, RingAppendFailure, s.monotonic);
            d->changeAt = 0;
            close(d->ring.fd);
            d->ring.fd = -1;
        } else if (previous != d->ring.generation) {
            if (!MMStateRecordMinute(&d->state, current)) notice(d, CheckpointFailure, s.monotonic);
            d->changeAt = MMRingDrift(&d->ring, 1, &d->change) ? s.wall : 0;
        }
    }
    d->ready = publish(d, sample, decision);
    if (!d->ready) {
        MMSetPulse(NULL, 0, 0);
        notice(d, PulseFailure, s.monotonic);
    }
}

static void tick(void *context) {
    Daemon *d = context;
    double now = clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
    double awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
    uint64_t wall = time(NULL);
#if MM_TEST_MODE
    if (d->clock) wall = d->clock;
#endif
    struct rusage_info_v4 usage;
    if (!proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&usage))
        MMCheckBudget(&d->budget, now, usage.ri_phys_footprint, usage.ri_resident_size);
    if (d->budget.exit) _exit(75);
    MMKernelSample sample = MMCollect(d->state.dir, now, wall, !d->budget.dropped && !d->budget.stopJobs);
#if MM_TEST_MODE
    if (d->fixtureIdle) sample.observation = (MMObservation){.wall=wall,.monotonic=now,.capacity=1ULL<<39,
        .freeBytes=1ULL<<37,.memory=MMGreen,.activityKnown=true};
#endif
    record(d, sample, awake);
}

static void stop(int sig) {
    (void)sig;
    MMStopping = 1;
}

#ifdef MM_TEST_MODE
const char *MMActorOptions[12];
#endif
int main(int argc, char **argv) {
    umask(077);
    static Daemon daemon;
    const char *root = NULL;
#ifdef MM_TEST_MODE
    int options = 0;
#endif
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--stay-quiet")) daemon.quiet = true;
#if MM_TEST_MODE
        else if (options < 10 && !strcmp(argv[i],"--studio-stop")) MMActorOptions[options++] = argv[i];
        else if (options < 10 && i+1 < argc && (!strcmp(argv[i],"--test-cdhash-file") ||
                 !strcmp(argv[i],"--test-la-decision") || !strcmp(argv[i],"--quarantine-root") || !strcmp(argv[i],"--fault"))) {
            MMActorOptions[options++] = argv[i];
            MMActorOptions[options++] = argv[++i];
        }
        else if (!strcmp(argv[i], "--fixture-idle")) daemon.fixtureIdle = true;
        else if (!strcmp(argv[i], "--slow-probe")) { extern bool MMSlowProbe; MMSlowProbe = true; }
        else if (!strcmp(argv[i], "--root") && i + 1 < argc) root = argv[++i];
        else if (!strcmp(argv[i], "--clock") && i + 1 < argc) daemon.clock = strtoull(argv[++i], NULL, 10);
#endif
        else return 64;
    }
#if MM_TEST_MODE
    if (!root) return 64;
#else
    struct passwd *user = getpwuid(getuid());
    char path[PATH_MAX];
    if (!user || snprintf(path, sizeof path, "%s/Library/Application Support/MinMacs", user->pw_dir)
        >= (int)sizeof path) return 78;
    root = path;
#endif
    signal(SIGPIPE, SIG_IGN);
    setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_THROTTLE);
    nice(10);
    if (!MMStateOpen(&daemon.state, root)) return 73;
    MMStartDecision start;
    do {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC) / NSEC_PER_SEC;
        if (!MMStateStart(&daemon.state, now, time(NULL), &start)) return 74;
        while (start.delay) start.delay = sleep(start.delay);
    } while (start.cooldown);
    int listener = MMListen(daemon.state.dir);
    if (listener < 0) return 71;
    daemon.ring.fd = -1;
    signal(SIGTERM,stop);
    signal(SIGINT,stop);
    MMInventoryStart(root,daemon.state.host,daemon.state.dir);
    dispatch_queue_t queue = dispatch_queue_create("no.guerrilla.minmacs.core.pulse", DISPATCH_QUEUE_SERIAL);
    dispatch_sync_f(queue, &daemon, tick);
    if (!daemon.ready) return 74;
#ifdef MM_ACT_BRIDGE
    // The actor validates its host/run against the first durable pulse.
    // A blocked return must not prevent read-only pulse service.
    MMRequest startup={0};
    (void)MMBridge(&daemon.state,&startup,NULL,0,NULL,0,NULL);
#endif
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_set_context(timer, &daemon);
    dispatch_source_set_event_handler_f(timer, tick);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                              5 * NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
    dispatch_resume(timer);
    MMServe(listener, &daemon.state);
    MMInventoryStop();
    return MMStopping ? 0 : 71;
}
