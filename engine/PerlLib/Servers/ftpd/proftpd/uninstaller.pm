=head1 NAME

 Servers::ftpd::proftpd::uninstaller - ServerPlane ProFTPD server uninstaller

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

package Servers::ftpd::proftpd::uninstaller;

use strict;
use warnings;
use File::Basename qw/ basename dirname /;
use ServerPlane::Boolean;
use ServerPlane::Crypt 'decryptRijndaelCBC';
use ServerPlane::Database;
use ServerPlane::Debug 'error';
use ServerPlane::File;
use Servers::ftpd::proftpd;
use Servers::sqld;
use parent 'Common::SingletonClass';

=head1 DESCRIPTION

 ServerPlane ProFTPD server uninstaller.

=head1 PUBLIC METHODS

=over 4

=item uninstall( )

 Uninstallation tasks

 Return int 0 on success, other on failure

=cut

sub uninstall
{
    my ( $self ) = @_;

    # In setup context, uninstallation must be delayed, else we won't be able
    # to connect to SQL server
    if ( $::execmode eq 'setup' ) {
        return $self->{'events'}->getInstance()->register(
            'afterSqldPreinstall',
            sub { $self->_uninstall(); }
        );
    }

    $self->_uninstall();
}

=back

=head1 PRIVATE METHODS

=over 4

=item _init( )

 Initialize instance

 Return Servers::ftpd::proftpd::uninstaller

=cut

sub _init
{
    my ( $self ) = @_;

    $self->{'ftpd'} = Servers::ftpd::proftpd->getInstance();
    $self->{'events'} = $self->{'ftpd'}->{'events'};
    $self->{'cfgDir'} = $self->{'ftpd'}->{'cfgDir'};
    $self->{'bkpDir'} = "$self->{'cfgDir'}/backup";
    $self->{'wrkDir'} = "$self->{'cfgDir'}/working";
    $self->{'config'} = $self->{'ftpd'}->{'config'};
    $self;
}

=item _uninstall( )

 Uninstallation tasks

 Return int 0 on success, other on failure

=cut

sub _uninstall
{
    my ( $self ) = @_;

    local $@;
    my $rs = eval {
        my $dbh = ServerPlane::Database->factory()->getRawDb();
        my ( $proftpdSqlUser ) = @{ $dbh->selectcol_arrayref(
            "
                SELECT `value`
                FROM `config`
                WHERE `name` = 'PROFTPD_SQL_USER'
            "
        ) };

        if ( defined $proftpdSqlUser ) {
             $proftpdSqlUser = decryptRijndaelCBC(
                $::serverplaneDBKey, $::serverplaneDBiv, $proftpdSqlUser
            );

            for my $host (
                $::serverplaneOldConfig{'DATABASE_USER_HOST'},
                $::serverplaneConfig{'DATABASE_USER_HOST'}
            ) {
                next unless length $host;
                Servers::sqld->factory()->dropUser( $proftpdSqlUser, $host );
            }
        }

        $dbh->do(
            "DELETE FROM `config` WHERE `name` LIKE 'PROFTPD_SQL_%'"
        );

        # Setup context means switching to another FTP server. In such case, we
        # simply delete the files
        if ( $::execmode eq 'setup' ) {
            if ( -f $self->{'config'}->{'FTPD_CONF_FILE'} ) {
                my $rs = ServerPlane::File->new(
                    filename => $self->{'config'}->{'FTPD_CONF_FILE'}
                )->delFile();
                return $rs if $rs;
            }

            my $filename = basename( $self->{'config'}->{'FTPD_CONF_FILE'} );
            if ( -f "$self->{'bkpDir'}/$filename.system" ) {
                my $rs = ServerPlane::File->new(
                    filename => "$self->{'bkpDir'}/$filename.system"
                )->delFile();
                return $rs if $rs;
            }
            return 0;
        }

        my $dirname = dirname( $self->{'config'}->{'FTPD_CONF_FILE'} );
        my $filename = basename( $self->{'config'}->{'FTPD_CONF_FILE'} );

        return 0 unless -d $dirname && -f "$self->{'bkpDir'}/$filename.system";

        ServerPlane::File->new(
            filename => "$self->{'bkpDir'}/$filename.system"
        )->copyFile(
            $self->{'config'}->{'FTPD_CONF_FILE'}, { preserve => 'no' }
        );
    };
    if ( $@ ) {
        error( $@ );
        $rs = 1;
    }

    $rs;
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

1;
__END__
