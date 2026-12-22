# Runs a canary.sh against a made-up Mac: HOME is a fixture folder, CU_RELEASE a folder that plays the published canary.
#   sh -c '. test/provision/canary-update.sh' sh <canary.sh words...>     with HOME, CU_RELEASE and CU_SCRIPT set
# Functions stand in for each command that would reach the network, launchd or the running app, so nothing does, and no
# fake binary is made. gh and git answer as on a Mac without them. Each call that must not happen goes to calls.log.
gh() { return 127; }
git() { echo "git $*" >>"$HOME/calls.log"; return 127; }
launchctl() { echo "launchctl $*" >>"$HOME/calls.log"; }
open() { echo "open $*" >>"$HOME/calls.log"; }
sleep() { :; }
ps() { [ ! -e "$HOME/runs" ] || echo "4242 1 $HOME/Applications/MinMacs.app/Contents/MacOS/MinMacs"; }
curl() {   # -fsSL <url> -o <file>
  echo "${2##*/}" >>"$HOME/downloads.log"
  [ -f "$CU_RELEASE/${2##*/}" ] || return 22
  # What a person does while the download runs, for the check right before the install.
  if [ "${2##*/}" = install.sh ] && [ -f "$HOME/meanwhile.sh" ]; then sh "$HOME/meanwhile.sh"; fi
  command cp "$CU_RELEASE/${2##*/}" "$4"
}
. "$CU_SCRIPT"
