vp="$MINMACS_HOME/probe$$"
MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$vp" ./build.sh --daemon-only &&
  clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 test/v2_probe/start.c -o "$vp/start"
check "probe: build isolated fixtures" 0 "$?"
fixture_run 30 python3 -IB test/v2_pulse/links.py "$MINMACS_HOME/build/minmacs-probe"
check "probe: universal libSystem closure and no release test flags" 0 "$?"
fixture_run 90 python3 -IB test/v2_probe/fixtures.py "$vp/home" "$vp/minmacs-probe-test"
check "probe: read-only proof and veto fixtures" 0 "$?"
clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_probe/receipt.c Sources/Probe/MMFields.c -framework Security -framework CoreFoundation -lcurl -o "$vp/receipt" &&
  fixture_run 5 "$vp/receipt" > "$vp/decoded" &&
  grep -q '"repoId":"1234","baseRefName":"main","state":"MERGED","headRefOid":"abc"' "$vp/decoded"
check "probe: fixed GraphQL selection and remaining quota header without network or Keychain access" 0 "$?"
clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_probe/path.c Sources/Probe/MMShared.c Sources/Probe/MMActivity.c Sources/Probe/MMFields.c \
  Sources/Probe/MMWalk.c -o "$vp/path" &&
  fixture_run 5 "$vp/path" "$vp"
check "probe: reject a symlink or foreign device before opening a Git candidate" 0 "$?"
clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources \
  test/v2_probe/partial.c Sources/Probe/MMShared.c Sources/Probe/MMRead.c Sources/Probe/MMWalk.c -o "$vp/partial" &&
  fixture_run 5 "$vp/partial" "$vp/home"
check "probe: incomplete descriptor, socket and staged enumeration batches" 0 "$?"
