#!/usr/bin/perl

# Servers::ftpd::vsftpd::uninstaller puts back both files that the installer
# saved, each in its own place.

use strict;
use warnings;
use Test::More;
use Servers::ftpd::vsftpd::uninstaller;
use ServerPlaneTest::Stub qw/ :all /;

sub spew { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} $_[1]; close $fh }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; <$fh> }

$::execmode = 'uninstaller';
my $events = stub_events();
my $config = stub_config();
my $db = stub_db( qr/SELECT/ => [], qr/DELETE/ => 0 );
my %file = (
    FTPD_CONF_FILE     => sandbox_path( '/etc/vsftpd.conf' ),
    FTPD_PAM_CONF_FILE => sandbox_path( '/etc/pam.d/vsftpd' )
);
my $bkpDir = sandbox_path( '/backup/x' ) =~ s%/x$%%r;
spew( $_, "ours\n" ) for values %file;
spew( "$bkpDir/vsftpd.conf.system", "packaged conf\n" );
spew( "$bkpDir/vsftpd.system", "packaged pam\n" );

my $uninstaller = bless {
    bkpDir => $bkpDir,
    config => { %file, FTPD_USER_CONF_DIR => sandbox() . '/none' }
}, 'Servers::ftpd::vsftpd::uninstaller';
ok( !$uninstaller->_uninstall(), 'vsftpd is uninstalled' ) or diag( debug_messages() );
is( slurp( $file{'FTPD_CONF_FILE'} ), "packaged conf\n", 'the configuration file is the one of the package' );
is( slurp( $file{'FTPD_PAM_CONF_FILE'} ), "packaged pam\n", 'and so is the PAM file' );

done_testing();
