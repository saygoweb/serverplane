#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Names.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Names.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Names;
use ServerPlaneTest::Migration 'server';
use Test::More;

my $N = 'ServerPlane::Migration::Names';

subtest 'settings' => sub {
    my $old = <<'EOT';
# imscp, IMSCP_USER = imscp
IMSCP_USER = imscp
IMSCP_GROUP = imscp
CONF_DIR = /etc/imscp
GUI_ROOT_DIR = /var/www/imscp/gui
CUSTOM = /etc/imscp-own
OTHER = see /etc/imscp
MTA_VIRTUAL_CONF_DIR = /etc/postfix/imscp
HTTPD_CUSTOM_SITES_DIR = /etc/apache2/imscp
DATABASE_NAME = imscp
DATABASE_USER = imscp_user
DATABASE_PASSWORD = im/scp=IMSCP_USER==
SERVER_HOSTNAME = imscp.example.com
EMPTY =
BASE_SERVER_IP=192.0.2.1
EOT
    my $new = <<'EOT';
# imscp, IMSCP_USER = imscp
SERVERPLANE_USER = serverplane
SERVERPLANE_GROUP = serverplane
CONF_DIR = /etc/serverplane
GUI_ROOT_DIR = /var/www/serverplane/gui
CUSTOM = /etc/imscp-own
OTHER = see /etc/imscp
MTA_VIRTUAL_CONF_DIR = /etc/postfix/serverplane
HTTPD_CUSTOM_SITES_DIR = /etc/apache2/serverplane
DATABASE_NAME = imscp
DATABASE_USER = imscp_user
DATABASE_PASSWORD = im/scp=IMSCP_USER==
SERVER_HOSTNAME = imscp.example.com
EMPTY =
BASE_SERVER_IP=192.0.2.1
EOT
    my $convert = $N->can( 'convertSettings' );
    is $convert->( $old ), $new, 'converted by name and by path';
    is $convert->( $new ), $new, 'a second time';
    is $convert->( "IMSCP_USER = panel\n" ), "SERVERPLANE_USER = panel\n", 'another user stays';
};

subtest 'markers' => sub {
    my $old = <<'EOT';
# imscp [Plugin::X] entry BEGIN
0 1 * * * root /usr/bin/x # imscp [1] entry BEGIN
# imscp [Plugin::X] entry ENDING
	// imscp [example.com] entry BEGIN
	// imscp [example.com] entry ENDING
### START i-MSCP PROTECTION ###
AuthName "### START i-MSCP PROTECTION ###"
### END i-MSCP PROTECTION ###
# imscp is a panel
EOT
    my $new = <<'EOT';
# serverplane [Plugin::X] entry BEGIN
0 1 * * * root /usr/bin/x # imscp [1] entry BEGIN
# serverplane [Plugin::X] entry ENDING
	// serverplane [example.com] entry BEGIN
	// serverplane [example.com] entry ENDING
### START ServerPlane PROTECTION ###
AuthName "### START i-MSCP PROTECTION ###"
### END ServerPlane PROTECTION ###
# imscp is a panel
EOT
    my ( $convert, $revert ) = map { $N->can( $_ ) } qw/ convertMarkers revertMarkers /;
    is $convert->( $old ), $new, 'converted';
    is $convert->( $new ), $new, 'a second time';
    is $revert->( $new ), $old, 'and back';
    is $convert->( "# i-MSCP [192.0.2.1] entry BEGIN\n" ), "# serverplane [192.0.2.1] entry BEGIN\n", 'network';
    is $revert->( "# serverplane [192.0.2.1] entry BEGIN\n", 'i-MSCP' ), "# i-MSCP [192.0.2.1] entry BEGIN\n", 'and back';
    is $convert->( "; sub [a.example.com] entry BEGIN\n; sub [a.example.com] entry ENDING\n; sub\n" ),
        "; subdomain [a.example.com] records BEGIN\n; subdomain [a.example.com] records ENDING\n; sub\n", 'zone file';
};

subtest 'files' => sub {
    my $s = server(
        '/etc/sysctl.d/imscp.conf' => '', '/etc/netplan/99-imscp-eth0.yaml' => '', '/etc/netplan/99-serverplane-eth1.yaml' => '',
        '/etc/nginx/conf.d/imscp_php.conf' => '', '/etc/nginx/conf.d/serverplane_php.conf' => ''
    );
    is_deeply [ $N->can( 'renamed' )->( $s ) ], [
        [ '/etc/netplan/99-imscp-eth0.yaml', '/etc/netplan/99-serverplane-eth0.yaml' ],
        [ '/etc/netplan/99-imscp-eth1.yaml', '/etc/netplan/99-serverplane-eth1.yaml' ],
        [ '/etc/nginx/conf.d/imscp_php.conf', '/etc/nginx/conf.d/serverplane_php.conf' ],
        [ '/etc/sysctl.d/imscp.conf', '/etc/sysctl.d/serverplane.conf' ]
    ], 'each pair once, whichever name it has now';

    ok !grep( /\/imscp_(?:roundcube|rainloop)/, $N->can( 'removed' )->(), $N->can( 'replaced' )->()),
        'the files of the external webmail packages stay';
    my %jobs = map { $_ => 1 } $N->can( 'jobs' )->();
    ok $jobs{'/var/lock/imscp.lock'} && $jobs{'/var/lock/imscp-backup-all.lock'}, 'locks of the engine and its scripts';
    ok grep( $_ eq '/var/lock/serverplane-backup-serverplane.lock', $N->can( 'newJobs' )->()), 'and the new ones';
};

subtest 'directories of the backup' => sub {
    my $s = server( '/etc/apache2/serverplane/a' => '', '/etc/apache2/imscp' => { link => 'serverplane' }, '/etc/imscp/b' => '' );
    my $found = $N->can( 'found' );
    is $found->( $s, '/etc/apache2/imscp' ), $s->path( '/etc/apache2/serverplane' ), 'renamed';
    is $found->( $s, '/etc/apache2/serverplane' ), undef, 'not twice';
    is $found->( $s, '/etc/imscp' ), $s->path( '/etc/imscp' ), 'not renamed yet';
    is $found->( $s, '/etc/apache2/x' ), $s->path( '/etc/apache2/x' ), 'anything else';
};

subtest 'accounts' => sub {
    my $s = server( '/etc/passwd' => "imscp2:x:1:1::/:/a\nimscp:x:1000:1000:G:/home:/bin/false\n" );
    my $account = $N->can( 'account' );
    is_deeply $account->( $s, 'passwd', 'imscp' ), [ qw{ imscp x 1000 1000 G /home /bin/false } ], 'found';
    is $account->( $s, 'passwd', 'none' ), undef, 'not found';
};

subtest 'the users of jobs' => sub {
    my $old = "MAILTO=imscp\n# * * * * * imscp x\n*/5 1-3 * jan mon\timscp  a imscp b\n-0 1 * * * imscp a\n\@reboot imscp a\n"
        . "* * * * * imscpx a\n* * * * * root imscp a\n# imscp [X] entry BEGIN\n";
    my $new = ServerPlane::Migration::Names::convertCron( $old );
    is $new, "MAILTO=imscp\n# * * * * * imscp x\n*/5 1-3 * jan mon\tserverplane  a imscp b\n-0 1 * * * serverplane a\n\@reboot serverplane a\n"
        . "* * * * * imscpx a\n* * * * * root imscp a\n# serverplane [X] entry BEGIN\n", 'only the user, and the marks';
    is ServerPlane::Migration::Names::revertCron( $new ), $old, 'and back';
    is_deeply [ ServerPlane::Migration::Names::cronUsers( $old ) ], [ qw/ imscp imscp imscp imscpx root / ], 'who runs them';
};

subtest 'jobs that were added to a new file' => sub {
    my $merge = ServerPlane::Migration::Names->can( 'mergeCron' );
    my $entry = sub { "# imscp [$_[0]] entry BEGIN\n$_[1]\n# imscp [$_[0]] entry ENDING\n" };
    my $head = "# CRON(8) configuration file - auto-generated by i-MSCP\n\nPATH=/bin\n\n";
    my $saved = "PATH=/sbin\n* * * * * root x\n\n" . $entry->( 'A', '1 * * * * root a' ) . "\n2 * * * * root hand";
    is $merge->( $saved, $saved ), $saved, 'the same';
    is $merge->( $saved, $head . "\n" . $entry->( 'B', '3 * * * * root b' )), "$saved\n\n" . $entry->( 'B', '3 * * * * root b' ), 'a new entry, without the head of the new file';
    is $merge->( $saved, $head . "\n" . $entry->( 'A', '4 * * * * root $1' )), $saved =~ s/1 \* \* \* \* root a/4 * * * * root \$1/r, 'another one in place of its predecessor';
    is $merge->( $saved, "$head* * * * * root x\n5 * * * * root new\n" ), "$saved\n\n5 * * * * root new\n", 'a line without marks';
    my $twice = $merge->( $saved, $head . $entry->( 'B', 'b' ) . "6 * * * * root c\n" );
    is $merge->( $twice, $head . $entry->( 'B', 'b' ) . "6 * * * * root c\n" ), $twice, 'once';
};

done_testing;
