#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Journal, which has to be right after a
# crash at any moment.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Journal.t

use strict;
use warnings;
use File::Temp;
use ServerPlane::Migration::Journal;
use Test::More;

my $dir = File::Temp->newdir();
my $number = 0;

sub content
{
    open my $h, '<', $_[0] or die "$_[0]: $!";
    local $/;
    <$h>;
}

# A journal with the given text
sub journal
{
    my ( $text ) = @_;
    my $file = "$dir/journal" . $number++;
    if ( defined $text ) {
        open my $h, '>', $file or die "$file: $!";
        print {$h} $text;
        close $h;
    }
    ServerPlane::Migration::Journal->new( $file );
}

my $T = '2027-01-02T10:00:00Z';

subtest 'a new journal' => sub {
    my $journal = journal();
    is $journal->state( 'Close' ), 'none', 'no step has started';
    ok $journal->isEmpty(), 'it is empty';
    ok !$journal->verified(), 'it is not verified';
    ok !-e $journal->{'file'}, 'asking does not create the file';
    $journal->start( 'Close' );
    is( ( stat $journal->{'file'} )[2] & 07777, 0600, 'only root can read it' );
};

subtest 'states' => sub {
    my $journal = journal();
    for ( [ start => 'started' ], [ done => 'done' ], [ undoing => 'undoing' ], [ undone => 'none' ] ) {
        my ( $method, $state ) = @{ $_ };
        $journal->$method( 'Close' );
        is $journal->state( 'Close' ), $state, "$state after $method()";
        is( ServerPlane::Migration::Journal->new( $journal->{'file'} )->state( 'Close' ), $state,
            'and for the next run' );
        is $journal->state( 'Backup' ), 'none', 'another step is not affected';
        my $before = content( $journal->{'file'} );
        $journal->$method( 'Close' );
        is content( $journal->{'file'} ), $before, "a repeated $method() adds nothing";
    }
    like content( $journal->{'file'} ), qr/
        \A\S+Z\ started\ Close\n\S+Z\ done\ Close\n\S+Z\ undoing\ Close\n\S+Z\ undone\ Close\n\z
    /x, 'the entries are in order';
    ok !$journal->isEmpty(), 'a journal whose steps are all undone is not empty';
};

subtest 'the steps in it' => sub {
    my $journal = journal();
    $journal->start( 'B' );
    $journal->done( 'B' );
    $journal->start( 'A' );
    is_deeply [ $journal->steps() ], [ qw/ B A / ], 'in the order in which they started';
    ok !$journal->rollingBack(), 'not going back';
    $journal->undoing( 'A' );
    ok $journal->rollingBack(), 'going back while a step is undone';
    $journal->undone( 'A' );
    is_deeply [ $journal->steps() ], [ 'B' ], 'without the undone one';
    ok $journal->rollingBack(), 'going back between two steps';
    $journal->undoing( 'B' );
    $journal->undone( 'B' );
    is_deeply [ $journal->steps() ], [], 'none when all are undone';
    ok !$journal->rollingBack(), 'finished going back';
};

subtest 'verified' => sub {
    my $journal = journal( "$T done A\n" );
    ok !$journal->verified( 0 ), 'a false value does not set it';
    ok !$journal->verified(), 'not verified';
    ok $journal->verified( 1 ), 'set';
    ok( ServerPlane::Migration::Journal->new( $journal->{'file'} )->verified(), 'and for the next run' );
    my $before = content( $journal->{'file'} );
    $journal->verified( 1 );
    is content( $journal->{'file'} ), $before, 'setting it again adds nothing';
    is $journal->state( 'A' ), 'done', 'the steps keep their states';
};

subtest 'finished' => sub {
    my $journal = journal( "$T done A\n$T verified\n" );
    ok !$journal->finished(), 'verified is not yet finished';
    ok $journal->finished( 1 ), 'set';
    my $again = ServerPlane::Migration::Journal->new( $journal->{'file'} );
    ok $again->finished() && $again->verified(), 'and for the next run';
    ok !$again->rollingBack(), 'this is not the way back';
};

subtest 'an interrupted write' => sub {
    for my $torn ( $T, "$T done", "$T done A", "$T undoing A", "\0\0\0" ) {
        my $journal = journal( "$T started A\n$torn" );
        is $journal->state( 'A' ), 'started', 'the torn line does not count';
        $journal->done( 'A' );
        is $journal->state( 'A' ), 'done', 'the next entry does';
        like content( $journal->{'file'} ), qr/\A\Q$T\E started A\n\S+Z done A\n\z/, 'and replaces it';
    }
    is journal( "$T star" )->state( 'A' ), 'none', 'the first line';
};

subtest 'failures' => sub {
    my $journal = journal( "$T started A\nsomething else\n$T done A\n" );
    ok !eval { $journal->state( 'A' ); 1 }, 'a damaged line stops it';
    like $@, qr/^Line 2 of .* is damaged/, 'and is named';
    ok !eval { $journal->done( 'A' ); 1 }, 'nothing is added to a damaged journal';
    ok !eval { journal()->start( "A\nB" ); 1 }, 'a name that would damage it';
    ok !eval { ServerPlane::Migration::Journal->new( "$dir/none/journal" )->start( 'A' ); 1 },
        'a journal that cannot be written';
};

# strace is not everywhere, so see that sync is called before the method returns
subtest 'on the disk' => sub {
    my @synced;
    no warnings 'redefine';
    my $sync = \&IO::Handle::sync;
    local *IO::Handle::sync = sub {
        push @synced, ( stat $_[0] )[1];
        $sync->( @_ );
    };
    my $journal = journal();
    $journal->start( 'A' );
    my ( $file, $parent ) = map { ( stat $_ )[1] } $journal->{'file'}, "$dir";
    is_deeply \@synced, [ $file, $parent ], 'the new file and its directory are synced';
    @synced = ();
    $journal->done( 'A' );
    is_deeply \@synced, [ $file ], 'and then the file';

    local *IO::Handle::sync = sub { 0 };
    ok !eval { $journal->undoing( 'A' ); 1 }, 'a failure to sync stops it';
};

done_testing();
