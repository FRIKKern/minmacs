v2_ring="$MINMACS_HOME/ring.$$"
mkdir -m 700 "$v2_ring"
clang -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -mmacosx-version-min=14.0 -ISources \
  test/v2_ring/check.c Sources/Core/V2/MMRing.c Sources/Core/V2/MMState.c -o "$v2_ring/check"
check "ring: build the fixture" 0 "$?"
fixture_run 60 "$v2_ring/check" "$v2_ring"
check "ring: preallocation, rollover, all owners, signed drift, gaps, CRC and header recovery" 0 "$?"
