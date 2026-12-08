# Fixture-only review redaction and the documented field inventory. No model CLI or renderer runs here.
pr_dir="$MINMACS_HOME/privacy"
mkdir -p "$pr_dir/Fixture Home"
ln -s "Fixture Home" "$pr_dir/home-link"
if clang -fobjc-arc -O1 -Wall -Werror -mmacosx-version-min=14.0 -DMM_TESTS -ISources -framework Foundation \
     Sources/Core/Review/MMReviewPrivacy.m test/privacy/redaction.m -o "$pr_dir/redaction" >"$pr_dir/clang.log" 2>&1; then
  check "privacy: redaction fixture builds without warnings" 0 0
  "$pr_dir/redaction" "$pr_dir/home-link" >"$pr_dir/results"
  check "privacy: redaction fixture runs" 0 "$?"
  pr_tab=$(printf '\t')
  while IFS="$pr_tab" read -r pr_name pr_result; do check "privacy: $pr_name" yes "$pr_result"; done <"$pr_dir/results"
else
  check "privacy: redaction fixture builds without warnings" 0 1
  tail -20 "$pr_dir/clang.log"
fi

python3 -I test/docs/privacy.py "$ROOT" >"$pr_dir/fields" 2>&1
check "privacy: the documented review field inventory matches" 0 "$?"
check "privacy: all review field inventory checks ran" 36 "$(grep -c '^ok' "$pr_dir/fields")"
if grep -q '^FAIL' "$pr_dir/fields"; then cat "$pr_dir/fields"; fi
