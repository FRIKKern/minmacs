#include "Daemon/mm_pulse_read_file.h"
#include "Core/V2/MMState.h"
#include <assert.h>
#include <fcntl.h>
#include <libproc.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static MMState state;
static char golden[2050];
static atomic_bool done;
static atomic_uint reads;

static void replace(char *dst, const char *from, const char *to) {
    const char *p = strstr(golden, from);
    assert(p);
    int n = snprintf(dst, 2050, "%.*s%s%s", (int)(p - golden), golden, to, p + strlen(from));
    assert(n > 0 && n <= 2048);
}

static void *writer(void *arg) {
    (void)arg;
    char text[2050], seq[32];
    for (int i = 9; i < 10009; i++) {
        snprintf(seq, sizeof seq, "\"seq\": %d", i);
        replace(text, "\"seq\": 8", seq);
        assert(MMStatePublish(&state, MMPulseFile, text, strlen(text)));
        if (i % 100 == 0) while (atomic_load(&reads) < (unsigned)i) sched_yield();
    }
    atomic_store(&done, true);
    return NULL;
}

static int compare(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

static void measure(int dir, const char *host, uint64_t now, pid_t pid) {
    uint64_t times[10000];
    MMPulse cursor = {0};
    for (int i = 0; i < 10000; i++) {
        uint64_t t = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        assert(mm_pulse_read_file(dir, host, now, &cursor) == MMFreshPulse);
        times[i] = clock_gettime_nsec_np(CLOCK_MONOTONIC) - t;
    }
    qsort(times, 10000, sizeof *times, compare);
    struct rusage_info_v4 usage;
    assert(pid > 1 && !proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&usage));
    printf("  file p99 %.3f ms, daemon RSS %llu B, footprint %llu B\n",
           times[9899] / 1e6, usage.ri_resident_size, usage.ri_phys_footprint);
    assert(times[9899] < 1000000 && usage.ri_resident_size < 15000000);
}

int main(int argc, char **argv) {
    umask(077);
    if (argc == 4) {
        measure(open(argv[1], O_RDONLY | O_DIRECTORY), argv[2], 1000, atoi(argv[3]));
        return 0;
    }
    assert(argc == 2 && MMStateOpen(&state, argv[1]));
    int dir = state.dir;
    FILE *file = fopen("docs/2.0/contracts/valid/system.pulse.rev3.json", "r");
    char supplied[2049];
    assert(file);
    size_t length = fread(supplied, 1, sizeof supplied, file);
    fclose(file);
    MMPulse parsed = {0}, roundtrip = {0};
    assert(MMPulseValidate(supplied, length, &parsed) && parsed.size == length);
    assert(MMStatePublish(&state, MMPulseFile, parsed.bytes, parsed.size));
    assert(mm_pulse_read_file(dir, "host_air_01", 1797282000, &roundtrip) == MMFreshPulse);
    assert(roundtrip.seq == 418 && roundtrip.size == length && !memcmp(supplied, roundtrip.bytes, length));
    file = fopen("docs/2.0/contracts/valid/system.pulse.v1.json", "r");
    assert(file && fread(golden, 1, 2048, file) > 0);
    fclose(file);
    MMPulse cursor = {0};
    assert(MMStatePublish(&state, MMPulseFile, golden, strlen(golden)));
    assert(mm_pulse_read_file(dir, "air", 1015, &cursor) == MMFreshPulse);
    assert(mm_pulse_read_file(dir, "air", 1016, &cursor) == MMStalePulse);
    assert(mm_pulse_read_file(dir, "air", 1060, &cursor) == MMStalePulse);
    assert(mm_pulse_read_file(dir, "air", 1061, &cursor) == MMExpiredPulse);
    assert(cursor.ts == 1000 && mm_pulse_read_file(dir, "air", 1010, &cursor) == MMExpiredPulse);
    MMPulse sleeping = {0};
    assert(mm_pulse_read_file(dir, "air", 1010, &sleeping) == MMFreshPulse);
    sleeping.observedMonoSec -= 51;
    assert(mm_pulse_read_file(dir, "air", 1010, &sleeping) == MMExpiredPulse);
    assert(mm_pulse_read_file(dir, "air", 999, &cursor) == MMInvalidPulse);
    assert(mm_pulse_read_file(dir, "other", 1000, &cursor) == MMInvalidPulse);
    const char *invalid[][2] = {
        {"\"epoch\": 2","\"epoch\": 1"}, {"run_1","run_2"}, {"\"seq\": 8","\"seq\": 7"},
        {"\"cpuPct\": 18","\"cpuPct\": 19"}, {"system.pulse.v1","system.pulse.v2"},
        {"\"seq\": 8","\"seq\": 9,\"seq\": 9"}, {"\"by\"","\"argv\""},
        {"\"pressure\"","\"arbitrary text\""}, {"\"home\"","\"/Users/foo\""},
        {"\"unknown\": 0","\"unknown\": false"}, {"\"agents\": {}","\"agents\": 1"},
        {"\"agents\": {}","\"agents\": {\"claude\":1,\"claude\":2}"},
        {"\"swift\": 1","\"swift\": -1"}, {"\"swift\": 1","\"argv\": 2"},
        {"\"builds\": {\n      \"swift\": 1\n    }","\"builds\": 1"},
        {"\"t3\": [\n    \"ok\",\n    1\n  ]","\"t3\": \"up\""},
        {"\"relay\": [\n    \"unknown\",\n    null\n  ]","\"relay\": null"},
        {"\"codex\",\n        -1","\"codex\",\n        false"},
        {"\"cache\"","\"somewhere\""}, {"\"https\"","\"/tmp/service\""},
        {"\"unknown\",","\"alive\","}, {"\"ok\",\n    1","\"ok\", -1"},
        {"\"agents\": {}","\"agents\": {\"codex\":true}"}, {"443","65536"}, {"443","0"}, {"\"cpuPct\": 18","\"cpuPct\": 101"},
        {"\"seq\": 8","\"seq\": 18446744073709551616"}, {"run_1","R"}, {"air","a"},
        {"443","1,2,3,4,5"}, {"\"seq\": 8","\"seq\": 9,\"note\": 2"}
    };
    char text[2050];
    for (unsigned i = 0; i < sizeof invalid / sizeof *invalid; i++) {
        replace(text, invalid[i][0], invalid[i][1]);
        assert(MMStatePublish(&state, MMPulseFile, text, strlen(text)));
        assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMInvalidPulse);
        assert(cursor.seq == 8 && !strcmp(cursor.bytes, golden));
        if (i >= 4) assert(!MMPulseValidate(text, strlen(text), &(MMPulse){0}));
    }
    // The collection limits are independent of the outer byte limit.
    char causes[512] = "";
    const char *begin = strstr(golden, "\"by\": [");
    assert(begin);
    char original[256];
    size_t n = strstr(begin, "],") - begin + 1;
    assert(n < sizeof original);
    memcpy(original, begin, n);
    original[n] = 0;
    for (int i = 1; i <= 7; i++) {
        strcat(causes, i == 1 ? "\"by\": [" : ",");
        strcat(causes, "[\"cache\",1]");
        char list[520];
        snprintf(list, sizeof list, "%s]", causes);
        replace(text, original, list);
        assert(MMPulseValidate(text, strlen(text), &(MMPulse){0}) == (i <= 6));
    }
    replace(text, original, "\"by\":[{\"owner\":1,\"lossMiB\":1}]");
    assert(!MMPulseValidate(text, strlen(text), &(MMPulse){0}));
    begin = strstr(golden, "\"listen\": [");
    assert(begin);
    n = strstr(begin, "],") - begin + 1;
    assert(n < sizeof original);
    memcpy(original, begin, n);
    original[n] = 0;
    replace(text, original, "\"listen\":[[1,\"vite\"],[2,\"vite\"],[3,\"vite\"],[65535,\"vite\"]]");
    assert(MMPulseValidate(text, strlen(text), &(MMPulse){0}));
    replace(text, original, "\"listen\":[[1,\"vite\"],[2,\"vite\"],[3,\"vite\"],[4,\"vite\"],[5,\"vite\"]]");
    assert(!MMPulseValidate(text, strlen(text), &(MMPulse){0}));
    replace(text, original, "\"listen\":[443]");
    assert(!MMPulseValidate(text, strlen(text), &(MMPulse){0}));
    memset(text, ' ', sizeof text);
    memcpy(text, golden, strlen(golden));
    assert(MMStatePublish(&state, MMPulseFile, text, 2048));
    assert(mm_pulse_read_file(dir, "air", 1000, &(MMPulse){0}) == MMFreshPulse);
    assert(!MMStatePublish(&state, MMPulseFile, text, 2049));
    int fd = openat(dir, MMPulseFile, O_WRONLY | O_APPEND);
    assert(fd >= 0 && write(fd, " ", 1) == 1);
    close(fd);
    assert(mm_pulse_read_file(dir, "air", 1000, &(MMPulse){0}) == MMInvalidPulse);
    assert(MMStatePublish(&state, MMPulseFile, golden, strlen(golden)));
    assert(!linkat(dir, MMPulseFile, dir, "extra", 0));
    assert(!MMStatePublish(&state, MMPulseFile, golden, strlen(golden)));
    assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMInvalidPulse);
    assert(!unlinkat(dir, "extra", 0));
    assert(!fchmodat(dir, MMPulseFile, 0620, 0));
    assert(!MMStatePublish(&state, MMPulseFile, golden, strlen(golden)));
    assert(!fchmodat(dir, MMPulseFile, 0600, 0));
    assert(!symlinkat(MMPulseFile, dir, MMHUDFile));
    assert(!MMStatePublish(&state, MMHUDFile, golden, strlen(golden)));
    assert(!unlinkat(dir, MMHUDFile, 0));
    // A newer sequence starts its own age even after the clock moved back.
    replace(text, "\"seq\": 8", "\"seq\": 9");
    assert(MMStatePublish(&state, MMPulseFile, text, strlen(text)));
    assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMFreshPulse);
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, writer, NULL));
    while (!atomic_load(&done) || atomic_load(&reads) < 10000) {
        assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMFreshPulse);
        // Avoid spinning on the same snapshot during the provenance flush.
        if (atomic_fetch_add(&reads, 1) % 32 == 0) usleep(500);
    }
    pthread_join(thread, NULL);
    assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMFreshPulse && cursor.seq == 10008);
    printf("  %u reads during 10000 atomic publishes\n", atomic_load(&reads));
    replace(text, "\"epoch\": 2", "\"epoch\": 3");
    assert(MMStatePublish(&state, MMPulseFile, text, strlen(text)));
    assert(mm_pulse_read_file(dir, "air", 1000, &cursor) == MMFreshPulse && cursor.seq == 8);
    return 0;
}
