// Drive the daemon's real publication and reply paths without starting its timer.
// Interpose only the fixture's file operations. Production has no failure switches.
#define main daemon_main
#include "Daemon/minmacsd_main.c"
#undef main
#include "Daemon/MMServer.c"
#include <assert.h>
#include <pthread.h>

static enum { Normal, Interrupt, FailWrite, FailClose, FailRename } fault;
static const char payload[] = "{\"v\":\"system.pulse.v1\"";
static int pulseFD = -1;

static ssize_t fixtureWrite(int fd, const void *bytes, size_t size) {
    if (size >= sizeof payload - 1 && !memcmp(bytes, payload, sizeof payload - 1)) {
        pulseFD = fd;
        if (fault == Interrupt) _exit(76);
        if (fault == FailWrite) { errno = ENOSPC; return -1; }
    }
    return write(fd, bytes, size);
}

static int fixtureClose(int fd) {
    int status = close(fd);
    if (fd == pulseFD) {
        pulseFD = -1;
        if (fault == FailClose) { errno = EIO; return -1; }
    }
    return status;
}

static int fixtureRename(int dir, const char *temp, int dest, const char *name) {
    if (fault == FailRename && !strcmp(name, MMPulseFile)) { errno = EIO; return -1; }
    return renameat(dir, temp, dest, name);
}

#define write fixtureWrite
#define close fixtureClose
#define renameat fixtureRename
#include "Core/V2/MMState.c"
#undef write
#undef close
#undef renameat

static void channels(Daemon *d, uint64_t expected, bool available) {
    MMPulse p = {0};
    assert(MMPulseReadFile(d->state.dir, d->state.host, 1000, &p) == MMFreshPulse);
    assert(p.seq == expected && d->ready == available);
    Client client = {0};
    client.need = 4 + snprintf(client.frame + 4, sizeof client.frame - 4,
        "{\"v\":1,\"id\":1,\"verb\":\"pulse\",\"execution_host_id\":\"%s\",\"args\":{}}", d->state.host);
    assert(respond(&client, &d->state));
    assert(sequence == expected);
    if (available) assert(strstr(client.reply + 4, p.bytes));
    else assert(strstr(client.reply + 4, "\"result\":null,\"error\":\"unavailable\""));
}

static void *finishInput(void *arg) {
    int fd = *(int *)arg;
    MMInput data = {.idle = 42, .battery = 1};
    assert(write(fd, &data, 3) == 3);
    usleep(10000);
    assert(write(fd, (char *)&data + 3, sizeof data - 3) == sizeof data - 3);
    return NULL;
}

static void partialInput(void) {
    int fds[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, fds));
    MMInput result;
    assert(!MMReadInput(fds[0], &result, 2));
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, finishInput, &fds[1]));
    assert(MMReadInput(fds[0], &result, 500) && result.idle == 42 && result.battery == 1);
    pthread_join(thread, NULL);
    close(fds[0]);
    close(fds[1]);
}

int main(int argc, char **argv) {
    assert(argc >= 2);
    umask(077);
    Daemon d = {.ring.fd = -1};
    assert(MMStateOpen(&d.state, argv[1]));
    if (argc == 3) {
        if (!strcmp(argv[2], "recover")) return 0;
        fault = Interrupt;
        MMStatePublish(&d.state, MMPulseFile, payload, sizeof payload);
        return 1;
    }
    partialInput();
    const unsigned clock[] = {0, 1, 12, 43, 104, 505, 1004, 1005, 1605};
    const unsigned delays[] = {0, 10, 30, 60, 900, 499, 0, 10, 0};
    for (unsigned i = 0; i < sizeof clock / sizeof *clock; i++) {
        MMStartDecision start;
        close(d.state.lock);
        close(d.state.dir);
        assert(MMStateOpen(&d.state, argv[1]));
        assert(MMStateStart(&d.state, clock[i], 5000 - clock[i], &start));
        assert(start.delay == delays[i] && start.cooldown == (i == 4 || i == 5));
    }
    int dir = d.state.dir;
    assert(!mkdirat(dir, "telemetry.ring", 0700));
    MMKernelSample sample = {.observation = {.wall = 1000, .capacity = 1ULL << 38,
                             .freeBytes = 1ULL << 36, .cpu = 10, .memory = MMGreen}};
    record(&d, sample, 0);
    channels(&d, 1, true);
    assert(strstr(latest, "\"phase\":null") && d.notices[RingOpenFailure] == 1);
    assert(!unlinkat(dir, "telemetry.ring", AT_REMOVEDIR));
    for (fault = FailWrite; fault <= FailRename; fault++) {
        record(&d, sample, 5);
        channels(&d, 1, false);
    }
    assert(d.notices[PulseFailure] == 1);
    fault = Normal;
    assert(!fchmodat(dir, MMHUDFile, 0644, 0));
    record(&d, sample, 10);
    channels(&d, 5, true);
    assert(d.notices[HUDFailure] == 1);
    assert(!fchmodat(dir, MMHUDFile, 0600, 0));
    // A read-only descriptor makes the next point write fail in the kernel.
    close(d.ring.fd);
    d.ring.fd = MMOpenFile(dir, "telemetry.ring", O_RDONLY);
    assert(d.ring.fd >= 0);
    sample.observation.wall += 60;
    sample.observation.monotonic = 3600;
    record(&d, sample, 15);
    assert(d.notices[RingAppendFailure] == 1 && !d.notices[MissingMinutes]);
    record(&d, sample, 125);
    assert(d.ring.last == 1060 && d.notices[MissingMinutes] == 1);
    record(&d, sample, 250);
    assert(d.notices[MissingMinutes] == 1);
    sample.observation.monotonic += 300;
    record(&d, sample, 550);
    assert(d.notices[MissingMinutes] == 2);
    return 0;
}
