#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

fixture=$(mktemp -d "${TMPDIR:-/tmp}/minmacs-core-act.XXXXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
fixture=$(cd "$fixture" && pwd -P)
export MINMACS_HOME="$fixture" MINMACS_PREFS_TRIPWIRE="${MINMACS_PREFS_TRIPWIRE:-$fixture/prefs-tripwire}"
export HOME="$fixture" CLAUDE_CONFIG_DIR="$fixture/claude" CODEX_HOME="$fixture/codex"
export GIT_CONFIG_GLOBAL="$fixture/gitconfig" GIT_CONFIG_NOSYSTEM=1
export MINMACS_INSOMNIA_CMD="$fixture/lid-fake"
cat >"$MINMACS_INSOMNIA_CMD" <<'EOF'
#!/bin/sh
case "$1 $2" in
  '/usr/bin/osascript -e') printf '%s' "$3" > "$MINMACS_HOME/script" ;;
  '/usr/bin/sudo -n')
    case "$3" in
      -l) test -f "$MINMACS_HOME/script" ;;
      /usr/bin/pmset)
        if [ "$6" = 0 ]; then
          printf '%s\n' "$$" > "$MINMACS_HOME/cleared"
        else
          awk 'BEGIN { for (i = 0; i < 5000; i++) printf "x" }' >&2
          exit 1
        fi ;;
      *) exit 2 ;;
    esac ;;
  *) exit 2 ;;
esac
EOF
chmod 0700 "$MINMACS_INSOMNIA_CMD"

find Sources/Core -name '*.m' -print | LC_ALL=C sort >"$fixture/sources"
TMPDIR="$fixture" clang -fobjc-arc -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wno-unused-parameter \
  -Wstrict-prototypes -Werror -DMM_TESTS "@$fixture/sources" test/headless/core-act.m \
  -framework Cocoa -framework IOKit -framework UserNotifications \
  -lsqlite3 -o "$fixture/core-act"
perl -e 'alarm shift; exec @ARGV' 90 "$fixture/core-act"
