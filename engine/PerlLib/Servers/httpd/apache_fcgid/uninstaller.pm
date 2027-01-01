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

package Servers::httpd::apache_fcgid::uninstaller;

use strict;
use warnings;
use ServerPlane::Boolean;
use ServerPlane::Crypt 'decryptRijndaelCBC';
use ServerPlane::Database;
use ServerPlane::Debug 'error';
use ServerPlane::Dir;
use ServerPlane::File;
use Servers::httpd::apache_fcgid;
use Servers::sqld;
use parent 'Common::SingletonClass';

sub uninstall
{
    my ( $self ) = @_;

    my $rs = eval {
        my $dbh = ServerPlane::Database->factory()->getRawDb();
        my ( $vloggerSqlUser ) = @{ $dbh->selectcol_arrayref(
            "
                SELECT `value`
                FROM `config`
                WHERE `name` = 'APACHE_VLOGGER_SQL_USER'
            "
        ) };

        if ( defined $vloggerSqlUser ) {
            $vloggerSqlUser = decryptRijndaelCBC(
                $::serverplaneDBKey, $::serverplaneDBiv, $vloggerSqlUser
            );

            for my $host (
                $::serverplaneOldConfig{'DATABASE_USER_HOST'},
                $::serverplaneConfig{'DATABASE_USER_HOST'},
            ) {
                next unless length $host;
                Servers::sqld->factory()->dropUser( $vloggerSqlUser, $host );
            }
        }

        $dbh->do(
            "DELETE FROM `config` WHERE `name` LIKE 'APACHE_VLOGGER_SQL_%'"
        );

        for my $dir (
            $self->{'config'}->{'HTTPD_CUSTOM_SITES_DIR'},
            $self->{'phpConfig'}->{'PHP_FCGI_STARTER_DIR'}
        ) {
            ServerPlane::Dir->new( dirname => $dir )->remove();
        }

        my $rs = $self->{'httpd'}->disableModules( 'fcgid_serverplane' );
        return $rs if $rs;

        for my $file ( 'fcgid_serverplane.conf', 'fcgid_serverplane.load' ) {
            next unless -f "$self->{'config'}->{'HTTPD_MODS_AVAILABLE_DIR'}/$file";
            $rs = ServerPlane::File->new(
                filename => "$self->{'config'}->{'HTTPD_MODS_AVAILABLE_DIR'}/$file"
            )->delFile();
            return $rs if $rs;
        }

        if ( -f "$self->{'config'}->{'HTTPD_SITES_AVAILABLE_DIR'}/00_nameserver.conf" ) {
            $rs = $self->{'httpd'}->disableSites( '00_nameserver.conf' );
            $rs ||= ServerPlane::File->new(
                filename => "$self->{'config'}->{'HTTPD_SITES_AVAILABLE_DIR'}/00_nameserver.conf"
            )->delFile();
            return $rs if $rs;
        }

        my $confDir = -d "$self->{'config'}->{'HTTPD_CONF_DIR'}/conf-available"
            ? "$self->{'config'}->{'HTTPD_CONF_DIR'}/conf-available"
            : "$self->{'config'}->{'HTTPD_CONF_DIR'}/conf.d";

        if ( -f "$confDir/00_serverplane.conf" ) {
            $rs = $self->{'httpd'}->disableConfs( '00_serverplane.conf' );
            $rs ||= ServerPlane::File->new(
                filename => "$confDir/00_serverplane.conf"
            )->delFile();
            return $rs if $rs;
        }

        for my $site ( '000-default.conf', 'default' ) {
            next unless -f "$self->{'config'}->{'HTTPD_SITES_AVAILABLE_DIR'}/$site";
            $rs = $self->{'httpd'}->enableSites( $site );
            return $rs if $rs;
        }

        if ( -f '/usr/local/sbin/vlogger' ) {
            $rs = ServerPlane::File->new(
                filename => '/usr/local/sbin/vlogger'
            )->delFile();
            return $rs if $rs;
        }

        0;
    };
    if ( $@ ) {
        error( $@ );
        $rs = 1;
    }

    $rs;
}

sub _init
{
    my ( $self ) = @_;

    $self->{'httpd'} = Servers::httpd::apache_fcgid->getInstance();
    $self->{'apacheCfgDir'} = $self->{'httpd'}->{'apacheCfgDir'};
    $self->{'config'} = $self->{'httpd'}->{'config'};
    $self->{'phpConfig'} = $self->{'httpd'}->{'phpConfig'};
    $self;
}

1;
__END__
