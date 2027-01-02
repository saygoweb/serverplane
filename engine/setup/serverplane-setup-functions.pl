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
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301, USA.

# Make sure to declare symbols in main package, whenever from which location
# this file is loaded from.
package main;

use strict;
use warnings;
use ServerPlane::Boolean;
use ServerPlane::Bootstrapper;
use ServerPlane::Database;
use ServerPlane::DbTasksProcessor;
use ServerPlane::Debug 'error';
use ServerPlane::Dialog;
use ServerPlane::Dir;
use ServerPlane::EventManager;
use ServerPlane::Execute 'executeNoWait';
use ServerPlane::File;
use ServerPlane::Getopt;
use ServerPlane::InstalledNames;
use ServerPlane::Packages;
use ServerPlane::Plugins;
use ServerPlane::Rights 'setRights';
use ServerPlane::Servers;
use ServerPlane::Service;
use ServerPlane::Stepper qw/ step endDetail startDetail /;
use ServerPlane::SystemGroup;
use ServerPlane::SystemUser;
use ServerPlane::Umask '$UMASK';

# A listener may use a question by its old name. Our own programs have done this
# already, before any listener could run.
ServerPlane::InstalledNames::tieSettings( \%::questions );

sub setupInstallFiles
{
    local $@;
    my $rs = eval {
        my $rs = ServerPlane::EventManager->getInstance()->trigger(
            'beforeSetupInstallFiles', $::{'INST_PREF'}
        );
        return $rs if $rs;

        if ( ServerPlane::Service->getInstance()->hasService( 'serverplane_daemon' ) ) {
            ServerPlane::Service->getInstance()->stop( 'serverplane_daemon' );
        }

        # Process cleanup to avoid any security risks and conflicts
        for my $service ( qw/ daemon engine gui / ) {
            my $path = "$::serverplaneConfig{'ROOT_DIR'}/$service";
            my $dir = ServerPlane::Dir->new( dirname => $path );
            my ( $user, $group ) = ( lstat $path )[4, 5];
            $dir->remove();
            next unless defined $user;

            # The panel's data, with customers' private keys, is copied into it,
            # and the files get their permissions only later. So nobody gets into
            # the directory meanwhile who didn't get into the old one.
            local $UMASK = 077;
            $dir->make( { user => $user, group => $group, mode => 0750 } );
        }

        my $dir = ServerPlane::Dir->new( dirname => $::{'INST_PREF'} );
        $dir->rcopy( '/' );
        $dir->remove();

        # The old names of what is installed so far. See also
        # setupRegisterListeners() and setupServersAndPackages().
        $rs = ServerPlane::InstalledNames::createLinks();
        return $rs if $rs;

        ServerPlane::EventManager->getInstance()->trigger(
            'afterSetupInstallFiles', $::{'INST_PREF'}
        );
    };
    if ( $@ ) {
        error( $@ );
        $rs = 1;
    }

    $rs;
}

sub setupBoot
{
    ServerPlane::Bootstrapper->getInstance()->boot( {
        # Backend mode
        mode            => 'setup',
        # We do not allow writing in conffile at this time
        config_readonly => TRUE,
        # We do not establish connection to the database at this time
        nodatabase      => TRUE
    } );

    untie( %::serverplaneOldConfig ) if %::serverplaneOldConfig;

    unless ( -f "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf" ) {
        local $UMASK = 027;
        my $rs = ServerPlane::File->new(
            filename => "$::serverplaneConfig{'CONF_DIR'}/serverplane.conf"
        )->copyFile(
            "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf", { preserve => 'no' }
        );
        return $rs if $rs;
    }

    local $@;
    eval {
        tie %::serverplaneOldConfig, 'ServerPlane::Config',
            fileName => "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf";
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    0;
}

sub setupRegisterListeners
{
    my $events = ServerPlane::EventManager->getInstance();

    # Local listener files put files of their own in the configuration
    # directories of Postfix and Dovecot, which these servers have just made
    my $rs = $events->register(
        [ 'afterMtaMakeDirs', 'beforePoBuildConf' ],
        sub { ServerPlane::InstalledNames::createLinks(); },
        999
    );
    return $rs if $rs;

    for my $server ( ServerPlane::Servers->getInstance()->getList() ) {
        ( my $sub = $server->can( 'registerSetupListeners' ) ) or next;
        my $rs = $sub->( $server->factory(), $events );
        return $rs if $rs;
    }

    for my $package ( ServerPlane::Packages->getInstance()->getList() ) {
        ( my $sub = $package->can( 'registerSetupListeners' ) ) or next;
        my $rs = $sub->( $package->getInstance(), $events );
        return $rs if $rs;
    }

    0;
}

sub setupDialog
{
    my @dialogStack;

    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupDialog', \@dialogStack
    );

    ServerPlane::Dialog->getInstance()->endGauge();

    $rs ||= ServerPlane::Dialog->getInstance()->execute( \@dialogStack );
    $rs ||= ServerPlane::EventManager->getInstance()->trigger(
        'afterSetupDialog'
    );
}

sub setupTasks
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger( 'beforeSetupTasks' );
    $rs ||= setupSaveQuestions();
    return $rs if $rs;

    my @steps = (
        [
            \&setupCreateMasterUser,
            'Creating system master user'
        ],
        [
            \&setupCoreServices,
            'Setup core services'
        ],
        [
            \&setupRegisterPluginListeners,
            'Registering plugin setup listeners'
        ],
        [
            \&setupServersAndPackages,
            'Processing servers/packages'
        ],
        [
            \&setupSetPermissions,
            'Setting up permissions'
        ],
        [
            \&setupDbTasks,
            'Processing DB tasks'
        ],
        [
            \&setupRestartServices,
            'Restarting services'
        ],
        [
            \&setupRemoveOldConfig,
            'Removing old configuration'
        ]
    );

    my $step = 1;
    my $nbSteps = @steps;
    for my $task ( @steps ) {
        $rs = step( @{ $task }, $nbSteps, $step );
        last if $rs;
        $step++;
    }

    ServerPlane::Dialog->getInstance()->endGauge();

    $rs ||= ServerPlane::EventManager->getInstance()->trigger( 'afterSetupTasks' );
}

sub setupSaveQuestions
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupSaveQuestions'
    );
    return $rs if $rs;

    local $@;
    eval {
        # Re-open main configuration file in read/write mode
        ServerPlane::Bootstrapper->getInstance()->loadMainConfig( {
            nocreate        => TRUE,
            nodeferring     => TRUE,
            config_readonly => FALSE
        } );
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    while ( my ( $key, $value ) = each( %::questions ) ) {
        next unless exists $::serverplaneConfig{$key};
        $::serverplaneConfig{$key} = $value;
    }

    ServerPlane::EventManager->getInstance()->trigger( 'afterSetupSaveQuestions' );
}

sub setupCreateMasterUser
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupCreateMasterUser'
    );
    $rs ||= ServerPlane::SystemGroup->getInstance()->addSystemGroup(
        $::serverplaneConfig{'SERVERPLANE_GROUP'}
    );
    $rs ||= ServerPlane::SystemUser->new(
        username => $::serverplaneConfig{'SERVERPLANE_USER'},
        group    => $::serverplaneConfig{'SERVERPLANE_GROUP'},
        comment  => 'ServerPlane master user',
        home     => $::serverplaneConfig{'SERVERPLANE_HOMEDIR'}
    )->addSystemUser();
    return $rs if $rs;

    local $@;
    eval {
        # Ensure that correct permissions are set on ServerPlane master user homedir
        # (handle upgrade case)
        ServerPlane::Dir->new( dirname => $::serverplaneConfig{'SERVERPLANE_HOMEDIR'} )->make( {
            user           => $::serverplaneConfig{'SERVERPLANE_USER'},
            group          => $::serverplaneConfig{'SERVERPLANE_GROUP'},
            mode           => 0755,
            fixpermissions => TRUE
        } );
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    # Give the configuration directory its base permissions now, rather than
    # only in setupSetPermissions at the end of the run.
    #
    # By this point the servers and packages have already replaced their
    # production .data files with the new .data.dist ones (see their
    # _mergeConfig() methods, called when they are first instantiated). The
    # .dist files are installed root:root, so until set-engine-permissions.pl
    # runs, files such as mysql/mysql.data are root:root and the panel, which
    # reads them through the ServerPlane group, cannot open them. A run that fails
    # anywhere in between, in setupServersAndPackages for instance, left them
    # that way. The ServerPlane group exists from here on, so apply the same rule
    # as set-engine-permissions.pl does for CONF_DIR.
    $rs = setRights( $::serverplaneConfig{'CONF_DIR'}, {
        user      => $::serverplaneConfig{'ROOT_USER'},
        group     => $::serverplaneConfig{'SERVERPLANE_GROUP'},
        dirmode   => '0750',
        filemode  => '0640',
        recursive => TRUE
    } );
    return $rs if $rs;

    ServerPlane::EventManager->getInstance()->trigger(
        'afterSetupCreateMasterUser'
    );
}

sub setupCoreServices
{
    local $@;
    eval {
        my $serviceMngr = ServerPlane::Service->getInstance();
        for my $service ( qw/ serverplane_daemon serverplane_traffic serverplane_mountall / ) {
            $serviceMngr->enable( $service );
        }
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    0;
}

sub setupSetPermissions
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupSetPermissions'
    );
    return $rs if $rs;

    for my $script ( qw/ set-engine-permissions.pl set-gui-permissions.pl / ) {
        startDetail();

        my @options = (
            '--setup',
            ( ServerPlane::Getopt->debug ? '--debug' : '' ),
            ( $script eq 'set-engine-permissions.pl' && ServerPlane::Getopt->fixPermissions
                ? '--fix-permissions' : ''
            )
        );

        my $stderr;
        $rs = executeNoWait(
            [
                '/usr/bin/perl', "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/setup/$script",
                @options
            ],
            ( ServerPlane::Getopt->noprompt && ServerPlane::Getopt->verbose
                ? undef
                : sub {
                return unless $_[0] =~ /^(.*)\t(.*)\t(.*)/;
                step( undef, "$1", "$2", "$3" );
            } ),
            sub { $stderr .= $_[0]; }
        );

        endDetail();

        if ( $rs ) {
            error( sprintf(
                'Error while setting permissions: %s',
                $stderr || 'Unknown error'
            ));
            last;
        }
    }

    $rs |= ServerPlane::EventManager->getInstance()->trigger(
        'afterSetupSetPermissions'
    );
}

sub setupDbTasks
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupDbTasks'
    );
    return $rs if $rs;

    local $@;
    eval {
        {
            my $tables = {
                ssl_certs       => 'status',
                admin           => [ 'admin_status', "AND admin_type = 'user'" ],
                domain          => 'domain_status',
                subdomain       => 'subdomain_status',
                domain_aliasses => 'alias_status',
                subdomain_alias => 'subdomain_alias_status',
                domain_dns      => 'domain_dns_status',
                ftp_users       => 'status',
                mail_users      => 'status',
                htaccess        => 'status',
                htaccess_groups => 'status',
                htaccess_users  => 'status',
                server_ips      => 'ip_status'
            };
            my $additionalCondition;

            my $db = ServerPlane::Database->factory();
            my $oldDbName = $db->useDatabase( setupGetQuestion( 'DATABASE_NAME' ));
            my $dbh = $db->getRawDb();

            while ( my ( $table, $field ) = each %{ $tables } ) {
                if ( ref $field eq 'ARRAY' ) {
                    $additionalCondition = $field->[1];
                    $field = $field->[0];
                } else {
                    $additionalCondition = ''
                }

                ( $table, $field ) = (
                    $dbh->quote_identifier( $table ),
                    $dbh->quote_identifier( $field )
                );
                $dbh->do(
                    "
                        UPDATE $table
                        SET $field = 'tochange'
                        WHERE $field NOT IN(
                            'toadd', 'torestore', 'toenable', 'todisable',
                            'disabled', 'ordered', 'todelete'
                        )
                        $additionalCondition
                    "
                );
                $dbh->do(
                    "
                        UPDATE $table
                        SET $field = 'todisable'
                        WHERE $field = 'disabled'
                        $additionalCondition
                    "
                );
            }

            $dbh->do(
                "
                    UPDATE plugin
                    SET plugin_status = 'tochange', plugin_error = NULL
                    WHERE plugin_status IN ('tochange', 'enabled')
                    AND plugin_backend = 'yes'
                "
            );

            $db->useDatabase( $oldDbName ) if $oldDbName;
        }

        startDetail();
        ServerPlane::DbTasksProcessor
            ->getInstance( mode => 'setup' )
            ->processDbTasks();
        endDetail();
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    ServerPlane::EventManager->getInstance()->trigger( 'afterSetupDbTasks' );
}

sub setupRegisterPluginListeners
{
    my $rs = ServerPlane::EventManager->getInstance()->trigger(
        'beforeSetupRegisterPluginListeners'
    );
    return $rs if $rs;

    my ( $db, $pluginNames ) = ( ServerPlane::Database->factory(), undef );

    local $@;

    my $oldDbName = eval {
        $db->useDatabase( setupGetQuestion( 'DATABASE_NAME' ));
    };
    return 0 if $@; # Fresh install case

    eval {
        my $dbh = $db->getRawDb();
        $pluginNames = $dbh->selectcol_arrayref(
            "SELECT plugin_name FROM plugin WHERE plugin_status = 'enabled'"
        );
        $db->useDatabase( $oldDbName ) if $oldDbName;
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    if ( @{ $pluginNames } ) {
        my $events = ServerPlane::EventManager->getInstance();
        my $plugins = ServerPlane::Plugins->getInstance();

        for my $pluginName ( $plugins->getList() ) {
            next unless grep ( $_ eq $pluginName, @{ $pluginNames } );
            my $pluginClass = $plugins->getClass( $pluginName );
            ( my $sub = $pluginClass->can(
                'registerSetupListeners'
            ) ) or next;
            $rs = $sub->( $pluginClass, $events );
            last if $rs;
        }
    }

    $rs ||= ServerPlane::EventManager->getInstance()->trigger(
        'afterSetupRegisterPluginListeners'
    );
}

sub setupServersAndPackages
{
    my $events = ServerPlane::EventManager->getInstance();

    my $rs = $events->trigger( 'beforeSetupServersAndPackages' );
    return $rs if $rs;

    my @servers = ServerPlane::Servers->getInstance()->getList();
    my @packages = ServerPlane::Packages->getInstance()->getList();
    my $nSteps = @servers+@packages;

    for my $task ( qw/ PreInstall Install PostInstall / ) {
        my $lcTask = lc( $task );

        $rs ||= $events->trigger( 'beforeSetup' . $task . 'Servers' );
        return $rs if $rs;

        startDetail();
        my $nStep = 1;

        for my $server ( @servers ) {
            ( my $sub = $server->can( $lcTask ) ) or $nStep++ && next;
            $rs = step(
                sub { $sub->( $server->factory()) },
                sprintf( "Executing %s %s tasks...", $server, $lcTask ),
                $nSteps,
                $nStep
            );
            last if $rs;
            $nStep++;
        }

        unless ( $rs ) {
            $rs = $events->trigger( 'afterSetup' . $task . 'Servers' );
            $rs ||= $events->trigger( 'beforeSetup' . $task . 'Packages' );

            unless ( $rs ) {
                for my $package ( @packages ) {
                    ( my $sub = $package->can( $lcTask ) ) or $nStep++ && next;
                    $rs = step(
                        sub { $sub->( $package->getInstance()) },
                        sprintf( "Executing %s %s tasks...", $package, $lcTask ),
                        $nSteps,
                        $nStep
                    );
                    last if $rs;
                    $nStep++;
                }
            }
        }

        endDetail();
        $rs ||= $events->trigger( 'afterSetup' . $task . 'Packages' );
        last if $rs;
    }

    # The old names of the files that were made on the way, such as the nginx
    # files that the webmail packages include: before services are restarted
    $rs ||= ServerPlane::InstalledNames::createLinks();
    $rs ||= $events->trigger( 'afterSetupServersAndPackages' );
}

sub setupRestartServices
{
    my @services = ();
    my $events = ServerPlane::EventManager->getInstance();

    # This is a bit annoying but we have not choice.
    # Not doing this would prevent propagation of upstream changes (eg: static
    # mount entries)
    my $rs = $events->register(
        'beforeSetupRestartServices',
        sub {
            push @{ $_[0] }, [
                sub {
                    ServerPlane::Service->getInstance()->restart( 'serverplane_mountall' );
                    0;
                },
                'ServerPlane mounts'
            ];
            0;
        },
        999
    );

    $rs ||= $events->register(
        'beforeSetupRestartServices',
        sub {
            push @{ $_[0] }, [
                sub {
                    ServerPlane::Service->getInstance()->restart( 'serverplane_traffic' );
                    0;
                },
                'ServerPlane Traffic Logger'
            ];
            0;
        },
        99
    );
    $rs ||= $events->register(
        'beforeSetupRestartServices',
        sub {
            push @{ $_[0] }, [
                sub {
                    ServerPlane::Service->getInstance()->start( 'serverplane_daemon' );
                    0;
                },
                'ServerPlane Daemon'
            ];
            0;
        },
        99
    );
    $rs ||= $events->trigger( 'beforeSetupRestartServices', \@services );
    return $rs if $rs;

    startDetail();

    my $nbSteps = @services;
    my $step = 1;

    for my $service ( @services ) {
        $rs = step(
            $service->[0],
            sprintf( 'Restarting/Starting %s service...', $service->[1] ),
            $nbSteps,
            $step
        );
        last if $rs;
        $step++;
    }

    endDetail();

    $rs ||= $events->trigger( 'afterSetupRestartServices' );
}

sub setupRemoveOldConfig
{
    untie %::serverplaneOldConfig;

    ServerPlane::File->new(
        filename => "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf"
    )->delFile();
}

sub setupGetQuestion
{
    my ( $qname, $default ) = @_;
    $default //= '';
    $qname = ServerPlane::InstalledNames::setting( $qname );

    if ( ServerPlane::Getopt->preseed ) {
        return length $::questions{$qname} ? $::questions{$qname} : $default;
    }

    length $::questions{$qname}
        ? $::questions{$qname}
        : ( exists $::serverplaneConfig{$qname} && length $::serverplaneConfig{$qname}
            ? $::serverplaneConfig{$qname} : $default
    );
}

sub setupSetQuestion
{
    $::questions{ ServerPlane::InstalledNames::setting( $_[0] ) } = $_[1];
}

1;
__END__
