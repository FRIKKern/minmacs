#!/usr/bin/perl
# Runs a filesystem-heavy test fixture in a process group of its own, with a time limit. Issue #342's follow-up: CI
# shards left settling/clones and clutterfix.py running in state U (uninterruptible kernel wait) after their shard and
# its temp folder were gone.
#
#   fixture-group.pl run <seconds> <records dir> <log|-> <command> [arg ...]
#       Runs the command as the leader of a new process group and writes "<pgid> <start time>" to <records dir>/<pgid>
#       before the command starts. When the command ends, whatever it left in its group is stopped too. When it runs
#       past <seconds>, or this script gets TERM, INT or HUP, the group gets TERM, then KILL 2 seconds later, and this
#       script waits up to 2 more seconds until no process of the group is left. Only then is the record removed.
#       Exit status: the command's own; 124 when it ran past its limit; 128 + n after signal n; 125 when a process of
#       the group outlived SIGKILL. A process in state U waits inside the kernel, and no signal ends it until the kernel
#       call returns: the record then stays, so whoever removes the fixture's folder knows something still works in it.
#       <log> gets one line per run: "ok", "timeout", "signal" or "survived", a tab, and the command line.
#   fixture-group.pl stop <records dir>
#       Stops every group a record names, as above, and removes its record. A group whose leader still runs but
#       started at another time than the record says belongs to someone else: it is never signalled. Exits 1 when a
#       process outlived SIGKILL, and prints it with its state.
#
# Every signal goes to a process group this script made, by its id. A pgid is not given out again while any member
# of the old group lives, so a group that still has members is the fixture's.
use strict;
use warnings;
use POSIX qw(setpgid WNOHANG);
use Time::HiRes qw(time);

$| = 1;
my $me = "fixture-group";
sub usage { print STDERR "usage: $0 run <seconds> <records dir> <log|-> <command> [arg ...] | stop <records dir>\n"; exit 2 }

# members <pgid>: "pid stat command" for each process of the group that is not a zombie.
sub members {
    my ($g) = @_;
    my @m;
    open my $ps, "-|", "ps", "-A", "-o", "pid=,pgid=,stat=,command=" or return ();
    while (<$ps>) {
        my ($pid, $pg, $stat, $cmd) = /^\s*(\d+)\s+(\d+)\s+(\S+)\s?(.*)$/ or next;
        push @m, "$pid $stat $cmd" if $pg == $g && $stat !~ /^Z/;
    }
    close $ps;
    return @m;
}

sub started { my $s = `ps -o lstart= -p $_[0] 2>/dev/null`; $s =~ s/^\s+|\s+$//g; return $s }

# stop_group <pgid> [leader pid to reap]: TERM, up to 2 s, KILL, up to 2 s. Returns what is left.
sub stop_group {
    my ($g, $leader) = @_;
    my $reap = sub { waitpid($leader, WNOHANG) if $leader };
    for my $step (["TERM", 2], ["KILL", 2]) {
        $reap->();
        return () unless members($g);
        kill $step->[0], -$g;
        my $until = time + $step->[1];
        while (time < $until) {
            $reap->();
            last unless members($g);
            select(undef, undef, undef, 0.1);
        }
    }
    $reap->();
    return members($g);
}

sub survived {
    my ($what, $g, @left) = @_;
    print STDERR "$me: $what: process group $g outlived SIGKILL; its folder must stay:\n";
    print STDERR "$me:   $_\n" for @left;
    print STDERR "$me:   state U is an uninterruptible wait inside the kernel, often a file system call that has not\n",
                 "$me:   returned. No signal ends it, not even from root, until that call returns.\n" if grep { (split ' ')[1] =~ /^U/ } @left;
}

my $mode = shift // usage();
if ($mode eq "run") {
    @ARGV >= 4 or usage();
    my ($limit, $dir, $log, @cmd) = @ARGV;
    $limit =~ /^\d+(\.\d+)?$/ && $limit > 0 or do { print STDERR "$me: the time limit must be a positive number of seconds\n"; exit 2 };
    -d $dir or mkdir $dir or do { print STDERR "$me: cannot make $dir: $!\n"; exit 2 };
    my $line = join(" ", @cmd);
    $line = substr($line, 0, 200) . "..." if length $line > 200;
    my $note = sub {
        return if $log eq "-";
        open my $f, ">>", $log or return;
        print $f "$_[0]\t$line\n";
        close $f;
    };
    # The child waits on this pipe until its record is written, so a cancel never misses a group.
    pipe(my $r, my $w) or die "$me: pipe: $!\n";
    my $pid = fork;
    defined $pid or die "$me: fork: $!\n";
    if (!$pid) {
        close $w;
        setpgid(0, 0) or die "$me: setpgid: $!\n";
        $SIG{$_} = "DEFAULT" for qw(INT QUIT TERM HUP PIPE);
        # EOF instead of the go byte: this script died before the record was written, so nothing could stop us.
        sysread($r, my $go, 1) == 1 or POSIX::_exit(125);
        close $r;
        exec { $cmd[0] } @cmd or die "$me: exec $cmd[0]: $!\n";
    }
    close $r;
    setpgid($pid, $pid);    # also from here, so the group exists before the record names it
    my $record = "$dir/$pid";
    if (open my $f, ">", $record) { print $f "$pid ", started($pid), "\n"; close $f }
    else { kill "KILL", $pid; waitpid($pid, 0); die "$me: cannot write $record: $!\n" }
    my $got;
    $SIG{$_} = do { my $s = $_; sub { $got //= $s } } for qw(INT TERM HUP);
    syswrite($w, "g");
    close $w;
    my $deadline = time + $limit;
    my $status;
    while (1) {
        my $k = waitpid($pid, WNOHANG);
        if ($k == $pid) { $status = $?; last }
        last if $got || time >= $deadline;
        select(undef, undef, undef, 0.1);
    }
    if (defined $status && !members($pid)) {
        unlink $record;
        $note->("ok");
        exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
    }
    my $why = defined $status ? "left processes in its group after it ended"
            : $got ? "got SIG$got"
            : "ran past its $limit s limit";
    print STDERR "$me: $line: $why; stopping process group $pid\n";
    my @left = stop_group($pid, defined $status ? undef : $pid);
    if (@left) {
        survived($line, $pid, @left);
        $note->("survived");
        exit 125;
    }
    unlink $record;
    if ($got) { $note->("signal"); exit({INT => 130, TERM => 143, HUP => 129}->{$got}) }
    if (!defined $status) { $note->("timeout"); exit 124 }
    $note->("ok");
    exit($status & 127 ? 128 + ($status & 127) : $status >> 8);
}
if ($mode eq "stop") {
    @ARGV == 1 or usage();
    my ($dir) = @ARGV;
    opendir my $d, $dir or exit 0;
    my $bad = 0;
    for my $name (sort grep { /^\d+$/ } readdir $d) {
        my $record = "$dir/$name";
        open my $f, "<", $record or next;
        my $text = <$f> // "";
        close $f;
        my ($g, $lstart) = $text =~ /^(\d+) (.*?)\s*$/ or next;
        next unless $g eq $name && $g > 1 && $g != $$;
        if (!members($g)) { unlink $record; next }
        my $now = started($g);
        if ($now ne "" && $now ne $lstart) {
            print STDERR "$me: pid $g now belongs to a process started $now, not $lstart; signalling nothing\n";
            unlink $record;
            next;
        }
        print STDERR "$me: stopping fixture process group $g\n";
        my @left = stop_group($g);
        if (@left) { survived("record $record", $g, @left); $bad = 1; next }
        unlink $record;
    }
    exit $bad;
}
usage();
