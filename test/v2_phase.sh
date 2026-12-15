v2_phase="$MINMACS_HOME/phase.$$"
clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 -ISources test/v2_phase/check.c \
  Sources/Core/V2/MMPhaseEngine.c Sources/Core/V2/MMPulse.c Sources/Daemon/MMSample.c -o "$v2_phase" && "$v2_phase"
check "phase: exact thresholds, priority, recovery, timebases, quiet, RSS and footprint limits" 0 "$?"
