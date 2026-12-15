#pragma once
#include "Core/V2/MMPulse.h"

// Standalone C client spelling, using the same implementation as Core.
static inline MMPulseAge mm_pulse_read_file(int dir, const char *host, uint64_t now, MMPulse *cursor) {
    return MMPulseReadFile(dir, host, now, cursor);
}
