#!/usr/bin/perl

# Plugins ask the service providers for the services by their old names.

use strict;
use warnings;
use File::Path 'make_path';
use File::Temp;
use Test::More;
use ServerPlane::Provider::Service::Debian::Systemd;
use ServerPlane::Provider::Service::Debian::SysVinit;

my $root = File::Temp->newdir();
my @UNITS = ( "$root/etc/systemd/system", "$root/lib/systemd/system" );
make_path( @UNITS, "$root/init.d" );
@ServerPlane::Provider::Service::Systemd::UNITFILEPATHS = @UNITS;

sub touch { open my $h, '>', $_[0] or die "$_[0]: $!"; close $h; }

# The commands that a provider would run
my @commands;
sub provider
{
    my ( $class ) = @_;
    no strict 'refs';
    no warnings qw/ redefine once /;
    *{"${class}::_exec"} = sub {
        my ( undef, $command, $stdout ) = @_;
        push @commands, join ' ', @{ $command };
        ${ $stdout } = "enabled\n" if ref $stdout;
        0;
    };
    bless { sysvinitscriptpaths => [ "$root/init.d" ] }, $class;
}

touch( "$UNITS[0]/serverplane_panel.service" );
touch( "$UNITS[0]/serverplane_daemon.service" );
touch( "$root/init.d/serverplane_panel" );
touch( "$root/init.d/serverplane_daemon" );

my $systemd = provider( 'ServerPlane::Provider::Service::Debian::Systemd' );
my $sysvinit = provider( 'ServerPlane::Provider::Service::Debian::SysVinit' );

# Without an alias first: a service that is disabled has none
for my $alias ( 0, 1 ) {
    if ( $alias ) {
        symlink "$UNITS[0]/serverplane_panel.service", "$UNITS[0]/imscp_panel.service" or die $!;
        symlink 'serverplane_panel', "$root/init.d/imscp_panel" or die $!;
    }
    for my $name ( 'imscp_panel' ) {
        my $label = $name . ( $alias ? ', with its alias' : ', without one' );
        ok( $systemd->hasService( $name ), "systemd has $label" );
        @commands = ();
        ok( $systemd->isEnabled( $name ), '  which is enabled' );
        ok( $systemd->isRunning( $name ), '  and runs' );
        $systemd->$_( $name ) for qw/ start stop restart reload enable disable /;
        is_deeply(
            [ grep { !/ serverplane_panel\.service$/ } @commands ], [], '  every command is for the new name'
        ) or diag( join "\n", @commands );
        is( $systemd->resolveUnit( $name, 1 ), "$UNITS[0]/serverplane_panel.service", '  and its file is found' );
    }

    ok( $sysvinit->hasService( 'imscp_panel' ), 'SysVinit has it' );
    @commands = ();
    $sysvinit->$_( 'imscp_panel' ) for qw/ enable disable restart /;
    is_deeply( [ grep { /imscp_/ } @commands ], [], '  every command is for the new name' ) or diag( join "\n", @commands );
    cmp_ok( scalar @commands, '>=', 5, '  and there are some' );
}

ok( !$systemd->hasService( 'imscp_mountall' ), 'a service that is not installed' );

# remove() is for what really has the name
@commands = ();
$_->remove( 'imscp_panel' ) for $systemd, $sysvinit;
is_deeply( \@commands, [], 'remove() leaves a new service alone when asked by the old name' );
ok( -f $_, "  $_" ) for "$UNITS[0]/serverplane_panel.service", "$root/init.d/serverplane_panel";

# A server that is being migrated can have both
touch( "$UNITS[0]/imscp_daemon.service" );
touch( "$root/init.d/imscp_daemon" );
@commands = ();
$systemd->stop( 'imscp_daemon' );
like( $commands[-1], qr/ stop imscp_daemon\.service$/, 'a real old service is the one that is meant' );
$systemd->remove( 'imscp_daemon' );
# Units are only removed from the real /etc/systemd/system, so it is still there
ok( !-e "$root/init.d/imscp_daemon", '  its init script is removed' );
ok( ( grep { / stop imscp_daemon\.service$/ } @commands ) >= 2, '  and its unit stopped' );
ok( -f $_, "  $_ is not" ) for "$UNITS[0]/serverplane_daemon.service", "$root/init.d/serverplane_daemon";

done_testing();
