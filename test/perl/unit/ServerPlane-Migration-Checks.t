#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Checks: a server without problems, and
# for each check what makes it fail. The server is a directory with files, and
# answers to commands and queries.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Checks.t

use strict;
use warnings;
use File::Basename 'dirname';
use File::Find 'find';
use File::Path qw/ make_path remove_tree /;
use File::Temp;
use FindBin;
use ServerPlane::InstalledNames;
use ServerPlane::Migration::Checks;
use ServerPlane::Migration::Context;
use Test::More;

my $CHECKOUT = "$FindBin::Bin/../../..";
my $MOUNTS = <<'EOT';
22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw
23 22 0:5 / /proc rw - proc proc rw
24 22 8:2 / /var/www/virtual/imscp.example.com/logs rw - ext4 /dev/sda1 rw
25 22 8:3 / /etc/imscp-other rw - ext4 /dev/sda3 rw
EOT

{
    package FakeContext;
    our @ISA = 'ServerPlane::Migration::Context';

    sub run
    {
        my ( $self, $command, %options ) = @_;
        my $name = join ' ', @{ $command };
        push @{ $self->{'commands'} }, $name;
        # The last answer that fits counts
        my ( $answer ) = map { $_->[1] } grep { $name =~ $_->[0] } reverse @{ $self->{'answers'} };
        die "unexpected command: $name\n" unless defined $answer;
        $answer = [ $answer, 0, '' ] unless ref $answer;
        my ( $stdout, $status, $stderr ) = @{ $answer };
        die "$name failed\n" if $status && !$options{'status'};
        ${ $options{'status'} } = $status if $options{'status'};
        ${ $options{'stderr'} } = $stderr // '' if $options{'stderr'};
        $stdout;
    }

    sub dbh { $_[0]->{'database'} || die "Couldn't connect to the database: Access denied\n" }

    package FakeChecks;
    our @ISA = 'ServerPlane::Migration::Checks';
    sub _isRoot { !$_[0]->{'context'}->{'notRoot'} }
    sub _isProtected { my ( $self, $path ) = @_; $path eq $self->_path( $self->{'context'}->{'protected'} // '/none' ) }

    # Tables: name => rows, each one a status, or the columns that are asked for
    package FakeDatabase;
    sub selectall_arrayref
    {
        my ( $self, $query ) = @_;
        my ( $table ) = $query =~ /FROM (\w+)/ or die "unexpected query: $query";
        my $rows = $self->{$table};
        defined $rows or die "Table '$table' doesn't exist\n";
        return [] unless @{ $rows };
        if ( my ( $column ) = $query =~ /^SELECT (\w+), COUNT\(\*\) .* GROUP BY \1$/ ) {
            my %count;
            $count{ ref $_ ? $_->{$column} // die "no $column in $table" : $_ }++ for @{ $rows };
            return [ map { [ $_, $count{$_} ] } sort keys %count ];
        }
        my ( $columns ) = $query =~ /^SELECT (.+?) FROM/;
        my @rows = @{ $rows };
        @rows = grep { $_->{'plugin_status'} eq 'enabled' } @rows if $query =~ /plugin_status = 'enabled'/;
        @rows = grep { $_->{'plugin_status'} ne 'uninstalled' } @rows if $query =~ /plugin_status <> 'uninstalled'/;
        [ map { my $row = $_; [ map { $row->{$_} } split /, /, $columns ] } @rows ];
    }

    sub selectcol_arrayref { [ 'imscp', 'imscp_pma' ] }

    sub selectrow_array
    {
        my ( $self, $query ) = @_;
        return $self->{'size'} if $query =~ /information_schema\.tables/;
        return $self->{'orphans'}->{$1} // 0 if $query =~ /^SELECT COUNT\(\*\) FROM (\w+) WHERE NOT /;
        return map { $_->{'value'} } grep { $_->{'name'} eq 'DATABASE_REVISION' } @{ $self->{'config'} }
            if $query =~ /FROM config WHERE name = 'DATABASE_REVISION'/;
        return scalar grep { defined $_->{'plugin_error'} } @{ $self->{'plugin'} } if $query =~ /plugin_error IS NOT NULL/;
        die "unexpected query: $query";
    }
}

# What the installer's code says is tested with apt, in ServerPlane-Migration-Packages.t
{
    no warnings 'redefine';
    *ServerPlane::Migration::Packages::needed = sub { ( 'wget', 'php7.4-cli' ) };
}

sub spew
{
    my ( $file, $text ) = @_;
    make_path( dirname( $file ));
    open my $h, '>', $file or die "$file: $!";
    print {$h} $text;
    close $h or die "$file: $!";
}

my @COMMANDS = map { $_->[0] =~ m{^/var/www/serverplane/(.+)} ? "/var/www/imscp/$1" : () }
    ServerPlane::InstalledNames::commands();

# A context of a server without problems
sub server
{
    my $root = File::Temp->newdir();
    my %files = (
        '/etc/os-release'         => qq{PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"\nVERSION_ID="12"\nID=debian\n},
        '/etc/imscp/imscp.conf'   => "BACKUP_DOMAINS = no\nDATABASE_NAME = imscp\nBASE_SERVER_VHOST = panel.test\nBASE_SERVER_VHOST_HTTP_PORT = 8880\n",
        '/etc/imscp/listeners.d/10_local.pl' => "my \$file = '/etc/postfix/main.cf';\n",
        '/proc/self/mountinfo'    => $MOUNTS,
        '/var/lock/imscp.lock'    => '',
        '/var/www/imscp/engine/PerlLib/iMSCP/Bootstrapper.pm' => 'x', # old name
        '/var/lock/other.lock'    => '',
        map { $_ => 'x' } @COMMANDS, map { "/var/www/imscp/$_" } qw{
            daemon/imscp_daemon engine/setup/set-engine-permissions.pl
            engine/setup/set-gui-permissions.pl gui/include/imscp-lib.php gui/public/index.php gui/vendor/autoload.php
        }
    );
    spew( "$root$_", $files{$_} ) for keys %files;
    make_path( map { "$root$_" } qw{ /var/log/imscp /etc/postfix/imscp /var/backups /run/systemd/system } );

    my $context = FakeContext->new( root => "$root" );
    $context->{'keepDir'} = $root;
    $context->{'answers'} = [
        [ qr/^getent /, [ '', 2 ] ],
        [ qr/^systemctl list-units /, "nginx.service loaded active running X\napache2.service loaded active running X\n" ],
        [ qr/^(?:nginx -t|apache2ctl configtest)/, '' ],
        [ qr/^wget /, '<input type="text" name="uname">' ],
        [ qr/^apt-get .* update$/, '' ],
        [ qr/^apt-get .* --simulate .*dist-upgrade$/, "Calculating upgrade...\n0 upgraded, 0 newly installed, 0 to remove.\n" ],
        [ qr/^apt-get .* --download-only install -- wget php7\.4-cli$/, '' ],
        [ qr/imscp_panel -v$/, "PHP 7.4.33 (fpm-fcgi)\n" ],
        [ qr/^du /, "1000\t/etc/imscp\n1000\ttotal\n" ],
        [ qr/^df /, "     Avail\n10000000000\n" ]
    ];
    $context->{'database'} = bless {
        size   => 1000000,
        config => [ { name => 'DATABASE_REVISION', value => 288 }, { name => 'PORT_SSH', value => '22;tcp' } ],
        plugin => [
            plugin( 'SGW_Mcp', '0.1.0' ),
            plugin( 'SGW_PhpVersion', '0.10.0' ),
            plugin( 'Gone', '1.0', plugin_status => 'uninstalled' )
        ],
        php_version => [ qw/ ok disabled / ],
        map { $_ => [ 'ok' ] } qw/
            admin domain domain_aliasses subdomain subdomain_alias domain_dns ftp_users mail_users htaccess
            htaccess_groups htaccess_users server_ips ssl_certs
        /
    }, 'FakeDatabase';
    $context;
}

sub plugin
{
    my ( $name, $version, %columns ) = @_;
    +{
        plugin_name   => $name,
        plugin_info   => qq/{"name":"$name","require_api":"1.5.1","version":"$version"}/,
        plugin_config => '{}',
        plugin_status => 'enabled',
        plugin_error  => undef,
        %columns
    };
}

sub check
{
    my ( $context, %options ) = @_;
    FakeChecks->new( $context, checkout => $CHECKOUT )->run( %options );
}

# The server with a change has one problem, or warning, and it looks like $expected
sub finds
{
    my ( $kind, $name, $change, $expected ) = @_;
    my $context = server();
    $change->( $context, $context->{'root'} );
    my $found = check( $context );
    my $other = $kind eq 'problems' ? 'warnings' : 'problems';
    subtest $name => sub {
        is scalar @{ $found->{$kind} }, 1, 'is found once';
        like $found->{$kind}->[0] // '', $expected, 'and told';
        is_deeply $found->{$other}, [], "without $other";
    } or diag explain $found;
}

sub problem { finds( 'problems', @_ ) }
sub warns { finds( 'warnings', @_ ) }

sub passes
{
    my ( $name, $change ) = @_;
    my $context = server();
    $change->( $context, $context->{'root'} );
    is_deeply check( $context ), { problems => [], warnings => [] }, $name;
}

# Every path, with its inode, times and content
sub snapshot
{
    my ( $root ) = @_;
    my %files;
    find( { no_chdir => 1, wanted => sub {
        my $content = '';
        if ( -f $_ ) { open my $h, '<', $_ or die; local $/; $content = <$h> // '' }
        $files{$_} = join ' ', ( lstat $_ )[0 .. 7, 9, 10], $content;
    } }, $root );
    \%files;
}

problem( 'without systemd', sub { remove_tree( "$_[1]/run/systemd" ) }, qr/^systemd doesn't run/ );

{
    my $context = server();
    my $before = snapshot( $context->{'root'} );
    is_deeply check( $context ), { problems => [], warnings => [] }, 'a server without problems';
    is_deeply snapshot( $context->{'root'} ), $before, 'nothing is changed';
    my $du = join "\n", grep { /^du / } @{ $context->{'commands'} };
    like $du, qr{ \Q$context->{'root'}\E/var/www/imscp/gui( |$)}m, 'what is backed up is measured';
    like $du, qr{ \Q$context->{'root'}\E/etc/imscp( |$)}m, 'the configuration too';
    unlike $du, qr{/var/local/imscp}, 'not what is not there';
    unlike $du, qr{\*}, 'and wildcards are expanded';
}

my $dir = sub { my ( $path ) = @_; sub { make_path( "$_[1]$path" ) } };
my $file = sub { my ( $path, $text ) = @_; sub { spew( "$_[1]$path", $text // '' ) } };
my $answer = sub { my @answer = @_; sub { push @{ $_[0]->{'answers'} }, [ @answer ] } };
my $table = sub { my ( $name, @rows ) = @_; sub { $_[0]->{'database'}->{$name} = [ @rows ] } };
my $addPlugin = sub { my $plugin = plugin( @_ ); sub { push @{ $_[0]->{'database'}->{'plugin'} }, $plugin } };
my $os = sub { $file->( '/etc/os-release', "ID=$_[0]\nVERSION_ID=\"$_[1]\"\nPRETTY_NAME=\"$_[0] $_[1]\"\n" ) };

# 1. User and distribution
problem( 'another user', sub { $_[0]->{'notRoot'} = 1 }, qr/must run as root/ );
passes( 'Debian 13', $os->( 'debian', 13 ));
warns( "Debian $_", $os->( 'debian', $_ ), qr/^Debian $_ has reached its end of life and is not supported\. .*Bug reports are accepted on a best effort basis\. .*Debian 12 first/ )
    for 10, 11;
problem( "$_->[0] $_->[1]", $os->( @{ $_ } ), qr/runs $_->[0] $_->[1]\. .*Debian 10, 11, 12, 13/ )
    for [ 'debian', 9 ], [ 'debian', 14 ], [ 'ubuntu', '12' ], [ 'devuan', 12 ];
problem( 'an unknown distribution', sub { unlink "$_[1]/etc/os-release" }, qr/^Couldn't check the distribution: / );

# 2. Installations
problem( 'no old installation', sub { unlink "$_[1]/etc/imscp/imscp.conf" }, qr/isn't installed/ );
problem( 'ServerPlane', $file->( '/etc/serverplane/serverplane.conf' ), qr/installed on this server already/ );

# 3. Database revision
my $revision = sub { $table->( 'config', { name => 'DATABASE_REVISION', value => $_[0] } ) };
passes( 'revision 287', $revision->( 287 ));
problem( 'revision 286', $revision->( 286 ), qr/is 286, .* 287 or later/ );
problem( 'a later revision', $revision->( 9999 ), qr/is 9999, .* up to \d+\. Use a newer version/ );
problem( 'no revision', $table->( 'config' ), qr/^Couldn't check the database revision/ );
passes( 'the revision of this version', $revision->(
    FakeChecks->new( server(), checkout => $CHECKOUT )->_lastRevision()
));

# 4. Last installation, pending items and errors
problem( 'an unfinished installation', $file->( '/etc/imscp/imscpOld.conf' ), qr/didn't finish: \S+imscpOld\.conf/ );
for (
    [ 'domain', 'Domains' ], [ 'domain_aliasses', 'Domain aliases' ], [ 'subdomain', 'Subdomains' ],
    [ 'subdomain_alias', 'Subdomains of aliases' ], [ 'domain_dns', 'Custom DNS records' ], [ 'ftp_users', 'FTP users' ],
    [ 'mail_users', 'Mail accounts' ], [ 'htaccess', 'Protected areas' ], [ 'htaccess_groups', 'Groups of .*' ],
    [ 'htaccess_users', 'Users of .*' ], [ 'server_ips', 'IP addresses' ], [ 'admin', 'Users' ],
    [ 'ssl_certs', 'SSL certificates' ], [ 'php_version', 'Items of SGW_PhpVersion' ]
) {
    my ( $name, $title ) = @{ $_ };
    problem( "pending and failed items in $name", $table->( $name, 'ok', 'toadd', 'tochange', 'It went wrong' ),
        qr/^$title: 2 pending, 1 in error\./ );
}
passes( "'$_->[1]' in $_->[0]", $table->( @{ $_ } ))
    for [ 'domain', 'disabled' ], [ 'mail_users', 'ordered' ], [ 'domain_aliasses', 'ordered' ];
problem( "'ordered' elsewhere", $table->( 'domain', 'ordered' ), qr/1 in error/ );
problem( 'a table that is not there', sub { delete $_[0]->{'database'}->{'domain_dns'} },
    qr/^Couldn't check the state of the table domain_dns: Table/ );
problem( 'a pending plugin', $addPlugin->( 'SGW_GraphQL', '1.2.23', plugin_status => 'toupdate' ), qr{^Plugins: 1 pending\. See Settings / Plugins} );
problem( 'a failed plugin', $addPlugin->( 'SGW_GraphQL', '1.2.23', plugin_error => 'x' ), qr/^Plugins: 1 in error/ );
passes( 'a failed certificate request', sub {
    push @{ $_[0]->{'database'}->{'plugin'} }, plugin( 'SGW_LetsEncrypt', '2.2.2' );
    $_[0]->{'database'}->{'letsencrypt'} = [ 'error' ];
} );
passes( 'items of a disabled plugin, which nothing processes', sub {
    push @{ $_[0]->{'database'}->{'plugin'} }, plugin( 'SGW_PostfixAuth', '0.1.2', plugin_status => 'disabled' );
    $_[0]->{'database'}->{'postfix_auth'} = [ 'toadd' ];
} );

# As the debugger page does it. Its own list of tables must not get ahead of ours
{
    open my $h, '<', "$CHECKOUT/gui/public/admin/serverplane_debugger.php" or die $!;
    my $page = do { local $/; <$h> };
    my @columns = $page =~ /debugger_countRequests\('(\w+)', '(\w+)'\)/g;
    cmp_ok scalar @columns, '>=', 24, 'the debugger page has tables';
    my $context = server();
    my @queries;
    no warnings 'redefine';
    my $select = \&FakeDatabase::selectall_arrayref;
    local *FakeDatabase::selectall_arrayref = sub { push @queries, $_[1]; $select->( @_ ) };
    check( $context );
    while ( my ( $column, $name ) = splice @columns, 0, 2 ) {
        ok scalar( grep { /^SELECT $column, .* FROM $name\b/ } @queries ), "$name.$column is read";
    }
    my ( $pending ) = $page =~ /WHERE `\$statusField` IN \((.*?)\)/s;
    for my $status ( $pending =~ /'(\w+)'/g ) {
        $context = server();
        $context->{'database'}->{'domain'} = [ $status ];
        like check( $context )->{'problems'}->[0], qr/1 pending/, "$status is pending";
    }
}

# 5. Locks
for ( [ 'imscp', qr/^The engine is at work/ ], [ 'imscp-backup-all', qr/^imscp-backup-all is running/ ] ) {
    my ( $name, $expected ) = @{ $_ };
    my $other;
    problem( "the lock $name", sub {
        $other = ServerPlane::Migration::Context->new( root => $_[1] );
        $other->lock( "/var/lock/$name.lock" );
    }, $expected );
}
passes( 'no directory for locks', sub { remove_tree( "$_[1]/var/lock" ) } );

# 6. Database password
{
    my $context = server();
    $context->{'database'} = undef;
    my $found = check( $context );
    is scalar @{ $found->{'problems'} }, 1, 'no database connection is one problem';
    like $found->{'problems'}->[0], qr/Access denied\. Without the database, .* couldn't be checked/,
        'which says why, and what has not been checked';
}

# 7. Directories
my $mount = sub { $file->( '/proc/self/mountinfo', $MOUNTS . "30 22 $_[0]\n" ) };
problem( 'a mount at a directory', $mount->( '8:5 / /var/log/imscp rw - ext4 /dev/sdb1 rw' ),
    qr{^Something is mounted at /var/log/imscp, so /var/log/imscp can't be renamed.*/etc/fstab}s );
problem( 'a mount beneath one', $mount->( '8:5 / /var/www/imscp/my\040backups rw shared:3 - ext4 /dev/sdb1 rw' ),
    qr{mounted at /var/www/imscp/my backups, so /var/www/imscp can't} );
problem( 'a read-only filesystem', $mount->( '8:5 / /var/log ro,relatime - ext4 /dev/sdb1 rw' ),
    qr{^/var/log/imscp is on a filesystem that is mounted read-only, at /var/log} );
passes( 'a mount beside them', $mount->( '8:5 / /var/www rw - ext4 /dev/sdb1 rw' ));
problem( 'a file in place of a directory', sub {
    rmdir "$_[1]/var/log/imscp";
    spew( "$_[1]/var/log/imscp", '' );
}, qr{^/var/log/imscp is not a directory} );
problem( 'an immutable directory', sub { $_[0]->{'protected'} = '/var/log/imscp' },
    qr{^/var/log/imscp can't be renamed: it has the immutable} );
problem( 'an immutable directory above it', sub { $_[0]->{'protected'} = '/var/log' },
    qr{^/var/log/imscp can't be renamed: /var/log has the immutable} );
problem( 'no list of mounts', sub { unlink "$_[1]/proc/self/mountinfo" }, qr/^Couldn't check the directories/ );
passes( "an administrator's link to another disk", sub {
    rmdir "$_[1]/var/log/imscp";
    make_path( "$_[1]/srv/log" );
    symlink '../../srv/log', "$_[1]/var/log/imscp" or die $!;
    spew( "$_[1]/proc/self/mountinfo", $MOUNTS . "30 22 8:5 / /srv/log rw - ext4 /dev/sdb1 rw\n" );
} );
problem( 'a mount where a directory above is a link', sub {
    rmdir "$_[1]/var/log/imscp";
    rmdir "$_[1]/var/log" or die $!;
    make_path( "$_[1]/srv/log/imscp" );
    symlink '../srv/log', "$_[1]/var/log" or die $!;
    spew( "$_[1]/proc/self/mountinfo", $MOUNTS . "30 22 8:5 / /srv/log/imscp rw - ext4 /dev/sdb1 rw\n" );
}, qr{mounted at /srv/log/imscp, so /var/log/imscp can't be renamed} );
( my $overlay = $MOUNTS ) =~ s{ext4 /dev/sda1 rw\n}{overlay overlay rw,lowerdir=/a,upperdir=/b\n};
warns( 'an overlay filesystem', $file->( '/proc/self/mountinfo', $overlay ),
    qr{on an overlay filesystem.*\n/etc/imscp\n}s );
$overlay =~ s/rw,lowerdir/rw,redirect_dir=on,lowerdir/;
passes( 'one that can rename', $file->( '/proc/self/mountinfo', $overlay ));

# 8. New names
problem( 'the user', $answer->( qr/^getent passwd serverplane$/, 'serverplane:x:1' ), qr/a user 'serverplane' already/ );
problem( 'the group', $answer->( qr/^getent group serverplane$/, 'serverplane:x:1' ), qr/a group 'serverplane' already/ );
problem( 'no answer about users', $answer->( qr/^getent passwd/, [ '', 1 ] ), qr/^Couldn't check the new names/ );
problem( $_, $dir->( $_ ), qr/^\Q$_\E exists already/ )
    for qw{ /etc/serverplane /var/www/serverplane /etc/postfix/serverplane /etc/vsftpd/serverplane
        /usr/local/sbin/serverplane_panel };
problem( 'a dangling link', sub { symlink 'gone', "$_[1]/etc/serverplane" or die $! }, qr{^/etc/serverplane exists} );
problem( 'a service', $file->( '/etc/systemd/system/serverplane_panel.service' ), qr/a service serverplane_panel already/ );

# 9. Free space: 1.1 times of the program twice, the other files twice, the database,
# the release and the installer's copy of the old panel; and 500 MB
my $MB = 1024 * 1024;
my $space = sub {
    my ( $files, $database, $free ) = map { $_ * $MB } @_;
    sub {
        push @{ $_[0]->{'answers'} }, [ qr/^du /, [ "1\t/etc\n$files\ttotal\n", 1 ] ], [ qr/^df /, "Avail\n$free\n" ];
        $_[0]->{'database'}->{'size'} = $database;
    };
};
passes( 'just enough room', $space->( 100, 400, 1601 ));
problem( 'not enough room', $space->( 100, 400, 1599 ), qr{
    filesystem\ of\ /\S+:\ 160\d\ MB\ are\ needed\ for\ the\ backup\ in\ \S+/var/backups/serverplane-migration,
    \ a\ second\ copy\ of\ the\ program\ in\ \S+/var/www/imscp,\ .+\ /\S+/tmp,\ new\ packages\ in\ \S+/usr,\ and\ 1599\ MB\ are\ free
}x );
{
    my $context = server();
    $space->( 100, 400, 1 )->( $context );
    symlink '/dev/shm', "$context->{'root'}/tmp" or die $!;
    my @found = @{ check( $context )->{'problems'} };
    is scalar @found, 2, 'each filesystem is counted for itself';
    like $found[0], qr{^There is not enough room on the filesystem of \S+/tmp: 221 MB are needed for the installer's working directory}, 'such as that of /tmp';
}
problem( 'an unknown size', $answer->( qr/^du /, [ '', 1 ] ), qr/^Couldn't check the free space/ );
problem( 'unknown free space', $answer->( qr/^df /, '' ), qr/^Couldn't check the free space/ );

# The panel and the services: what has to work at the end has to work now
my $panel = sub { $answer->( qr/^wget /, [ '', 8, "http://x/:\n2027 ERROR $_[0].\n" ] ) };
my $site = sub { my ( $rules ) = @_; sub {
    spew( "$_[1]/etc/nginx/sites-available/00_master.conf", "server {\n    listen 1;\n$rules    location / {\n        x y;\n    }\n}\n" );
    $panel->( '403: Forbidden' )->( @_ );
} };
problem( 'a panel that does not answer', $panel->( '502: Bad Gateway' ), qr/^The panel's login page can't be fetched: ERROR 502: Bad Gateway\. .*neither the migration nor --rollback/ );
problem( 'a panel with a password', $panel->( '401: Unauthorized' ), qr/ERROR 401.*auth_basic/ );
problem( 'another start page', $answer->( qr/^wget /, 'It works' ), qr/not with its login page/ );
passes( 'rules for addresses in its server block', $site->( "    allow 192.0.2.1;\n    deny all;\n" ));
problem( 'rules in a location', $site->( "    location ~ php {\n        deny all;\n    }\n" ), qr/ERROR 403.*deny in a location/ );
problem( 'nginx with a fault', $answer->( qr/^nginx -t/, [ '', 1, "nginx: [emerg] unknown directive\n" ] ),
    qr/^nginx -t -q finds a fault in its configuration: nginx: \[emerg\] unknown directive\. Repair that first/ );

# A release that may be gone when it is needed
{
    my $checkout = File::Temp->newdir( DIR => '/tmp' );
    my $checks = sub { FakeChecks->new( server(), checkout => "$_[0]" ) };
    like $checks->( $checkout )->checkoutProblem(), qr{^This release of ServerPlane is in /tmp/.*such as /root}, 'a release in /tmp';
    is $checks->( $CHECKOUT )->checkoutProblem(), undef, 'one in another directory';
}

# Rows that belong to nobody
warns( 'a mailbox without a domain', sub { $_[0]->{'database'}->{'orphans'} = { mail_users => 2 } },
    qr/belong to no account or domain.*\nMail accounts: 2\. To see them: SELECT \* FROM mail_users WHERE NOT EXISTS \(/s );

# 10. Plugins
problem( 'an unknown plugin', $addPlugin->( 'Mine', '1.0', plugin_status => 'disabled' ),
    qr/^The plugin Mine has not been tested .*--allow-untested-plugins/ );
problem( 'an old version', $addPlugin->( 'SGW_GraphQL', '1.2.9' ), qr/^The plugin SGW_GraphQL 1\.2\.9 is older than 1\.2\.23/ );
problem( 'a version that is not known', $addPlugin->( 'SGW_GraphQL', '', plugin_info => '{}' ), qr/version of .* unknown/ );
{
    my $context = server();
    push @{ $context->{'database'}->{'plugin'} }, plugin( 'Mine', '1.0' ), plugin( 'SGW_GraphQL', '1.2.9' );
    my $found = check( $context, allowUntestedPlugins => 1 );
    is_deeply $found->{'problems'}, [], 'untested plugins are no problem when they are allowed';
    my $warnings = join "\n", @{ $found->{'warnings'} };
    like $warnings, qr/$_/, 'but a warning' for 'Mine has not been tested', 'GraphQL 1\.2\.9 is older',
        'Mine has pending items or errors couldn\'t be checked';
}
{
    my %tested;
    open my $h, '<', "$CHECKOUT/configs/migration/tested-plugins" or die $!;
    /^(\w+)\s+(\S+)$/ and $tested{$1} = $2 while <$h>;
    is join( ' ', sort keys %tested ),
        'SGW_ApacheCache SGW_DnsExternal SGW_GraphQL SGW_LetsEncrypt SGW_Mcp SGW_PhpVersion SGW_PostfixAuth',
        'the tested plugins';
}

# Waiting upgrades
problem( 'an upgrade', $answer->( qr/ dist-upgrade$/, "3 upgraded, 1 newly installed\n" ), qr/upgrades waiting, for this many packages: 3\./ );
problem( 'a list that can not be fetched', $answer->( qr/ update$/, [ '', 0, "W: Failed to fetch http://x  Unable\n" ] ),
    qr/^Couldn't check waiting upgrades: .*Failed to fetch/s );
problem( 'apt that fails', $answer->( qr/ update$/, [ '', 100, "E: no\n" ] ), qr/^Couldn't check waiting upgrades: .*E: no/s );
problem( 'output that is not known', $answer->( qr/ dist-upgrade$/, 'x' ), qr/^Couldn't check waiting upgrades/ );

# Packages that can't be downloaded
{
    my $fetch = sub { join '', ( map { "E: Failed to fetch $_  404  Not Found [IP: 192.0.2.1 443]\n" } @_ ), "E: Unable to fetch some archives\n" };
    my $sury = 'https://packages.sury.org/php/pool/main/p/php7.4/';
    problem( 'files that a repository has lost', $answer->( qr/ --download-only /, [ '', 100,
        $fetch->( map { "${sury}php7.4-${_}_7.4.33-1_amd64.deb" } qw/ cli fpm gd curl xml zip zip / )
    ] ), qr{from https://packages\.sury\.org/php: php7\.4-cli, php7\.4-curl, php7\.4-fpm, php7\.4-gd, php7\.4-xml and 1 more \(6 packages\)\. The first answer was: 404 Not Found\. .*newer} );
    problem( 'a password of a repository', $answer->( qr/ --download-only /, [ '', 100, $fetch->( 'http://me:secret@x.test/a/b_1.deb' ) ] ),
        qr{from http://x\.test/a: b \(1 package\)} );
    problem( 'packages that no repository has', $answer->( qr/ --download-only /, [ '', 100,
        "E: Unable to locate package one\nE: Package 'two' has no installation candidate\n"
    ] ), qr/no repository has them: one, two \(2 packages\)/ );
    problem( 'another fault of apt', $answer->( qr/ --download-only /, [ '', 100, "E: broken\n" ] ),
        qr/^Couldn't check whether the packages can be downloaded: E: broken$/ );
}

# Installed program
problem( "without $_", do { my $path = $_; sub { unlink "$_[1]$path" or die $! } },
    qr/isn't completely installed.*\n\Q$_\E$/s ) for '/var/www/imscp/gui/vendor/autoload.php',
    '/var/www/imscp/daemon/imscp_daemon', '/var/www/imscp/engine/imscp-rqst-mngr';
problem( 'an empty file', $file->( '/var/www/imscp/gui/public/index.php' ), qr{\n/var/www/imscp/gui/public/index\.php$} );

# Warnings
warns( 'customer backups', $file->( '/etc/imscp/imscp.conf', "BACKUP_DOMAINS = 0\nDATABASE_NAME = imscp\n" ), qr/BACKUP_DOMAINS is 0/ );
warns( 'PHP 7.3', $answer->( qr/_panel -v$/, "PHP 7.3.33 (fpm-fcgi)\n" ), qr/runs on PHP 7\.3.*does not bring back/ );
problem( 'an unknown PHP version', $answer->( qr/_panel -v$/, '' ), qr/^Couldn't check the panel's PHP version/ );
warns( 'a listener file', $file->( '/etc/imscp/listeners.d/20_x.pl', "'/var/www/imscp/gui'" ),
    qr{listener files contain old paths.*\n/etc/imscp/listeners\.d/20_x\.pl$}s );
warns( 'plugin settings', $addPlugin->( 'SGW_GraphQL', '1.2.23', plugin_config => '{"secret":"s3cret","a":"\/etc\/imscp\/x"}' ),
    qr/settings of these plugins contain old paths[^{]*\nSGW_GraphQL$/ );
warns( 'settings in the database', $table->( 'config',
    { name => 'DATABASE_REVISION', value => 288 }, { name => 'X', value => '/var/log/imscp' }
), qr/in the table config contain old paths.*\nX$/s );
passes( 'paths that only look old', $file->( '/etc/imscp/listeners.d/20_x.pl',
    "/var/www/virtual/imscp.example.com /etc/imscp-mine /srv/etc/imscp"
));

# After the migration, only that
{
    my $context = server();
    $dir->( '/etc/serverplane' )->( $context, $context->{'root'} );
    is_deeply [ FakeChecks->new( $context )->items() ], [], 'no pending work and no errors';
    $table->( 'domain', 'toadd', 'it broke' )->( $context );
    my @found = FakeChecks->new( $context )->items();
    is scalar @found, 1, 'the one table that has both';
    like $found[0], qr/^Domains: 1 pending, 1 in error\./, 'is told';
}

# Everything in one run
{
    my $context = server();
    my $root = $context->{'root'};
    $os->( 'debian', 9 )->( $context, $root );
    $dir->( '/etc/serverplane' )->( $context, $root );
    unlink "$root/var/www/imscp/gui/public/index.php";
    $revision->( 5 )->( $context );
    $table->( 'domain', 'toadd' )->( $context );
    $addPlugin->( 'Mine', '1' )->( $context );
    is scalar @{ check( $context )->{'problems'} }, 6, 'all problems are reported in one run';
}

done_testing();
