# Owner rule 2026-12-11: no browser, screenshot, Playwright, simulator or window tests on a machine
# marked with ~/.config/fleet/no-browser (the Studio). Enforced here instead of a line in every brief.
# A helper, not a section: it sits outside test/*.sh. test.sh sources it for every section, and tools/render.sh
# sources it on its own. Only `test -e` on the marker: the file is never read or printed.
NO_BROWSER_MESSAGE="Nettleseren startes ikke her: maskinen er merket med ~/.config/fleet/no-browser (eierens arbeidsmaskin). Kjør skjermbilde-, nettleser-, Playwright-, simulator- og vindutester på Mac mini: zsh ~/rex-tailscale-setup/scripts/mac-run.sh mac-mini '<kommando>'. Air er reserve."

# assert_browser_allowed [marker_path ...]: returns 0 where windows may open. Where a marker exists it prints the
# message on stderr and returns 1, before the caller starts anything. Without arguments it checks the fleet's two
# markers, the machine-wide one first so CI runners that set their own HOME see it too (Pelle 2026-12-11).
assert_browser_allowed() {
  [ $# -gt 0 ] || set -- /Users/Shared/fleet/no-browser "$HOME/.config/fleet/no-browser"
  for nb_marker in "$@"; do
    if [ -e "$nb_marker" ]; then
      printf '%s\n' "$NO_BROWSER_MESSAGE" >&2
      return 1
    fi
  done
  return 0
}
