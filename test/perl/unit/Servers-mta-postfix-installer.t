#!/usr/bin/perl

# Servers::mta::postfix::installer writes main.cf anew, and keeps the lines with
# which serverplane-migrate makes each failure a passing one.

use strict;
use warnings;
use Test::More;
use ServerPlaneTest::Stub qw/ :all /;

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; <$fh> }
sub spew { open my $fh, '>', $_[0] or die "$_[0]: $!"; print { $fh } $_[1]; close $fh }

my $events = stub_events();
my $guard = stub_config( Version => '1.7.0' );
my %answers = ( BASE_SERVER_IP => '0.0.0.0', SERVER_HOSTNAME => 'host.example.test', SERVICES_SSL_ENABLED => 'no' );
{
    no warnings 'once';
    *main::setupGetQuestion = sub { $answers{$_[0]} };
}

my $dir = sandbox();
spew( "$dir/main.cf", "myhostname = {MTA_HOSTNAME}\n" );
my $installer = new_server( 'Servers::mta::postfix::installer', cfgDir => $dir, config => {
    POSTFIX_CONF_FILE => "$dir/installed.cf", MTA_MAILBOX_GID_NAME => 'root', MTA_MAILBOX_UID_NAME => 'root'
} );
my $new = "myhostname = host.example.test\n";

is $installer->_buildMainCfFile(), 0, 'no main.cf yet';
is slurp( "$dir/installed.cf" ), $new, '  it is made';
spew( "$dir/installed.cf", "x = 1\nsoft_bounce = yes\n" );
is $installer->_buildMainCfFile(), 0, 'an ordinary upgrade';
is slurp( "$dir/installed.cf" ), $new, "  nothing of the old one is left";
my $lines = "# serverplane-migrate BEGIN. x\nsoft_bounce = yes\n# serverplane-migrate END\n";
spew( "$dir/installed.cf", "x = 1\n$lines" );
is $installer->_buildMainCfFile(), 0, 'during a migration';
is slurp( "$dir/installed.cf" ), $new . $lines, '  failures are passing ones from the first moment';

done_testing;
