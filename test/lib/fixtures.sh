# Shared fixture roots for test.sh and standalone test scripts. A helper, not a section: it sits outside test/*.sh.
# RUNNER_TEMP may be indexed. The root is itself a .noindex directory, made before any fixture files, so Spotlight
# cannot hold them open during a removal check. Its name keeps minmacs-test, which test fixtures such as
# test/log/pass.m require of a test home. Keep the path short for the fixture Unix sockets.
test_fixture_root() {
  local tmp
  tmp=$(mktemp -d "${1%/}/minmacs-test.XXXXXX") || return 1
  # mkdir fails if the name exists, so the .noindex root is as much ours as the one mktemp made.
  if mkdir "$tmp.noindex"; then
    rmdir "$tmp"
    printf '%s\n' "$tmp.noindex"
  else
    rmdir "$tmp"
    return 1
  fi
}

test_fixture_cleanup() {
  case "$1" in */minmacs-test.??????.noindex) rm -rf "$1" ;; esac
}
