# ===== Gains: the kept log of what came back, designs 100 to 103 =====
# Sourced by test.sh. It builds test/gains/gains.m with all of Sources/Core and runs it on fixtures inside
# $MINMACS_HOME: a stop, moves to the test's own Trash, an undo, a failed action, a Wrap Up, the day boundary and
# the 30 days. Then it reads the same table through the built binary's `minmacs gains`.
# The test binary starts its fixture processes itself, and they exit on their own when it ends.

gn_dir="$MINMACS_HOME/gains.$$"
mkdir -p "$gn_dir/fixtures"
gn_cc="clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter -Wstrict-prototypes -Werror -DMM_TESTS"
$gn_cc $(find Sources/Core -name '*.m' | LC_ALL=C sort) test/gains/gains.m \
  -framework Cocoa -framework IOKit -framework UserNotifications -lsqlite3 -o "$gn_dir/gainstest-$$" >"$gn_dir/build.log" 2>&1
gn_r=$?
check "gains: the test binary builds with no warnings" 0 "$gn_r"
[ "$gn_r" = 0 ] || tail -20 "$gn_dir/build.log"
clang -Wall -Werror -o "$gn_dir/gainsfixture-$$" test/gains/fixture.c >>"$gn_dir/build.log" 2>&1
check "gains: the fixture process builds" 0 "$?"

if [ "$gn_r" = 0 ]; then
  "$gn_dir/gainstest-$$" "$gn_dir/gainsfixture-$$" "$gn_dir/fixtures" >"$gn_dir/out.txt" 2>"$gn_dir/err.txt"
  gn_r=$?
  check "gains: the checks ran to the end" "0 END" "$gn_r $(tail -1 "$gn_dir/out.txt")"
  [ "$gn_r" = 0 ] || tail -10 "$gn_dir/err.txt"
  gn_tab=$(printf '\t')
  while IFS="$gn_tab" read -r gn_tag gn_name gn_want gn_got; do
    [ "$gn_tag" = CHECK ] && check "$gn_name" "$gn_want" "$gn_got"
  done <"$gn_dir/out.txt"
fi
check "gains: no fixture process is left running" 0 "$(pgrep -f "gainsfixture-$$" | grep -c .)"

# The verb reads the same table the test binary wrote in $MINMACS_HOME/minmacs.sqlite.
gn_json=$("$BIN" gains --json 2>/dev/null)
check "gains: gains --json runs" 0 "$?"
check "gains: --json has today, total, byDay, byKind, byWho and byWorkstream" "yes" \
  "$(printf '%s' "$gn_json" | json "'yes' if all(k in j for k in ('today','total','byDay','byKind','byWho','byWorkstream','gains','meaning')) else 'no'")"
check "gains: 7 days by default, today last" "7 yes" \
  "$(printf '%s' "$gn_json" | json "'%d %s' % (len(j['byDay']), 'yes' if j['byDay'][-1]['day'] == __import__('time').strftime('%Y-%m-%d') else 'no')")"
check "gains: --json counts today's five actions" 5 "$(printf '%s' "$gn_json" | json "j['today']['actions']")"
check "gains: --json gives disk back apart from memory back" "7000000 yes" \
  "$(printf '%s' "$gn_json" | json "'%d %s' % (j['today']['diskBack'], 'yes' if j['today']['memoryBack'] >= 64*2**20 else 'no')")"
check "gains: --json by kind" "1 3 1" \
  "$(printf '%s' "$gn_json" | json "'%d %d %d' % (j['byKind']['server']['actions'], j['byKind']['cache']['actions'], j['byKind']['workstream']['actions'])")"
check "gains: --json by who" "3 1 1" \
  "$(printf '%s' "$gn_json" | json "'%d %d %d' % (j['byWho']['you']['actions'], j['byWho']['auto']['actions'], j['byWho']['run']['actions'])")"
check "gains: --json lists no undone row" 0 "$(printf '%s' "$gn_json" | json "sum(1 for g in j['gains'] if g['undone'])")"
check "gains: --days 30 gives 30 days" 30 "$("$BIN" gains --days 30 --json 2>/dev/null | json "len(j['byDay'])")"
check "gains: --days 1 says 1 day, not 1 days" 1 "$("$BIN" gains --days 1 2>/dev/null | grep -c '^1 day ')"
"$BIN" gains --days 31 >/dev/null 2>&1
check "gains: --days 31 is a usage error" 2 "$?"
"$BIN" gains --days x >/dev/null 2>&1
check "gains: --days x is a usage error" 2 "$?"
gn_text=$("$BIN" gains 2>/dev/null)
check "gains: the text says memory and disk are never added" 1 "$(printf '%s\n' "$gn_text" | grep -c 'never added together')"
check "gains: the text has today's line" 1 "$(printf '%s\n' "$gn_text" | grep -c '^Today .* 5 actions')"
check "gains: the text lists by who did it" 1 "$(printf '%s\n' "$gn_text" | grep -c '^By who did it')"
gn_most_text=$("$BIN" gains --days 7 2>/dev/null)
# The lines under one heading of `minmacs gains`, up to the blank line after it.
gn_under() { awk -v h="$1" '$0 == h { on = 1; next } on && /^$/ { exit } on'; }

# A server under an app, both ended by fixes: its memory came back once. In a home of its own, so the counts above hold.
if [ -x "$gn_dir/gainstest-$$" ]; then
  echo "-- a process two fixes end counts once"
  gn_tw="$(cd "$gn_dir" && pwd -P)/twice-home"; testpath "$gn_tw"; mkdir -p "$gn_tw/fixtures"
  MINMACS_HOME="$gn_tw" "$gn_dir/gainstest-$$" "$gn_dir/gainsfixture-$$" "$gn_tw/fixtures" twice >"$gn_dir/twice.txt" 2>"$gn_dir/twice-err.txt"
  gn_r=$?
  check "gains: the twice checks ran to the end" "0 END" "$gn_r $(tail -1 "$gn_dir/twice.txt")"
  [ "$gn_r" = 0 ] || tail -10 "$gn_dir/twice-err.txt"
  while IFS="$gn_tab" read -r gn_tag gn_name gn_want gn_got; do
    [ "$gn_tag" = CHECK ] && check "$gn_name" "$gn_want" "$gn_got"
  done <"$gn_dir/twice.txt"
fi

# A removal whose size was not measured, issue #83, in a home of its own, so the counts above hold. The fake removal
# deletes nothing. The verb then reads the one row not measured that the binary left in that home's log.
if [ -x "$gn_dir/gainstest-$$" ]; then
  echo "-- a removal whose size was not measured"
  gn_un="$(cd "$gn_dir" && pwd -P)/unsized-home"; testpath "$gn_un"; mkdir -p "$gn_un/fixtures"
  MINMACS_HOME="$gn_un" "$gn_dir/gainstest-$$" "$gn_dir/gainsfixture-$$" "$gn_un/fixtures" unsized >"$gn_dir/unsized.txt" 2>"$gn_dir/unsized-err.txt"
  gn_r=$?
  check "gains: the unsized checks ran to the end" "0 END" "$gn_r $(tail -1 "$gn_dir/unsized.txt")"
  [ "$gn_r" = 0 ] || tail -10 "$gn_dir/unsized-err.txt"
  while IFS="$gn_tab" read -r gn_tag gn_name gn_want gn_got; do
    [ "$gn_tag" = CHECK ] && check "$gn_name" "$gn_want" "$gn_got"
  done <"$gn_dir/unsized.txt"
  gn_json=$(MINMACS_HOME="$gn_un" "$BIN" gains --json 2>/dev/null)
  check "gains: --json marks today's disk back as no total, and holds null for the row not measured" "True 1" \
    "$(printf '%s' "$gn_json" | json "'%s %d' % (j['today'].get('diskBackPartial'), sum(1 for g in j['gains'] if g['diskBack'] is None and g.get('measured') is False))")"
  gn_text=$(MINMACS_HOME="$gn_un" "$BIN" gains 2>/dev/null)
  check "gains: the text says or more for a sum with a row not measured, today and by kind" "1 1" \
    "$(printf '%s\n' "$gn_text" | grep -cE '^Today +.* memory, [0-9.,]+ [KMG]B or more disk, 4 actions$') $(printf '%s\n' "$gn_text" | grep -cE '^  worktree +.* [KMG]B or more disk, 4 actions$')"
  check "gains: performance --json carries the mark in its look-back" "True True" \
    "$(MINMACS_HOME="$gn_un" MINMACS_COLD=1 "$BIN" performance --json 2>/dev/null | json "'%s %s' % (j['lookBack']['today'].get('diskBackPartial'), j['lookBack']['week'].get('diskBackPartial'))")"
  check "gains: and its text says or more on the Back line" 1 \
    "$(MINMACS_HOME="$gn_un" MINMACS_COLD=1 "$BIN" performance 2>/dev/null | grep -cE '^Back .*this week memory .*, disk [0-9.,]+ [KMG]B or more; today memory .*, disk [0-9.,]+ [KMG]B or more$')"
  # The biggest actions, memory and disk apart: the 48 MB server stop of the first home leads its memory list, and
  # this home's disk list ranks the two removals measured above 0 and never the one nobody measured, nor shows it as 0.
  check "gains: the text names the biggest actions" "yes 0 2 0" \
    "$(printf '%s\n' "$gn_most_text" | gn_under 'Most memory back' | head -1 | grep -cE '^  fixture server [0-9]+, server, [0-9.,]+ [KMG]B, ' | sed 's/^1$/yes/;s/^0$/no/') $(MINMACS_HOME="$gn_un" "$BIN" gains --days 7 2>/dev/null | gn_under 'Most disk back' | awk '/tree-left/ { l++ } /^  tree-(sized|walked), worktree, / { m++ } / Zero | 0 bytes/ { z++ } END { printf "%d %d %d", l, m, z }')"
  # Issue #100: the by-day Disk column is as wide as its widest cell, so today's "or more" keeps Actions in line.
  # Prints the day rows, the partial ones and the rows whose last field does not start under the Actions header.
  check "gains: --days 7 lines up Actions on every day row, a partial day too" "7 1 0" \
    "$(MINMACS_HOME="$gn_un" "$BIN" gains --days 7 2>/dev/null | awk '
      /^Day / { col = index($0, "Actions"); next }
      /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] / {
        n++; if ($0 ~ / or more /) p++
        sub(/ +$/, ""); if (!col || length($0) - length($NF) + 1 != col) bad++
      }
      END { printf "%d %d %d", n, p, bad }')"
fi

# The disk's pace and the Trash purge, whose freed and in-the-Trash split these rows keep.
. ./test/gains/pace.sh
