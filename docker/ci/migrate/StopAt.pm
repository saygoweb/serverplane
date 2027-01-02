package StopAt;

# Stops serverplane-migrate at a chosen place. The command doesn't know of this:
# migrate-test.sh loads it from outside,
#
#   perl -I<this directory> -MStopAt=<argument> serverplane-migrate ...
#
#   STEP           after this step, as with Ctrl-C: the command ends by itself
#   STEP,N         SIGKILL before the Nth change of the step. If it has fewer,
#                  as STEP
#   -STEP,N        the same while the step is undone. If it has fewer, it goes on
#   count,FILE     adds lines "<step> <number of changes>" to the file, and ends
#                  after the step before the last
#   spoiled,FILE   runs this script when all steps are done, before the command
#                  looks at the result
#
# A change is what goes through the functions below: a file that is renamed,
# exchanged or removed, or a program that is run.

use strict;
use warnings;

my @CHANGES = (
    ( map { "ServerPlane::Migration::Files::$_" } qw/ _rename _removing _exchange / ), 'ServerPlane::Migration::Context::run'
);

my ( $what, $number ) = ( '', 0 );
my ( $current, %count ) = ( '' );

sub import
{
    ( undef, $what, $number ) = @_;
    $number //= 0;
}

# before( $function, $code ): have $code run, with its arguments, before a function
sub before
{
    my ( $name, $code ) = @_;
    no strict 'refs';
    no warnings 'redefine';
    defined &{$name} or die "StopAt: there is no $name any more\n";
    my $original = \&{$name};
    *{$name} = sub { $code->( @_ ); goto &{$original} };
}

INIT {
    require ServerPlane::Migration;
    require ServerPlane::Migration::Files;
    require ServerPlane::Migration::Verify;
    my $last = ( map { $_->name() } ServerPlane::Migration->steps() )[-2];

    before( 'ServerPlane::Migration::Journal::start', sub { $current = $_[1] } );
    before( 'ServerPlane::Migration::Journal::undoing', sub { $current = "-$_[1]" } );
    before( $_, sub {
        $count{$current}++;
        kill 'KILL', $$ if $number =~ /^[1-9]\d*\z/ && $current eq $what && $count{$current} == $number;
    } ) for @CHANGES;
    before( 'ServerPlane::Migration::Journal::done', sub {
        kill 'TERM', $$ if $_[1] eq ( $what eq 'count' ? $last : $what );
        $current = '';
    } );
    before( 'ServerPlane::Migration::Journal::undone', sub { $current = '' } );
    before( 'ServerPlane::Migration::Verify::run', sub {
        system( 'bash', $number ) == 0 or die "StopAt: $number failed\n";
    } ) if $what eq 'spoiled';
}

END {
    if ( $what eq 'count' ) {
        open my $h, '>>', $number or die "$number: $!\n";
        print {$h} "$_ $count{$_}\n" for grep { length } sort keys %count;
    }
}

1;
