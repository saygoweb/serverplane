#!/usr/bin/perl

# Events renamed from i-MSCP: a listener under either name runs, once.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use Test::More;
use File::Temp 'tempdir';
use ServerPlane::EventManager;

$::serverplaneConfig{'CONF_DIR'} = tempdir( CLEANUP => 1 );
my $em = ServerPlane::EventManager->getInstance();

for my $moment ( qw/ BeforeAdd BeforeDelete AfterDelete / ) {
    my ( $old, $new ) = ( "on${moment}ImscpUnixUser", "on${moment}ServerPlaneUnixUser" );
    my @got;
    my $listener = sub { push @got, "@_"; 0 };

    is( $em->register( $old, $listener ), 0, "$old can be registered" );
    ok( $em->hasListener( $_, $listener ), "$_ has the listener" ) for $old, $new;
    $em->trigger( $new, 'x' );
    is( "@got", 'x', "triggering $new runs the listener of $old once" );
    $em->trigger( $old, 'y' );
    is( "@got", 'x y', "triggering $old runs it too" );

    $em->unregister( $listener, $old );
    ok( !$em->hasListener( $new, $listener ), "unregistering from $old works" );

    @got = ();
    $em->register( [ $old, $new ], $listener );
    $em->trigger( $new, 'z' );
    is( "@got", 'z', 'a listener registered under both names runs once' );
    $em->clearListeners( $old );
    ok( !$em->hasListener( $new, $listener ), "clearing $old clears $new" );
}

{
    package Old; sub new { bless { got => [] }, shift }
    sub onBeforeAddImscpUnixUser { push @{ $_[0]{got} }, $_[1]; 0 }
    package New; sub new { bless { got => [] }, shift }
    sub onBeforeAddServerPlaneUnixUser { push @{ $_[0]{got} }, $_[1]; 0 }
}
my ( $o, $n ) = ( Old->new(), New->new() );
$em->register( 'onBeforeAddImscpUnixUser', $o );
$em->registerOne( 'onBeforeAddServerPlaneUnixUser', $n );
$em->trigger( 'onBeforeAddServerPlaneUnixUser', $_ ) for 1, 2;
is( "@{ $o->{got} }", '1 2', 'an object listener is called by the old method name' );
is( "@{ $n->{got} }", '1', 'registerOne runs once under the new name' );

# An object may have a method for each name, to work with i-MSCP as well
{
    package Both; sub new { bless { got => [] }, shift }
    sub onBeforeAddImscpUnixUser { push @{ $_[0]{got} }, "old $_[1]"; 0 }
    sub onBeforeAddServerPlaneUnixUser { push @{ $_[0]{got} }, "new $_[1]"; 0 }
}
my $both = Both->new();
$em->register( [ 'onBeforeAddImscpUnixUser', 'onBeforeAddServerPlaneUnixUser' ], $both );
$em->trigger( 'onBeforeAddServerPlaneUnixUser', 'x' );
is( "@{ $both->{got} }", 'old x', 'an object listener registered under both names runs once, by the first' );

done_testing();
