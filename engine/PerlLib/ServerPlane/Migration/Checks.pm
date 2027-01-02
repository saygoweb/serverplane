=head1 NAME

 ServerPlane::Migration::Checks - Whether a server can be migrated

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

package ServerPlane::Migration::Checks;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use File::Basename qw/ basename dirname /;
use File::Temp;
use ServerPlane::Boolean;
use ServerPlane::InstalledNames;
use ServerPlane::Migration;
use ServerPlane::Migration::Database;
use ServerPlane::Migration::Packages;
use ServerPlane::Migration::Panel;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 Looks for everything that would stop the migration, and changes nothing. All
 problems are reported in one run. A check that can't be made is a problem too.

=cut

# Releases of Debian, and whether they have reached their end of life
my %RELEASES = ( 10 => 1, 11 => 1, 12 => 0, 13 => 0 );

# The last one is that of this version: see _lastRevision()
my $FIRST_REVISION = 287;

# Statuses of items that the engine still has to process
my @PENDING = qw/
    toadd tochange tochangepwd todelete todisable toenable toinstall topurge torestore touninstall toupdate
/;

# What has a status, as the debugger page of the panel reads it: [ name, table,
# column, statuses other than ok that are neither pending nor an error, condition,
# where the panel shows them, if not on that page ]
my @ITEMS = (
    # Only customers' accounts can be in error, but the page counts pending ones of all
    [ 'Users', 'admin', 'admin_status', [], "admin_type = 'user' OR admin_status LIKE 'to%'" ],
    [ 'Domains', 'domain', 'domain_status', [ 'disabled' ] ],
    [ 'Domain aliases', 'domain_aliasses', 'alias_status', [ 'disabled', 'ordered' ] ],
    [ 'Subdomains', 'subdomain', 'subdomain_status', [ 'disabled' ] ],
    [ 'Subdomains of aliases', 'subdomain_alias', 'subdomain_alias_status', [ 'disabled' ] ],
    [ 'Custom DNS records', 'domain_dns', 'domain_dns_status', [ 'disabled' ] ],
    [ 'FTP users', 'ftp_users', 'status', [ 'disabled' ] ],
    [ 'Mail accounts', 'mail_users', 'status', [ 'disabled', 'ordered' ] ],
    [ 'Protected areas', 'htaccess', 'status', [ 'disabled' ] ],
    [ 'Groups of protected areas', 'htaccess_groups', 'status', [ 'disabled' ] ],
    [ 'Users of protected areas', 'htaccess_users', 'status', [ 'disabled' ] ],
    [ 'IP addresses', 'server_ips', 'ip_status', [] ],
    # Not on that page, but the engine processes them as well
    [ 'SSL certificates', 'ssl_certs', 'status', [ 'disabled' ], undef, "the customers' domains" ],
    [ 'Plugins', 'plugin', 'plugin_status', [ 'enabled', 'disabled', 'uninstalled' ], undef, 'Settings / Plugins' ]
);

# The same for the items of plugins, which the page asks the plugins about. In
# those without a table nothing has a status
my %PLUGIN_ITEMS = (
    SGW_ApacheCache => [ 'apache_cache', [ 'disabled' ] ],
    SGW_DnsExternal => [ 'dns_external', [ 'disabled' ] ],
    SGW_GraphQL     => undef,
    # An error there is for the customer to solve
    SGW_LetsEncrypt => [ 'letsencrypt', [ 'disabled', 'error' ] ],
    SGW_Mcp         => undef,
    SGW_PhpVersion  => [ 'php_version', [ 'disabled' ] ],
    SGW_PostfixAuth => [ 'postfix_auth', [ 'disabled' ] ]
);

# Who something belongs to. The engine leaves out what belongs to nobody, whatever
# its status is. Such rows are left over from accounts that were deleted
my $DOMAIN = 'EXISTS (SELECT 1 FROM domain AS d JOIN admin AS a ON a.admin_id = d.domain_admin_id WHERE %s)';
my $ALIAS = 'EXISTS (SELECT 1 FROM domain_aliasses AS l JOIN domain AS d ON d.domain_id = l.domain_id'
    . ' JOIN admin AS a ON a.admin_id = d.domain_admin_id WHERE %s)';
my %BELONGS = (
    domain          => 'EXISTS (SELECT 1 FROM admin AS a WHERE a.admin_id = domain.domain_admin_id)',
    subdomain_alias => sprintf( $ALIAS, 'l.alias_id = subdomain_alias.alias_id' ),
    domain_dns      => sprintf( "(domain_dns.alias_id = 0 AND $DOMAIN OR domain_dns.alias_id <> 0 AND $ALIAS)",
        'd.domain_id = domain_dns.domain_id', 'l.alias_id = domain_dns.alias_id' ),
    ftp_users       => sprintf( $DOMAIN, 'd.domain_admin_id = ftp_users.admin_id' ),
    ( map { $_ => sprintf( $DOMAIN, "d.domain_id = $_.domain_id" ) } qw/ domain_aliasses subdomain mail_users / ),
    ( map { $_ => sprintf( $DOMAIN, "d.domain_id = $_.dmn_id" ) } qw/ htaccess htaccess_groups htaccess_users / )
);

# Files without which the old version doesn't work, apart from its commands
my $OLD_ROOT = '/var/www/imscp'; # old name
my @PROGRAM_FILES = map { "$OLD_ROOT/$_" } (
    'daemon/imscp_daemon', # old name
    'engine/PerlLib/iMSCP/Bootstrapper.pm', # old name
    'engine/setup/set-engine-permissions.pl',
    'engine/setup/set-gui-permissions.pl',
    'gui/include/imscp-lib.php', # old name
    'gui/public/index.php',
    'gui/vendor/autoload.php'
);

my $OLD_CONF_DIR = '/etc/imscp'; # old name
my $OLD_PANEL = '/usr/local/sbin/imscp_panel'; # old name

# A release in one of these may be gone when the server was restarted, and the
# installer empties its own directory in /tmp
my @PASSING = qw{ /tmp /var/tmp /run /dev/shm };

# Room for the packages that the installer adds
my $RESERVE = 500 * 1024 * 1024;

# Seconds that the engine gets for its pending work
our $PATIENCE = 1800;

=head1 PUBLIC METHODS

=over 4

=item new( $context [, checkout => $directory ] )

 Param ServerPlane::Migration::Context $context
 Param string checkout OPTIONAL The ServerPlane release that is going to be
                       installed (default: the one that this file is in)
 Return ServerPlane::Migration::Checks

=cut

sub new
{
    my ( $class, $context, %options ) = @_;

    bless {
        context  => $context,
        checkout => $options{'checkout'} // dirname( realpath( __FILE__ )) . '/../../../..'
    }, $class;
}

=item run( [ allowUntestedPlugins => FALSE ] )

 Param bool allowUntestedPlugins OPTIONAL Only warn about plugins that have not
                                 been tested
 Return hashref problems => [ texts ], what stops the migration;
                warnings => [ texts ], what the administrator should know

=cut

sub run
{
    my ( $self, %options ) = @_;

    @{ $self }{qw/ problems warnings allowUntestedPlugins /} = ( [], [], $options{'allowUntestedPlugins'} );

    $self->_check( 'the user', \&_checkUser );
    $self->_check( 'the distribution', \&_checkRelease );
    $self->_check( 'the init system', \&_checkInit );
    $self->_check( 'the directory of this release', \&_checkCheckout );

    # Anything more would only repeat that
    if ( -f $self->_path( '/etc/serverplane/serverplane.conf' )) {
        $self->_problem( 'ServerPlane is installed on this server already.' );
        return $self->_result();
    }

    $self->_check( 'the last installation', \&_checkLastInstallation );
    $self->_check( 'the locks', \&_checkLocks );
    $self->_check( 'the directories', \&_checkDirectories );
    $self->_check( 'the new names', \&_checkNewNames );
    $self->_check( 'waiting upgrades', \&_checkUpgrades );

    if ( -f $self->_path( "$OLD_CONF_DIR/imscp.conf" )) { # old name
        $self->_check( 'the installed program', \&_checkProgram );
        $self->_check( 'customer backups', \&_checkDomainBackups );
        $self->_check( 'local listener files', \&_checkListeners );
        $self->_check( "the panel's PHP version", \&_checkPanelPhp );
        $self->_check( 'whether the packages can be downloaded', \&_checkPackages );
        $self->_check( 'the configuration of the services', \&_checkConfigurations );
        $self->_check( 'the panel', \&_checkPanel );
        $self->_checkDatabase();
    } elsif ( !$!{'ENOENT'} ) {
        $self->_problem( "Couldn't look for i-MSCP in $OLD_CONF_DIR: $!" ); # old name
    } else {
        $self->_problem( "i-MSCP isn't installed on this server: there is no $OLD_CONF_DIR/imscp.conf." ); # old name
    }

    $self->_result();
}

=item items( )

 Only whether the engine has pending work or errors. This works after the
 migration, too

 Return list of texts, the problems

=cut

sub items
{
    my ( $self ) = @_;

    @{ $self }{qw/ problems warnings /} = ( [], [] );
    $self->_checkItems();
    @{ $self->{'problems'} };
}

=item settle( $engine )

 The same, after pending work has been done. The engine is ended when it takes too
 long, or when somebody interrupts us: what it hasn't done is still pending then

 Param string $engine Path of the engine's request manager
 Return list of texts, the problems. Die if the engine had to be ended

=cut

sub settle
{
    my ( $self, $engine ) = @_;

    my @problems = $self->items();
    # What belongs to something that was pending itself may have to wait
    for ( 1 .. 3 ) {
        last unless grep { /\d+ pending/ } @problems;
        $self->{'context'}->run( [ '/usr/bin/perl', $engine ], status => \my $ignored, limit => $PATIENCE );
        @problems = $self->items();
    }
    @problems;
}

=item checkoutProblem( )

 Return string|undef Why this release can't be used from where it is

=cut

sub checkoutProblem
{
    my ( $self ) = @_;

    my $path = realpath( $self->{'checkout'} ) // die( "Couldn't find $self->{'checkout'}: $!\n" );
    my ( $parent ) = grep { index( "$path/", ( realpath( $_ ) // $_ ) . '/' ) == 0 } @PASSING or return undef;
    "This release of ServerPlane is in $path. What is in $parent may be gone after a restart or while the installer runs, and "
        . 'it is needed until the migration has finished. Put it into another directory, such as /root, and run it there.';
}

=item belongs( $table )

 A function, for other queries

 Return string The condition in SQL for what the engine doesn't leave out

=cut

sub belongs
{
    $BELONGS{$_[0]};
}

=back

=head1 PRIVATE METHODS

=over 4

=item _result( )

=cut

sub _result
{
    my ( $self ) = @_;

    # With what was downloaded
    delete $self->{'apt'};
    +{ problems => $self->{'problems'}, warnings => $self->{'warnings'} };
}

=item _check( $subject, $method )

 Make a check. If it dies it couldn't be made, and that is a problem

 Return bool Whether it was made

=cut

sub _check
{
    my ( $self, $subject, $method ) = @_;

    return TRUE if eval { $self->$method(); 1 };

    ( my $reason = $@ ) =~ s/\s+\z//;
    $self->_problem( "Couldn't check $subject: $reason" );
    FALSE;
}

sub _problem
{
    my ( $self, $text ) = @_;
    push @{ $self->{'problems'} }, $text;
}

sub _warning
{
    my ( $self, $text ) = @_;
    push @{ $self->{'warnings'} }, $text;
}

sub _path
{
    my ( $self, $path ) = @_;
    $self->{'context'}->path( $path );
}

=item _checkUser( ), _checkRelease( ), _checkInit( )

=cut

sub _checkUser
{
    my ( $self ) = @_;

    $self->_isRoot() or $self->_problem( 'serverplane-migrate must run as root.' );
}

sub _isRoot
{
    $> == 0;
}

sub _checkRelease
{
    my ( $self ) = @_;

    my %os = _slurp( $self->_path( '/etc/os-release' )) =~ /^(\w+)="?([^"\n]*)"?$/mg;
    my ( $id, $release ) = ( $os{'ID'} // '', $os{'VERSION_ID'} // '' );
    if ( $id eq 'debian' && exists $RELEASES{$release} ) {
        $self->_warning(
            "Debian $release has reached its end of life and is not supported. The migration isn't tested there. Bug reports are accepted on a best effort basis. "
                . 'It is better to upgrade the server to Debian 12 first.'
        ) if $RELEASES{$release};
        return;
    }

    $self->_problem( sprintf(
        'This server runs %s. The migration is only possible on Debian %s.',
        $os{'PRETTY_NAME'} // 'an unknown system', join( ', ', sort keys %RELEASES )
    ));
}

sub _checkInit
{
    my ( $self ) = @_;

    # What sd_booted(3) looks at
    $self->_problem( "systemd doesn't run on this server. The migration needs it to stop and start services." )
        unless -d $self->_path( '/run/systemd/system' );
}

=item _checkCheckout( )

=cut

sub _checkCheckout
{
    my ( $self ) = @_;

    my $problem = $self->checkoutProblem();
    $self->_problem( $problem ) if defined $problem;
}

=item _checkConfigurations( ), _checkPanel( )

 The migration, and also the way back, can only end when these pass

=cut

sub _checkConfigurations
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    $self->_problem( s/[.:\s]+\z//r . '. Repair that first: neither the migration nor --rollback could be finished.' )
        for ServerPlane::Migration::Services::faults( $context, ServerPlane::Migration::Services::active( $context ));
}

sub _checkPanel
{
    my ( $self ) = @_;

    my $problem = ServerPlane::Migration::Panel->problemWhenClosed( $self->{'context'} ) // return;
    $self->_problem(
        "$problem The page is asked for from this server itself, and neither the migration nor --rollback could be finished without it. "
            . "See whether the panel works. If nginx' configuration for it has rules of your own, such as deny in a location, auth_basic "
            . 'or a redirect, take them out until the migration has finished.'
    );
}

=item _checkLastInstallation( )

 The installer removes the old configuration, which it keeps aside, as the last
 thing

=cut

sub _checkLastInstallation
{
    my ( $self ) = @_;

    my $file = "$OLD_CONF_DIR/imscpOld.conf"; # old name
    $self->_problem(
        "The last installation or update of i-MSCP didn't finish: $file is still there. " # old name
            . 'Run its installer again.'
    ) if -e $self->_path( $file );
}

=item _checkLocks( )

 Each script of the engine, backups too, has such a lock while it runs

=cut

sub _checkLocks
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    for my $name ( grep { /^imscp.*\.lock$/ } $self->_entries( '/var/lock' )) { # old name
        my $file = "/var/lock/$name";
        if ( $context->lock( $file, create => FALSE ) ) {
            $context->unlock( $file );
            next;
        }
        ( my $script = $name ) =~ s/\.lock$//;
        $self->_problem( $script eq 'imscp' # old name
            ? "The engine is at work: another process holds $file. Wait until it has finished."
            : "$script is running: it holds $file. Wait until it has finished."
        );
    }
}

=item _checkDirectories( )

 Each directory has to be renamed in its place. What a link of the administrator
 points to isn't touched: then the link is renamed.

=cut

sub _checkDirectories
{
    my ( $self ) = @_;

    my @mounts = $self->_mounts();
    my @layered;
    for ( ServerPlane::Migration->directories()) {
        my ( $directory ) = @{ $_ };
        my $path = $self->_path( $directory );
        next unless -l $path || -e _;

        my $isLink = -l $path;
        unless ( $isLink || -d $path ) {
            $self->_problem( "$directory is not a directory." );
            next;
        }

        # Its own links are followed in the directory above it only
        my $parent = realpath( dirname( $path )) // die( "Couldn't find out where $directory is: $!\n" );
        my $real = substr( "$parent/" . basename( $path ), length( $self->_path( '/' )) - 1 );
        unless ( $isLink ) {
            for ( grep { $_->{'point'} =~ m{^\Q$real\E(?:/|$)} } @mounts ) {
                # systemd refuses a mount point that is behind a link, and then
                # the server may not start
                $self->_problem(
                    "Something is mounted at $_->{'point'}, so $directory can't be renamed. Unmount it. If /etc/fstab has an "
                        . 'entry for it, change or remove that too: once the directory has its new name, the old path is a link, '
                        . 'and the server may not start with a mount point behind a link.'
                );
            }
        }

        my ( $mount ) = sort { length $b->{'point'} <=> length $a->{'point'} } grep {
            $_->{'point'} eq '/' || index( $real, "$_->{'point'}/" ) == 0
        } @mounts;
        if ( $mount ) {
            $self->_problem( "$directory is on a filesystem that is mounted read-only, at $mount->{'point'}." )
                if $mount->{'readOnly'};
            push @layered, $directory if !$isLink && $mount->{'layered'};
        }

        for ( $isLink ? () : $path, $parent ) {
            $self->_problem( sprintf(
                "%s can't be renamed: %s has the immutable or the append-only attribute. Remove it with chattr.",
                $directory, $_ eq $path ? 'it' : dirname( $directory )
            )) if $self->_isProtected( $_ );
        }
    }

    $self->_warning(
        "This system's files are on an overlay filesystem, as in a container. Directories that come from "
            . "its image can't be renamed there, and the migration would stop at the first of them:\n"
            . join( "\n", @layered )
    ) if @layered;
}

=item _mounts( )

 Return list of hashrefs: point; readOnly: bool; layered: bool, whether it's an
             overlay filesystem that can't rename directories of its lower layers

=cut

sub _mounts
{
    my ( $self ) = @_;

    my @mounts;
    # See proc_pid_mountinfo(5)
    for ( split /\n/, _slurp( $self->_path( '/proc/self/mountinfo' ))) {
        my ( $mount, $filesystem ) = split / - /, $_, 2;
        my ( $point, $options ) = ( split / /, $mount )[4, 5];
        my ( $type, undef, $super ) = split / /, $filesystem // '', 3;
        defined $super or die( "/proc/self/mountinfo has an unknown format\n" );

        $point =~ s/\\([0-7]{3})/chr oct $1/ge;
        push @mounts, {
            point    => $point,
            readOnly => scalar "$options,$super" =~ /(?:^|,)ro(?:,|$)/,
            layered  => $type eq 'overlay' && $super !~ /(?:^|,)redirect_dir=on(?:,|$)/
        };
    }
    @mounts or die( "/proc/self/mountinfo is empty\n" );

    # The last one on a mount point is the one that is seen
    my %last = map { $_->{'point'} => $_ } @mounts;
    values %last;
}

=item _isProtected( $path )

 Return bool Whether an attribute of the directory forbids to rename it or what
             is in it. Die if that can't be found out

=cut

sub _isProtected
{
    my ( $self, $path ) = @_;

    require ServerPlane::Ext2Attributes;
    my $flags;
    if ( ServerPlane::Ext2Attributes::_getAttributes( $path, \$flags ) == -1 ) {
        # Filesystems without attributes
        return FALSE if $!{'ENOTTY'} || $!{'EOPNOTSUPP'} || $!{'EINVAL'} || $!{'ENOSYS'};
        die( "Couldn't read the attributes of $path: $!\n" );
    }

    # FS_IMMUTABLE_FL and FS_APPEND_FL of linux/fs.h
    !!( $flags & ( 0x10 | 0x20 ) );
}

=item _checkNewNames( )

 The names that the migration gives, and that the installer uses, are free

=cut

sub _checkNewNames
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    for ( [ 'passwd', 'user' ], [ 'group', 'group' ] ) {
        my ( $database, $what ) = @{ $_ };
        $context->run( [ 'getent', $database, 'serverplane' ], status => \my $status );
        # 2: there is none
        $status == 0 || $status == 2 or die( "getent $database failed with status $status\n" );
        $self->_problem( "There is a $what 'serverplane' already." ) if $status == 0;
    }

    my @paths = (
        ( map { $_->[1] } ServerPlane::Migration->directories()),
        '/etc/nginx/serverplane_fastcgi.conf',
        ( grep { m{^/usr/local/} } map { $_->[1] } ServerPlane::InstalledNames::commands()),
        '/usr/local/etc/serverplane_panel',
        '/usr/local/lib/serverplane_panel'
    );
    for ( @paths ) {
        my $path = $self->_path( $_ );
        $self->_problem( "$_ exists already. Move it away, if it isn't from an installation of ServerPlane." )
            if -l $path || -e _;
    }

    for my $service ( map { $_->[1] } ServerPlane::InstalledNames::services()) {
        my ( $file ) = grep { my $path = $self->_path( $_ ); -l $path || -e _ } (
            ( map { "$_/$service.service" } qw{ /etc/systemd/system /usr/lib/systemd/system /lib/systemd/system } ),
            "/etc/init.d/$service"
        );
        $self->_problem( "There is a service $service already: $file." ) if defined $file;
    }
}

=item _checkUpgrades( ), _checkPackages( )

 The installer stops when the distribution has upgrades, which it looks for after
 updating the package lists. And it stops halfway when a package can't be
 downloaded: a repository may list files that it doesn't have any more, as
 packages.sury.org does for old releases of Debian. Do the same as the installer,
 with lists, repositories and an archive of our own.

=cut

sub _checkUpgrades
{
    my ( $self ) = @_;

    my $apt = $self->_apt();
    $self->_updateLists( @{ $apt->{'command'} } );
    $apt->{'updated'} = TRUE;

    my $output = $self->{'context'}->run( [ @{ $apt->{'command'} }, '--simulate', '--assume-yes', 'dist-upgrade' ] );
    my ( $count ) = $output =~ /^(\d+) upgraded/m or die( "the output of apt-get is unknown\n" );
    $self->_problem(
        "The distribution has upgrades waiting, for this many packages: $count. "
            . 'Install them first: apt-get update && apt-get dist-upgrade.'
    ) if $count > 0;
}

sub _checkPackages
{
    my ( $self ) = @_;

    my $apt = $self->_apt();
    # That has been told
    return unless $apt->{'updated'};

    my ( $dir, $context ) = ( $apt->{'dir'}, $self->{'context'} );
    mkdir "$dir/$_", 0755 or die( "Couldn't create $dir/$_: $!\n" ) for qw{ apt apt/sources.list.d apt/preferences.d };
    mkdir "$dir/gnupg", 0700 or die( "Couldn't create $dir/gnupg: $!\n" );
    for my $path ( 'sources.list', 'preferences', map { my $name = $_; map { "$name/$_" } $self->_entries( "/etc/apt/$name" ) }
        qw/ sources.list.d preferences.d /
    ) {
        # The installer writes this one anew, by its new name
        next if $path eq 'preferences.d/imscp'; # old name
        my $file = $self->_path( "/etc/apt/$path" );
        next unless -f $file;
        # Some have a password
        my $mode = ( stat _ )[2] & 07777;
        open my $fh, '>', "$dir/apt/$path" or die( "Couldn't create $dir/apt/$path: $!\n" );
        chmod $mode, $fh or die( "Couldn't set the permissions of $dir/apt/$path: $!\n" );
        print {$fh} _slurp( $file );
        close $fh or die( "Couldn't write $dir/apt/$path: $!\n" );
    }

    my @packages = ServerPlane::Migration::Packages::needed(
        $context, realpath( $self->{'checkout'} ), "$dir", APT_CONFIG => $apt->{'file'}, GNUPGHOME => "$dir/gnupg"
    );

    my @command = ( @{ $apt->{'command'} }, map { ( '--option', $_ ) } (
        "Dir::Etc::sourcelist=$dir/apt/sources.list",
        "Dir::Etc::sourceparts=$dir/apt/sources.list.d",
        "Dir::Etc::preferences=$dir/apt/preferences",
        "Dir::Etc::preferencesparts=$dir/apt/preferences.d",
        "Dir::Cache::archives=$dir/archives",
        # The locks of apt and dpkg stay free, and nothing of theirs is changed
        'Debug::NoLocking=1'
    ));
    $self->_updateLists( @command );
    $context->run(
        [
            @command, '--assume-yes', '--auto-remove', '--purge', '--no-install-recommends', '--allow-downgrades',
            # The installer takes them off hold
            '--allow-change-held-packages', '--download-only', 'install', '--', @packages
        ],
        stderr => \my $errors, status => \my $status
    );
    $self->_tellMissing( $errors ) or die( $errors || "apt-get failed with status $status\n" ) if $status;
}

=item _tellMissing( $errors )

 Param string $errors What apt-get said
 Return bool Whether that is that packages can't be had

=cut

sub _tellMissing
{
    my ( $self, $errors ) = @_;

    my @unknown = $errors =~ /^E: (?:Unable to locate package |Package ')([\w.+:-]+)/mg;
    $self->_problem(
        'The installer needs these packages, and no repository has them: ' . _few( @unknown )
            . '. Look whether a repository is missing in /etc/apt.'
    ) if @unknown;

    my ( %missing, %reason );
    while ( $errors =~ /^E: Failed to fetch (\S+)[ \t]+(.*)$/mg ) {
        my ( $address, $reason ) = ( $1, $2 );
        my ( $repository, $file ) = $address =~ m{^(.+?)/(?:pool/(?:.*/)?)?([^/]+)\z} or next;
        # A password may be in it
        $repository =~ s{//[^/@]*@}{//};
        push @{ $missing{$repository} }, $file =~ s/_.*//r;
        $reason{$repository} //= $reason =~ s/\s*\[IP:.*//r =~ s/\s+/ /gr;
    }
    $self->_problem( sprintf(
        "The installer would stop halfway, because these packages can't be downloaded from %s: %s. The first answer was: %s. "
            . "If this is a passing fault, try again later. If the repository has given up this release of Debian, upgrade the "
            . "server to a newer one first, or add a repository to /etc/apt that still has the same versions of these packages.",
        $_, _few( @{ $missing{$_} } ), $reason{$_}
    )) for sort keys %missing;
    !!( @unknown || %missing );
}

=item _apt( )

 Return hashref dir: a directory for apt, which goes with this object; file: its
                configuration; command: arrayref, apt-get that leaves the
                system's lists and caches as they are

=cut

sub _apt
{
    my ( $self ) = @_;

    $self->{'apt'} //= do {
        # /tmp may be in memory, and too small for packages
        my $dir = File::Temp->newdir( 'serverplane-migrate-XXXXXX', -w '/var/tmp' ? ( DIR => '/var/tmp' ) : ( TMPDIR => TRUE ));
        for ( map { ( "$dir/$_", "$dir/$_/partial" ) } qw/ lists archives / ) {
            mkdir $_, 0755 or die( "Couldn't create $_: $!\n" );
        }
        # apt downloads as a user of its own. What is secret here isn't readable
        chmod 0755, "$dir" or die( "Couldn't set the permissions of $dir: $!\n" );
        if ( $> == 0 && defined( my $uid = getpwnam( '_apt' ))) {
            for ( map { "$dir/$_/partial" } qw/ lists archives / ) {
                chown $uid, 0, $_ or die( "Couldn't set the owner of $_: $!\n" );
            }
        }

        # Without the hooks, which change the caches of other programs
        open my $fh, '>', "$dir/apt.conf" or die( "Couldn't create $dir/apt.conf: $!\n" );
        print {$fh} <<"EOT";
#clear APT::Update::Pre-Invoke;
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Success;
Acquire::Languages "none";
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
Dir::State::lists "$dir/lists";
EOT
        close $fh or die( "Couldn't write $dir/apt.conf: $!\n" );
        { dir => $dir, file => "$dir/apt.conf", command => [ 'apt-get', '--config-file', "$dir/apt.conf", '--quiet' ] };
    };
}

=item _updateLists( @apt )

=cut

sub _updateLists
{
    my ( $self, @apt ) = @_;

    # It only warns when it can't get a list, and would find no upgrades then
    $self->{'context'}->run( [ @apt, 'update' ], stderr => \my $errors, status => \my $status );
    die( "the package lists couldn't be updated.\n$errors" )
        if $status || $errors =~ /^[WE]: (?:Failed to fetch|Some index files failed)/m;
}

=item _checkProgram( )

 The installer replaces these files, and going back puts a copy of them in place.
 A damaged installation could not be brought back.

=cut

sub _checkProgram
{
    my ( $self ) = @_;

    my @commands = map { my $path = $_->[0]; $path =~ s{^/var/www/serverplane/}{$OLD_ROOT/} ? $path : () }
        ServerPlane::InstalledNames::commands();
    my @missing = grep { !-f $self->_path( $_ ) || !-s _ } @PROGRAM_FILES, @commands;
    $self->_problem(
        "i-MSCP isn't completely installed, so that going back to it would fail. " # old name
            . "These files are missing or empty:\n" . join( "\n", @missing )
    ) if @missing;
}

=item _checkDomainBackups( ), _checkListeners( ), _checkPanelPhp( )

 These only warn

=cut

sub _checkDomainBackups
{
    my ( $self ) = @_;

    $self->_warning(
        "The setting BACKUP_DOMAINS is 0: customers' domains are not backed up, and that stays so. Older versions "
            . 'could set this by mistake. To change it, run perl /var/www/serverplane/engine/setup/serverplane-reconfigure '
            . 'after the migration.'
    ) if ( $self->{'context'}->config()->{'BACKUP_DOMAINS'} // '' ) eq '0';
}

sub _checkListeners
{
    my ( $self ) = @_;

    my $dir = "$OLD_CONF_DIR/listeners.d";
    my @files = grep {
        _hasOldPath( _slurp( $self->_path( $_ )))
    } map { "$dir/$_" } grep { /\.pl$/ } $self->_entries( $dir );
    $self->_warning(
        "These local listener files contain old paths. Links keep them working until ServerPlane 2.0.0:\n"
            . join( "\n", @files )
    ) if @files;
}

sub _checkPanelPhp
{
    my ( $self ) = @_;

    my $output = $self->{'context'}->run( [ $self->_path( $OLD_PANEL ), '-v' ] );
    my ( $version ) = $output =~ /^PHP (\d+\.\d+)/ or die( "$OLD_PANEL doesn't tell its version\n" );
    $self->_warning(
        'The panel runs on PHP 7.3, and ServerPlane on PHP 7.4. Going back with --rollback does not bring back '
            . 'packages that the installer removes: you may have to install those of PHP 7.3 again.'
    ) if $version eq '7.3';
}

=item _checkDatabase( )

 Whether the password can be decrypted and is right, and what is in the database

=cut

sub _checkDatabase
{
    my ( $self ) = @_;

    unless ( eval { $self->{'context'}->dbh(); 1 } ) {
        ( my $reason = $@ ) =~ s/\s+\z//;
        $self->_problem(
            "$reason. Without the database, its revision, the state of customers' accounts, the plugins and "
                . "the free space for the backup couldn't be checked."
        );
        return;
    }

    $self->_check( 'the database revision', \&_checkRevision );
    $self->_checkItems();
    $self->_check( 'rows that belong to nobody', \&_checkOrphans );
    $self->_check( 'the plugins', \&_checkPlugins );
    $self->_check( 'old paths in the database', \&_checkStoredPaths );
    $self->_check( 'the free space for the backup', \&_checkSpace );
}

sub _checkRevision
{
    my ( $self ) = @_;

    my $last = $self->_lastRevision();
    my ( $revision ) = $self->{'context'}->dbh()->selectrow_array(
        "SELECT value FROM config WHERE name = 'DATABASE_REVISION'"
    );
    ( $revision // '' ) =~ /^\d+$/ or die( "the database doesn't have it\n" );

    $self->_problem(
        "The database revision is $revision, and the migration needs $FIRST_REVISION or later. "
            . 'Update to i-MSCP 1.6 first.' # old name
    ) if $revision < $FIRST_REVISION;
    $self->_problem(
        "The database revision is $revision, but this version of ServerPlane only knows those up to $last. "
            . 'Use a newer version.'
    ) if $revision > $last;
}

=item _lastRevision( )

 Return int The database revision of the release that is going to be installed

=cut

sub _lastRevision
{
    my ( $self ) = @_;

    my $file = "$self->{'checkout'}/gui/src/Update/DatabaseUpdate.php";
    _slurp( $file ) =~ /^\s*protected \$lastUpdate = (\d+);/m or die( "$file doesn't have the last one\n" );
    $1;
}

=item _checkItems( )

 No item is pending or in error. Only the numbers are told: what is in the log
 must not be customers' data.

=cut

sub _checkItems
{
    my ( $self ) = @_;

    $self->_check( "the state of the table $_->[1]", $self->_itemsCheck( @{ $_ } )) for @ITEMS;

    $self->_check( 'the state of the plugins', sub {
        my $dbh = $self->{'context'}->dbh();

        # A plugin that failed keeps its status, and has the error next to it
        my ( $failed ) = $dbh->selectrow_array(
            "SELECT COUNT(*) FROM plugin WHERE plugin_error IS NOT NULL AND plugin_status <> 'uninstalled'"
        );
        $self->_problem( "Plugins: $failed in error. See Settings / Plugins in the panel." ) if $failed;

        my $enabled = $dbh->selectall_arrayref( "SELECT plugin_name FROM plugin WHERE plugin_status = 'enabled'" );
        for my $plugin ( sort map { $_->[0] } @{ $enabled } ) {
            unless ( exists $PLUGIN_ITEMS{$plugin} ) {
                $self->_warning(
                    "Whether $plugin has pending items or errors couldn't be checked. See the debugger page of the panel."
                );
                next;
            }
            my ( $table, $settled ) = @{ $PLUGIN_ITEMS{$plugin} // next };
            $self->_check( "the items of $plugin", $self->_itemsCheck( "Items of $plugin", $table, 'status', $settled ));
        }
    } );
}

=item _checkOrphans( )

 They do no harm, and aren't counted as pending

=cut

sub _checkOrphans
{
    my ( $self ) = @_;

    my @found;
    for ( @ITEMS ) {
        my ( $name, $table ) = @{ $_ };
        my $where = "FROM $table WHERE NOT " . ( $BELONGS{$table} // next );
        my ( $count ) = $self->{'context'}->dbh()->selectrow_array( "SELECT COUNT(*) $where" );
        push @found, "$name: $count. To see them: SELECT * $where;" if $count;
    }
    $self->_warning( join "\n",
        'The database has rows that belong to no account or domain any more. The engine leaves them out, and the migration does too:', @found
    ) if @found;
}

=item _itemsCheck( $name, $table, $column, \@settled [, $condition [, $where ] ] )

 Return coderef A check that looks for pending items and errors in the table

=cut

sub _itemsCheck
{
    my ( $self, $name, $table, $column, $settled, $condition, $where ) = @_;
    $where //= 'Admin / System Tools / Debugger';

    $condition //= $BELONGS{$table};

    sub {
        my $rows = $self->{'context'}->dbh()->selectall_arrayref(
            "SELECT $column, COUNT(*) FROM $table" . ( $condition ? " WHERE $condition" : '' ) . " GROUP BY $column"
        );
        my %kind = ( ( map { $_ => 'settled' } 'ok', @{ $settled } ), map { $_ => 'pending' } @PENDING );
        my %count;
        $count{ $kind{ $_->[0] // '' } // 'in error' } += $_->[1] for @{ $rows };
        my @found = map { $count{$_} ? "$count{$_} $_" : () } 'pending', 'in error' or return;
        $self->_problem(
            "$name: " . join( ', ', @found ) . ". See $where in the panel."
        );
    };
}

=item _checkPlugins( )

 Each installed plugin has been tested, in that version or an older one

=cut

sub _checkPlugins
{
    my ( $self ) = @_;

    my %tested;
    my $file = "$self->{'checkout'}/configs/migration/tested-plugins";
    for ( split /\n/, _slurp( $file )) {
        next if /^\s*(?:#|$)/;
        /^(\w+)\s+([\d.]+)\s*$/ or die( "$file has an unknown line: $_\n" );
        $tested{$1} = $2;
    }

    my $plugins = $self->{'context'}->dbh()->selectall_arrayref(
        "SELECT plugin_name, plugin_info FROM plugin WHERE plugin_status <> 'uninstalled' ORDER BY plugin_name"
    );
    my $report = $self->{'allowUntestedPlugins'} ? '_warning' : '_problem';
    my $hint = $self->{'allowUntestedPlugins'} ? '' : ' Uninstall it, or use --allow-untested-plugins.';
    for ( @{ $plugins } ) {
        my ( $name, $info ) = @{ $_ };
        unless ( exists $tested{$name} ) {
            $self->$report( "The plugin $name has not been tested with the migration.$hint" );
            next;
        }

        my ( $version ) = ( $info // '' ) =~ /"version"\s*:\s*"?(\d[^",}\s]*)/;
        unless ( defined $version ) {
            $self->$report( "The version of the plugin $name is unknown.$hint" );
        } elsif ( _compareVersions( $version, $tested{$name} ) < 0 ) {
            $self->$report(
                "The plugin $name $version is older than $tested{$name}, with which the migration has been tested. "
                    . 'Update it.' . ( $hint && ' Or use --allow-untested-plugins.' )
            );
        }
    }
}

=item _checkStoredPaths( )

 Only the names are told: settings may have passwords in them

=cut

sub _checkStoredPaths
{
    my ( $self ) = @_;

    for (
        [ 'The settings of these plugins', 'SELECT plugin_name, plugin_config FROM plugin ORDER BY plugin_name' ],
        [ 'These settings in the table config', 'SELECT name, value FROM config ORDER BY name' ]
    ) {
        my ( $what, $query ) = @{ $_ };
        my @names = map { $_->[0] } grep { _hasOldPath( $_->[1] ) }
            @{ $self->{'context'}->dbh()->selectall_arrayref( $query ) };
        $self->_warning(
            "$what contain old paths. Links keep them working until ServerPlane 2.0.0:\n" . join( "\n", @names )
        ) if @names;
    }
}

=item _checkSpace( )

 What is needed is counted for each filesystem, at the time when it is the most

=cut

sub _checkSpace
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my %isProgram = map { $_ => 1 } grep { m{^\Q$OLD_ROOT\E/} } ServerPlane::Migration->backupPaths();
    my $program = $self->_size( map { $self->_path( $_ ) } sort keys %isProgram );
    my $other = $self->_size( map { $self->_path( $_ ) } grep { !$isProgram{$_} } ServerPlane::Migration->backupPaths());
    my $gui = $self->_size( $self->_path( "$OLD_ROOT/gui" ));
    my $release = $self->_size( map { "$self->{'checkout'}/$_" } qw/ configs daemon engine gui / );
    my @databases = ServerPlane::Migration::Database::databases( $context );
    my ( $database ) = $context->dbh()->selectrow_array(
        'SELECT SUM(data_length + index_length) FROM information_schema.tables WHERE table_schema IN ('
            . join( ', ', ( '?' ) x @databases ) . ')',
        undef, @databases
    );
    defined $database or die( "the size of the database is unknown\n" );

    my %filesystems;
    for (
        # Most of what isn't the program is there a second time while the installer
        # runs: see Interim
        [ $context->backup( '' ) =~ s{/\z}{}r, $program + 2 * $other + $database, 'the backup' ],
        [ $self->_path( $OLD_ROOT ), $program, 'a second copy of the program' ],
        # It keeps the panel's data, plugins and libraries there
        [ $self->_path( '/tmp' ), $release + $gui, "the installer's working directory" ],
        [ $self->_path( '/usr' ), $RESERVE, 'new packages' ]
    ) {
        my ( $path, $size, $what ) = @{ $_ };
        my $dir = $path;
        $dir = dirname( $dir ) until -d $dir;
        my $found = $filesystems{ ( stat _ )[0] } //= { dir => $dir, size => 0, for => [] };
        # Another filesystem may take a bit more
        $found->{'size'} += int( $size * ( $size == $RESERVE ? 1 : 1.1 ));
        push @{ $found->{'for'} }, "$what in $path";
    }
    for ( sort { $a->{'dir'} cmp $b->{'dir'} } values %filesystems ) {
        my ( $free ) = $context->run( [ 'df', '-B1', '--output=avail', '--', $_->{'dir'} ] ) =~ /^\s*(\d+)\s*$/m
            or die( "df doesn't tell the free space\n" );
        $self->_problem( sprintf(
            'There is not enough room on the filesystem of %s: %d MB are needed for %s, and %d MB are free.',
            $_->{'dir'}, $_->{'size'} / 1024 / 1024 + 1, join( ', ', @{ $_->{'for'} } ), $free / 1024 / 1024
        )) if $free < $_->{'size'};
    }
}

=item _size( @patterns )

 Return int Bytes that is taken on the disk by what there is

=cut

sub _size
{
    my ( $self, @patterns ) = @_;

    my @paths = grep { -l $_ || -e _ } map { glob( $_ =~ s/([\s\\{}\[\]~'"])/\\$1/gr ) } @patterns or return 0;
    # It fails when a file vanishes meanwhile, such as a session of the panel
    my $output = $self->{'context'}->run( [ 'du', '-s', '-c', '-B1', '--', @paths ], status => \my $status );
    $output =~ /^(\d+)\ttotal$/m or die( "du failed with status $status\n" );
    $1;
}

=item _entries( $directory )

 Return list Sorted names of what is in a directory of the server, none if it
             doesn't exist. Die if it can't be read

=cut

sub _entries
{
    my ( $self, $directory ) = @_;

    opendir my $dh, $self->_path( $directory ) or do {
        return if $!{'ENOENT'};
        die( "Couldn't read $directory: $!\n" );
    };
    sort grep { !/^\.\.?$/ } readdir $dh;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _slurp( $file )

=cut

sub _slurp
{
    my ( $file ) = @_;

    open my $fh, '<', $file or die( "Couldn't read $file: $!\n" );
    local $/;
    <$fh> // '';
}

=item _few( @names )

 Return string A few of the names, and how many there are

=cut

sub _few
{
    my %seen;
    my @names = sort grep { !$seen{$_}++ } @_;
    @names > 5 ? join( ', ', @names[0 .. 4] ) . sprintf( ' and %d more (%d packages)', @names-5, scalar @names )
        : join( ', ', @names ) . sprintf( ' (%d %s)', scalar @names, @names == 1 ? 'package' : 'packages' );
}

=item _hasOldPath( $text )

 Return bool Whether there is a path in the text that the migration renames. In
             JSON the slashes may have a backslash

=cut

sub _hasOldPath
{
    my ( $text ) = @_;

    ( $text //= '' ) =~ s{\\/}{/}g;
    my $paths = join '|', map { quotemeta } (
        ( map { $_->[0] } ServerPlane::Migration->directories()),
        ( grep { m{^/usr/local/} } map { $_->[0] } ServerPlane::InstalledNames::commands()),
        '/etc/nginx/imscp_fastcgi.conf', # old name
        '/usr/local/etc/imscp_panel', # old name
        '/usr/local/lib/imscp_panel', # old name
        '/run/imscp' # old name
    );
    # Not /etc/imscp-mine, nor /srv/etc/imscp # old name
    !!( $text =~ m{(?<![\w.-])(?:$paths)(?![\w-])} );
}

=item _compareVersions( $a, $b )

 Return int Less than, equal to or greater than 0, by the numbers in the versions

=cut

sub _compareVersions
{
    my @a = $_[0] =~ /\d+/g;
    my @b = $_[1] =~ /\d+/g;

    while ( @a || @b ) {
        my $order = ( shift( @a ) // 0 ) <=> ( shift( @b ) // 0 );
        return $order if $order;
    }
    0;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
