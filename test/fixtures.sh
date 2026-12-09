# Shared fixture roots for test.sh and standalone test scripts.
# RUNNER_TEMP may be indexed. Create the .noindex directory before any fixture files, so Spotlight cannot hold
# them open during a removal check. Keep the path short for the fixture Unix sockets.
test_fixture_root() {
  local tmp
  tmp=$(mktemp -d "${1%/}/mm.XXXXXX") || return 1
  if mkdir "$tmp/t.noindex"; then
    printf '%s\n' "$tmp/t.noindex"
  else
    rmdir "$tmp"
    return 1
  fi
}

test_fixture_cleanup() {
  case "$1" in */mm.??????/t.noindex) rm -rf "${1%/*}" ;; esac
}
