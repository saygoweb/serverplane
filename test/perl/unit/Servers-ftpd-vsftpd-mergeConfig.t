#!/usr/bin/perl

# Tests for Servers::ftpd::vsftpd::_mergeConfig(), which carries the saved
# configuration over to a new version.
#
# Run with: test/run.sh unit test/perl/unit/Servers-ftpd-vsftpd-mergeConfig.t

use strict;
use warnings;
use File::Copy qw/ copy /;
use File::Temp qw/ tempdir /;
use FindBin;
use ServerPlane::Config;
use Servers::ftpd::vsftpd;
use Test::More;

my $dist = "$FindBin::Bin/../../../configs/debian/default/vsftpd/vsftpd.data.dist";
my $new = 'Welcome to ServerPlane FTP server';

# The FTPD_BANNER and MAX_PER_IP of a server after its upgrade, and the
# FTPD_BANNER remembered as the old one
sub merge
{
    my ( $saved ) = @_;
    my $dir = tempdir( 'serverplane-vsftpd-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    copy( $dist, "$dir/vsftpd.data.dist" ) or die "$dist: $!";
    if ( defined $saved ) {
        open my $fh, '>', "$dir/vsftpd.data" or die "$dir/vsftpd.data: $!";
        print { $fh } "FTPD_BANNER = $saved\nMAX_PER_IP = 7\n";
        close $fh or die "$dir/vsftpd.data: $!";
    }

    my $server = bless { cfgDir => $dir, oldConfig => {} }, 'Servers::ftpd::vsftpd';
    $server->_mergeConfig();

    tie my %config, 'ServerPlane::Config', fileName => "$dir/vsftpd.data", readonly => 1;
    [ @config{qw/ FTPD_BANNER MAX_PER_IP /}, $server->{'oldConfig'}->{'FTPD_BANNER'} ];
}

is_deeply merge( 'Welcome to i-MSCP FTP server' ), [ $new, 7, 'Welcome to i-MSCP FTP server' ],
    'the old default banner becomes the new one, other saved values stay';
is_deeply merge( $_ ), [ $_, 7, $_ ], "kept: '$_'"
    for 'Welcome to i-MSCP FTP server!', 'Welcome to i-MSCP', 'ACME FTP', $new, '';
is_deeply merge(), [ $new, 0, undef ], 'fresh install: the new default';

done_testing();
