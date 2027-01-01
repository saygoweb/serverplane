#!/usr/bin/perl

# The tooling's variables: an old IMSCP_* name still works, the new one wins.

use strict;
use warnings;
use FindBin;
use Test::More;

my $file = "$FindBin::Bin/../../docker/scripts/env-names.sh";

sub value
{
    my ( $shell, $name, %env ) = @_;
    local @ENV{ keys %env } = values %env;
    open my $out, '-|', $shell, '-euc', ". '$file'; printf '%s' \"\${$name-unset}\"" or die "$shell: $!";
    local $/;
    my $value = <$out>;
    close $out;
    is( $?, 0, "$shell exits 0" );
    $value // '';
}

for my $shell ( qw/ sh bash / ) {
    is( value( $shell, 'SERVERPLANE_DOMAIN', IMSCP_DOMAIN => 'a.test' ), 'a.test', "$shell: old name" );
    is( value( $shell, 'SERVERPLANE_DOMAIN', IMSCP_DOMAIN => 'a.test', SERVERPLANE_DOMAIN => 'b.test' ),
        'b.test', "$shell: the new name wins" );
    is( value( $shell, 'SERVERPLANE_PUBLIC_IP', IMSCP_PUBLIC_IP => '1.1.1.1', SERVERPLANE_PUBLIC_IP => '' ),
        '', "$shell: also when it is empty" );
    is( value( $shell, 'SERVERPLANE_PLUGINS', IMSCP_PLUGINS => q{a b $(id) "c" 'd'} ),
        q{a b $(id) "c" 'd'}, "$shell: a value is never evaluated" );
    is( value( $shell, 'SERVERPLANE_CONF', IMSCP_CONF => '/etc/x' ), 'unset', "$shell: IMSCP_CONF is left alone" );
    is( value( $shell, 'SERVERPLANE_DOMAIN' ), 'unset', "$shell: nothing set, nothing made up" );
}

done_testing();
