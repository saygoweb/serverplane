#!/usr/bin/perl

# The engine's i-MSCP names: the same packages, loaded once, by either name.
# The old name comes first here, as it does in a plugin's own script.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use File::Find 'find';
use Test::More;
use iMSCP::File;
use iMSCP::Debug qw/ debug /;
use iMSCP::EventManager;
use ServerPlane::EventManager;

my $file = iMSCP::File->new( filename => '/nonexistent' );
is( ref $file, 'ServerPlane::File', 'ref() gives the new name' );
ok( $file->isa( $_ ), "isa $_" ) for qw/ iMSCP::File ServerPlane::File /;
ok( ServerPlane::File->new( filename => 'x' )->isa( 'iMSCP::File' ), 'a new object is an old one' );
is( \&debug, \&ServerPlane::Debug::debug, 'imports are the same functions' );

{
    no warnings 'once';
    %::serverplaneConfig = ( CONF_DIR => '/nonexistent' );
    is( $::imscpConfig{'CONF_DIR'}, '/nonexistent', 'one configuration hash' );
    $::imscpOldConfig{'Version'} = '1.6.9';
    is( $::serverplaneOldConfig{'Version'}, '1.6.9', 'one old configuration hash' );
}

# The database key, which a plugin may read or replace
{
    no warnings 'once';
    for ( [ qw/ serverplaneDBKey imscpDBKey / ], [ qw/ serverplaneDBiv imscpDBiv / ] ) {
        my ( $new, $old ) = @{ $_ };
        no strict 'refs';
        ${"main::$new"} = 'set by its new name';
        is( ${"main::$old"}, 'set by its new name', "\$::$old is \$::$new" );
        ${"main::$old"} = 'set by its old name';
        is( ${"main::$new"}, 'set by its old name', '  and the other way round' );
        {
            local ${"main::$new"} = 'inside';
            is( ${"main::$old"}, 'inside', '  also local' );
        }
        is( ${"main::$old"}, 'set by its old name', '  and undone' );
    }
}

# Environment variables, as a process sees them that loads the engine
for ( qw/ CONF SETUP PKG_DEVELOPMENT DIALOG_FORCE_WHIPTAIL / ) {
    my ( $old, $new ) = ( "IMSCP_$_", "SERVERPLANE_$_" );
    my $seen = sub {
        local %ENV = ( PATH => $ENV{'PATH'}, @_ );
        my $print = "print join '|', map { \$ENV{\$_} // 'unset' } '$old', '$new'";
        open my $h, '-|', $^X, "-I$FindBin::Bin/../../../engine/PerlLib", '-MServerPlane::Compat', '-e', $print or die $!;
        local $/;
        scalar <$h>;
    };
    is( $seen->( $old => 'x' ), 'x|x', "$old set by someone outside" );
    is( $seen->( $new => 'x' ), 'x|x', "$new too" );
    is( $seen->( $old => 'old', $new => 'new' ), 'new|new', '  the new one counts' );
    is( $seen->(), 'unset|unset', '  neither' );
}
{
    local @ENV{qw/ IMSCP_SETUP SERVERPLANE_SETUP /} = ( 0, 1 );
    ServerPlane::Compat::shareEnvironment();
    is( $ENV{'IMSCP_SETUP'}, 1, 'what a script sets later is shared when it says so' );
}

# A test or a listener may replace the whole hash, or one value, for a while.
# Each side is read through a sub, as the engine and a plugin would.
{
    no warnings 'once';
    my %read = (
        imscpConfig          => sub { $::imscpConfig{'CONF_DIR'} },
        serverplaneConfig    => sub { $::serverplaneConfig{'CONF_DIR'} },
        imscpOldConfig       => sub { $::imscpOldConfig{'CONF_DIR'} },
        serverplaneOldConfig => sub { $::serverplaneOldConfig{'CONF_DIR'} }
    );
    my @pairs = map {
        [ "imscp$_", "serverplane$_" ], [ "serverplane$_", "imscp$_" ]
    } qw/ Config OldConfig /;

    for ( @pairs ) {
        my ( $set, $get ) = @{ $_ };
        no strict 'refs';
        %{"main::$set"} = ( CONF_DIR => '/outside' );
        {
            local %{"main::$set"} = ( CONF_DIR => '/inside' );
            is( $read{$get}->(), '/inside', "local %$set is seen in %$get" );
        }
        is( $read{$get}->(), '/outside', '  and undone' );
        {
            local ${"main::$set"}{'CONF_DIR'} = '/inside';
            is( $read{$get}->(), '/inside', "local \$$set\{...} is seen in %$get" );
        }
        is( $read{$get}->(), '/outside', '  and undone' );
        *{"main::$set"} = { CONF_DIR => '/reference' };
        is( $read{$get}->(), '/reference', "*$set = \$hashref is seen in %$get" );
    }
}

is( iMSCP::EventManager->getInstance(), ServerPlane::EventManager->getInstance(), 'one event manager' );

{
    package iMSCP::Mine;
    our @ISA = ( 'iMSCP::File' );
}
ok( iMSCP::Mine->new( filename => 'x' )->isa( 'ServerPlane::File' ), 'a subclass by the old name' );

{
    no warnings qw/ redefine once /;
    local *iMSCP::File::save = sub { 'replaced' };
    is( ServerPlane::File->new( filename => 'x' )->save(), 'replaced', 'replacing an old-named method' );
}

# Every module, by its old name
my $lib = "$FindBin::Bin/../../../engine/PerlLib";
my @modules;
find( { no_chdir => 1, wanted => sub {
    push @modules, $1 if m{^\Q$lib\E/ServerPlane/(.+\.pm)$} && $1 ne 'Compat.pm';
} }, $lib );
cmp_ok( scalar @modules, '>', 50, 'found the modules' );
for my $module ( sort @modules ) {
    ok( eval { require "iMSCP/$module" }, "iMSCP/$module loads" ) or diag( $@ );
    ok( $INC{"ServerPlane/$module"}, '  and is the new one' );
}

done_testing();
