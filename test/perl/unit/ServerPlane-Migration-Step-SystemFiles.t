#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::SystemFiles.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-SystemFiles.t

use strict;
use warnings;
use File::Basename 'dirname';
use File::Path 'make_path';
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ expand saved /;
use ServerPlane::Migration::Step::SystemFiles;
use ServerPlaneTest::Migration qw/ server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::SystemFiles';
my $UNITS = '/etc/systemd/system';
my $KEY = '/etc/apt/keyrings/imscp-packages.sury.org.gpg';
my $INTERIM = "$UNITS/serverplane_migration_mounts.service";

sub old
{
    my $s = server(
        '/etc/sysctl.d/imscp.conf'                     => 'S',
        '/etc/logrotate.d/imscp'                       => 'L',
        '/etc/logrotate.d/imscp_panel'                 => 'P',
        '/etc/logrotate.d/imscp_roundcube'             => 'R',
        '/etc/mysql/conf.d/imscp.cnf'                  => 'M',
        '/etc/apache2/conf-available/00_imscp.conf'    => 'A',
        '/etc/apache2/conf-enabled/00_imscp.conf'      => { link => '../conf-available/00_imscp.conf' },
        '/var/lib/apache2/conf/enabled_by_admin/00_imscp' => '',
        '/etc/nginx/imscp_pma.conf'                    => 'N',
        '/etc/nginx/imscp_roundcube.conf'              => 'N',
        $KEY                                           => 'K',
        '/etc/apt/sources.list'                        => "deb [signed-by=$KEY] https://packages.sury.org/php/ trixie main\n",
        '/etc/apt/apt.conf.d/90imscp'                  => 'H',
        '/etc/imscp/cron/imscp'                        => 'C',
        "$UNITS/imscp_daemon.service"                  => 'D',
        "$UNITS/imscp_mountall.service"                => 'U',
        "$UNITS/multi-user.target.wants/imscp_mountall.service" => { link => "$UNITS/imscp_mountall.service" },
        "$UNITS/multi-user.target.wants/ssh.service"   => { link => '/lib/ssh.service' },
        '/etc/init.d/imscp_panel'                      => 'I',
        '/etc/rc2.d/S01imscp_panel'                    => { link => '../init.d/imscp_panel' },
        '/usr/local/lib/imscp_panel/reopen'            => 'X',
        '/usr/local/lib/imscp-docker'                  => { link => 'serverplane-docker' },
        '/usr/local/sbin/imscp_panel'                  => 'php'
    );
    for ( expand( $s, ServerPlane::Migration->backupPaths())) {
        make_path( dirname( saved( $s, $_ )));
        system( 'cp', '-a', $s->path( $_ ), saved( $s, $_ )) == 0 or die;
    }
    $s;
}

subtest 'interruptions' => sub { survives( $STEP, \&old ); };

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    my $is = $s->contents();
    for (
        [ '/etc/sysctl.d/imscp.conf', '/etc/sysctl.d/serverplane.conf' ], [ '/etc/logrotate.d/imscp', '/etc/logrotate.d/serverplane' ],
        [ '/etc/mysql/conf.d/imscp.cnf', '/etc/mysql/conf.d/serverplane.cnf' ], [ $KEY, '/etc/apt/keyrings/serverplane-packages.sury.org.gpg' ],
        [ '/etc/apache2/conf-available/00_imscp.conf', '/etc/apache2/conf-available/00_serverplane.conf' ]
    ) {
        my ( $old, $new ) = @{ $_ };
        ok exists $is->{$new} && !exists $is->{$old}, "$new instead of $old";
    }
    is $is->{'/etc/apache2/conf-enabled/00_serverplane.conf'}, 'link ../conf-available/00_serverplane.conf', 'it is enabled';
    ok !exists $is->{'/etc/apache2/conf-enabled/00_imscp.conf'}, 'once';
    like $is->{'/etc/apt/sources.list'}, qr{signed-by=/etc/apt/keyrings/serverplane-packages\.sury\.org\.gpg\]}, 'apt finds the key';
    ok !exists $is->{$_}, "$_ is gone" for '/etc/logrotate.d/imscp_panel', '/etc/apt/apt.conf.d/90imscp', "$UNITS/imscp_daemon.service",
        "$UNITS/imscp_mountall.service", "$UNITS/multi-user.target.wants/imscp_mountall.service", '/etc/init.d/imscp_panel',
        '/etc/rc2.d/S01imscp_panel', '/usr/local/lib/imscp_panel', '/usr/local/sbin/imscp_panel';
    ok exists $is->{$_}, "$_ stays" for '/etc/logrotate.d/imscp_roundcube', '/etc/nginx/imscp_roundcube.conf',
        '/usr/local/lib/imscp-docker', "$UNITS/multi-user.target.wants/ssh.service";
    ok exists $is->{$_}, "$_ stays until the installer has run" for '/etc/nginx/imscp_pma.conf', '/etc/imscp/cron/imscp';
    my $program = '/var/backups/serverplane-migration/files/var/www/imscp/engine/tools/imscp-mountall';
    like $is->{$INTERIM}, qr{^ExecStart=/usr/bin/perl \Q$program\E start$}m, "customers' mounts come back after a restart of the server";
    is $is->{"$UNITS/multi-user.target.wants/serverplane_migration_mounts.service"}, "link $INTERIM", 'with a unit that is enabled';
    ok $s->ran( qr/^systemctl daemon-reload$/ ), 'systemd knows';

    $STEP->finish( $s );
    $is = $s->contents();
    ok !exists $is->{$_}, "$_ is gone at the end" for '/etc/nginx/imscp_pma.conf', '/etc/imscp/cron/imscp', $INTERIM,
        "$UNITS/multi-user.target.wants/serverplane_migration_mounts.service";
    $STEP->undo( $s );
    is_deeply $s->contents(), old()->contents(), 'it can be undone then, too';
};

subtest "customers' mounts after a restart of the server" => sub {
    my $s = old();
    $STEP->apply( $s );
    $s->{'active'}->{'serverplane_migration_mounts'} = 1;
    $s->{'commands'} = [];
    $STEP->undo( $s );
    my $program = '/var/backups/serverplane-migration/files/var/www/imscp/engine/tools/imscp-mountall';
    is_deeply [ $s->ran( qr{^(?:systemctl (?:stop|restart|reset-failed)|/usr/bin/perl) } ) ], [
        "/usr/bin/perl $program stop", 'systemctl reset-failed imscp_mountall.service', 'systemctl restart imscp_mountall.service',
        'systemctl stop serverplane_migration_mounts.service', 'systemctl reset-failed serverplane_migration_mounts.service'
    ], 'undone: they are there once, by the old service';

    $s = old();
    $STEP->apply( $s );
    $s->{'active'}->{'serverplane_migration_mounts'} = 1;
    $STEP->finish( $s );
    ok !$s->{'active'}->{'serverplane_migration_mounts'}, 'at the end, our service is not left without its file';
};

subtest 'Apache can always start' => sub {
    my $s = old();
    my $rename = \&ServerPlane::Migration::Files::_rename;
    my $removing = \&ServerPlane::Migration::Files::_removing;
    my @wrong;
    my $look = sub {
        my $dir = $s->path( '/etc/apache2/conf-enabled' );
        my @links = grep { -l $_ } glob "$dir/*.conf";
        push @wrong, "@_" if !@links || grep { !-e $_ } @links;
    };
    no warnings 'redefine';
    local *ServerPlane::Migration::Files::_rename = sub { $look->( @_ ); $rename->( @_ ); $look->( @_ ); };
    local *ServerPlane::Migration::Files::_removing = sub { $look->( @_ ); $removing->( @_ ); };
    $STEP->apply( $s );
    $STEP->undo( $s );
    is_deeply \@wrong, [], 'its configuration is enabled, and no link leads nowhere';
};

done_testing;
