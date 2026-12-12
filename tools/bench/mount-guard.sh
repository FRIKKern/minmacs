#!/bin/sh
# Issue #312: time only MMRepoIndex's volume-guard calls, with fixture worktrees and a synthetic macOS mount table.
set -eu
cd "$(dirname "$0")/../.."
MINMACS_HOME=$(mktemp -d "${TMPDIR:-/tmp}/minmacs-mount-guard.XXXXXX")
trap 'rm -rf "$MINMACS_HOME"' EXIT
MINMACS_HOME=$(cd "$MINMACS_HOME" && pwd -P)
export MINMACS_HOME
export CLAUDE_CONFIG_DIR="$MINMACS_HOME/claude" CODEX_HOME="$MINMACS_HOME/codex"
export GIT_CONFIG_GLOBAL="$MINMACS_HOME/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
unset GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
: >"$GIT_CONFIG_GLOBAL"

clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -ISources -Itest/senses-resilience -DMM_TESTS \
  -Wall -Wextra -Wno-unused-parameter -Werror Sources/Core/Senses/MMVolumes.m tools/bench/mount-guard.m \
  -framework Foundation -o "$MINMACS_HOME/mount-guard"
python3 -I test/git/benchfix.py "$MINMACS_HOME/roots" 30 300 8 >"$MINMACS_HOME/worktrees.json"
"$MINMACS_HOME/mount-guard" "$MINMACS_HOME/worktrees.json"
