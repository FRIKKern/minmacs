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

# `minmacs self` writes a CPU percent with two decimals under 10; one that rounds to 10 takes one decimal, as 10 does.
if clang -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=14.0 -ISources -framework Foundation \
     Sources/CLI/MMArgs.m Sources/CLI/MMSelfCLI.m test/cli/self.m -o "$cl_dir/self" >"$cl_dir/self-clang.log" 2>&1; then
  check "cli: self CPU fixture builds without warnings" 0 0
  check "cli: self writes a CPU percent just under 10 as 10.0 %, never 10.00 %" \
    "0 -> 0.00 % | 0.004 -> 0.00 % | 0.3 -> 0.30 % | 9.994 -> 9.99 % | 9.996 -> 10.0 % | 9.9999 -> 10.0 % | 10 -> 10.0 % | 10.04 -> 10.0 % | 123.456 -> 123.5 %" \
    "$("$cl_dir/self" | paste -sd '|' - | sed 's/|/ | /g')"
else
  check "cli: self CPU fixture builds without warnings" 0 1
  tail -20 "$cl_dir/self-clang.log"
fi
