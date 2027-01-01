#!/usr/bin/perl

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

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../../PerlLib", "$FindBin::Bin/../../../../PerlVendor";
use ServerPlane::Boolean;
use ServerPlane::Bootstrapper;
use ServerPlane::Debug qw/ debug newDebug setDebug setVerbose /;
use ServerPlane::Execute 'execute';
use ServerPlane::File;
use ServerPlane::ProgramFinder;
use POSIX 'locale_h';

@{ENV}{qw/ LANG PATH /} = (
    'C.UTF-8',
    '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
);
delete $ENV{'LANGUAGE'};
setlocale( LC_MESSAGES, 'C.UTF-8' );

newDebug( 'serverplane-rkhunter-cron.log' );
setDebug( TRUE );
setVerbose( TRUE );

ServerPlane::Bootstrapper->getInstance()->boot( {
    nolock          => TRUE,
    nokeys          => TRUE,
    nodatabase      => TRUE,
    config_readonly => TRUE
} );

exit unless ServerPlane::ProgramFinder::find(
    'rkhunter'
) && ServerPlane::Bootstrapper->getInstance()->lock(
    '/var/lock/serverplane-rkhunter-cron.lock', 'nowait'
);

my $logFile = $::serverplaneConfig{'RKHUNTER_LOG'} || '/var/log/rkhunter.log';

execute(
    [ '/usr/bin/rkhunter', '--cronjob', '--logfile', $logFile ],
    \my $stdout,
    \my $stderr
);
debug( $stdout ) if length $stdout;
debug( $stderr ) if length $stderr;

exit 0 unless -f $logFile;

my $file = ServerPlane::File->new( filename => $logFile );
my $rs = $file->owner( $::serverplaneConfig{'ROOT_USER'}, $::serverplaneConfig{'SERVERPLANE_GROUP'} );
$rs ||= $file->mode( 0640 );
exit $rs;
