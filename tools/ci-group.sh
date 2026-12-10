#!/bin/bash
# Runs a CI shard as one process group, so a cancelled job can stop all of it. Issue #342.
#
#   tools/ci-group.sh run <file> <command> [arg ...]   runs the command in a session of its own and writes
#                                                      "<pgid> <start time>" to <file>. A TERM, INT or HUP to this
#                                                      script stops the whole group. Exits with the command's status.
#   tools/ci-group.sh stop <file>                      stops what is left of that group: TERM, up to 5 seconds, KILL.
#                                                      Then each fixture group the shard recorded in <file>.fixtures.
#
# A fixture that test.sh runs through fixture_run, or run_section_child, leads a process group of its own, which a
# signal to the shard's group does not reach. test.sh stops those itself before it removes its folders. For a shard
# that was killed outright, run gives the command MINMACS_FIXTURE_GROUPS=<file>.fixtures, test.sh records each such
# group there, and stop ends them with tools/fixture-group.pl stop, which checks each one's start time as below.
#
# The runner sends a cancel's SIGINT and SIGTERM to the step's own process only. Before this, that was the step's
# shell, which died and left ./test.sh and everything under it running in the workspace of the next job. The step
# runs this script with exec, so the runner's signal reaches it, and it passes the signal to the group.
#
# Only the group this script made is ever signalled, by its id: other runners' jobs share the host. A pgid is not
# given to a new process while any member of the old group lives, so a group that still has members is ours. When
# its leader still runs, its start time must match the one written down, or nothing is signalled.
set -u

die() { echo "ci-group: $*" >&2; exit 2; }
started() { ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'; }
# alive <pgid>: a process in the group still runs. A zombie does not count: the leader stays one until this script's
# wait reaps it.
alive() { ps -A -o pgid=,stat= | awk -v g="$1" '$1 == g && $2 !~ /^Z/ { f = 1 } END { exit !f }'; }

# stop_group <pgid> <seconds>: TERM, then KILL whatever is left after <seconds>.
stop_group() {
  kill -TERM -- "-$1" 2>/dev/null || return 0
  sg_n=0
  while alive "$1" && [ "$sg_n" -lt $(($2 * 10)) ]; do sleep 0.1; sg_n=$((sg_n + 1)); done
  if alive "$1"; then
    echo "ci-group: group $1 still runs after ${2}s, sending KILL" >&2
    kill -KILL -- "-$1" 2>/dev/null
  fi
  return 0
}

# stop_fixtures <file>: the fixture groups the shard recorded. 1 when one outlived SIGKILL.
stop_fixtures() {
  [ -d "$1.fixtures" ] || return 0
  perl "$(dirname "$0")/fixture-group.pl" stop "$1.fixtures"
}

case "${1:-}" in
run)
  [ $# -ge 3 ] || die "usage: $0 run <file> <command> [arg ...]"
  shift
  # Perl, not a shell trap: a shell cannot trap a signal it started with ignored, and a background job of a script
  # starts with SIGINT ignored. The child calls setsid before exec, so it leads a new session and process group with
  # its own pid as the id, and gets SIGINT and SIGQUIT back as default.
  exec perl -MPOSIX=setsid,WNOHANG -e '
    my ($file, @cmd) = @ARGV;
    $| = 1;
    my $pid = fork;
    die "ci-group: fork: $!\n" unless defined $pid;
    if (!$pid) {
      setsid() != -1 or die "ci-group: setsid: $!\n";
      $ENV{MINMACS_FIXTURE_GROUPS} = "$file.fixtures";
      $SIG{$_} = "DEFAULT" for qw(INT QUIT TERM HUP);
      exec { $cmd[0] } @cmd or die "ci-group: exec $cmd[0]: $!\n";
    }
    my $start = `ps -o lstart= -p $pid`; $start =~ s/^\s+|\s+$//g;
    open my $f, ">", $file or do { kill "KILL", $pid; die "ci-group: cannot write $file: $!\n" };
    print $f "$pid $start\n"; close $f;
    print "ci-group: running $cmd[0] as process group $pid\n";
    my ($got, $deadline);
    for my $sig (qw(INT TERM HUP)) {
      $SIG{$sig} = sub {
        return if $got;
        $got = $sig; $deadline = time + 5;
        print STDERR "ci-group: got SIG$sig, stopping process group $pid\n";
        # Before setsid has run the group does not exist yet: then the child alone gets it.
        kill("TERM", -$pid) or kill("TERM", $pid);
      };
    }
    my $status;
    while (1) {
      my $r = waitpid($pid, WNOHANG);
      if ($r == $pid) { $status = $?; last }
      if ($got && time >= $deadline) { kill "KILL", -$pid; $deadline = time + 3600 }
      select(undef, undef, undef, 0.1);
    }
    # The leader is gone. After a signal, wait up to the deadline for the rest of its group, then KILL it.
    if ($got) {
      $deadline = time + 5 if $deadline > time + 5;
      select(undef, undef, undef, 0.1) while kill(0, -$pid) && time < $deadline;
      if (kill 0, -$pid) { print STDERR "ci-group: group $pid still runs, sending KILL\n"; kill "KILL", -$pid }
      exit({INT => 130, TERM => 143, HUP => 129}->{$got});
    }
    exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
  ' -- "$@"
  ;;
stop)
  [ $# -eq 2 ] || die "usage: $0 stop <file>"
  [ -f "$2" ] || { echo "ci-group: no $2, nothing was started"; exit 0; }
  read -r pgid lstart <"$2" || true
  case "${pgid:-}" in ''|*[!0-9]*) die "$2 does not hold a process group id" ;; esac
  [ "$pgid" -gt 1 ] || die "$2 holds process group $pgid"
  [ "$pgid" != "$$" ] || die "$2 names this script's own process"
  # The shard's group first: a fixture_run in it still passes a stop on to its fixture's group. Then the fixture groups.
  st=0
  now=$(started "$pgid")
  if ! alive "$pgid"; then
    echo "ci-group: process group $pgid has ended"
  elif [ -n "$now" ] && [ "$now" != "${lstart:-}" ]; then
    echo "ci-group: pid $pgid now belongs to a process started $now, not $lstart; signalling nothing" >&2
  else
    echo "ci-group: stopping what is left of process group $pgid:"
    ps -A -o pid=,pgid=,command= | awk -v g="$pgid" '$2 == g'
    stop_group "$pgid" 5
    if alive "$pgid"; then echo "ci-group: process group $pgid survived SIGKILL" >&2; st=1
    else echo "ci-group: process group $pgid has ended"; fi
  fi
  stop_fixtures "$2" || st=1
  exit "$st"
  ;;
*)
  die "usage: $0 run <file> <command> [arg ...] | stop <file>"
  ;;
esac
