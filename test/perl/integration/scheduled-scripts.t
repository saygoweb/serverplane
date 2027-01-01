#!/usr/bin/perl

# The scripts cron, apt and systemd run, on a server with a customer. Nothing
# else notices when one of them fails: cron sends its output to a log file.
# On the CI image only:
#
#   docker/ci/engine-test.sh -- integration test/perl/integration/scheduled-scripts.t

use strict;
use warnings;
use Test::More;
use ServerPlaneTest::Engine qw/ boot_engine engine_dir dbh run_engine is_ok /;
use ServerPlaneTest::Fixture qw/ customer subdomain reseller /;

boot_engine();

# Run a script as cron does, and check what it says as well as how it exits
sub runs
{
    my ( $command, $name ) = @_;

    my $out = `perl $command --verbose 2>&1`;
    my $status = $?;
    my $ok = $status == 0 && $out !~ /\[(?:\e\[[\d;]*m)*(?:ERROR|WARN)/i;
    ok( $ok, $name ) or diag( "status: @{ [ $status >> 8 ] }\n$out" );
}

my $engine = engine_dir();
my $customer = customer( label => 'scripts' );
my $sub = subdomain( $customer, 'sub' );

run_engine() or BAIL_OUT( 'the engine could not add the customer' );
is_ok( $customer );
is_ok( $sub );

subtest 'the reseller is complete' => sub {
    my ( $ips ) = dbh()->selectrow_array(
        'SELECT reseller_ips FROM reseller_props WHERE reseller_id = ?', undef, reseller()
    );
    like( $ips // '', qr/^\d+;$/, 'it has its properties, with an IP address' );
};

subtest 'server traffic' => sub {
    my $total = sub {
        ( dbh()->selectrow_array( 'SELECT COALESCE(SUM(bytes_in + bytes_out), 0) FROM server_traffic' ) )[0]
    };
    my $before = $total->();

    # The rules leave out the loopback interface. Nobody has to answer.
    my ( $gateway ) = `ip -4 route show default` =~ /via (\S+)/ or die( 'there is no default route' );
    system( 'ping', '-q', '-c', '1', '-W', '1', $gateway ) if -x '/usr/bin/ping';
    system( 'bash', '-c', "echo test > /dev/udp/$gateway/9" );

    runs( "$engine/traffic/serverplane-srv-traff", 'it collects the traffic' );
    cmp_ok( $total->(), '>', $before, 'and stores it' );
    is( system( 'iptables -S | grep -q SERVERPLANE_INPUT' ), 0, 'the counters are running again' );
};

runs( "$engine/traffic/serverplane-vrl-traff", 'customer traffic' );

subtest 'disk usage' => sub {
    runs( "$engine/quota/serverplane-dsk-quota", 'it measures the disk usage' );
    my ( $usage ) = dbh()->selectrow_array(
        'SELECT domain_disk_usage FROM domain WHERE domain_id = ?', undef, $customer->{'domain_id'}
    );
    cmp_ok( $usage, '>', 0, 'and stores it' );
};

subtest 'backups' => sub {
    # The CI image is installed without them
    my $conf = "$::serverplaneConfig{'CONF_DIR'}/serverplane.conf";
    is( system( 'sed', '-i', 's/^BACKUP_DOMAINS *=.*/BACKUP_DOMAINS = yes/', $conf ), 0, 'customer backups are on' );

    runs( "$engine/backup/serverplane-backup-all", 'it backs the customers up' );
    my @archives = glob( "$::serverplaneConfig{'USER_WEB_DIR'}/$customer->{'name'}/backups/*" );
    ok( scalar @archives, 'the customer has an archive' );
    runs( "$engine/backup/serverplane-backup-serverplane", 'it backs the panel up' );
};

subtest 'expired customers' => sub {
    runs( "$engine/tools/serverplane-disable-accounts", 'nobody has expired' );
    is_ok( $customer, 'the customer is left alone' );

    dbh()->do(
        'UPDATE domain SET domain_expires = ? WHERE domain_id = ?', undef, time - 60, $customer->{'domain_id'}
    );
    runs( "$engine/tools/serverplane-disable-accounts", 'one has expired' );
    my ( $status ) = dbh()->selectrow_array(
        'SELECT domain_status FROM domain WHERE domain_id = ?', undef, $customer->{'domain_id'}
    );
    is( $status, 'disabled', 'and is disabled' );
};

subtest 'services and package hook' => sub {
    for my $unit ( qw/ serverplane_traffic serverplane_mountall / ) {
        is( system( 'systemctl', 'restart', $unit ), 0, "$unit restarts" );
    }
    is( system( 'perl /usr/local/sbin/serverplane-dpkg-post-invoke.pl >/dev/null' ), 0, 'the apt hook runs' );
};

done_testing();
