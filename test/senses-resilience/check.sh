# Headless regressions for MMNet, MMSenses, MMVolumes and MMFolders. Sourced by test/senses.sh.
# The probe uses fixtures in MINMACS_HOME. It needs no app bundle or display session.
sr_dir="$MINMACS_HOME/senses-resilience.$$"
mkdir -p "$sr_dir"
sr_probe="$sr_dir/probe"
clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -arch arm64 -arch x86_64 -ISources -DMM_TESTS \
  -Wall -Wextra -Wno-unused-parameter -Werror \
  $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/senses-resilience/probe.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$sr_probe" >"$sr_dir/clang.log" 2>&1
sr_status=$?
check "senses resilience: probe compiles without warnings" 0 "$sr_status"
if [ "$sr_status" -ne 0 ]; then
  tail -20 "$sr_dir/clang.log"
  return
fi
# Name the fixture home through the Data volume so Foundation keeps the physical /private/var spelling.
sr_physical=$(python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$sr_dir")
CFFIXED_USER_HOME="/System/Volumes/Data$sr_physical/home" \
  perl -e 'alarm shift; exec @ARGV' "$(test_time 20)" "$sr_probe" "$sr_dir" >"$sr_dir/results" 2>"$sr_dir/probe.log"
sr_status=$?
check "senses resilience: probe exits within its time limit" 0 "$sr_status"
[ "$sr_status" -eq 0 ] || tail -20 "$sr_dir/probe.log"
while IFS='|' read -r sr_value sr_name; do
  check "$sr_name" yes "$sr_value"
done <"$sr_dir/results"
