=head1 NAME

 autoinstaller::Functions - Functions for the ServerPlane autoinstaller

=cut

# i-MSCP - internet Multi Server Control Panel
# Copyright 2010-2019 by internet Multi Server Control Panel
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

package autoinstaller::Functions;

use strict;
use warnings;
use autouse 'ServerPlane::Stepper' => qw/ step /;
use Digest::SHA;
use Fcntl ':mode';
use File::Basename qw/ basename dirname fileparse /;
use File::Find 'find';
use File::Temp 'tempdir';
use ServerPlane::Boolean;
use ServerPlane::Bootstrapper;
use ServerPlane::Config;
use ServerPlane::Cwd '$CWD';
use ServerPlane::Debug qw/ debug error output /;
use ServerPlane::Dialog;
use ServerPlane::Dir;
use ServerPlane::EventManager;
use ServerPlane::Execute 'execute';
use ServerPlane::File;
use ServerPlane::Getopt;
use ServerPlane::LsbRelease;
use ServerPlane::Umask '$UMASK';
use ServerPlane::Rights 'setRights';
use version;
use parent 'Exporter';

our @EXPORT_OK = qw/
    isOldServer loadConfig install prepareDistFiles distributionCheckDialog
    showGitVersionWarnDialog showWelcomeDialog writeMasterConfigFile
/;

=head1 DESCRIPTION

 Common functions for the ServerPlane installer

=head1 PUBLIC FUNCTIONS

=over 4

=item isOldServer( [ $root = '' ] )

 Whether the server runs i-MSCP (old name), or is half-way through being moved here.
 The installer looks for neither configuration, and would install over it.

 Param string $root OPTIONAL Directory under which to look, for the tests
 Return bool

=cut

sub isOldServer
{
    my ( $root ) = @_;
    $root //= '';

    # A ServerPlane server, whatever links serverplane-migrate left under the old names
    return FALSE if -e "$root/etc/serverplane/serverplane.conf";

    # The new directory has them when serverplane-migrate has moved it, but not yet converted them
    for my $dir ( qw/ imscp serverplane / ) { # old name
        for ( qw/ imscp.conf imscpOld.conf / ) { # old name
            return TRUE if -f "$root/etc/$dir/$_";
        }
    }

    FALSE;
}

=item loadConfig( )

 Load main ServerPlane configuration

 Return void, die on failure

=cut

sub loadConfig
{
    my $lsb = ServerPlane::LsbRelease->getInstance();
    my $distConf = "$FindBin::Bin/configs/" . lc( $lsb->getId( TRUE ))
        . '/default/serverplane.conf';
    my $defaultConf = "$FindBin::Bin/configs/debian/default/serverplane.conf";
    my $newConf = -f $distConf ? $distConf : $defaultConf;

    # Load new configuration
    tie %::serverplaneConfig, 'ServerPlane::Config',
        fileName  => $newConf,
        readonly  => TRUE,
        temporary => TRUE;

    # Load old configuration
    if ( -f "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf" ) {
        # Recovering following an installation or upgrade failure
        tie %::serverplaneOldConfig,
            'ServerPlane::Config',
            fileName  => "$::serverplaneConfig{'CONF_DIR'}/serverplaneOld.conf",
            readonly  => TRUE,
            temporary => TRUE;
    } elsif ( -f "$::serverplaneConfig{'CONF_DIR'}/serverplane.conf" ) {
        # Upgrade case
        tie %::serverplaneOldConfig,
            'ServerPlane::Config',
            fileName  => "$::serverplaneConfig{'CONF_DIR'}/serverplane.conf",
            readonly  => TRUE,
            temporary => TRUE;
    } else { # Fresh installation case
        %::serverplaneOldConfig = %::serverplaneConfig;
    }

    if ( tied( %::serverplaneOldConfig ) ) {
        debug( 'Merging old configuration with new configuration...' );
        # Merge old configuration in new configuration, excluding upstream defined values
        while ( my ( $key, $value ) = each( %::serverplaneOldConfig ) ) {
            next unless exists $::serverplaneConfig{$key};
            next if $key =~ /^(?:Build|Version|PluginApi|THEME_ASSETS_VERSION|COMPOSER_VERSION)$/;
            $::serverplaneConfig{$key} = $value;
        }

        # Make sure that all configuration parameters exist
        while ( my ( $param, $value ) = each( %::serverplaneConfig ) ) {
            next if exists $::serverplaneOldConfig{$param};
            $::serverplaneOldConfig{$param} = $value;
        }
    }

    # Version and build of the Git checkout or release archive the installer runs from, when it is one
    my @gitVersion = getGitVersion( $FindBin::Bin );
    @{main::serverplaneConfig}{qw/ Version Build /} = @gitVersion if @gitVersion;

    # Set system based values
    @{main::serverplaneConfig}{qw/ DISTRO_ID DISTRO_CODENAME DISTRO_RELEASE /} = (
        lc $lsb->getId( TRUE ), lc $lsb->getCodename( TRUE ),
        $lsb->getRelease( TRUE, TRUE )
    );
}

=item getGitVersion( $dir )

 Get the version and build from the Git checkout or release archive in the given directory

 Param string $dir Source directory
 Return list The nearest version tag and the short SHA of HEAD in a Git checkout, the version tag and the short SHA of
             the archived commit in a source archive of a release, or an empty list if there is no such version

=cut

sub getGitVersion
{
    my ( $dir ) = @_;

    return _getArchiveVersion( $dir ) unless -e "$dir/.git";

    # The installer runs as root, usually from a checkout owned by another user
    my @git = ( 'git', '-c', "safe.directory=$dir", '-C', $dir );
    my ( $version, $build, $stderr );
    execute( [ @git, qw/ describe --tags --abbrev=0 --match [0-9]* / ], \$version, \$stderr ) == 0 or return;
    execute( [ @git, qw/ rev-parse --short HEAD / ], \$build, \$stderr ) == 0 or return;
    ( $version, $build );
}

=item _getArchiveVersion( $dir )

 Get the version and build from the VERSION file, as filled in by git archive

 Param string $dir Source directory
 Return list The X.Y.Z tag and the short SHA of the archived commit, or an empty list if the file doesn't give both

=cut

sub _getArchiveVersion
{
    my ( $dir ) = @_;

    open my $fh, '<', "$dir/VERSION" or return;
    my $content = do { local $/; <$fh> } // '';
    close $fh;

    my ( $refs ) = $content =~ /^refs: (.*)$/m or return;
    my ( $build ) = $content =~ /^commit: ([0-9a-f]{4,64})$/m or return;

    # The highest version when the commit has several, like .github/workflows/tag.yml
    my ( $version ) = sort { version->parse( "v$b" ) <=> version->parse( "v$a" ) }
        map { /^tag: ([0-9]+\.[0-9]+\.[0-9]+)$/ ? $1 : () } split /, /, $refs;
    return unless defined $version;

    ( $version, $build );
}

=item install( )

 Process install tasks

 Return int 0 on success, other otherwise

=cut

sub install
{
    #@type autoinstaller::Adapter::AbstractAdapter
    my $distAdapter = eval {
        my $distID = ucfirst $::serverplaneConfig{'DISTRO_ID'};
        my $file = "$FindBin::Bin/autoinstaller/Adapter/${distID}Adapter.pm";
        my $distAdapter = "autoinstaller::Adapter::${distID}Adapter";
        require $file;
        $distAdapter->new();
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    # No event is triggered before/after the preinstall tasks as the required
    # Perl packages might not be installed yet
    my $rs = $distAdapter->preinstall();
    return $rs if $rs;

    ServerPlane::Requirements->new()->all();

    my $events = ServerPlane::EventManager->getInstance();
    $rs = $events->trigger( 'beforeInstall' );
    $rs ||= $distAdapter->install();
    $rs ||= $events->trigger( 'afterInstall' );
    $rs ||= $events->trigger( 'beforePostInstall' );
    $rs ||= $distAdapter->postinstall();
    $rs ||= $events->trigger( 'afterPostInstall' );
    return $rs if $rs;

    require Net::LibIDN;
    Net::LibIDN->import( 'idn_to_unicode' );

    if ( ServerPlane::Getopt->noprompt ) {
        if ( ServerPlane::Getopt->verbose ) {
            print output( 'ServerPlane has been successfully installed/updated.', 'ok' );
        }
    } else {
        my $dialog = ServerPlane::Dialog->getInstance();

        # Disable backup feature for last dialog
        $dialog->backup( FALSE );

        # Override default button label
        local $dialog->{'_opts'}->{
            $dialog->{'program'} eq 'dialog' ? 'ok-label' : 'ok-button'
        } = 'Ok';

        $dialog->note( <<"EOF" );
\\Z1\\ZbCongratulations\\Zn

ServerPlane has been successfully installed/updated.

You can login at $::questions{'BASE_SERVER_VHOST_PREFIX'}@{ [
    idn_to_unicode( $::questions{'BASE_SERVER_VHOST'}, 'utf-8' )
] }:@{ [ $::questions{'BASE_SERVER_VHOST_PREFIX'} eq 'http://'
    ? $::questions{'BASE_SERVER_VHOST_HTTP_PORT'}
    : $::questions{'BASE_SERVER_VHOST_HTTPS_PORT'}
] } with the master administrator account credentials.

Thank you for choosing ServerPlane.
EOF
        system( 'clear' );
    }

    0;
}

=item showWelcomeDialog( \%dialog )

 Show welcome dialog

 Param ServerPlane::Dialog \%dialog
 Return int 0 (Next), 20 (Skip), 30 (Back), 50 (Abort)

=cut

sub showWelcomeDialog
{
    my ( $dialog ) = @_;

    return 20 if ServerPlane::Getopt->noprompt;

    # Override default button labels
    local @{ $dialog->{'_opts'} }{
        $dialog->{'program'} eq 'dialog'
            ? qw/ yes-label no-label /
            : qw/ yes-button no-button /
    } = qw/ Continue Abort /;

    exit 50 if $dialog->boolean( <<"EOF" );
Welcome to the \\Z1\\ZbServerPlane $::serverplaneConfig{'Version'}\\Zn installer.

ServerPlane is an open source control panel for shared hosting environments management on Linux servers. It comes with a large choice of modules for various services such as Apache2, ProFTPd, Dovecot, Courier, Bind9, and can be easily extended through plugins, or listener files using its events-based API.

ServerPlane has been designed for professional Hosting Service Providers (HSPs), Internet Service Providers (ISPs) and IT professionals.

\\Zb\\Z4LICENSE\\Zn\\ZB

Unless otherwise stated, all source code and material is licensed under LGPL 2.1.

 \\ZbBased on i-MSCP, © 2010-2020 Laurent Declercq
 All rights reserved\\ZB
EOF
}

=item showGitVersionWarnDialog

 Show warning dialog if Git version is detected

 Return int 0 (Next), 20 (Skip), 30 (Back), 50 (Abort)

=cut

sub showGitVersionWarnDialog
{
    my ( $dialog ) = @_;

    return 20 if ServerPlane::Getopt->noprompt || index( lc $::serverplaneConfig{'Version'}, 'git' ) == -1;

    # Override default button labels
    local @{ $dialog->{'_opts'} }{
        $dialog->{'program'} eq 'dialog'
            ? qw/ ok-label extra-label /
            : qw/ yes-button no-button /
    } = qw/ Continue Abort /;

    my $ret = $dialog->boolean( <<"EOF", TRUE );
\\Zb\\Z1ServerPlane Git (unstable) version has been detected\\Zn\\ZB

The installer detected that you intends to @{ [ !%::serverplaneOldConfig ? 'install' : 'update your installation to' ]} the ServerPlane \\ZbGit\\ZB version.

We would remind you that the Git version can be \\Zuhighly unstable\\ZU and that the ServerPlane team \\Zudoesn't provide any support\\ZU for it.
EOF
    return 50 if $ret == 1;
    $ret;
}

=item distributionCheckDialog( \%dialog )

 Distribution check dialog

 Param ServerPlane::Dialog \%dialog
 Return 20 (Skip), 50 (Abort)

=cut

sub distributionCheckDialog
{
    my ( $dialog ) = @_;

    if ( $::serverplaneConfig{'DISTRO_ID'} ne 'n/a'
        && $::serverplaneConfig{'DISTRO_CODENAME'} ne 'n/a'
        && $::serverplaneConfig{'DISTRO_ID'} =~ /^(?:de(?:bi|vu)an|ubuntu)$/
    ) {
        unless ( -f "$FindBin::Bin/autoinstaller/Packages/"
            . $::serverplaneConfig{'DISTRO_ID'} . '-'
            . $::serverplaneConfig{'DISTRO_CODENAME'} . '.xml'
        ) {
            $dialog->error( <<"EOF" );
\\Z1Distribution not supported\\Zn

We are sorry but your \\Zb@{ [ ucfirst $::serverplaneConfig{'DISTRO_ID'} ] }\\ZB version is not supported. This can be due to one of the following reasons:

 - Your @{ [ ucfirst $::serverplaneConfig{'DISTRO_ID'} ] } version has reached its end of life and its support has been dropped
 - Your @{ [ ucfirst $::serverplaneConfig{'DISTRO_ID'} ] } version has not been released yet and its support hasn't been added yet
 - Your @{ [ ucfirst $::serverplaneConfig{'DISTRO_ID'} ] } version is a non-LTS Ubuntu version
EOF
            return 50;
        }
    } else {
        $dialog->error( <<"EOF" );
\\Z1Operating system not supported\\Zn

We are sorry but your operating system is not supported.

At this time, only \\ZuDebian\\Zn, \\ZuDevuan\\Zn and \\ZuUbuntu\\Zn operating systems are supported.
EOF
        return 50;
    }

    20;
}

=item prepareDistFiles( )

 Prepare distribution files
 
 Return int 0 on success, other on failure

=cut

sub prepareDistFiles
{
    my $rs = _buildLayout();
    $rs ||= _buildConfigFiles();
    $rs ||= _buildEngineFiles();
    $rs ||= _buildFrontendFiles();
    $rs ||= _compileDaemon();
    $rs ||= _removeObsoleteFiles();
    $rs ||= _savePersistentData();
    return $rs if $rs;

    eval {
        # Clean build directory
        find(
            sub {
                return unless $_ eq '.gitkeep';
                unlink or die( sprintf(
                    "Couldn't remove %s file: %s", $File::Find::name, $!
                ));
            },
            $::{'INST_PREF'}
        );
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    0;
}

=item writeMasterConfigFile( )

 Write master configuration
 
 Return int 0 on success, other on failure

=cut

sub writeMasterConfigFile
{
    eval {
        my %confMap = (
            serverplane    => \%::serverplaneConfig,
            serverplaneOld => \%::serverplaneOldConfig
        );

        # Write configuration
        while ( my ( $name, $config ) = each %confMap ) {
            if ( $name eq 'serverplaneOld' ) {
                local $UMASK = 027;
                ServerPlane::File->new(
                    filename => "$::{'SYSTEM_CONF'}/$name.conf"
                )->save();
            }

            tie my %config, 'ServerPlane::Config', fileName => "$::{'SYSTEM_CONF'}/$name.conf";
            @config{ keys %{ $config } } = values %{ $config };
            untie %config;
        }
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    0;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _buildLayout( )

 Build layout

 Return int 0 on success, other on failure

=cut

sub _buildLayout
{
    my $distroLayout = "$FindBin::Bin/autoinstaller/Layout/"
        . $::serverplaneConfig{'DISTRO_ID'} . '.xml';
    my $defaultLayout = "$FindBin::Bin/autoinstaller/Layout/Debian.xml";

    $::{'INST_PREF'} = eval { _makeStagingDir( '/tmp' ) };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    _processXmlFile( -f $distroLayout ? $distroLayout : $defaultLayout );
}

=item _makeStagingDir( $parent )

 Make the directory in which everything is put together before it is installed

 The panel's data is in it for a while, with customers' private keys and the
 passwords of plugins. So only root can enter it, and its name can't be known
 before, as anybody can make directories in /tmp.

 Param string $parent Directory in which to make it. What an installation has
                      left there that failed is removed
 Return string Its path, die on failure

=cut

sub _makeStagingDir
{
    my ( $parent ) = @_;

    for my $dir ( glob "$parent/serverplane-install-*" ) {
        # Only what tempdir() made below. An administrator may have unpacked a
        # release as serverplane-install-1.7.0
        next unless $dir =~ m{/serverplane-install-[A-Za-z0-9_]{10}\z};
        my ( $mode, $uid ) = ( lstat $dir )[2, 4];
        next unless defined $mode && S_ISDIR( $mode ) && S_IMODE( $mode ) == 0700 && $uid == $>;
        ServerPlane::Dir->new( dirname => $dir )->remove();
    }

    tempdir( 'serverplane-install-XXXXXXXXXX', DIR => $parent );
}

=item _buildConfigFiles( )

 Build configuration files

 Return int 0 on success, other on failure

=cut

sub _buildConfigFiles
{
    my $distroConfigDir = -d "$FindBin::Bin/configs/$::serverplaneConfig{'DISTRO_ID'}/$::serverplaneConfig{'DISTRO_CODENAME'}"
        ? "$FindBin::Bin/configs/$::serverplaneConfig{'DISTRO_ID'}/$::serverplaneConfig{'DISTRO_CODENAME'}"
        : "$FindBin::Bin/configs/$::serverplaneConfig{'DISTRO_ID'}/default";
    my $defaultConfigDir = "$FindBin::Bin/configs/debian/default";
    my $confDir = -d $distroConfigDir ? $distroConfigDir : $defaultConfigDir;

    local $CWD = $confDir;
    my $file = -f "$distroConfigDir/install.xml"
        ? "$distroConfigDir/install.xml" : "$defaultConfigDir/install.xml";
    my $rs = _processXmlFile( $file );
    return $rs if $rs;

    for my $dir ( ServerPlane::Dir->new(
        dirname => $defaultConfigDir
    )->getDirs() ) {
        # Override sub config dir path if it is available in selected distro,
        # else set it to default path
        $confDir = -d "$distroConfigDir/$dir"
            ? "$distroConfigDir/$dir"
            : "$defaultConfigDir/$dir";

        local $CWD = $confDir;

        $file = -f "$distroConfigDir/$dir/install.xml"
            ? "$distroConfigDir/$dir/install.xml"
            : "$defaultConfigDir/$dir/install.xml";

        next unless -f $file;

        $rs = _processXmlFile( $file );
        return $rs if $rs;
    }

    0;
}

=item _buildEngineFiles( )

 Build engine files

 Return int 0 on success, other on failure

=cut

sub _buildEngineFiles
{
    local $CWD = "$FindBin::Bin/engine";
    my $rs = _processXmlFile( "$FindBin::Bin/engine/install.xml" );
    return $rs if $rs;

    for my $dir (
        ServerPlane::Dir->new( dirname => "$FindBin::Bin/engine" )->getDirs()
    ) {
        next unless -f "$FindBin::Bin/engine/$dir/install.xml";
        local $CWD = "$FindBin::Bin/engine/$dir";
        $rs = _processXmlFile( "$FindBin::Bin/engine/$dir/install.xml" );
        return $rs if $rs;
    }

    0;
}

=item _buildFrontendFiles( )

 Build frontEnd files

 Return int 0 on success, other on failure

=cut

sub _buildFrontendFiles
{
    ServerPlane::Dir->new(
        dirname => "$FindBin::Bin/gui"
    )->rcopy(
        "$::{'SYSTEM_ROOT'}/gui", { preserve => 'no' }
    );
}

=item _compileDaemon( )

 Compile daemon

 Return int 0 on success, other on failure

=cut

sub _compileDaemon
{
    local $CWD = "$FindBin::Bin/daemon";

    my $rs = execute( 'make clean serverplane_daemon', \my $stdout, \my $stderr );
    debug( $stdout ) if length $stdout;
    error( $stderr || 'Unknown error' ) if $rs;
    return $rs if $rs;

    ServerPlane::Dir->new( dirname => "$::{'SYSTEM_ROOT'}/daemon" )->make();

    $rs = ServerPlane::File->new( filename => 'serverplane_daemon' )->copyFile(
        "$::{'SYSTEM_ROOT'}/daemon", { preserve => 'no' }
    );
    $rs ||= ServerPlane::Rights::setRights(
        "$::{'SYSTEM_ROOT'}/daemon/serverplane_daemon",
        {
            user  => $::serverplaneConfig{'ROOT_GROUP'},
            group => $::serverplaneConfig{'ROOT_GROUP'},
            mode  => '0750'
        }
    )
}

=item _savePersistentData( )

 Save persistent data

 Return int 0 on success, other on failure

=cut

sub _savePersistentData
{
    my $destdir = $::{'INST_PREF'};

    my $skelDir = "$::serverplaneConfig{'CONF_DIR'}/skel";

    # Copy old skeleton directory to new location. It is left where it was, so
    # only the first time: it must not overwrite the skeleton in use.
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'CONF_DIR'}/apache/skel"
    )->rcopy(
        $skelDir, { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'CONF_DIR'}/apache/skel" && !-d $skelDir;

    if ( -d $skelDir ) {
        my @obsolete = _mergeSkeleton(
            $skelDir, "$destdir$skelDir", _getShippedSkeletonChecksums()
        );
        # Not before the new pages are there, as the old ones show these logos
        my $rs = !@obsolete ? 0 : ServerPlane::EventManager->getInstance()->registerOne(
            'afterSetupInstallFiles',
            sub {
                for my $file ( @obsolete ) {
                    next unless -f "$skelDir/$file";
                    my $rs = ServerPlane::File->new( filename => "$skelDir/$file" )->delFile();
                    return $rs if $rs;
                }
                0;
            }
        );
        return $rs if $rs;
    }

    # Move old listener files to new location
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'CONF_DIR'}/hooks.d"
    )->rcopy(
        "$::serverplaneConfig{'CONF_DIR'}/listeners.d", { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'CONF_DIR'}/hooks.d";

    # Save ISP logos (older location)
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/themes/user_logos"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/ispLogos",
        { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/themes/user_logos";

    # Save ISP logos (new location)
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/ispLogos"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/ispLogos",
        { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/ispLogos";

    # Save GUI logs
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/logs"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/logs",
        { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/logs";

    # Save persistent data
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent",
        { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent";

    # Save customers' certificates. The engine writes them anew, but after the
    # plugins have been updated, and until then Apache's configuration has a fault
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/certs"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/certs"
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/certs";

    # Save RainLoop data directory to new location if any
    if ( !-l "$::serverplaneConfig{'GUI_ROOT_DIR'}/public/tools/rainloop" &&
        -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/public/tools/rainloop/data"
    ) {
        ServerPlane::Dir->new(
            dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/public/tools/rainloop/data"
        )->rcopy(
            "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/rainloop",
            { preserve => 'no' }
        );

        my $dataDir;
        if ( -d "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/rainloop/_data_11c052c218cd2a2febbfb268624efdc1" ) {
            $dataDir = "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/rainloop/_data_11c052c218cd2a2febbfb268624efdc1";
        } else {
            $dataDir = "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/rainloop/_data_";
        }

        if ( -d "$dataDir/_default_" ) {
            ServerPlane::Dir->new(
                dirname => "$dataDir/_default_"
            )->moveDir(
                "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/rainloop/imscp" # old name
            );
        }

        ServerPlane::Dir->new( dirname => $dataDir )->remove();
    }

    # Save vendor data
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor", { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor";

    # Save GUI bin directory
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'GUI_ROOT_DIR'}/bin"
    )->rcopy(
        "$destdir$::serverplaneConfig{'GUI_ROOT_DIR'}/bin", { preserve => 'no' }
    ) if -d "$::serverplaneConfig{'GUI_ROOT_DIR'}/bin";

    # Save plugins
    ServerPlane::Dir->new(
        dirname => "$::serverplaneConfig{'PLUGINS_DIR'}"
    )->rcopy(
        "$destdir$::serverplaneConfig{'PLUGINS_DIR'}", { preserve => 'no' }
    ) if -d $::serverplaneConfig{'PLUGINS_DIR'};

    # Save package handlers if any
    if ( -d "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package" ) {
        for my $packageTypeDir (
            ServerPlane::Dir->new(
                dirname => "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package"
            )->getDirs()
        ) {
            for my $packageDir (
                ServerPlane::Dir->new(
                    dirname => "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package/$packageTypeDir"
                )->getDirs()
            ) {
                for my $handlerFile (
                    ServerPlane::Dir->new(
                        dirname  => "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package/$packageTypeDir/$packageDir",
                        fileType => qr/^Handler\.pm/
                    )->getFiles()
                ) {
                    my $rs = ServerPlane::File->new(
                        filename => "$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package/$packageTypeDir/$packageDir/$handlerFile"
                    )->copyFile(
                        "$destdir$::serverplaneConfig{'ENGINE_ROOT_DIR'}/PerlLib/Package/$packageTypeDir/$packageDir/$handlerFile"
                    );
                    return $rs if $rs;
                }
            }
        }
    }

    0;
}

=item _getShippedSkeletonChecksums( )

 Get the checksums of all the files that were ever shipped in the skeletons

 The list is made by autoinstaller/skel-checksums.sh.

 Return hashref Path in the skeleton => { SHA-256 checksum => 1, ... }, die on failure

=cut

sub _getShippedSkeletonChecksums
{
    my $file = "$FindBin::Bin/autoinstaller/skel-checksums.txt";
    my %shipped;

    open my $fh, '<', $file or die( sprintf( "Couldn't open %s: %s", $file, $! ));
    while ( my $line = <$fh> ) {
        $shipped{$2}->{$1} = 1 if $line =~ /^([0-9a-f]{64})  (.+)$/;
    }
    close $fh;

    \%shipped;
}

=item _mergeSkeleton( $installedDir, $stagedDir, \%shipped )

 Copy what the admin changed or added in the installed skeleton over the new one

 An installed file that is byte-identical to one shipped under the same path,
 in any version, isn't copied when the new skeleton has that file: the new one
 replaces it. Anything else is copied and wins over the new file, symlinks
 included. Shipped files that the new skeleton doesn't have are copied too, as a
 customised page can use them.

 The old logos are the exception: an unmodified one is copied only when a file
 that was kept in the same page folder mentions it. A page folder is the folder
 that holds the pages, that is the parent of the logo's images or inc folder.

 Each file is decided on its own. A customised page keeps its links: every
 file it can link to is there, either as it was or in its new version. The
 stylesheets are replaced even then, because the new pages beside it need them.

 Param string $installedDir Installed skeleton directory, which isn't changed
 Param string $stagedDir New skeleton directory
 Param hashref \%shipped See _getShippedSkeletonChecksums()
 Return list Old logos to remove from the installed skeleton, die on failure

=cut

sub _mergeSkeleton
{
    my ( $installedDir, $stagedDir, $shipped ) = @_;
    my ( @dirs, @kept, @logos, @obsolete ) = ( '' );

    my $keep = sub {
        my ( $file ) = @_;
        my ( $src, $dst ) = ( "$installedDir/$file", "$stagedDir/$file" );
        # A file or a symlink can stand where the new skeleton has a directory
        -d $dst ? ServerPlane::Dir->new( dirname => $dst )->remove() : unlink $dst;
        ServerPlane::File->new( filename => $src )->copyFile(
            $dst, { preserve => 'no' }
        ) == 0 or die( sprintf( "Couldn't copy %s to %s", $src, $dst ));
    };

    while ( defined( my $dir = shift @dirs ) ) {
        my $dst = "$stagedDir/$dir";
        unlink $dst or die( sprintf( "Couldn't remove %s: %s", $dst, $! )) if -f $dst;
        ServerPlane::Dir->new( dirname => $dst )->make();

        opendir my $dh, "$installedDir/$dir" or die( sprintf(
            "Couldn't open %s: %s", "$installedDir/$dir", $!
        ));
        my @names = grep !/^\.{1,2}\z/, readdir $dh;
        closedir $dh;

        for my $file ( map { length $dir ? "$dir/$_" : $_ } @names ) {
            my $path = "$installedDir/$file";

            if ( !-l $path && -d _ ) {
                push @dirs, $file;
                next;
            }

            if ( !-l $path && -f _ && $shipped->{$file} && $shipped->{$file}->{
                Digest::SHA->new( 256 )->addfile( $path, 'b' )->hexdigest()
            } ) {
                next if -f "$stagedDir/$file";

                if ( $file =~ m{/imscp_logo(?:32|90)\.png\z} ) {
                    push @logos, $file;
                    next;
                }
            }

            $keep->( $file );
            push @kept, $file;
        }
    }

    for my $logo ( @logos ) {
        my $pageDir = dirname( dirname( $logo ));
        my ( $name ) = fileparse( $logo, '.png' );

        if ( grep { index( $_, "$pageDir/" ) == 0 && _mentions( "$installedDir/$_", $name ) } @kept ) {
            $keep->( $logo );
        } else {
            push @obsolete, $logo;
        }
    }

    @obsolete;
}

=item _mentions( $file, $name )

 Whether a file contains the given name, in any case

 Param string $file File path
 Param string $name Name to search for
 Return bool TRUE also if the file can't be read, such as a symlink to a directory

=cut

sub _mentions
{
    my ( $file, $name ) = @_;

    return TRUE if -d $file;
    open my $fh, '<:raw', $file or return TRUE;
    while ( my $line = <$fh> ) {
        return TRUE if $line =~ /\Q$name\E/i;
    }

    FALSE;
}

=item _removeObsoleteFiles( [ $root = '' ] )

 Removes obsolete files

 Param string $root OPTIONAL Directory that stands for the root directory
 Return int 0 on success, other on failure

=cut

sub _removeObsoleteFiles
{
    my ( $root ) = @_;
    $root //= '';

    for my $dir ( "$::serverplaneConfig{'CACHE_DATA_DIR'}/addons",
        "$::serverplaneConfig{'CONF_DIR'}/apache/backup",
        "$::serverplaneConfig{'CONF_DIR'}/apache/skel/alias/phptmp",
        "$::serverplaneConfig{'CONF_DIR'}/apache/skel/subdomain/phptmp",
        "$::serverplaneConfig{'CONF_DIR'}/apache/working",
        "$::serverplaneConfig{'CONF_DIR'}/cron.d",
        "$::serverplaneConfig{'CONF_DIR'}/fcgi",
        "$::serverplaneConfig{'CONF_DIR'}/hooks.d",
        "$::serverplaneConfig{'CONF_DIR'}/init.d",
        "$::serverplaneConfig{'CONF_DIR'}/nginx",
        "$::serverplaneConfig{'CONF_DIR'}/php-fpm",
        "$::serverplaneConfig{'CONF_DIR'}/courier/backup",
        "$::serverplaneConfig{'CONF_DIR'}/courier/working",
        "$::serverplaneConfig{'CONF_DIR'}/postfix/backup",
        "$::serverplaneConfig{'CONF_DIR'}/postfix/imscp", # old name
        "$::serverplaneConfig{'CONF_DIR'}/postfix/parts",
        "$::serverplaneConfig{'CONF_DIR'}/postfix/working",
        "$::serverplaneConfig{'CONF_DIR'}/skel/domain/domain_disable_page",
        "$::serverplaneConfig{'SERVERPLANE_HOMEDIR'}/packages/.composer",
        "$::serverplaneConfig{'LOG_DIR'}/imscp-arpl-msgr", # old name
        "$root/var/local/imscp/.composer", # old name
        "$root/var/local/imscp/packages", # old name
        "$::serverplaneConfig{'CONF_DIR'}/pma",
        "$::serverplaneConfig{'CONF_DIR'}/roundcube",
        "$::serverplaneConfig{'CONF_DIR'}/rainloop",
        "$::serverplaneConfig{'GUI_ROOT_DIR'}/data/persistent/softwares",
        "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor/imscp/monsta-ftp",
        "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor/imscp/phpmyadmin",
    ) {
        next if _isBehindOldName( $dir );
        ServerPlane::Dir->new( dirname => $dir )->remove();
    }

    for my $file ( "$::serverplaneConfig{'CONF_DIR'}/apache/parts/domain_disabled_ssl.tpl",
        "$::serverplaneConfig{'CONF_DIR'}/apache/parts/domain_redirect.tpl",
        "$::serverplaneConfig{'CONF_DIR'}/apache/parts/domain_redirect_ssl.tpl",
        "$::serverplaneConfig{'CONF_DIR'}/apache/parts/domain_ssl.tpl",
        "$::serverplaneConfig{'CONF_DIR'}/vsftpd/imscp_allow_writeable_root.patch", # old name
        "$::serverplaneConfig{'CONF_DIR'}/vsftpd/imscp_pthread_cancel.patch", # old name
        "$::serverplaneConfig{'CONF_DIR'}/apache/parts/php5.itk.ini",
        "$::serverplaneConfig{'CONF_DIR'}/dovecot/dovecot.conf.2.0",
        "$::serverplaneConfig{'CONF_DIR'}/dovecot/dovecot.conf.2.1",
        "$root/etc/default/imscp_panel", # old name
        "$::serverplaneConfig{'CONF_DIR'}/frontend/00_master.conf",
        "$::serverplaneConfig{'CONF_DIR'}/frontend/00_master_ssl.conf",
        "$::serverplaneConfig{'CONF_DIR'}/frontend/imscp_fastcgi.conf", # old name
        "$::serverplaneConfig{'CONF_DIR'}/frontend/imscp_php.conf", # old name
        "$::serverplaneConfig{'CONF_DIR'}/frontend/nginx.conf",
        "$::serverplaneConfig{'CONF_DIR'}/frontend/php-fcgi-starter",
        "$::serverplaneConfig{'CONF_DIR'}/listeners.d/README",
        "$::serverplaneConfig{'CONF_DIR'}/skel/domain/.htgroup",
        "$::serverplaneConfig{'CONF_DIR'}/skel/domain/.htpasswd",
        "$::serverplaneConfig{'SERVERPLANE_HOMEDIR'}/packages/composer.phar",
        "$root/usr/sbin/maillogconvert.pl",
        # Due to a mistake in previous i-MSCP versions (Upstart conffile copied
        # into systemd confdir)
        "$root/etc/systemd/system/php5-fpm.override",
        "$root/etc/init/php5-fpm.override", # Removed in 1.4.x
        "$::serverplaneConfig{'CONF_DIR'}/imscp.old.conf", # old name
        "$root/usr/local/lib/imscp_panel/imscp_panel_checkconf", # Removed in 1.4.x, old name
        "$root/var/local/imscp/composer.phar" # old name
    ) {
        next if !-f $file || _isBehindOldName( $file );
        my $rs = ServerPlane::File->new( filename => $file )->delFile();
        return $rs if $rs;
    }

    0;
}

=item _isBehindOldName( $path )

 Whether a path leads through a link that stands for a renamed directory

 On a migrated server, /var/local/imscp for instance is an old name of
 /var/local/serverplane, which is in use.

 Param string $path
 Return bool

=cut

sub _isBehindOldName
{
    my ( $path ) = @_;

    while ( ( my $parent = dirname( $path ) ) ne $path ) {
        $path = $parent;
        return TRUE if -l $path && basename( $path ) =~ /^imscp/; # old name
    }

    FALSE;
}

=item _processXmlFile( $filepath )

 Process an install.xml file or distribution layout.xml file

 Param string $filepath xml file path
 Return int 0 on success, other on failure

=cut

sub _processXmlFile
{
    my ( $file ) = @_;

    unless ( -f $file ) {
        error( sprintf( "File %s doesn't exists", $file ));
        return 1;
    }

    my $data = eval {
        require XML::Simple;
        XML::Simple->new( ForceArray => TRUE, ForceContent => TRUE )->XMLin(
            $file, VarAttr => 'export'
        );
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    # Permissions hardening
    local $UMASK = 027;

    # Process xml 'folders' nodes if any
    for my $node ( @{ $data->{'folders'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        $::{$node->{'export'}} = $node->{'content'}
            if defined $node->{'export'};
        my $rs = _processFolder( $node );
        return $rs if $rs;
    }

    # Process xml 'copy_config' nodes if any
    for my $node ( @{ $data->{'copy_config'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        my $rs = _copyConfig( $node );
        return $rs if $rs;
    }

    # Process xml 'copy' nodes if any
    for my $node ( @{ $data->{'copy'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        my $rs = _copy( $node );
        return $rs if $rs;
    }

    # Process xml 'create_file' nodes if any
    for my $node ( @{ $data->{'create_file'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        my $rs = _createFile( $node );
        return $rs if $rs;
    }

    # Process xml 'chmod_file' nodes if any
    for my $node ( @{ $data->{'chmod_file'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        my $rs = _chmodFile( $node ) if $node->{'content'};
        return $rs if $rs;
    }

    # Process xml 'chmod_file' nodes if any
    for my $node ( @{ $data->{'chown_file'} } ) {
        $node->{'content'} = _expandVars( $node->{'content'} );
        my $rs = _chownFile( $node );
        return $rs if $rs;
    }

    0;
}

=item _expandVars( $string )

 Expand variables in the given string

 Param string $string string containing variables to expands
 Return string

=cut

sub _expandVars
{
    my ( $string ) = @_;
    $string //= '';

    while ( my ( $var ) = $string =~ /\$\{([^\}]+)\}/g ) {
        if ( defined $::{$var} ) {
            $string =~ s/\$\{$var\}/$::{$var}/g;
        } elsif ( defined $::serverplaneConfig{$var} ) {
            $string =~ s/\$\{$var\}/$::serverplaneConfig{$var}/g;
        } else {
            die( "Couldn't expand variable \${$var}. Variable not found." );
        }
    }

    $string;
}

=item _processFolder( \%data )

 Process a folder node from an install.xml file

 Process the xml folder node by creating the described directory.

 Param hashref %data
 Return int 0 on success, other on failure

=cut

sub _processFolder
{
    my ( $data ) = @_;

    ServerPlane::Dir->new( dirname => $data->{'content'} )->make( {
        user  => defined $data->{'user'}
            ? _expandVars( $data->{'owner'} ) : undef,
        group => defined $data->{'group'}
            ? _expandVars( $data->{'group'} ) : undef,
        mode  => defined $data->{'mode'}
            ? oct( $data->{'mode'} ) : undef
    } );
}

=item _copyConfig( \%data )

 Process a copy_config node from an install.xml file

 Param hashref %data
 Return int 0 on success, other on failure

=cut

sub _copyConfig
{
    my ( $data ) = @_;

    if ( defined $data->{'if'} && !eval _expandVars( $data->{'if'} ) ) {
        return 0 if $data->{'kept'};
        ( my $sysPath = $data->{'content'} ) =~ s/^$::{'INST_PREF'}//;
        return 0 unless $sysPath ne '/' && -f $sysPath;
        return ServerPlane::File->new( filename => $sysPath )->delFile();
    }

    my ( $name, $path ) = fileparse( $data->{'content'} );
    my $distribution = $::serverplaneConfig{'DISTRO_ID'};
    ( my $alternativeFolder = $CWD ) =~ s/$distribution/debian/;
    my $source = -f $name ? $name : "$alternativeFolder/$name";

    if ( -d $source ) {
        ServerPlane::Dir->new( dirname => $source )->rcopy(
            "$path/$name", { preserve => 'no' }
        );
    } else {
        my $rs = ServerPlane::File->new( filename => $source )->copyFile(
            $path, { preserve => 'no' }
        );
        return $rs if $rs;
    }

    return 0 unless defined $data->{'user'}
        || defined $data->{'group'} || defined $data->{'mode'};

    my $file = ServerPlane::File->new(
        filename => -e "$path/$name" ? "$path/$name" : $path
    );

    if ( defined $data->{'user'} || defined $data->{'group'} ) {
        my $rs = $file->owner(
            ( defined $data->{'user'} ? _expandVars( $data->{'user'} ) : -1 ),
            ( defined $data->{'group'} ? _expandVars( $data->{'group'} ) : -1 )
        );
        return $rs if $rs;
    }

    return 0 unless defined $data->{'mode'};

    $file->mode( oct( $data->{'mode'} ));
}

=item _copy( \%data )

 Process the copy node from an install.xml file

 Param hashref %data
 Return int 0 on success, other on failure

=cut

sub _copy
{
    my ( $data ) = @_;

    my ( $name, $path ) = fileparse( $data->{'content'} );

    if ( -d $name ) {
        ServerPlane::Dir->new( dirname => $name )->rcopy(
            "$path/$name", { preserve => 'no' }
        );
    } else {
        my $rs = ServerPlane::File->new( filename => $name )->copyFile(
            $path, { preserve => 'no' }
        );
        return $rs if $rs;
    }

    return 0 unless defined $data->{'user'}
        || defined $data->{'group'} || defined $data->{'mode'};

    my $file = ServerPlane::File->new(
        filename => -e "$path/$name" ? "$path/$name" : $path
    );

    if ( defined $data->{'user'} || defined $data->{'group'} ) {
        my $rs = $file->owner(
            ( defined $data->{'user'} ? _expandVars( $data->{'user'} ) : -1 ),
            ( defined $data->{'group'} ? _expandVars( $data->{'group'} ) : -1 )
        );
        return $rs if $rs;
    }

    return 0 unless defined $data->{'mode'};

    $file->mode( oct( $data->{'mode'} )) if defined $data->{'mode'};
}

=item _createFile( \%data )

 Create a file

 Param hashref %data
 Return int 0 on success, other on failure

=cut

sub _createFile
{
    my ( $data ) = @_;

    ServerPlane::File->new( filename => $data->{'content'} )->save();
}

=item _chownFile( )

 Change file/directory owner and/or group recursively

 Return int 0 on success, other on failure

=cut

sub _chownFile
{
    my ( $data ) = @_;

    return 0 unless defined $data->{'owner'} && defined $data->{'group'};

    my $rs = execute(
        "chown $data->{'owner'}:$data->{'group'} $data->{'content'}",
        \my $stdout,
        \my $stderr
    );
    debug( $stdout ) if length $stdout;
    error( $stderr || 'Unknown error' ) if $rs;
    $rs;
}

=item _chmodFile( \%data )

 Process chmod_file from an install.xml file

 Param hashref %data
 Return int 0 on success, other on failure

=cut

sub _chmodFile
{
    my ( $data ) = @_;

    return 0 unless defined $data->{'mode'};

    my $rs = execute(
        "chmod $data->{'mode'} $data->{'content'}", \my $stdout, \my $stderr
    );
    debug( $stdout ) if length $stdout;
    error( $stderr || 'Unknown error' ) if $rs;
    $rs;
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

1;
__END__
