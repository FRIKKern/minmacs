# ===== Pace: cleanup in step with how fast the disk fills, and the Trash emptied of what MinMacs put there =====
# Sourced by test/gains.sh at its end, so CI's gains shard runs it. It builds test/pace/pace.m with all of Sources/Core and runs it on fixtures it makes
# inside $MINMACS_HOME/pace<pid>. With MINMACS_HOME set the Trash is $MINMACS_HOME/Trash, the purge looks only there,
# and its one delete refuses anything outside it, so nothing here can reach the person's Trash or files.
# It checks the slope and time to full (rising, falling, flat, gaps, too few points), the interval's bounds, the
# identity-checked purge (deleted, inode changed, put back, younger than the window, the window shrunk under pressure,
# the person's own items with the opt-in off and on) and the gains split of freed from in the Trash.

pc_dir=$MINMACS_HOME_P/pace$$
testpath "$pc_dir"
# A home of its own inside the test home, so the gains rows the checks above wrote do not count here.
mkdir -p "$pc_dir/home/fx"
pc_cc="clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
# shellcheck disable=SC2046
$pc_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/pace/pace.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$pc_dir/pacetest-$$" >"$pc_dir/build.log" 2>&1
pc_r=$?
check "pace: the test binary builds with no warnings" 0 "$pc_r"
[ "$pc_r" = 0 ] || tail -20 "$pc_dir/build.log"

if [ "$pc_r" = 0 ]; then
  MINMACS_HOME="$pc_dir/home" "$pc_dir/pacetest-$$" "$pc_dir/home/fx" >"$pc_dir/out.txt" 2>"$pc_dir/err.txt"
  pc_r=$?
  check "pace: the checks ran to the end" "0 END" "$pc_r $(tail -1 "$pc_dir/out.txt")"
  [ "$pc_r" = 0 ] || tail -10 "$pc_dir/err.txt"
  pc_tab=$(printf '\t')
  while IFS="$pc_tab" read -r pc_tag pc_name pc_want pc_got; do
    [ "$pc_tag" = CHECK ] && check "$pc_name" "$pc_want" "$pc_got"
  done <"$pc_dir/out.txt"
fi

echo "-- the purge deletes in one place, behind its own checks"
check "pace: the purge's one delete is in MMRemovalApply.m, after the exclusive rename and the held identity check" "1 1 1" \
  "$(grep -cF 'if (!Unlink(held, asidePath, &e)) {' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'renameatx_np(held->folder, name.fileSystemRepresentation, held->folder, aside.fileSystemRepresentation, RENAME_EXCL)' Sources/Core/Act/MMRemovalApply.m) $(grep -cF 'if (!MMRemovalHeldAt(held, held->folder, aside)) {' Sources/Core/Act/MMRemovalApply.m)"
check "pace: the purge's policy deletes nothing itself" 0 \
  "$(grep -cE 'removeItemAt|unlink\(|rmdir\(|removefile\(|emptyTrash|rm -rf' Sources/Core/Act/MMTrashPurge.m)"
check "pace: the person's own Trash items go only with the opt-in, off unless a stored true" "1 1" \
  "$(grep -c 'if (own) Theirs(res, now, listed);' Sources/Core/Act/MMTrashPurge.m) $(grep -c 'BOOL MMTrashPurgeOwnOn(void) { return MMElevatedEnabled(MMElevatedPurgeOwnTrash); }' Sources/Core/Act/MMTrashPurge.m)"

# The verbs: history and gains say the pace and the split in --json.
pc_hist=$("$BIN" history --days 1 --json 2>/dev/null)
check "pace: history --json has the pace and the gains split" "yes" \
  "$(printf '%s' "$pc_hist" | json "'yes' if all(k in j['pace'] for k in ('measured','fillBytesPerHour','hoursToLimit','limitBytes','level','intervalSeconds','trashWindowHours')) and all(k in j['gains'] for k in ('freedToday','inTrash')) else 'no'")"
pc_gains=$("$BIN" gains --json 2>/dev/null)
check "pace: gains --json says the Trash window, within 1 to 24 h, and that the person's own items stay by default" "yes False" \
  "$(printf '%s' "$pc_gains" | json "'%s %s' % ('yes' if 1 <= j['trash']['windowHours'] <= 24 else j['trash']['windowHours'], j['trash']['purgeOwnTrash'])")"
