va="$MINMACS_HOME/a$$"
section_tmp="$va"
mkdir -m 700 "$va"
python3 -IB test/v2_act/links.py "$MINMACS_HOME/build"
check "actor: both architectures, closure, signing, symbols and release flags" 0 "$?"
MM_TEST_MODE=1 MM_ARCH=arm64 BUILD_DIR="$va/bin" ./build.sh --daemon-only &&
  cp "$PORT" "$va/bin/wrong-peer" &&
  codesign -f -s - -i no.guerrilla.minmacs.act "$va/bin/wrong-peer" &&
  cp "$PORT" "$va/bin/hud-peer" &&
  codesign -f -s - -i no.guerrilla.minmacs "$va/bin/hud-peer" &&
  mv "$va/bin/minmacs-input" "$va/bin/unused-input"
check "actor: separate test daemon and actor" 0 "$?"
va_lib="$va/bin/libminmacs-act-test.a"
va_cc="clang -std=c11 -D_DARWIN_C_SOURCE -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 -ISources"
if $va_cc test/v2_act/preview.c "$va_lib" -o "$va/bin/preview"; then
  fixture_run 5 "$va/bin/preview"
else false; fi
check "actor: one discovery per stable generation and no partial reuse" 0 "$?"
if $va_cc test/v2_act/journal.c "$va_lib" -o "$va/bin/journal"; then
  mkdir -m 700 "$va/j" && fixture_run 20 "$va/bin/journal" "$va/j"
else false; fi
check "actor: full disk, short writes, sync failure, corruption, rotation and completion reserve" 0 "$?"
if $va_cc -DMM_TEST_SLOTS=32 test/v2_act/stress.c Sources/Actor/MMJournal.c "$va_lib" -o "$va/bin/stress"; then
  mkdir -m 700 "$va/stress" && fixture_run 30 "$va/bin/stress" "$va/stress"
else false; fi
check "actor: pinned segments, refused undo, interrupted compaction and repeated restores" 0 "$?"
if $va_cc test/v2_act/recovery.c "$va_lib" -o "$va/bin/recovery"; then
  mkdir -m 700 "$va/r" && fixture_run 20 "$va/bin/recovery" "$va/r"
else false; fi
check "actor: crash boundaries, unknown Q, identity, occupied destination and Studio stop" 0 "$?"
if clang -fobjc-arc -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 \
  -ISources test/v2_act/hud_peer.m "$va_lib" -framework Foundation -framework Security -o "$va/bin/hud-peer-check"; then
  fixture_run 120 python3 -IB test/v2_act/reversible.py "$va/bin" "$va/bin/hud-peer"
else false; fi
check "actor: HUD peer roles, daemon enrollment, preview cap, asynchronous act, lossless P1, P2 and R undo, refusal and replay" 0 "$?"
if $va_cc test/v2_act/ringcheck.c "$va_lib" -o "$va/bin/ringcheck"; then
  fixture_run 360 python3 -IB test/v2_act/migrate_v2.py "$va/bin" "$va/bin/hud-peer"
else false; fi
check "actor: WAL import, gaps, 23 owners, archive, index CRC and oldest open undo once" 0 "$?"
if clang -fobjc-arc -DMM_ACTOR_BUILD=1 -DMM_TEST_MODE=1 -Wall -Wextra -Werror -O2 -mmacosx-version-min=14.0 \
  -ISources test/v2_act/approval.m "$va_lib" \
  -framework Foundation -framework Security -framework LocalAuthentication -o "$va/bin/approval"; then
  fixture_run 5 "$va/bin/approval" "$va"
  check "actor: approval pages, delays, Studio STOP, exact binding, expiry and single use" 0 "$?"
  # Only a contract mismatch counts. A surviving mutant, crash or timeout fails.
  for va_fault in other-action other-peer other-request other-return other-mode late-copy \
                  expired spent missing accept-all reject-all; do
    fixture_run 5 "$va/bin/approval" "$va" "$va_fault"
    check "actor: approval contract catches $va_fault" 42 "$?"
  done
else
  check "actor: compile approval fixture" 0 "$?"
fi
fixture_run 180 python3 -IB test/v2_act/interrupt.py "$va/bin" "$va/bin/hud-peer"
check "actor: startup without requests, real worker faults, restarts and undo under saturation" 0 "$?"
