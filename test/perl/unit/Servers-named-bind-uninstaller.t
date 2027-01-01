#!/usr/bin/perl

# Servers::named::bind::uninstaller gives the distribution its systemd units
# back, by the names that they have in the release: Debian 12 renamed
# bind9.service and bind9-resolvconf.service.

use strict;
use warnings;
use File::Path 'make_path';
use Test::More;
use Servers::named::bind::uninstaller;
use ServerPlaneTest::Stub qw/ :all /;

{
    package StubService;
    # As ServerPlane::Service, it dies for a unit that isn't there
    sub new { my ( $class, %self ) = @_; bless { calls => [], %self }, $class }
    sub isSystemd { $_[0]->{'systemd'} }
    sub getProvider { $_[0] }
    sub daemonReload { push @{ $_[0]->{'calls'} }, 'daemon-reload' }
    sub _call
    {
        my ( $self, $action, $unit ) = @_;
        grep { -e "$_/$unit.service" } @{ $self->{'dirs'} } or die "Couldn't resolve the $unit unit\n";
        push @{ $self->{'calls'} }, "$action $unit";
    }
    sub enable { shift->_call( 'enable', @_ ) }
    sub disable { shift->_call( 'disable', @_ ) }
    sub unmask { shift->_call( 'unmask', @_ ) }
}

my $events = stub_events();
my ( $case, $etc, $dist ) = ( 0 );

sub touch { open my $fh, '>', $_[0] or die "$_[0]: $!"; close $fh }

# Returns the result, and what the service manager was asked for
sub restore
{
    my ( %case ) = @_;

    my $root = sandbox() . '/' . ++$case;
    ( $etc, $dist ) = ( "$root/etc", "$root/lib" );
    make_path( $etc, $dist );
    touch( "$dist/$_.service" ) for @{ $case{'dist'} };
    touch( "$etc/$_.service" ) for @{ $case{'ours'} || [] };
    symlink "$dist/$case{'links'}->{$_}.service", "$etc/$_.service" or die $! for keys %{ $case{'links'} || {} };

    no warnings 'once';
    local $Servers::named::bind::uninstaller::SYSTEMD_ETC_DIR = $etc;
    local @Servers::named::bind::uninstaller::SYSTEMD_DIST_DIRS = ( $dist );
    my $service = StubService->new( systemd => $case{'systemd'} // 1, dirs => [ $etc, $dist ] );
    my $guard = stub_singleton( 'ServerPlane::Service', $service );
    my $uninstaller = bless { config => $case{'config'} }, 'Servers::named::bind::uninstaller';
    ( $uninstaller->_restoreUnits(), $service->{'calls'} );
}

my ( $rs, $calls ) = restore(
    config => { NAMED_SERVICE => 'named', LOCAL_DNS_RESOLVER => 'no' },
    dist   => [ 'named', 'named-resolvconf' ],
    links  => { bind9 => 'named' }
);
is( $rs, 0, 'Debian 13, where there is no bind9-resolvconf unit' );
is_deeply( $calls, [ 'enable named', 'unmask named-resolvconf' ], '  named is enabled, its helper only loses the mask' );
ok( -l "$etc/bind9.service", '  the alias of named stays' );

( $rs, $calls ) = restore(
    config => { NAMED_SERVICE => 'named', LOCAL_DNS_RESOLVER => 'yes' },
    dist   => [ 'named', 'named-resolvconf' ]
);
is( $rs, 0, 'Debian 13 with named as the local resolver' );
is_deeply( $calls, [ 'enable named', 'enable named-resolvconf' ], '  which it stays' );

( $rs, $calls ) = restore(
    config => { NAMED_SERVICE => 'bind9', LOCAL_DNS_RESOLVER => 'no' },
    dist   => [ 'bind9', 'bind9-resolvconf' ],
    ours   => [ 'bind9', 'bind9-resolvconf' ]
);
is( $rs, 0, 'units of ours over those of an old release' );
is_deeply(
    $calls,
    [
        'disable bind9', 'daemon-reload', 'disable bind9-resolvconf', 'daemon-reload',
        'enable bind9', 'unmask bind9-resolvconf'
    ],
    '  make way for those of the distribution'
);
ok( !-e "$etc/bind9.service" && !-e "$etc/bind9-resolvconf.service", '  and are removed' );

( $rs, $calls ) = restore( config => { NAMED_SERVICE => 'named' }, dist => [] );
is( $rs, 0, 'a server whose bind9 package is gone' );
is_deeply( $calls, [], '  has no unit to restore' );

( $rs, $calls ) = restore(
    config => { NAMED_SERVICE => 'bind9' }, dist => [ 'bind9' ], ours => [ 'bind9' ], systemd => 0
);
is( $rs, 0, 'without systemd' );
is_deeply( $calls, [], '  systemctl is not run' );
ok( !-e "$etc/bind9.service", '  and our unit is removed' );

open my $fh, '<', repo_root() . '/engine/setup/serverplane-uninstaller' or die $!;
my $script = do { local $/; <$fh> };
unlike( $script, qr/bind9/, 'the uninstaller leaves the units of bind9 to this module' );

done_testing();
