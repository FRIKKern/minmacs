perm="$MINMACS_HOME/qp$$"
if mkdir -m 700 "$perm"; then
  section_tmp="$perm"
  MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$perm/bin" ./build.sh --daemon-only &&
    cp "$PORT" "$perm/bin/hud-peer" &&
    codesign -f -s - -i no.guerrilla.minmacs "$perm/bin/hud-peer" &&
    mv "$perm/bin/minmacs-input" "$perm/bin/unused-input" &&
    clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 test/v2_probe/start.c -o "$perm/bin/start" &&
    clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 test/v2_permanent/slow-git.c -o "$perm/bin/slow-git"
  perm_status=$?
  check "permanent: isolated actor and process identity helper" 0 "$perm_status"
  if [ "$perm_status" = 0 ]; then
    for suite in reclaim proof watch approval recovery durability locks interrupted overtime orphan siblings reversible nested; do
      fixture_run 180 python3 -IB test/v2_permanent/permanent.py "$perm/bin" "$perm/bin/hud-peer" "$suite" "$BIN"
      check "permanent: $suite" 0 "$?"
    done
  fi
else
  check "permanent: private fixture directory" 0 "$?"
fi
