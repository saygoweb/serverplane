#!/usr/bin/perl

# Unit tests for docker/ci/migrate/StopAt.pm, with which migrate-test.sh stops
# serverplane-migrate from outside: that it finds the migration's functions, and
# stops where it is told to.
#
# Run with: test/run.sh unit test/perl/unit/docker-ci-StopAt.t

use strict;
use warnings;
use File::Temp 'tempdir';
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../../..";

# Steps with three changes each, applied and then undone, as the command does it
my $program = <<'EOT';
use ServerPlane::Migration;
use ServerPlane::Migration::Context;
use ServerPlane::Migration::Files;
use ServerPlane::Migration::Journal;
use ServerPlane::Migration::Verify;
$| = 1;
my $dir = shift;
my $journal = ServerPlane::Migration::Journal->new( "$dir/journal" );
my $ended = 0;
$SIG{'TERM'} = sub { $ended = 1 };
sub changes
{
    for ( 1 .. 3 ) {
        open my $h, '>', "$dir/x" or die $!;
        ServerPlane::Migration::Files::_rename( "$dir/x", "$dir/y" );
        print "$_[0]$_ ";
    }
}
my @steps = map { $_->name() } ServerPlane::Migration->steps();
my @done;
for ( @steps ) {
    last if $ended;
    $journal->start( $_ );
    changes( $_ );
    $journal->done( $_ );
    push @done, $_;
}
eval { ServerPlane::Migration::Verify::run( undef ) } unless $ended;
for ( reverse @done ) {
    $journal->undoing( $_ );
    changes( "-$_" );
    $journal->undone( $_ );
}
EOT

# run( $argument ): what was changed, and the signal that ended it
sub run
{
    my ( $argument ) = @_;
    my $dir = tempdir( CLEANUP => 1 );
    open my $h, '>', "$dir/program" or die $!;
    print {$h} $program;
    close $h;
    my $output = `$^X -I$root/engine/PerlLib -I$root/engine/PerlVendor -I$root/docker/ci/migrate -MStopAt=$argument $dir/program $dir 2>&1`;
    ( $output, $? & 127 );
}

is_deeply [ run( 'Close' ) ], [ 'Close1 Close2 Close3 -Close1 -Close2 -Close3 ', 0 ], 'after a step';
is_deeply [ run( 'Close,1' ) ], [ '', 9 ], 'before the first change of a step';
is_deeply [ run( 'Backup,3' ) ], [ 'Close1 Close2 Close3 Backup1 Backup2 ', 9 ], 'before the last one of the next step';
is_deeply [ run( 'Close,4' ) ], [ run( 'Close' ) ], 'after the step, if it has fewer changes';
my ( $output, $signal ) = run( '-Installer,2' );
is $signal, 9, 'while a step is undone';
like $output, qr/Installer3 -Installer1 $/, 'before the second change';

my $dir = tempdir( CLEANUP => 1 );
( $output, $signal ) = run( "count,$dir/counts" );
is $signal, 0, 'counting';
unlike $output, qr/Installer/, 'without the last step';
my %count = do { local @ARGV = "$dir/counts"; map { split } <> };
is $count{$_}, 3, "changes of $_" for qw/ Close -Close Cache -Cache /;

open my $h, '>', "$dir/spoil" or die $!;
print {$h} "echo spoiled >> '$dir/spoiled'\n";
close $h;
run( "spoiled,$dir/spoil" );
is do { local ( @ARGV, $/ ) = "$dir/spoiled"; <> }, "spoiled\n", 'a script before the result is checked';

done_testing();
