#!/usr/bin/perl

# The default site of Apache comes back when ServerPlane is uninstalled. The one
# of nginx does too, but not next to Apache: both listen on port 80.

use strict;
use warnings;
use File::Path 'make_path';
use Test::More;
use Package::FrontEnd;
use Servers::httpd;
use ServerPlaneTest::Stub qw/ :all /;

{
    package StubHttpd;
    sub new { bless { enabled => [], config => $_[1] }, $_[0] }
    sub enableSites { my $self = shift; push @{ $self->{'enabled'} }, @_; 0 }
    sub disableSites { 0 }
    sub disableConfs { 0 }
    sub disableModules { 0 }
    sub enableModules { 0 }

    package StubService;
    sub new { bless { service => $_[1] }, $_[0] }
    sub hasService { $_[1] eq $_[0]->{'service'} }

    package StubDir;
    sub new { bless {}, $_[0] }
    sub remove { 0 }
    sub getDirs { () }
}

$::execmode = 'uninstaller';
my $events = stub_events();
my $config = stub_config();

sub touch { open my $fh, '>', $_[0] or die "$_[0]: $!"; close $fh }

for my $impl ( qw/ apache_fcgid apache_itk apache_php_fpm / ) {
    my $class = "Servers::httpd::${impl}::uninstaller";
    eval "require $class; 1" or die $@;

    for my $site ( '000-default.conf', 'default' ) {
        my $sites = sandbox() . "/$impl-$site";
        make_path( $sites );
        touch( "$sites/$site" );

        my $db = stub_db( qr/SELECT/ => [], qr/DELETE/ => 0 );
        my $dir = stub_method( 'ServerPlane::Dir', 'new', sub { StubDir->new() } );
        # It removes vlogger from /usr/local/sbin
        my $delete = stub_method( 'ServerPlane::File', 'delFile', sub { 0 } );
        my $httpd = StubHttpd->new( {} );
        my $uninstaller = bless {
            httpd  => $httpd,
            config => {
                HTTPD_SITES_AVAILABLE_DIR => $sites,
                HTTPD_CONF_DIR            => "$sites/none",
                HTTPD_CUSTOM_SITES_DIR    => "$sites/none",
                HTTPD_MODS_AVAILABLE_DIR  => "$sites/none"
            }
        }, $class;
        is( $uninstaller->uninstall(), 0, "$impl is uninstalled" ) or diag( debug_messages() );
        is_deeply( $httpd->{'enabled'}, [ $site ], "  the $site site is enabled" );
    }
}

for (
    [ 'apache2', [], 'next to Apache' ],
    [ 'none', [ 'default' ], 'without Apache' ]
) {
    my ( $service, $expected, $name ) = @{ $_ };

    my $root = sandbox() . "/nginx-$service";
    make_path( "$root/$_" ) for qw/ sites-available sites-enabled /;
    touch( "$root/sites-available/default" );

    my $manager = stub_singleton( 'ServerPlane::Service', StubService->new( $service ) );
    my $factory = stub_method( 'Servers::httpd', 'factory', sub { StubHttpd->new( { HTTPD_SNAME => 'apache2' } ) } );
    my $frontEnd = new_server( 'Package::FrontEnd', config => {
        HTTPD_CONF_DIR            => $root,
        HTTPD_SITES_AVAILABLE_DIR => "$root/sites-available",
        HTTPD_SITES_ENABLED_DIR   => "$root/sites-enabled"
    } );
    is( $frontEnd->_deconfigureHTTPD(), 0, "nginx $name" ) or diag( debug_messages() );
    is_deeply( [ map { s%.*/%%r } glob "$root/sites-enabled/*" ], $expected, '  has the right sites' );
}

# Or Package::FrontEnd restarts nginx as the test ends
$::execmode = 'setup';
done_testing();
