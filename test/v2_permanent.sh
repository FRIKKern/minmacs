perm="$MINMACS_HOME/p$$"
section_tmp="$perm"
mkdir -m 700 "$perm" &&
  MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$perm/bin" ./build.sh --daemon-only &&
  mv "$perm/bin/minmacs-input" "$perm/bin/unused-input" &&
  clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 test/v2_probe/start.c -o "$perm/bin/start"
check "permanent: isolated actor and process identity helper" 0 "$?"
for suite in reclaim proof watch approval recovery; do
  fixture_run 180 python3 -IB test/v2_permanent/permanent.py "$perm/bin" "$PORT" "$suite"
  check "permanent: $suite" 0 "$?"
done
