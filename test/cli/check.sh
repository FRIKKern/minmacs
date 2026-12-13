# Headless CLI output and escaping, through the real binary and a fixture for values argv cannot carry.
cl_dir="$MINMACS_HOME/cli"
mkdir -p "$cl_dir"
python3 -I test/cli/output.py "$BIN"
check "cli: the cold binary round-trips quotes, Unicode and control characters" 0 "$?"

if clang -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=14.0 -ISources -framework Foundation \
     Sources/CLI/MMArgs.m test/cli/output.m -o "$cl_dir/output" >"$cl_dir/clang.log" 2>&1; then
  check "cli: JSON output fixture builds without warnings" 0 0
  python3 -I test/cli/output.py "$BIN" "$cl_dir/output"
  check "cli: direct and buffered JSON preserve data and replace non-finite numbers" 0 "$?"
else
  check "cli: JSON output fixture builds without warnings" 0 1
  tail -20 "$cl_dir/clang.log"
fi
