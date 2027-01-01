#!/usr/bin/perl

# Package::FrontEnd: --skip-composer-update is not followed when gui/vendor
# predates the rename to ServerPlane, as the panel cannot start with it.
#
#   test/run.sh unit

use strict;
use warnings;
use File::Path qw/ make_path /;
use Test::More;
use ServerPlane::Composer;
use ServerPlane::Debug ();
use ServerPlane::Getopt;
use ServerPlaneTest::Stub qw/ :all /;

# Keeps the END block of Package::FrontEnd quiet
{ no warnings 'once'; $::execmode = 'setup'; }

ServerPlane::Debug::setDebug( 1 ); # the log keeps debug messages only then
my $events = stub_events();
my $config = stub_config( GUI_ROOT_DIR => sandbox() . '/none' );
my $frontEnd = new_server( 'Package::FrontEnd' );

# What the listener does: 0 when it skips the update, 1 when it starts one,
# which the stub turns into an error.
my $composer = stub_method( 'ServerPlane::Composer', 'new', sub { die "update started\n" } );
$frontEnd->registerSetupListeners( $events->object() );
my $update = ( grep { $_->[0] eq 'beforeSetupPreInstallServers' } @{ $events->object()->{'registered'} } )[1]->[1];

sub gui
{
    my ( $name, @packages ) = @_;

    my $dir = sandbox() . "/$name";
    make_path( $dir, map { "$dir/vendor/$_" } @packages );
    $dir;
}

my $none = gui( 'fresh' );
my $old = gui( 'old', 'imscp/composer-installers', 'composer' );
my $new = gui( 'new', 'serverplane/composer-installers', 'composer' );

for (
    [ 0, $none, 0, 0, 'flag off, no vendor tree' ],
    [ 0, $old, 0, 0, 'flag off, old vendor tree' ],
    [ 0, $new, 0, 0, 'flag off, renamed vendor tree' ],
    [ 1, $new, 1, 0, 'flag on, renamed vendor tree' ],
    [ 1, $old, 0, 1, 'flag on, old vendor tree' ],
    [ 1, $none, 0, 1, 'flag on, no vendor tree' ]
) {
    my ( $flag, $gui, $skips, $notices, $what ) = @{ $_ };

    ServerPlane::Getopt->skipComposerUpdate( $flag );
    $::serverplaneConfig{'GUI_ROOT_DIR'} = $gui;
    debug_messages( $_ ) for qw/ debug error /;

    is( $frontEnd->_skipComposerUpdate() ? 1 : 0, $skips, "$what: " . ( $skips ? 'skipped' : 'updated' ));
    my @said = grep { /skip-composer-update/ } debug_messages( 'debug' );
    is( scalar @said, $notices, '  and ' . ( $notices ? 'says so once' : 'says nothing' ));

    is( $update->(), $skips ? 0 : 1, '  and the listener does the same' );
    my @errors = debug_messages( 'error' );
    is( scalar( grep { /update started/ } @errors ), $skips ? 0 : 1, '  by starting Composer or not' );
}

done_testing();
