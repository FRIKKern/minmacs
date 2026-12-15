v2_phase="$MINMACS_HOME/phase.$$"
mkdir -m 700 "$v2_phase"
clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 -ISources test/v2_phase/check.c \
  Sources/Core/V2/MMPhaseEngine.c Sources/Core/V2/MMPulse.c -o "$v2_phase/check" &&
  ln "$v2_phase/check" "$v2_phase/minmacs-input" && fixture_run 10 "$v2_phase/check"
check "phase: low-CPU turns, sleeping agents, hung input, thresholds, recovery, quiet and memory limits" 0 "$?"
