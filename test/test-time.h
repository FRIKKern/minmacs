// test.sh sets the timing scale for fixture probes. Standalone probes use the local budgets by default.
#pragma once

#include <stdlib.h>

static inline double MMTestTime(double seconds) {
    const char *value = getenv("MINMACS_TEST_TIME_SCALE");
    if (!value) return seconds;
    char *end;
    long scale = strtol(value, &end, 10);
    return *end || scale < 1 || scale > 99 ? seconds : seconds * scale;
}
