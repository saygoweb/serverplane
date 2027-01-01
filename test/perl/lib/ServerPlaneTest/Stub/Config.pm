package ServerPlaneTest::Stub::Config;

# The configuration files ServerPlane ships, for the Debian release production runs
# (trixie; SERVERPLANE_TEST_SUITE picks another), falling back to configs/debian/default.
#
#   my $config = stub_config( DEBUG => 1 );           # %main::serverplaneConfig
#   my $bind   = server_config( 'bind', BIND_MODE => 'master' );
#   my $tplDir = config_path( 'bind/parts' );

use strict;
use warnings;
use Carp qw/ croak /;
use Cwd qw/ abs_path /;
use File::Basename qw/ dirname /;
use ServerPlaneTest::Guard;
use parent 'Exporter';

our @EXPORT_OK = qw/ repo_root config_path stub_config server_config /;

# test/perl/lib/ServerPlaneTest/Stub/Config.pm, five levels down.
my $ROOT = abs_path( dirname( __FILE__ ) . '/../../../../..' );

sub repo_root { $ROOT }

sub config_path
{
    my ( $relative ) = @_;

    my $suite = $ENV{'SERVERPLANE_TEST_SUITE'} || $ENV{'IMSCP_TEST_SUITE'} || 'trixie'; # IMSCP_: old name
    for my $dir ( "configs/debian/$suite", 'configs/debian/default' ) {
        my $path = "$ROOT/$dir/$relative";
        return $path if -e $path;
    }
    croak( "$relative is shipped neither for $suite nor in configs/debian/default" );
}

# A file as ServerPlane::Config reads it, without a lock, root or an installed ServerPlane.
sub _read
{
    my ( $path ) = @_;

    require ServerPlane::Config;
    tie my %tied, 'ServerPlane::Config', fileName => $path, readonly => 1, nocreate => 1;
    my %config = %tied;
    untie %tied;
    \%config;
}

sub stub_config
{
    my ( %over ) = @_;

    ServerPlaneTest::Guard::require_kept( wantarray, 'stub_config' );

    no warnings 'once';
    my $tie = tied %main::serverplaneConfig;
    my %old = %main::serverplaneConfig;
    { no warnings 'untie'; untie %main::serverplaneConfig if $tie }    # we hold the object
    %main::serverplaneConfig = ( %{ _read( config_path( 'serverplane.conf' ) ) }, %over );

    ServerPlaneTest::Guard->new( sub {
        # A tied hash goes back to the object it was tied to, which kept its
        # own contents; a plain one gets its values back.
        # Code under test may have tied the hash to something newer: let that
        # go without a CLEAR, which would write to its file.
        { no warnings 'untie'; untie %main::serverplaneConfig }
        if ( $tie ) {
            tie %main::serverplaneConfig, 'ServerPlaneTest::Stub::Config::Retie', $tie;
        } else {
            %main::serverplaneConfig = %old;
        }
    } );
}

sub server_config
{
    my ( $server, %over ) = @_;

    +{ %{ _read( config_path( "$server/$server.data.dist" ) ) }, %over };
}

package ServerPlaneTest::Stub::Config::Retie;

# tie() with an object it is given instead of a new one.
sub TIEHASH { $_[1] }

1;
