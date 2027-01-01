#!/usr/bin/perl

# Servers::mta::postfix::uninstaller puts the configuration files of the postfix
# package in the place of ours, which name files that it removes.

use strict;
use warnings;
use Test::More;
use Servers::mta::postfix::uninstaller;
use ServerPlaneTest::Stub qw/ :all /;

sub spew { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} $_[1]; close $fh }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; <$fh> }

my $events = stub_events();
my $config = stub_config( SERVER_HOSTNAME => 'host.example.test' );
my $confDir = sandbox_path( '/etc/postfix/main.cf' ) =~ s%/main\.cf$%%r;
my $distDir = sandbox_path( '/usr/share/postfix/main.cf.debian' ) =~ s%/main\.cf\.debian$%%r;
my $exec = stub_execute( qr/^postconf / => [ 0 ] );

no warnings 'once';
local $Servers::mta::postfix::uninstaller::DIST_CONF_DIR = $distDir;
my $uninstaller = bless { config => { POSTFIX_CONF_DIR => $confDir } }, 'Servers::mta::postfix::uninstaller';

spew( "$confDir/$_", "ours\n" ) for qw/ main.cf master.cf /;
is( $uninstaller->_restoreConffiles(), 0, 'no packaged files' );
is( slurp( "$confDir/main.cf" ), "ours\n", '  so ours stay' );
is_deeply( [ $exec->commands ], [], '  as they are' );

spew( "$distDir/main.cf.debian", "packaged main\n" );
spew( "$distDir/master.cf.dist", "packaged master\n" );
is( $uninstaller->_restoreConffiles(), 0, 'packaged files' );
is( slurp( "$confDir/main.cf" ), "packaged main\n", '  main.cf is the one of the package' );
is( slurp( "$confDir/master.cf" ), "packaged master\n", '  and master.cf too' );
is_deeply(
    [ $exec->commands ],
    [ "postconf -c $confDir -e myhostname=host.example.test alias_maps=hash:/etc/aliases alias_database=hash:/etc/aliases" ],
    '  with what the package sets when it is installed'
);

# Deleting the mail accounts, earlier in the same run, leaves maps to be rebuilt
# when the program ends
my $maps = sandbox() . '/maps';
mkdir $_ or die $! for $maps, sandbox() . '/mail';
spew( "$maps/domains", '' );
my $mta = { _postmap => { "$maps/domains" => 1 } };
$uninstaller = bless {
    mta    => $mta,
    config => {
        MTA_VIRTUAL_CONF_DIR  => $maps,
        MTA_VIRTUAL_MAIL_DIR  => sandbox() . '/mail',
        MAIL_LOG_CONVERT_PATH => sandbox() . '/maillogconvert.pl'
    }
}, 'Servers::mta::postfix::uninstaller';
is( $uninstaller->_removeFiles(), 0, 'the maps are removed' );
ok( !-e $maps, '  with their directory' );
is_deeply( $mta->{'_postmap'}, {}, '  and are not rebuilt afterwards' );

done_testing();
