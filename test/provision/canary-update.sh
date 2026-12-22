# Runs a canary.sh against a made-up Mac: HOME is a fixture folder, CU_RELEASE a folder that plays the published canary.
#   sh -c '. test/provision/canary-update.sh' sh <canary.sh words...>     with HOME, CU_RELEASE and CU_SCRIPT set
# Functions stand in for each command that would reach the network, launchd or the running app, so nothing does, and no
# fake binary is made. gh and git answer as on a Mac without them. Each call that must not happen goes to calls.log.
gh() { return 127; }
git() { echo "git $*" >>"$HOME/calls.log"; return 127; }
launchctl() { echo "launchctl $*" >>"$HOME/calls.log"; }
open() { echo "open $*" >>"$HOME/calls.log"; }
# The health check waits 60 s once: what happens to the Mac in that minute.
CU_PID=$$; export CU_PID
sleep() { if [ "$1" = 60 ] && [ -f "$HOME/in-health.sh" ]; then sh "$HOME/in-health.sh" || :; fi; }
ps() { [ ! -e "$HOME/runs" ] || echo "$(cat "$HOME/runs" | grep . || echo 4242) 1 $HOME/Applications/MinMacs.app/Contents/MacOS/MinMacs"; }
curl() {   # -fsSL <url> -o <file>
  echo "${2##*/}" >>"$HOME/downloads.log"
  [ -f "$CU_RELEASE/${2##*/}" ] || return 22
  # What a person does while the download runs, for the check right before the install.
  if [ "${2##*/}" = install.sh ] && [ -f "$HOME/meanwhile.sh" ]; then sh "$HOME/meanwhile.sh"; fi
  command cp "$CU_RELEASE/${2##*/}" "$4"
}
. "$CU_SCRIPT"
