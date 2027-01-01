#!/usr/bin/perl

# The tooling's variables: an old IMSCP_* name still works, the new one wins.

use strict;
use warnings;
use File::Copy qw/ copy /;
use File::Path qw/ make_path /;
use File::Temp;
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
    is( value( $shell, 'SERVERPLANE_CONF', IMSCP_CONF => '/etc/x' ), '/etc/x', "$shell: and that of the configuration file" );
    is( value( $shell, 'SERVERPLANE_DOMAIN' ), 'unset', "$shell: nothing set, nothing made up" );
}

# A bare `docker compose` runs no shell to translate an old docker/.env, so the
# compose file names both. Ignoring one could recreate an installed server.
{
    open my $h, '<', "$FindBin::Bin/../../docker/docker-compose.yml" or die "docker-compose.yml: $!";
    local $/;
    ( my $compose = <$h> ) =~ s/^\s*#.*\n//mg;
    close $h;

    # $$ is a literal dollar to compose, not an interpolation
    my @uses;
    push @uses, [ $1, $2 ] while $compose =~ /(?<!\$)\$\{?SERVERPLANE_(\w+)([^\n]*)/g;
    ok( @uses, 'docker-compose.yml uses SERVERPLANE_ variables' );
    like( $_->[1], qr/^:-\$\{IMSCP_$_->[0]\b/, "SERVERPLANE_$_->[0] falls back to IMSCP_$_->[0]" ) for @uses;
}

# docker/serverplane itself, with a docker/.env from before the rename. It reads
# the .env beside it, so it is copied; the docker on PATH only notes what it got.
{
    my $dir = File::Temp->newdir();
    make_path( "$dir/bin", "$dir/docker/scripts" );
    for ( qw{ serverplane docker-compose.yml scripts/env-names.sh } ) {
        copy( "$FindBin::Bin/../../docker/$_", "$dir/docker/$_" ) or die "$_: $!";
    }
    open my $h, '>', "$dir/bin/docker" or die $!;
    print {$h} qq{#!/bin/sh\n[ "\$2" = version ] || env > "$dir/env"\n};
    close $h;
    chmod 0755, "$dir/bin/docker";

    open $h, '>', "$dir/docker/.env" or die $!;
    print {$h} "IMSCP_HOSTNAME_SHORT=old\nIMSCP_DOMAIN=a.test\nIMSCP_ADMIN_LOGIN=boss\nIMSCP_PLUGINS_ROOT=/plugins\n"; # old name
    close $h;

    local $ENV{'PATH'} = "$dir/bin:$ENV{'PATH'}";
    delete local @ENV{ grep { /^(?:IMSCP|SERVERPLANE)_/ } keys %ENV }; # old name
    my $out = `bash '$dir/docker/serverplane' ps 2>&1`;
    is( $?, 0, 'docker/serverplane runs with an old .env' ) or diag( $out );

    my %got;
    if ( open my $env, '<', "$dir/env" ) {
        %got = map { /^(\w+)=(.*)/ ? ( $1 => $2 ) : () } <$env>;
    }
    is( $got{ $_->[0] }, $_->[1], "  docker gets $_->[0] from it" ) for
        [ 'SERVERPLANE_HOSTNAME_SHORT', 'old' ], [ 'SERVERPLANE_DOMAIN', 'a.test' ],
        [ 'SERVERPLANE_ADMIN_LOGIN', 'boss' ], [ 'PLUGINS_SRC_ROOT', '/plugins' ];
}

done_testing();
