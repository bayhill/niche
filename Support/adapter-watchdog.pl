#!/usr/bin/perl
# Runs a command as its child and ends it when Niche goes away, however Niche ends.
#   /usr/bin/perl adapter-watchdog.pl COMMAND [ARGS...]
#
# The Now Playing adapter (`mediaremote-adapter.pl stream`) only writes when something changes, so it does not notice
# that Niche was killed or crashed, and lives on under launchd. The adapter is vendored unchanged, so this small
# process stands between the two: it checks every second whether its parent is still the process that started it,
# and if not, it ends the adapter and itself.
#
# Otherwise it stays out of the way: the adapter writes straight to Niche's pipe, TERM, INT and HUP are passed on, and
# the watchdog exits the way the adapter did, with the same status or signal.
use strict;
use warnings;
use POSIX ();

@ARGV or die "usage: adapter-watchdog.pl COMMAND [ARGS...]\n";

my $parent = getppid();
my @forwarded = qw(TERM INT HUP);
my $child;

# Hold the forwarded signals until the child exists, so none can end the watchdog and orphan the adapter.
my $held = POSIX::SigSet->new(map { POSIX->can("SIG$_")->() } @forwarded);
POSIX::sigprocmask(POSIX::SIG_BLOCK(), $held) or die "sigprocmask: $!\n";
$SIG{$_} = sub { kill $_[0], $child if $child } for @forwarded;
# Wakes the `sleep` below as soon as the adapter exits.
$SIG{CHLD} = sub { };

$child = fork() // die "fork: $!\n";
if ($child == 0) {
  $SIG{$_} = 'DEFAULT' for @forwarded, 'CHLD';
  POSIX::sigprocmask(POSIX::SIG_UNBLOCK(), $held);
  exec { $ARGV[0] } @ARGV or POSIX::_exit(127);
}
POSIX::sigprocmask(POSIX::SIG_UNBLOCK(), $held);

# Only the adapter writes to Niche's pipe, so Niche sees it close when the adapter exits.
close STDIN;
close STDOUT;

my $orphaned = 0;
while (1) {
  if (waitpid($child, POSIX::WNOHANG()) == $child) {
    my $status = $?;
    if (my $signal = $status & 127) {
      $SIG{$_} = 'DEFAULT' for @forwarded;
      kill $signal, $$;
      exit 128 + $signal;
    }
    exit $status >> 8;
  }
  my $now = getppid();
  if ($orphaned || $now != $parent || $now == 1) {
    # Niche is gone. TERM first, as Niche itself would; KILL if the adapter is still there after five seconds.
    kill($orphaned >= 5 ? 'KILL' : 'TERM', $child);
    $orphaned++;
  }
  sleep 1;
}
