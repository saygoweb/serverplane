=head1 NAME

 ServerPlane::InstalledNames - The old names of what ServerPlane installs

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

package ServerPlane::InstalledNames;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Basename 'dirname';
use File::Spec;
use ServerPlane::Debug qw/ debug error warning /;

=head1 DESCRIPTION

 Plugins, local listener files and external packages that were written before
 1.7.0 use the paths, services and settings of that time. This module is the
 list of those names, and makes the links that keep the paths working.

 The links are made on every server, new ones too. All of this is kept until
 ServerPlane 2.0.0.

=cut

my $ENGINE = '/var/www/serverplane/engine';

my @DIRECTORIES = (
    [ '/etc/imscp', '/etc/serverplane' ], # old name
    [ '/var/www/imscp', '/var/www/serverplane' ], # old name
    [ '/var/log/imscp', '/var/log/serverplane' ], # old name
    [ '/var/local/imscp', '/var/local/serverplane' ], # old name
    [ '/var/cache/imscp', '/var/cache/serverplane' ], # old name
    [ '/var/cache/bind/imscp', '/var/cache/bind/serverplane' ], # old name
    # Local listener files add files of their own to these two
    [ '/etc/postfix/imscp', '/etc/postfix/serverplane' ], # old name
    [ '/etc/dovecot/imscp.d', '/etc/dovecot/serverplane.d' ] # old name
);

my @FILES = (
    [ '/etc/serverplane/imscp.conf', '/etc/serverplane/serverplane.conf' ], # old name
    [ '/etc/serverplane/imscp-db-keys', '/etc/serverplane/serverplane-db-keys' ], # old name
    [ '/etc/serverplane/imscp_services.pem', '/etc/serverplane/serverplane_services.pem' ], # old name
    # Included by the nginx files of the Roundcube and RainLoop packages
    [ '/etc/nginx/imscp_fastcgi.conf', '/etc/nginx/serverplane_fastcgi.conf' ] # old name
);

my @COMMANDS = (
    ( map {
        ( my $new = $_ ) =~ s/imscp/serverplane/g; # old name
        [ "$ENGINE/$_", "$ENGINE/$new" ];
    } (
        'imscp-rqst-mngr', # old name
        'backup/imscp-backup-all', # old name
        'backup/imscp-backup-imscp', # old name
        'messenger/imscp-arpl-msgr', # old name
        'quota/imscp-dsk-quota', # old name
        'setup/imscp-reconfigure', # old name
        'setup/imscp-setup-functions.pl', # old name
        'setup/imscp-uninstaller', # old name
        'setup/imscp-update-db.php', # old name
        'tools/imscp-disable-accounts', # old name
        'tools/imscp-mountall', # old name
        'tools/imscp-net-traffic-logger', # old name
        'traffic/imscp-srv-traff', # old name
        'traffic/imscp-vrl-traff' # old name
    ) ),
    [ '/usr/local/sbin/imscp-dpkg-post-invoke.pl', '/usr/local/sbin/serverplane-dpkg-post-invoke.pl' ], # old name
    [ '/usr/local/sbin/imscp_panel', '/usr/local/sbin/serverplane_panel' ] # old name
);

my @SERVICES = map { [ "imscp_$_", "serverplane_$_" ] } qw/ daemon mountall panel traffic /; # old name

my %SETTINGS = (
    # serverplane.conf
    IMSCP_USER           => 'SERVERPLANE_USER', # old name
    IMSCP_GROUP          => 'SERVERPLANE_GROUP', # old name
    IMSCP_HOMEDIR        => 'SERVERPLANE_HOMEDIR', # old name
    BACKUP_IMSCP         => 'BACKUP_SERVERPLANE', # old name
    # The config table, which the panel reads. See OLD_NAMES in
    # gui/src/Config/ArrayConfig.php
    PORT_IMSCP_DAEMON    => 'PORT_SERVERPLANE_DAEMON', # old name
    IMSCP_SUPPORT_SYSTEM => 'SERVERPLANE_SUPPORT_SYSTEM' # old name
);

=head1 PUBLIC FUNCTIONS

=over 4

=item directories( )

 Return list of [ $old, $new ], absolute paths

=cut

sub directories
{
    map { [ @{ $_ } ] } @DIRECTORIES;
}

=item files( )

 Return list of [ $old, $new ], absolute paths

=cut

sub files
{
    map { [ @{ $_ } ] } @FILES;
}

=item commands( )

 Return list of [ $old, $new ], absolute paths

=cut

sub commands
{
    map { [ @{ $_ } ] } @COMMANDS;
}

=item services( )

 Return list of [ $old, $new ], names of services

=cut

sub services
{
    map { [ @{ $_ } ] } @SERVICES;
}

=item settings( )

 Return hashref Old setting name => new setting name

=cut

sub settings
{
    +{ %SETTINGS };
}

=item setting( $name )

 Param string $name Name of a setting, old or new
 Return string Its new name

=cut

sub setting
{
    my ( $name ) = @_;

    defined $name ? $SETTINGS{$name} // $name : $name;
}

=item service( $name )

 Param string $name Name of a service, old or new, with or without .service
 Return string Its new name, in the same form

=cut

sub service
{
    my ( $name ) = @_;

    my ( $service, $suffix ) = $name =~ /^(.*?)(\.service)?$/s;
    for ( @SERVICES ) {
        return $_->[1] . ( $suffix // '' ) if $_->[0] eq $service;
    }

    $name;
}

=item renameSettings( \%settings )

 Give the settings in a hash, such as the answers of a preseed file, their new
 names. A value that is there under both names stays as the new one has it,
 unless that one is empty.

 Param hashref \%settings
 Return void

=cut

sub renameSettings
{
    my ( $settings ) = @_;

    while ( my ( $old, $new ) = each %SETTINGS ) {
        next unless exists $settings->{$old};
        my $value = delete $settings->{$old};
        $settings->{$new} = $value unless length $settings->{$new};
    }
}

=item tieSettings( \%settings )

 From now on, make the old name of a setting in this hash the same key as the
 new one, as it is in the configuration files. The installer does so with its
 questions, which local listener files read and answer. What the hash has
 already is renamed first, see renameSettings().

 Param hashref \%settings
 Return void

=cut

sub tieSettings
{
    my ( $settings ) = @_;

    return if tied %{ $settings };

    my %values = %{ $settings };
    renameSettings( \%values );
    tie %{ $settings }, 'ServerPlane::InstalledNames::Settings';
    %{ $settings } = %values;
}

=item createLinks( [ $root = '' ] )

 Make a link at each old path, to the new one

 It can be run any number of times. A link is made only when its target exists,
 so run it again when more has been installed. Whatever is at an old path
 already is left as it is, and a warning says so unless it is the link.

 systemd makes the old names of the services itself, from the Alias= lines of
 the units. The links in /etc/init.d are for SysVinit, and for scripts that run
 the init scripts.

 Param string $root OPTIONAL Directory that stands for the root directory
 Return int 0 on success, other on failure

=cut

sub createLinks
{
    my ( $root ) = @_;
    $root //= '';

    my $rs = 0;
    for ( _links()) {
        my ( $old, $new ) = map { "$root$_" } @{ $_ };

        next unless -e $new && -d dirname( $old );
        next if _isLinkTo( $old, $new );

        if ( -l $old || -e _ ) {
            warning( sprintf(
                "%s isn't a link to %s, and has been left as it is. What uses the old name won't find ServerPlane there.",
                $old, $new
            ));
            next;
        }

        my $target = File::Spec->abs2rel( $new, dirname( $old ));
        unless ( symlink $target, $old ) {
            error( sprintf( "Couldn't create the %s link: %s", $old, $! ));
            $rs = 1;
            next;
        }
        debug( sprintf( 'Created the %s link', $old ));
    }

    $rs;
}

=item removeLinks( [ $root = '' ] )

 Remove the links that createLinks() made, whether their targets are still
 there or not. Anything else at an old path is left as it is.

 Param string $root OPTIONAL Directory that stands for the root directory
 Return int 0 on success, other on failure

=cut

sub removeLinks
{
    my ( $root ) = @_;
    $root //= '';

    my $rs = 0;
    for ( _links()) {
        my ( $old, $new ) = map { "$root$_" } @{ $_ };
        next unless _isLinkTo( $old, $new );

        unless ( unlink $old ) {
            error( sprintf( "Couldn't remove the %s link: %s", $old, $! ));
            $rs = 1;
            next;
        }
        debug( sprintf( 'Removed the %s link', $old ));
    }

    $rs;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _links( )

 Return list of [ $old, $new ], every link that there can be

=cut

sub _links
{
    directories(), files(), commands(), map {
        [ map { "/etc/init.d/$_" } @{ $_ } ]
    } services();
}

=item _isLinkTo( $link, $target )

 Param string $link Absolute path
 Param string $target Absolute path
 Return bool Whether $link is a link that names $target, be it there or not

=cut

sub _isLinkTo
{
    my ( $link, $target ) = @_;

    return !!0 unless -l $link;

    my $path = File::Spec->rel2abs( readlink( $link ), dirname( $link ));
    # Without following links: the target may be gone
    1 while $path =~ s%/[^/]+/\.\.(?=/|$)%%;
    File::Spec->canonpath( $path ) eq File::Spec->canonpath( $target );
}

=back

=cut

# What tieSettings() makes of a hash
package ServerPlane::InstalledNames::Settings;

use Tie::Hash;
use parent -norequire, 'Tie::StdHash';

sub STORE  { $_[0]->{ ServerPlane::InstalledNames::setting( $_[1] ) } = $_[2]; }
sub FETCH  { $_[0]->{ ServerPlane::InstalledNames::setting( $_[1] ) }; }
sub EXISTS { exists $_[0]->{ ServerPlane::InstalledNames::setting( $_[1] ) }; }
sub DELETE { delete $_[0]->{ ServerPlane::InstalledNames::setting( $_[1] ) }; }

package ServerPlane::InstalledNames;

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
