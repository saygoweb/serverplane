#!/usr/bin/perl

=head1 NAME

 serverplane-dpkg-post-invoke.pl - Process dpkg(1) post-invoke tasks

=head1 SYNOPSIS

 serverplane-dpkg-post-invoke [OPTION]...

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

use strict;
use warnings;
use FindBin;
use lib '/var/www/serverplane/engine/PerlLib', '/var/www/serverplane/engine/PerlVendor';
use File::Basename;
use ServerPlane::Boolean;
use ServerPlane::Bootstrapper;
use ServerPlane::Debug qw/
    debug error getMessageByType getLastError newDebug setDebug setVerbose
/;
use ServerPlane::Getopt;
use ServerPlane::Servers;
use ServerPlane::Packages;
use POSIX 'locale_h';

@{ENV}{qw/ LANG PATH SERVERPLANE_SETUP /} = (
    'C.UTF-8',
    '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
    TRUE
);
ServerPlane::Compat::shareEnvironment();
delete $ENV{'LANGUAGE'};
setlocale( LC_MESSAGES, 'C.UTF-8' );

# Set execution context
# Need to be setup as some post-invoke tasks could have to write
# in configuration files which are readonly in default (backend) context.
$::execmode = 'setup';

ServerPlane::Getopt->parseNoDefault( sprintf( 'Usage: perl %s [OPTION]...', basename( $0 )) . qq{

Execute dpkg(1) post-invoke tasks from ServerPlane servers and packages

OPTIONS:
 -d,    --debug         Enable debug mode.
 -v,    --verbose       Enable verbose mode.},
    'debug|d'   => \&ServerPlane::Getopt::debug,
    'verbose|v' => \&ServerPlane::Getopt::verbose
);

newDebug( 'serverplane-dpkg-post-invoke.log' );
setDebug( ServerPlane::Getopt->debug );
setVerbose( ServerPlane::Getopt->verbose );

ServerPlane::Bootstrapper->getInstance()->boot( {
    config_readonly => FALSE,
    mode            => $::execmode,
    nodatabase      => TRUE,
    nolock          => TRUE,
    nokeys          => TRUE,
    norequirements  => TRUE
} );

eval {
    my $server = $_;

    if ( my $sub = $server->can( 'dpkgPostInvokeTasks' ) ) {
        debug( sprintf( '%s dpkg(1) post-invoke tasks', $server ), FALSE );
        $sub->( $server->factory()) == 0 or die( getMessageByType(
            'error', { amount => 1, remove => TRUE }
        ));
    }

    TRUE;
} or error( $@ ) for ServerPlane::Servers->getInstance()->getList();

eval {
    my $package = $_;

    if ( my $sub = $package->can( 'dpkgPostInvokeTasks' ) ) {
        debug( sprintf( '%s dpkg(1) post-invoke tasks', $package ), FALSE );
        $sub->( $package->getInstance()) == 0 or die( getMessageByType(
            'error', { amount => 1, remove => TRUE }
        ));
    }
    TRUE;
} or error( $@ ) for ServerPlane::Packages->getInstance()->getList();

exit 1 if getLastError();

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

1;
__END__
