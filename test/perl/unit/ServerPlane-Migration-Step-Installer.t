#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Installer. What it puts back is in
# ServerPlane-Migration-Restore.t and ServerPlane-Migration-Database.t.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Installer.t

use strict;
use warnings;
use FindBin;
use JSON::PP;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Config;
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ expand load save saved survey /;
use ServerPlane::Migration;
use ServerPlane::Migration::Step::Installer;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Installer';
my $GUARD = '/etc/nginx/conf.d/00_serverplane_migration.conf';
my $UNITS = '/etc/systemd/system';

my $CRON = <<'EOT';
PATH=/usr/bin:/bin

0,30 * * * * root perl /var/www/imscp/engine/traffic/imscp-srv-traff > /var/log/imscp/imscp-srv-traff.log 2>&1
# imscp [Package::Known] entry BEGIN
@weekly root old
# imscp [Package::Known] entry ENDING

# imscp [Plugin::Local] entry BEGIN
15 3 * * * root /usr/bin/plugin
# imscp [Plugin::Local] entry ENDING

# mine
MAILTO=me@example.com
17 4 * * * root /usr/bin/true
EOT
my $TEMPLATE = "PATH=/usr/bin:/bin\n\n0,30 * * * * root perl {TRAFF_ROOT_DIR}/imscp-srv-traff > {LOG_DIR}/imscp-srv-traff.log 2>&1\n";
my $NEW_CRON = "PATH=/usr/bin:/bin\n\n0,30 * * * * root perl /var/www/serverplane/engine/traffic/serverplane-srv-traff\n"
    . "# serverplane [Package::Known] entry BEGIN\n\@weekly root new\n# serverplane [Package::Known] entry ENDING\n";

no warnings qw/ redefine once /;
my @database;
*ServerPlane::Migration::Database::rememberUsers = sub {};
*ServerPlane::Migration::Database::rememberNames = sub { push @database, 'names' };
*ServerPlane::Migration::Database::restore = sub { push @database, 'restored' };
# It takes too long to do that a hundred times
*ServerPlane::Migration::Interim::_keepProgram = sub {};
*ServerPlane::Migration::Step::Installer::_checkout = sub { '/' };

# After the step Cache
sub old
{
    my $s = server(
        '/etc/group'                        => "serverplane:x:1000:\n",
        '/etc/serverplane/serverplane.conf' => "CONF_DIR = /etc/serverplane\n",
        '/etc/serverplane/imscp.conf'       => { link => 'serverplane.conf' },
        '/etc/serverplane/bind/bind.data'   => "A = converted\n",
        '/etc/imscp'                        => { link => 'serverplane' },
        '/var/www/serverplane/gui/index.php' => 'old',
        '/var/www/serverplane/gui/plugins/p' => 'plugin',
        '/var/www/imscp'                    => { link => 'serverplane' },
        '/etc/nginx/imscp_pma.conf'         => 'pma',
        $GUARD                              => 'closed',
        '/etc/cron.d'                       => undef,
        '/usr/local/lib'                    => undef,
        '/usr/local/sbin'                   => undef
    );
    spew( saved( $s, $_->[0] ), $_->[1], 0644 ) for
        [ '/etc/imscp/cron/imscp', $TEMPLATE ], [ '/etc/imscp/imscp.conf', "CONF_DIR = /etc/imscp\n" ],
        [ '/etc/imscp/bind/bind.data', "A = old\n" ], [ '/var/www/imscp/gui/index.php', 'old' ],
        [ '/var/www/imscp/gui/plugins/p', 'plugin' ], [ '/etc/nginx/imscp_pma.conf', 'pma' ];
    my %before = map { $_ => survey( saved( $s, $_ )) } '/etc/imscp', '/etc/nginx', '/var/www/imscp/gui';
    $before{'/etc/nginx'}->{$_} = survey( $s->path( '/etc/nginx' ))->{$_} for '', '/conf.d', '/conf.d/00_serverplane_migration.conf';
    $before{'/etc/cron.d'} = survey( $s->path( '/etc/cron.d' ));
    spew( saved( $s, $GUARD ), 'closed', 0644 );
    spew( $s->backup( 'before.json' ), encode_json( \%before ));
    spew( $s->backup( 'active.json' ), encode_json( [ qw/ apache2 mariadb php7.4-fpm ssh / ] ));
    spew( $s->backup( 'cron' ), $CRON );
    $s->{'active'} = { map { $_ => 1 } qw/ nginx apache2 mariadb ssh / };
    $s->{'answers'}->{'//serverplane-autoinstall'} = \&install;
    $s;
}

sub install
{
    my ( $s ) = @_;
    spew( $s->path( '/var/www/serverplane/gui/index.php' ), 'new' );
    spew( $s->path( '/etc/serverplane/serverplane.conf' ), "CONF_DIR = /etc/serverplane\nNEW = 1\n" );
    spew( $s->path( '/etc/cron.d/serverplane' ), $NEW_CRON );
    spew( $s->path( '/etc/nginx/serverplane_pma.conf' ), 'pma' );
    spew( $s->path( '/usr/local/sbin/serverplane_panel' ), 'php' );
    $s->{'active'}->{$_} = 1 for qw/ serverplane_panel serverplane_daemon serverplane_mountall /;
    0;
}

# Undoing it gives the state before the step Configuration, which undoes the rest
my $VIEW = qr{^/etc/(?:serverplane|nginx/imscp_pma\.conf)};

subtest 'interruptions' => sub { survives( $STEP, \&old, $VIEW ); };

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    is_deeply [ $s->ran( qr/autoinstall/ ) ], [ '//serverplane-autoinstall --noprompt --verbose --debug' ], 'the installer is run';
    my $cron = slurp( $s->path( '/etc/cron.d/serverplane' ));
    is index( $cron, $NEW_CRON ), 0, 'the cron file of the installer';
    is substr( $cron, length $NEW_CRON ), <<'EOT', "and the entries that aren't the old version's";

# serverplane [Plugin::Local] entry BEGIN
15 3 * * * root /usr/bin/plugin
# serverplane [Plugin::Local] entry ENDING

# mine
MAILTO=me@example.com
17 4 * * * root /usr/bin/true
EOT
    ok $s->ran( qr/^systemctl restart serverplane_mountall\.service$/ ), "customers' mounts are there once";
    ok !-e $s->path( '/etc/nginx/imscp_pma.conf' ), 'what the installer has replaced is gone';
    ok -f $s->path( $GUARD ), 'the panel is still closed';
    ok !$s->ran( qr/^dpkg/ ), 'dpkg has nothing to finish';
};

subtest 'what it is told' => sub {
    my $s = old();
    my $mark;
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub { $mark = $_[2]->{'env'}->{ ServerPlane::Migration::INSTALLER_MARK() }; install( @_ ) };
    for my $try ( 'first', 'next' ) {
        undef $mark;
        $STEP->apply( $s );
        ok $mark, "the installer knows who starts it, at the $try try";
    }
    is $s->{'said'}->[0], 'This can take half an hour.', 'the administrator knows that it takes long';
    unlike $STEP->description(), qr/hour/, 'but undoing it does not';
};

subtest 'locks' => sub {
    my $s = old();
    my $other = ServerPlane::Migration::Context->new( root => $s->{'root'} );
    $s->lock( $_ ) for ServerPlane::Migration::Names::jobs();
    my %free;
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub {
        $free{$_} = $other->lock( "/var/lock/$_.lock" ) for qw/ imscp awstats_updateall.pl /;
        install( @_ );
    };
    $STEP->apply( $s );
    ok $free{'awstats_updateall.pl'}, 'the installer can take the one that has the same name in both versions';
    ok !$free{'imscp'}, 'the others are held';
};

subtest 'the panel stays closed' => sub {
    my $s = old();
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub { unlink $s->path( $GUARD ); install( @_ ) };
    $STEP->apply( $s );
    like slurp( $s->path( $GUARD )), qr/^deny all;$/m, 'even if the installer opens it';
};

subtest 'it fails' => sub {
    my $s = old();
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub { install( @_ ); 255 };
    like error( sub { $STEP->apply( $s ) } ), qr/^The installer has failed.*migrate\.log/s, 'and says where to look';
    spew( $s->path( '/etc/serverplane/serverplane.conf' ), "CORRECTED = 1\n" );
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub { spew( $s->path( '/etc/serverplane/serverplane.conf' ), '' ); 137 };
    like error( sub { $STEP->apply( $s ) } ), qr/was killed/, 'the next try is killed';
    my $seen;
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub {
        $seen = slurp( $s->path( '/etc/serverplane/serverplane.conf' )) . slurp( $s->path( '/var/www/serverplane/gui/index.php' ));
        install( @_ );
    };
    $STEP->apply( $s );
    is $seen, "CORRECTED = 1\nold", "the one after that has the administrator's correction, and the whole old program";
    ok $s->ran( qr/^dpkg .*--configure -a$/ ), 'dpkg finishes first';
};

subtest 'it is killed' => sub {
    my $s = old();
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub {
        spew( $s->path( '/etc/serverplane/serverplane.conf' ), 'CONF' );
        spew( $s->path( '/etc/serverplane/serverplaneOld.conf' ), 'CONF' );
        spew( $s->path( '/etc/serverplane/bind/bind.data' ), '' );
        system( 'rm', '-r', $s->path( '/var/www/serverplane/gui' ));
        137;
    };
    like error( sub { $STEP->apply( $s ) } ), qr/^The installer was killed/, 'and says so';
    my @seen;
    $s->{'answers'}->{'//serverplane-autoinstall'} = sub {
        @seen = ( ( map { slurp( $s->path( "/etc/serverplane/$_" )) } 'serverplane.conf', 'bind/bind.data' ),
            slurp( $s->path( '/var/www/serverplane/gui/plugins/p' )), -e $s->path( '/etc/serverplane/serverplaneOld.conf' ) ? 1 : 0 );
        install( @_ );
    };
    $STEP->apply( $s );
    is_deeply \@seen, [ "CONF_DIR = /etc/serverplane\n", "A = converted\n", 'plugin', 0 ],
        'the next try begins with the converted configuration and the whole old program';
};

# Where customers' sites are while it isn't there
my $POOL = '/etc/php/7.4/fpm/pool.d/cust.conf';
my $UNIT = '/usr/local/lib/systemd/system/serverplane_migration_interim.service';

subtest "customers' services when it doesn't end" => sub {
    for my $status ( 1, 137 ) {
        my $s = old();
        spew( $s->path( $POOL ), 'pool' );
        my $unit;
        $s->{'answers'}->{'//serverplane-autoinstall'} = sub {
            $unit = -f $s->path( $UNIT );
            unlink $s->path( $POOL ) or die;
            $s->{'active'}->{'apache2'} = 0;
            install( @_ );
            $status;
        };
        like error( sub { $STEP->apply( $s ) } ), qr/^The installer /, "status $status";
        ok $unit, 'the unit for a restart was there before';
        is slurp( $s->path( $POOL )), 'pool', 'their files are back';
        ok $s->{'active'}->{'apache2'}, 'and they are started again';
        ok !-e $s->path( '/etc/cron.d/serverplane' ), "the panel's jobs don't run";
        ok load( $s->backup( 'installer.json' ))->{'restored'}, 'a restart has nothing more to do';

        $s->{'answers'}->{'//serverplane-autoinstall'} = \&install;
        $STEP->apply( $s );
        ok !-e $s->path( $UNIT ), 'the unit is gone when it has ended';
    }
};

subtest 'undoing it with what does not work any more' => sub {
    my $s = old();
    $STEP->apply( $s );
    $s->{'answers'}->{'dpkg'} = sub { 1 };
    my $systemctl = sub { $_[1]->[0] eq 'restart' && "@{ $_[1] }" =~ /imscp_mountall/ ? 1 : ( 0, 'LoadState=loaded' ) };
    $s->{'answers'}->{'systemctl'} = $systemctl;
    $STEP->undo( $s );
    is slurp( $s->path( '/var/www/imscp/gui/index.php' )), 'old', 'the old program is back';
    my @warnings = grep { /^WARNING/ } @{ $s->{'said'} };
    is scalar @warnings, 2, 'and what went wrong is told';
    like $warnings[0], qr/dpkg --configure -a/, 'packages';
    like $warnings[1], qr/can't be started: imscp_mountall\./, 'and a service';
};

subtest 'undoing it is interrupted' => sub {
    my $s = old();
    $STEP->apply( $s );
    my ( $unit, $state );
    local *ServerPlane::Migration::Database::restore = sub {
        ( $unit, $state ) = ( -f $s->path( $UNIT ), load( $s->backup( 'installer.json' )) );
        die "killed\n";
    };
    is error( sub { $STEP->undo( $s ) } ), "killed\n", 'in the middle';
    ok $unit && $state->{'undoing'} && !$state->{'restored'}, 'a restart would put the files back';
};

subtest 'undone' => sub {
    my $s = old();
    @database = ();
    $STEP->undo( $s );
    is_deeply [ @database, @{ $s->{'commands'} } ], [], 'nothing is done when it has never been run';

    $STEP->apply( $s );
    $s->{'commands'} = [];
    $STEP->undo( $s );
    is slurp( $s->path( '/var/www/imscp/gui/index.php' )), 'old', 'the old program';
    ok !-e $s->path( $_ ), "$_ is gone" for '/etc/cron.d/serverplane', '/etc/nginx/serverplane_pma.conf', '/usr/local/sbin/serverplane_panel';
    is_deeply \@database, [ 'names', 'restored' ], 'the databases, after the names of their users were read';
    ok !$s->{'active'}->{$_}, "$_ is stopped" for qw/ serverplane_panel serverplane_daemon /;
    is_deeply load( $s->backup( 'restart.json' )), [ qw/ mariadb php7.4-fpm apache2 / ],
        "customers' services are to be restarted, the database first, and no others";
    ok -f $s->path( $GUARD ), 'the panel is still closed';
    my @mounts = grep { !/reset-failed|show/ } $s->ran( qr/mountall/ );
    is_deeply [ grep { !/is-active/ } @mounts ], [ 'systemctl stop serverplane_mountall.service', "/usr/bin/perl /var/backups/serverplane-migration/files/var/www/imscp/engine/tools/imscp-mountall stop", 'systemctl restart imscp_mountall.service' ],
        "customers' mounts are the old service's again";
};

done_testing;
