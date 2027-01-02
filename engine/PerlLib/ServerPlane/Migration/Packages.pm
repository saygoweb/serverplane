=head1 NAME

 ServerPlane::Migration::Packages - Which packages the installer will install, and from where

=cut

# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

package ServerPlane::Migration::Packages;

use strict;
use warnings;
use ServerPlane::Compat;
use FindBin;
use JSON::PP ();
use ServerPlane::Migration::Files qw/ load save /;

=head1 DESCRIPTION

 The answer comes from the installer's own code. That needs its global variables
 and loads local listener files, as the installer does, so it runs in a process
 of its own. All that it changes is in a directory for it.

=head1 PUBLIC FUNCTIONS

=over 4

=item needed( $context, $checkout, $dir [, %env ] )

 Param string $checkout The release that is going to be installed
 Param string $dir Directory for it, with a copy of the system's repositories and
                   preferences in apt/. They are then those that the installer
                   will have made
 Param hash %env Environment variables for it
 Return list Names of packages, die on failure

=cut

sub needed
{
    my ( $context, $checkout, $dir, %env ) = @_;

    my $config = $context->config();
    save( "$dir/server.json", JSON::PP->new()->encode( {
        CONF_DIR => $context->path( '/etc/imscp' ), # old name
        map { $_ => $config->{$_} } grep { /^(?:\w+_SERVER|KEEP_LOCAL_SQL_SERVER)\z/ } keys %{ $config }
    } ));
    $context->run(
        [
            $^X, ( map { "-I$checkout/$_" } '.', 'engine/PerlLib', 'engine/PerlVendor' ), '-MServerPlane::Migration::Packages',
            '-e', 'ServerPlane::Migration::Packages::write( @ARGV )', $checkout, $dir
        ],
        env => \%env
    );
    @{ load( "$dir/packages.json" ) // die( "The installer's list of packages is missing\n" ) };
}

=item write( $checkout, $dir )

 The other process

=cut

sub write
{
    my ( $checkout, $dir ) = @_;

    # Where the installer's files are, and its variables. See serverplane-autoinstall
    no warnings 'once';
    $FindBin::Bin = $checkout;
    $::execmode = 'setup';
    %::questions = ();

    require ServerPlane::Config;
    require ServerPlane::Getopt;
    require ServerPlane::InstalledNames;
    require ServerPlane::LsbRelease;
    ServerPlane::Getopt->noprompt( 1 );
    tie my %new, 'ServerPlane::Config',
        fileName => "$checkout/configs/debian/default/serverplane.conf", nocreate => 1, readonly => 1;
    my $lsb = ServerPlane::LsbRelease->getInstance();
    %::serverplaneConfig = (
        %new, %{ load( "$dir/server.json" ) },
        DISTRO_ID => lc $lsb->getId( 1 ), DISTRO_CODENAME => lc $lsb->getCodename( 1 )
    );
    ServerPlane::InstalledNames::tieSettings( $_ ) for \%::serverplaneConfig, \%::questions;

    require autoinstaller::Adapter::DebianAdapter;
    my @packages = autoinstaller::Adapter::DebianAdapter->new( aptDir => "$dir/apt" )->packages();
    my %seen;
    save( "$dir/packages.json", JSON::PP->new()->encode( [ grep { !$seen{$_}++ } @packages ] ));
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
