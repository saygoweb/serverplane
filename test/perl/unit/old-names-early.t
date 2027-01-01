#!/usr/bin/perl

# Code compiled before the engine is loaded may already name old things. Loading
# the engine afterwards must connect them. SGW_LetsEncrypt's tests do this.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use Test::More;

{
    package iMSCP::Early;
    our @ISA = ( 'iMSCP::File' );
    our $VALUE = 7;
    sub hi { 'hi' }
}
my $early = bless {}, 'iMSCP::Early';

sub message { scalar iMSCP::Debug::getMessageByType( 'error' ) }
sub config { no warnings 'once'; $main::imscpConfig{'X'} }
sub newConfig { no warnings 'once'; $main::serverplaneConfig{'X'} }
sub file { iMSCP::File->new( filename => 'x' ) }

# A script may fill in the configuration before it loads the engine
{
    no warnings 'once';
    %::imscpConfig = ( EARLY_OLD => 'old', EARLY_BOTH => 'old' );
    %::serverplaneConfig = ( EARLY_NEW => 'new', EARLY_BOTH => 'new' );
    %::imscpOldConfig = ( EARLY_OLD => 'old' );
}

require ServerPlane::EventManager;
require ServerPlane::File;
require ServerPlane::Debug;

open my $stderr, '>&', \*STDERR or die $!;
close STDERR;
open STDERR, '>', '/dev/null' or die $!;
ServerPlane::Debug::error( 'boom' );
open STDERR, '>&', $stderr or die $!;

like( message(), qr/boom/, 'a function named before it existed' );
{ no warnings 'once'; $::serverplaneConfig{'X'} = 5; }
is( config(), 5, 'the configuration hash, named before' );
is( newConfig(), 5, 'and by its new name' );
{
    no warnings 'once';
    my %expected = ( EARLY_OLD => 'old', EARLY_NEW => 'new', EARLY_BOTH => 'new', X => 5 );
    is_deeply( \%::serverplaneConfig, \%expected, 'early values are kept, the new name winning' );
    is_deeply( \%::imscpConfig, \%expected, 'under both names' );
    is_deeply( \%::serverplaneOldConfig, { EARLY_OLD => 'old' }, 'early values of the old configuration' );
    local %::imscpConfig = ( X => 6 );
    is( newConfig(), 6, 'replacing the hash reaches code compiled before, by the old name' );
    local %::serverplaneConfig = ( X => 7 );
    is( config(), 7, 'and by the new name' );
}
isa_ok( file(), 'ServerPlane::File' );
is( $iMSCP::Early::VALUE, 7, 'a variable in an early package survives' );
is( $early->hi(), 'hi', 'an early object keeps its methods' );
ok( $early->can( 'save' ), 'and inherits from a class loaded later' );

done_testing();
