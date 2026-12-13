# Foundation-only Runtime regression tool. All paths and sockets live in this run's fixture home.
rt_dir="$MINMACS_HOME/rt"
mkdir -p "$rt_dir"
rt_cc="clang -fobjc-arc -O1 -mmacosx-version-min=14.0 -ISources -Wall -Wextra -Wstrict-prototypes -Werror"
rt_src=Sources/Core/Runtime
if $rt_cc -include test/wire/runtime-plain.h -c "$rt_src/MMPlainFile.m" -o "$rt_dir/plain.o" &&
   $rt_cc -Dclock_gettime_nsec_np=MMTestUptime -Dpwrite=MMTestCrumbWrite -c "$rt_src/MMRuntime.m" -o "$rt_dir/runtime.o" &&
   $rt_cc -Dclock_gettime_nsec_np=MMTestUptime -c "$rt_src/MMStall.m" -o "$rt_dir/stall.o" &&
   $rt_cc -DMM_TEST_SOCKET -c "$rt_src/MMCoreSocket.m" -o "$rt_dir/socket.o" &&
   $rt_cc "$rt_dir/socket.o" "$rt_src/MMSelfCost.m" "$rt_dir/plain.o" "$rt_dir/runtime.o" "$rt_dir/stall.o" \
       test/wire/runtime.m -framework Foundation -o "$rt_dir/runtime"; then
  check "runtime: the Foundation-only fixture builds" yes yes
  for rt_case in socket socket-released plain job self stall crumb; do
    mkdir -p "$rt_dir/$rt_case"
    MINMACS_HOME="$rt_dir/$rt_case" perl -e 'alarm shift; exec @ARGV' 20 "$rt_dir/runtime" "$rt_case" >"$rt_dir/$rt_case.out"
    check "runtime: $rt_case fixture exits cleanly" 0 "$?"
    while IFS= read -r rt_result; do
      check "runtime: ${rt_result#* }" yes "${rt_result%% *}"
    done <"$rt_dir/$rt_case.out"
  done
  rt_crumb=$(cat "$rt_dir/crumb/crumb-name" 2>/dev/null)
  check "runtime: exit leaves the replacement breadcrumb in place" replacement "$(cat "$rt_dir/crumb/running/$rt_crumb" 2>/dev/null)"
else
  check "runtime: the Foundation-only fixture builds" yes no
fi
