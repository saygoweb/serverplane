=head1 NAME

 Servers::named::bind::uninstaller - ServerPlane Bind9 Server implementation

=cut

# i-MSCP - internet Multi Server Control Panel
# Copyright (C) 2010-2019 by Laurent Declercq <l.declercq@nuxwin.com>
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

package Servers::named::bind::uninstaller;

use strict;
use warnings;
use File::Basename qw/ basename dirname /;
use ServerPlane::Debug qw/ debug error /;
use ServerPlane::Dir;
use ServerPlane::File;
use ServerPlane::Service;
use Servers::named::bind;
use parent 'Common::SingletonClass';

our $SYSTEMD_ETC_DIR = '/etc/systemd/system';
our @SYSTEMD_DIST_DIRS = ( '/usr/lib/systemd/system', '/lib/systemd/system' );

=head1 DESCRIPTION

 Uninstaller for the ServerPlane Bind9 Server implementation.

=head1 PUBLIC METHODS

=over 4

=item uninstall( )

 Process uninstall tasks

 Return int 0 on success, other on failure

=cut

sub uninstall
{
    my ( $self ) = @_;

    my $rs = $self->_removeConfig();
    $rs ||= $self->_restoreUnits();
}

=back

=head1 PRIVATE METHODS

=over 4

=item _init( )

 Initialize instance

 Return Servers::named::bind::uninstaller

=cut

sub _init
{
    my ( $self ) = @_;

    $self->{'named'} = Servers::named::bind->getInstance();
    $self->{'cfgDir'} = $self->{'named'}->{'cfgDir'};
    $self->{'bkpDir'} = "$self->{'cfgDir'}/backup";
    $self->{'wrkDir'} = "$self->{'cfgDir'}/working";
    $self->{'vrlDir'} = "$self->{'cfgDir'}/serverplane";
    $self->{'config'} = $self->{'named'}->{'config'};
    $self;
}

=item _removeConfig( )

 Remove configuration

 Return int 0 on success, other on failure

=cut

sub _removeConfig
{
    my ( $self ) = @_;

    if ( exists $self->{'config'}->{'BIND_CONF_DEFAULT_FILE'} ) {
        my $dirname = dirname( $self->{'config'}->{'BIND_CONF_DEFAULT_FILE'} );
        if ( -d $dirname ) {
            my $filename = basename(
                $self->{'config'}->{'BIND_CONF_DEFAULT_FILE'}
            );

            if ( -f "$self->{'bkpDir'}/$filename.system" ) {
                my $rs = ServerPlane::File->new(
                    filename => "$self->{'bkpDir'}/$filename.system"
                )->copyFile(
                    $self->{'config'}->{'BIND_CONF_DEFAULT_FILE'}, { preserve => 'no' }
                );
                return $rs if $rs;

                my $file = ServerPlane::File->new(
                    filename => $self->{'config'}->{'BIND_CONF_DEFAULT_FILE'}
                );
                $rs = $file->mode( 0640 );
                $rs ||= $file->owner(
                    $::serverplaneConfig{'ROOT_USER'}, $self->{'config'}->{'BIND_GROUP'}
                );
                return $rs if $rs;
            }
        }
    }

    for (
        'BIND_CONF_FILE',
        'BIND_LOCAL_CONF_FILE',
        'BIND_OPTIONS_CONF_FILE'
    ) {
        next unless exists $self->{'config'}->{$_};

        my $dirname = dirname( $self->{'config'}->{$_} );
        next unless -d $dirname;

        my $filename = basename( $self->{'config'}->{$_} );
        next unless -f "$self->{'bkpDir'}/$filename.system";

        my $rs = ServerPlane::File->new(
            filename => "$self->{'bkpDir'}/$filename.system"
        )->copyFile(
            $self->{'config'}->{$_}, { preserve => 'no' }
        );
        return $rs if $rs;

        my $file = ServerPlane::File->new( filename => $self->{'config'}->{$_} );
        $rs = $file->mode( 0640 );
        $rs ||= $file->owner(
            $::serverplaneConfig{'ROOT_USER'}, $self->{'config'}->{'BIND_GROUP'}
        );
        return $rs if $rs;
    }

    eval {
        ServerPlane::Dir->new(
            dirname => $self->{'config'}->{'BIND_DB_MASTER_DIR'}
        )->remove();
        ServerPlane::Dir->new(
            dirname => $self->{'config'}->{'BIND_DB_SLAVE_DIR'}
        )->remove();
        ServerPlane::Dir->new( dirname => $self->{'wrkDir'} )->clear();
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    0;
}

=item _restoreUnits( )

 Give the distribution its systemd units back

 ServerPlane installs units of its own over those of Debian up to 11, and
 disables (which also masks) the unit that adds named to resolv.conf unless
 named is the local DNS resolver. The units have other names since Debian 12:
 see Servers::named::bind::installer::_resolvconfService().

 Return int 0 on success, other on failure

=cut

sub _restoreUnits
{
    my ( $self ) = @_;

    my $service = ServerPlane::Service->getInstance();
    my $named = $self->{'config'}->{'NAMED_SERVICE'} || 'bind9';

    local $@;
    my $rs = eval {
        for my $unit ( 'bind9', 'bind9-resolvconf' ) {
            my $file = "$SYSTEMD_ETC_DIR/$unit.service";
            # A link there is systemd's own record of an alias
            next unless -f $file && !-l $file;

            $service->disable( $unit ) if $service->isSystemd();
            debug( sprintf( 'Removing the %s unit', $file ));
            my $rs = ServerPlane::File->new( filename => $file )->delFile();
            return $rs if $rs;
            $service->getProvider()->daemonReload() if $service->isSystemd();
        }

        return 0 unless $service->isSystemd();

        # enable() also removes the mask
        $service->enable( $named ) if _isDistUnit( $named );

        return 0 unless _isDistUnit( "$named-resolvconf" );

        if ( ( $self->{'config'}->{'LOCAL_DNS_RESOLVER'} // '' ) eq 'yes' ) {
            # named is in resolv.conf and may be the only nameserver there
            $service->enable( "$named-resolvconf" );
        } else {
            $service->getProvider()->unmask( "$named-resolvconf" );
        }

        0;
    };
    if ( $@ ) {
        error( $@ );
        $rs = 1;
    }

    $rs;
}

=item _isDistUnit( $unit )

 Param string $unit Unit name, without suffix
 Return bool Whether a distribution package has installed that systemd unit

=cut

sub _isDistUnit
{
    my ( $unit ) = @_;

    grep { -f "$_/$unit.service" } @SYSTEMD_DIST_DIRS;
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

1;
__END__
