#!/usr/bin/perl

# The listener files in contrib/Listeners: each one is loaded as an installed
# file is, from listeners.d by the event manager, and its handlers are run with
# what the engine gives them: the templates that ServerPlane ships.
#
# A listener whose settings are empty is given values. Those that only work as
# root, or that call programs, are as far as this goes only loaded:
# System/10_system_mount_userwebdir.pl, Backup/10_backup_storage_outsourcing.pl.

use strict;
use warnings;
use Config;
use File::Find 'find';
use File::Path qw/ make_path remove_tree /;
use Test::More;
use ServerPlane::Dir;
use ServerPlane::EventManager;
use ServerPlane::File;
use ServerPlane::TemplateParser 'process';
use Servers::httpd;
use Servers::mta;
use Servers::named;
use Servers::po;
use ServerPlaneTest::Stub qw/ stub_config stub_method stub_singleton sandbox sandbox_path config_path repo_root debug_messages /;

my $root = repo_root() . '/contrib/Listeners';
my $confDir = sandbox() . '/etc/serverplane';
my $guiDir = sandbox() . '/gui';
make_path( "$confDir/listeners.d" );
my $config = stub_config(
    CONF_DIR                     => $confDir,
    GUI_ROOT_DIR                 => $guiDir,
    HTTPD_SERVER                 => 'apache_php_fpm',
    PANEL_SSL_ENABLED            => 'yes',
    BASE_SERVER_VHOST            => 'panel.example.test',
    BASE_SERVER_VHOST_HTTPS_PORT => 8443,
    ROOT_USER                    => 'root',
    SQL_ADMIN_TOOL_PACKAGES      => 'PhpMyAdmin',
    WEB_MAIL_CLIENT_PACKAGES     => 'Roundcube,RainLoop',
    WEB_FTP_CLIENT_PACKAGES      => 'MonstaFTP'
);

sub spew { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} $_[1]; close $fh }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; <$fh> }

my @files;
find( sub { push @files, $File::Find::name =~ s%^\Q$root\E/%%r if /\.pl\z/ }, $root );
@files = sort @files;
cmp_ok( scalar @files, '>', 30, 'there are listener files' );

# Everything that the engine and its installer can trigger, and one event of the
# Roundcube package, which is in a repository of its own
my %events = ( beforeUpdateRoundCubeMailHostEntries => 1 );
find( sub {
    return unless -f && ( /\.p[lm]\z/ || $File::Find::dir =~ m%/engine/setup\z% );
    my $code = slurp( $_ );
    $events{$1} = 1 while $code =~ /trigger\(\s*'(\w+)'/g;
}, map { repo_root() . "/$_" } qw/ engine autoinstaller / );

# Source of a listener file, with its settings changed
sub source
{
    my ( $file, %settings ) = @_;

    my $code = slurp( "$root/$file" );
    for my $name ( keys %settings ) {
        $code =~ s/^(my \Q$name\E\s*=\s*).*?;$/$1$settings{$name};/ms or die "$file has no $name setting\n";
    }
    $code;
}

# An event manager with only this listener file
my $loaded = 0;
sub listener
{
    my ( $file, %settings ) = @_;

    unlink glob "$confDir/listeners.d/*.pl";
    # require() loads a path once
    my $installed = sprintf( '%s/listeners.d/%03d_%s', $confDir, ++$loaded, $file =~ s%.*/%%r );
    spew( $installed, source( $file, %settings ) );

    no warnings 'once';
    undef $ServerPlane::EventManager::_instance;
    ServerPlane::EventManager->getInstance();
}

# Runs the handlers, and fails the test for errors as well as for a result
sub fires
{
    my ( $events, $name, @params ) = @_;

    debug_messages();
    my $rs = eval { $events->trigger( $name, @params ) };
    my $died = $@;
    my @errors = debug_messages();
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    ok( !$died && defined $rs && $rs eq '0' && !@errors, "  $name runs" )
        or diag( 'result: ', $rs // 'undef', "\n$died", @errors );
}

subtest 'all of them' => sub {
    my $engine = repo_root() . '/engine';
    for my $file ( @files ) {
        # On its own: a module that it forgets to load isn't there by chance
        my $log = sandbox() . '/load.log';
        unlink glob "$confDir/listeners.d/*.pl";
        spew( "$confDir/listeners.d/listener.pl", slurp( "$root/$file" ) );
        my $pid = fork() // die $!;
        unless ( $pid ) {
            open STDOUT, '>', $log;
            open STDERR, '>&', \*STDOUT;
            exec $Config{'perlpath'}, "-I$engine/PerlLib", "-I$engine/PerlVendor", '-e', <<'CODE', $confDir or die $!;
%::serverplaneConfig = ( CONF_DIR => $ARGV[0] );
require ServerPlane::EventManager;
ServerPlane::EventManager->getInstance();
$::execmode = 'setup';
CODE
        }
        waitpid $pid, 0;
        ok( $? == 0 && !-s $log, "$file is loaded" ) or diag( slurp( $log ) );

        my $code = slurp( "$root/$file" ) =~ s/^\s*#.*$//mgr =~ s/^<\?php\n.*?^EOF\n//msr;
        my %used = map { $_ => 1 } $code =~ /^\s*(?:use|require)\s+([\w:]+)/mg;
        my %called = map { $_ => 1 } $code =~ /\b((?:ServerPlane|Servers)(?:::\w+)+)->/g;
        is_deeply( [ grep { !$used{$_} } sort keys %called ], [], '  it loads the modules that it uses' );

        is_deeply(
            [ $code =~ /((?:File|Dir)->new\(\s*+(?!(?:file|dir)name\s*=>)\S+)/g ], [],
            '  it names the arguments of File and Dir'
        );

        my @registered = $code =~ /->register(?:One)?\(\s*'(\w+)'/g;
        ok( scalar @registered, '  it listens to something' );
        is_deeply( [ grep { !$events{$_} } @registered ], [], '  that is triggered' );
    }
};

#
## Dovecot, by the configuration language of both generations
#

my $dovecotDir = sandbox_path( '/etc/dovecot/serverplane.d/x' ) =~ s%/serverplane\.d/x\z%%r;
my $po = stub_method( 'Servers::po', 'factory', sub { {
    config => { DOVECOT_CONF_DIR => $dovecotDir },
    mta    => { config => { MTA_MAILBOX_GID_NAME => 'mail' } }
} } );
# Files that only root can read are left out by Dovecot's deliver, without a word
my %owner;
my $owner = stub_method( 'ServerPlane::File', 'owner', sub { $owner{ $_[0]->{'filename'} } = "$_[1]:$_[2]"; 0 } );

for (
    [ '2.3', repo_root() . '/configs/debian/default/dovecot/dovecot.conf' ],
    [ '2.4', repo_root() . '/configs/debian/trixie/dovecot/dovecot.conf' ]
) {
    my ( $version, $path ) = @{ $_ };
    my $new = $version eq '2.4';
    my $template = slurp( $path ) . "\nssl = yes\n";

    subtest "Dovecot $version" => sub {
        my $conf = $template;
        my $events = listener( 'Dovecot/10_dovecot_compress.pl' );
        fires( $events, 'beforePoBuildConf', \$conf, 'dovecot.conf' );
        if ( $new ) {
            like( $conf, qr/^mail_plugins \{\n    mail_compress = yes\n/m, '  compress: the plugin is enabled' );
            like( $conf, qr/^mail_compress_write_method = gz\ncompress_gz_level = 6\n/m, '  with its settings' );
            unlike( $conf, qr/zlib/, '  which are not those of 2.3' );
        } else {
            like( $conf, qr/^mail_plugins = .* zlib$/m, '  compress: the plugin is enabled' );
            like( $conf, qr/^plugin \{.*^    zlib_save = gz\n    zlib_save_level = 6\n.*?^\}/ms, '  with its settings' );
        }

        $conf = $template;
        $events = listener( 'Dovecot/30_dovecot_namespace.pl' );
        fires( $events, 'beforePoBuildConf', \$conf, 'dovecot.conf' );
        like( $conf, qr/^namespace inbox \{\n\s+separator = \/\n\s+prefix = \n.*?^\}\n\n# BEGIN[^\n]+\nnamespace compat \{\n/ms, '  namespace: the compatible one is there' );

        $conf = $template;
        $events = listener( 'Dovecot/40_dovecot_pfs.pl' );
        fires( $events, 'beforePoBuildConf', \$conf, 'dovecot.conf' );
        my $written = "$dovecotDir/serverplane.d/40-dovecot-pfs.conf";
        like( -f $written ? slurp( $written ) : '', $new
            ? qr/^login_log_format_elements = user=<%\{user\}> .* %\{ssl_security\} session=<%\{session\}>$/m
            : qr/^login_log_format_elements = user=<%u> .* %k session=<%\{session\}>$/m,
            '  pfs: the log format is written'
        );
        is( $owner{$written}, 'root:mail', '  and can be read by the mailbox user' );
        unlink $written;

        $conf = $template;
        $events = listener( 'Dovecot/50_dovecot_plaintext.pl' );
        fires( $events, 'afterPoBuildConf', \$conf, 'dovecot.conf' );
        like( $conf, $new ? qr/^auth_allow_cleartext = no$/m : qr/^disable_plaintext_auth = yes$/m, '  plaintext: it is not allowed' );
        ( $conf = $template ) =~ s/^ssl = yes$/ssl = no/m;
        my $before = $conf;
        fires( $events, 'afterPoBuildConf', \$conf, 'dovecot.conf' );
        is( $conf, $before, '  unless there is no SSL' );

        $conf = $template;
        $events = listener( 'Dovecot/60_dovecot_service_login.pl' );
        fires( $events, 'beforePoBuildConf', \$conf, 'dovecot.conf' );
        $written = "$dovecotDir/serverplane.d/60-dovecot-service-login.conf";
        my $services = -f $written ? slurp( $written ) : '';
        my ( $address, $count ) = $new
            ? ( 'listen = * ::', 'service_restart_request_count = unlimited' ) : ( 'address = * ::', 'service_count = 0' );
        is( scalar( () = $services =~ /^        \Q$address\E$/mg ), 4, '  service login: each listener has its address' );
        is( scalar( () = $services =~ /^    \Q$count\E$/mg ), 2, '  and each service its number of connections' );
        is( $owner{$written}, 'root:mail', '  and can be read by the mailbox user' );
        unlink $written;
    };
}

#
## Bind
#

subtest 'Named' => sub {
    my $named = stub_method( 'Servers::named', 'factory', sub {
        { config => { BIND_OPTIONS_CONF_FILE => '/etc/bind/named.conf.options' } }
    } );
    my $options = slurp( config_path( 'bind/named.conf.options' ) );

    my $conf = $options;
    fires( listener( 'Named/10_named_localnets.pl' ), 'afterNamedBuildConf', \$conf, 'named.conf.options' );
    like( $conf, qr/^\s+allow-$_ \{ localnets; \};$/m, "  localnets: $_" ) for qw/ recursion query-cache transfer /;

    $conf = $options;
    fires( listener( 'Named/10_named_rrl.pl' ), 'afterNamedBuildConf', \$conf, 'named.conf.options' );
    like( $conf, qr/rate-limit \{\s+responses-per-second 10;\s+\};/, '  rrl: the limit is there' );

    my $zone = slurp( config_path( 'bind/parts/db.tpl' ) );
    my $servers = "( [ 'ns1.example.test', '192.0.2.1' ], [ 'ns2.example.net', '2001:db8::2' ] )";
    my $events = listener( 'Named/10_named_global_ns.pl', '$ZONE_NAME' => "'example.test'", '@NAME_SERVERS' => $servers );
    my $db = $zone;
    fires( $events, 'beforeNamedAddDmnDb', \$db, { DOMAIN_NAME => 'example.test' } );
    like( $db, qr/SOA\tns1\.example\.test\. hostmaster\.example\.test\. \(/, '  global ns: the SOA record' );
    like( $db, qr/^\@\t+IN\tNS\tns1\.example\.test\.\n\@\t+IN\tNS\tns2\.example\.net\.\n/m, '  the NS records' );
    like( $db, qr/^ns1\.example\.test\.\tIN\tA\t192\.0\.2\.1\nns2\.example\.net\.\tIN\tAAAA\t2001:db8::2\n/m, '  and the glue' );
    $db = $zone;
    fires( $events, 'beforeNamedAddDmnDb', \$db, { DOMAIN_NAME => 'other.test' } );
    unlike( $db, qr/192\.0\.2\.1/, '  which the other zones do not have' );

    # Public addresses: those for documentation are not among the allowed types
    my $extra = "( 'IP1', '203.0.114.9', '2a00:1450::9' )";
    my $sub = "; subdomain [sub.example.test] records BEGIN\n\$ORIGIN sub.example.test.\n"
        . "; subdomain [sub.example.test] records ENDING\n";
    for ( [ 'as shipped' ], [ 'with addresses', '@ADDITIONAL_IPS' => $extra ] ) {
        my ( $name, @settings ) = @{ $_ };
        $events = listener( 'Named/20_named_dualstack.pl', @settings );
        ( $db = $zone ) =~ s/\{DOMAIN_NAME\}/example.test/g;
        fires( $events, 'afterNamedAddDmnDb', \$db, { DOMAIN_NAME => 'domain1.tld' } );
        my $subDb = $sub;
        fires( $events, 'afterNamedAddSub', \$subDb, { DOMAIN_NAME => 'sub.example.test' } );
        if ( @settings ) {
            like( $db, qr/^mail\tIN\tA\t203\.0\.114\.9\n.*^mail\tIN\tAAAA\t2a00:1450::9\n.*^; subdomain records BEGIN$/ms, "  dualstack $name: the domain has them" );
            like( $subDb, qr/^\$ORIGIN .*^mail\tIN\tA\t203\.0\.114\.9\n.*^; subdomain \[sub\.example\.test\] records ENDING$/ms, '  and the subdomain' );
        } else {
            unlike( $db . $subDb, qr/dualstack/, "  dualstack $name: what is no address is ignored" );
        }
    }

    remove_tree( $guiDir );
    make_path( "$guiDir/public" );
    my $owner = stub_method( 'ServerPlane::File', 'owner', sub { 0 } );
    my $make = stub_method( 'ServerPlane::Dir', 'make', sub { mkdir $_[0]->{'dirname'} or die $!; 0 } );
    $events = listener(
        'Named/10_named_slave_provisioning.pl', '$AUTH_USER' => "'slave'", '$AUTH_PASSWD' => "'secret'"
    );
    fires( $events, 'afterFrontEndInstall' );
    like( slurp( "$guiDir/public/provisioning/.htpasswd" ), qr/^slave:\$apr1\$/, '  provisioning: the password file' );
    like( slurp( "$guiDir/public/provisioning/slave_provisioning.php" ), qr/^<\?php$/m, '  and the script' );
    my $site = slurp( config_path( 'frontend/00_master_ssl.nginx' ) );
    fires( $events, 'afterFrontEndBuildConfFile', \$site, '00_master_ssl.nginx', {}, {} );
    like( $site, qr%# SECTION custom BEGIN\.\n\s+location \^~ /provisioning/ \{%, '  and its location' );
};

#
## The web servers, PHP and the panel
#

subtest 'Nginx, FrontEnd, PhpMyAdmin and Roundcube' => sub {
    my $site = slurp( config_path( 'frontend/00_master_ssl.nginx' ) );
    fires( listener( 'Nginx/10_nginx_hsts.pl' ), 'afterFrontEndBuildConfFile', \$site, '00_master_ssl.nginx', {}, {} );
    like( $site, qr/# SECTION custom BEGIN\.\n\s+add_header Strict-Transport-Security "max-age=31536000";\n\s+# SECTION custom END\./, '  hsts: the header' );

    my $theme = sandbox() . '/theme';
    make_path( "$theme/shared", "$guiDir/themes/default" );
    spew( "$theme/shared/a.tpl", 'mine' );
    my $events = listener( 'FrontEnd/10_frontend_templates_override.pl' );
    fires( $events, 'afterSetupInstallFiles', '' );
    $events = listener( 'FrontEnd/10_frontend_templates_override.pl', '$CUSTOM_THEME_PATH' => "'$theme'" );
    fires( $events, 'afterSetupInstallFiles', '' );
    is( -f "$guiDir/themes/default/shared/a.tpl" && slurp( "$guiDir/themes/default/shared/a.tpl" ), 'mine', '  the template is copied' );

    my $own = sandbox() . '/config.inc.php';
    spew( $own, 'mine' );
    $events = listener( 'PhpMyAdmin/10_phpmyadmin_conffile.pl', '$CONFIG_TPL_FILE_PATH' => "'$own'" );
    # As the package triggers it
    my ( $tplName ) = slurp( repo_root() . '/gui/composer-packages/phpmyadmin/src/Handler.pm' )
        =~ /'onLoadTemplate',\s+'phpmyadmin',\s+'([^']+)'/;
    my $tpl;
    fires( $events, 'onLoadTemplate', 'phpmyadmin', $tplName, \$tpl, {} );
    is( $tpl, 'mine', '  the template is ours' );

    # As the package links it
    my $roundcube = "$guiDir/vendor/roundcubemail/config";
    make_path( $roundcube, "$guiDir/vendor/roundcubemail/public_html", "$guiDir/public/tools" );
    symlink '../../vendor/roundcubemail/public_html', "$guiDir/public/tools/roundcube" or die $!;
    spew( "$roundcube/config.inc.php", "\$config['default_host'] = 'localhost';\n\$config['smtp_server'] = 'localhost';\n" );
    $events = listener( 'Roundcube/10_roundcube_tls.pl' );
    fires( $events, 'afterSetupTasks' );
    is( scalar( () = slurp( "$roundcube/config.inc.php" ) =~ m%= 'tls://panel\.example\.test';%g ), 2, '  both hosts are' );
    my $hostname = 'localhost';
    fires( $events, 'beforeUpdateRoundCubeMailHostEntries', \$hostname );
    is( $hostname, 'panel.example.test', '  and that of the users' );
};

subtest 'Apache2 and PHP' => sub {
    my @ips = ( '192.0.2.1' );
    fires( listener( 'Apache2/10_apache2_dualstack.pl' ), 'onAddHttpdVhostIps', { DOMAIN_NAME => 'domain1.tld' }, \@ips );
    is_deeply( \@ips, [ '192.0.2.1', ( 'IP1', 'IP2' ) x 2 ], '  dualstack: the addresses are added' );

    {
        package StubHttpd;
        sub new { bless { data => { SERVER_ALIASES => 'www.example1.com' } }, $_[0] }
        sub getData { $_[0]->{'data'} }
        sub setData { @{ $_[0]->{'data'} }{ keys %{ $_[1] } } = values %{ $_[1] }; 0 }
    }
    my $httpd = StubHttpd->new();
    my $factory = stub_method( 'Servers::httpd', 'factory', sub { $httpd } );
    my $vhost = slurp( config_path( 'apache/parts/domain.tpl' ) );
    my $events = listener( 'Apache2/20_apache2_serveralias_override.pl' );
    fires( $events, 'beforeHttpdBuildConfFile', \my $unused, 'domain.tpl', { DOMAIN_NAME => $_ }, {} ) for qw/ example1.com other.com /;
    is( $httpd->getData()->{'SERVER_ALIASES'}, 'www.example1.com example1.in example1.br', '  aliases: they are added' );

    for my $file ( 'Apache2/30_apache2_tools_proxy.pl', 'Apache2/40_apache2_security_headers.pl' ) {
        $events = listener( $file );
        for ( [ 'domain', 1 ], [ 'domain', 0 ], [ 'domain_ssl', 1 ] ) {
            my $conf = $vhost;
            fires( $events, 'beforeHttpdBuildConf', \$conf, 'domain.tpl', { DOMAIN_NAME => 'a.test', VHOST_TYPE => $_->[0], SSL_SUPPORT => $_->[1] } );
            like( $conf, qr/# SECTION addons BEGIN\.\n(?!    # SECTION addons END\.)/, "  $file adds to $_->[0]" );
        }
    }

    # The tools are where the packages put them: gui/composer-packages, and the
    # packages imscp/roundcube and imscp/rainloop # old name
    for (
        [ 'Roundcube,RainLoop', '/webmail/ /roundcube/' ], [ 'RainLoop', '/webmail/ /rainloop/' ], [ 'No' ]
    ) {
        my ( $webmails, @webmail ) = @{ $_ };
        local $::serverplaneConfig{'WEB_MAIL_CLIENT_PACKAGES'} = $webmails;
        my $conf = $vhost;
        fires(
            listener( 'Apache2/30_apache2_tools_proxy.pl' ), 'beforeHttpdBuildConf', \$conf, 'domain.tpl',
            { DOMAIN_NAME => 'a.test', VHOST_TYPE => 'domain', SSL_SUPPORT => 0 }
        );
        my @expected = ( '/ftp/ /monstaftp/', '/pma/ /phpmyadmin/', @webmail );
        is_deeply(
            [ map { s%https://panel\.example\.test:8443%%r } $conf =~ /^    ProxyPass (\S+ \S+) /mg ], \@expected,
            "  tools proxy: the paths, with the webmails $webmails"
        );
        is_deeply(
            [ $conf =~ /^    ProxyPassReverseCookiePath (.+)$/mg ], [ map { join ' ', reverse split / / } @expected ],
            '  and the cookies'
        );
    }

    my $pool = slurp( config_path( 'php/fpm/pool.conf' ) );
    for my $file ( 'PHP/10_php_confoptions_override.pl', 'PHP/10_phpfpm_settings_override.pl' ) {
        $events = listener( $file );
        for my $domain ( 'a.test', 'test.domain.tld' ) {
            my $conf = $pool;
            fires( $events, 'beforeHttpdBuildConfFile', \$conf, 'pool.conf', { DOMAIN_NAME => $domain }, {} );
            if ( $file =~ /confoptions/ ) {
                like( $conf, qr/^php_admin_value\[<option_name1>\] = <option_value1>$/m, '  the option is added' );
            } else {
                my $own = $domain ne 'a.test';
                is_deeply(
                    { $conf =~ /^(pm(?:\.\w+)?) = (.*)$/mg },
                    {
                        pm                        => $own ? 'dynamic' : 'ondemand',
                        'pm.max_children'         => $own ? 10 : 6,
                        'pm.start_servers'        => $own ? 2 : 1,
                        'pm.min_spare_servers'    => 1,
                        'pm.max_spare_servers'    => $own ? 4 : 2,
                        'pm.process_idle_timeout' => '60s',
                        'pm.max_requests'         => 1000
                    },
                    '  each setting is replaced'
                );
            }
        }
    }
};

#
## The rest
#

subtest 'ProFTPd' => sub {
    my $template = slurp( config_path( 'proftpd/proftpd.conf' ) ) . "  TLSRequired              off\n";
    my $conf = $template;
    fires( listener( 'ProFTPd/10_proftpd_auth_unix.pl' ), 'afterFtpdBuildConf', \$conf, 'proftpd.conf' );
    like( $conf, qr/^\s+AuthOrder\s+mod_sql\.c mod_auth_unix\.c$/m, '  auth unix: the order' );
    $conf = $template;
    fires( listener( 'ProFTPd/10_proftpd_tls.pl' ), 'afterFtpdBuildConf', \$conf, 'proftpd.conf' );
    like( $conf, qr/^\s+TLSRequired\s+on$/m, '  tls: it is required' );
    $conf = $template;
    fires( listener( 'ProFTPd/10_proftpd_serverident.pl' ), 'beforeFtpdBuildConf', \$conf, 'proftpd.conf' );
    like( $conf, qr/^\s+ServerIdent\s+on "ServerPlane FTP server\."$/m, '  serverident: the message' );
};

subtest 'Postfix' => sub {
    {
        package StubMta;
        sub new { bless { config => { MTA_TRANSPORT_HASH => '/maps/transport' }, maps => [], params => {} }, $_[0] }
        sub addMapEntry { my ( $self, $path, $entry ) = @_; defined $path or die; push @{ $self->{'maps'} }, $entry // $path; 0 }
        sub postconf
        {
            my ( $self, %params ) = @_;
            %params or die "Missing parameters\n";
            ref $_->{'values'} eq 'ARRAY' or die "no values\n" for values %params;
            $self->{'params'}->{$_} = join ' ', @{ $params{$_}->{'values'} } for keys %params;
            0;
        }
    }
    my $mta;
    my $factory = stub_method( 'Servers::mta', 'factory', sub { $mta } );
    my $run = sub {
        my ( $file, $event, @params ) = @_;
        $mta = StubMta->new();
        fires( listener( "Postfix/$file" ), $event, @params );
        $mta;
    };

    my $events = listener( 'Postfix/10_postfix_smarthost.pl' );
    my ( $packages, $unwanted ) = ( [ 'postfix' ], [ 'libsasl2-modules', 'vsftpd' ] );
    fires( $events, 'beforeInstallPackages', $packages, [] );
    fires( $events, 'beforeUninstallPackages', $unwanted );
    is_deeply( [ $packages, $unwanted ], [ [ 'postfix', 'libsasl2-modules' ], [ 'vsftpd' ] ], '  smarthost: its package' );
    $run->( '10_postfix_smarthost.pl', 'afterMtaBuildConf' );
    is( $mta->{'params'}->{'relayhost'}, '[smtp.host.tld]:587', '  and its relay' );

    $run->( '10_postfix_transport_table.pl', 'afterCreatePostfixMaps', [] );
    is( scalar @{ $mta->{'maps'} }, 2, '  transport table: the entries' );

    $run->( '10_postfix_tuning.pl', 'afterMtaBuildConf' );
    is( $mta->{'params'}->{'inet_protocols'}, 'ipv4 ipv6', '  tuning: main.cf' );
    my $master = slurp( config_path( 'postfix/master.cf' ) );
    my $conf = $master;
    $run->( '10_postfix_tuning.pl', 'afterMtaBuildMasterCfFile', \$conf, 'master.cf' );
    like( $conf, qr/^125\s+inet .* smtpd\n\z/m, '  and master.cf' );

    for (
        [ '20_postfix_policy_whitelist.pl', 'smtpd_recipient_restrictions', 2 ],
        [ '30_postfix_bcc_maps.pl', 'sender_bcc_maps', 2 ],
        [ '40_postfix_sender_canonical.pl', 'sender_canonical_maps', 1 ],
        [ '50_postfix_sender_generic.pl', 'smtp_generic_maps', 1 ]
    ) {
        my ( $file, $param, $maps ) = @{ $_ };
        $run->( $file, 'afterMtaBuildConf' );
        like( $mta->{'params'}->{$param}, qr/hash:/, "  $file sets $param" );
        is( scalar @{ $mta->{'maps'} }, $maps, '  and makes its maps' );
    }

    # It looks for the files in /etc/postfix
    fires( listener( 'Postfix/60_postfix_pfs.pl' ), 'afterMtaBuildConf' );

    $conf = $master;
    $run->( '70_postfix_submission_tls.pl', 'afterMtaBuildMasterCfFile', \$conf, 'master.cf' );
    like( $conf, qr/^submission inet [^\n]+\n -o smtpd_tls_security_level=encrypt\n/m, '  submission tls: master.cf' );
    $run->( '70_postfix_submission_tls.pl', 'afterMtaBuildConf' );
    is( $mta->{'params'}->{'smtpd_tls_mandatory_protocols'}, '!SSLv2 !SSLv3', '  and main.cf' );
};

subtest 'Packages and System' => sub {
    my $path;
    fires( listener( 'Packages/10_packages_override.pl' ), 'onLoadPackagesFile', \$path );
    is( $path, undef, '  packages: nothing as shipped' );
    fires( listener( 'Packages/10_packages_override.pl', '$DISTRO_PACKAGES_FILE' => "'/root/p.xml'" ), 'onLoadPackagesFile', \$path );
    is( $path, '/root/p.xml', '  and the file that is set' );

    my $hosts = sandbox() . '/hosts';
    spew( $hosts, "127.0.0.1\tlocalhost\n" );
    fires( listener( 'System/10_system_hosts.pl', '$HOST_FILE_PATH' => "'$hosts'" ), 'afterSetupServerHostname' );
    like( slurp( $hosts ), qr/^127\.0\.0\.1\tlocalhost\n192\.168\.1\.10\tfoo\.mydomain\.org\tfoo\n/, '  hosts: the entries' );
};

undef $ServerPlane::EventManager::_instance;
# Or the servers restart their services as the test ends
$::execmode = 'setup';
done_testing();
