#!/usr/bin/perl

# docker/serverplane, where this checkout still has a development server from
# before the rename: it says what it found and how to replace it, and changes
# nothing. The docker on PATH is a fake one that lists the containers of a test
# and notes what it is asked to do.

use strict;
use warnings;
use Cwd 'realpath';
use File::Copy 'copy';
use File::Path 'make_path';
use File::Temp;
use FindBin;
use Test::More;

my $tmp = File::Temp->newdir();
my $dir = realpath( "$tmp" );
make_path( map { "$dir/$_" } 'bin', 'my-checkout/docker/scripts', 'elsewhere/docker' );
for ( qw{ serverplane docker-compose.yml scripts/env-names.sh } ) {
    copy( "$FindBin::Bin/../../docker/$_", "$dir/my-checkout/docker/$_" ) or die "$_: $!";
}

sub spew
{
    my ( $file, $content ) = @_;
    open my $h, '>', $file or die "$file: $!";
    print {$h} $content;
    close $h or die "$file: $!";
}

spew( "$dir/bin/docker", <<'EOT' );
#!/bin/sh
echo "$*" >> "$FAKE_DIR/calls"
case "$*" in
    'ps -a --filter label=com.docker.compose.service=imscp '*) cat "$FAKE_DIR/containers"; exit "${FAKE_PS:-0}" ;;
    *' ps -q '*|*' ps -aq '*) [ -z "${FAKE_RUNNING-}" ] || echo id ;;
    inspect*) echo true ;;
    *is-system-running*) echo running ;;
    *'echo old'*) printf '%s' "${FAKE_LAYOUT-}" ;;
    *autoload_psr4*) exit 0 ;;
esac
EOT
chmod 0755, "$dir/bin/docker";

delete @ENV{ 'COMPOSE_PROJECT_NAME', grep { /^(?:IMSCP|SERVERPLANE)_/ } keys %ENV };
# A port that nothing listens on, or `up` stops for that
@ENV{ 'FAKE_DIR', 'PATH', 'PANEL_HTTP_PORT' } = ( $dir, "$dir/bin:$ENV{'PATH'}", 1 );

# The containers are [ project, name, state, directory it was made from ]
sub serverplane
{
    my ( $command, $containers, $env ) = @_;
    spew( "$dir/containers", join '', map { join( '|', @{ $_ } ) . "\n" } @{ $containers } );
    spew( "$dir/calls", '' );
    my $file = "$dir/my-checkout/docker/.env";
    defined $env ? spew( $file, $env ) : unlink $file;

    my $out = `bash '$dir/my-checkout/docker/serverplane' $command 2>&1 < /dev/null`;
    my $rc = $? >> 8;
    open my $h, '<', "$dir/calls" or die $!;
    local $/;
    ( $rc, $out, scalar <$h> );
}

my $mine = "$dir/my-checkout/docker";
my $changes = qr/^(?!compose version).*\b(?:up|down|rm|stop|start|restart|exec|create|build|volume|network)\b/m;

for (
    [ 'the former default name', [ 'imscp-my-checkout', 'imscp-my-checkout', 'running', $mine ] ],
    [ 'the same, stopped', [ 'imscp-my-checkout', 'imscp-my-checkout', 'exited', $mine ] ],
    [ 'any name, made from this directory', [ 'hosting', 'hosting', 'running', $mine ] ],
    [ 'the name in docker/.env', [ 'imscp-feature', 'imscp-feature', 'running', "$dir/elsewhere/docker" ],
        "COMPOSE_PROJECT_NAME=imscp-feature\n" ],
    [ 'imscp, made from a directory that is gone', [ 'imscp', 'imscp', 'exited', "$dir/renamed-since/docker" ] ],
    [ 'imscp-dev, made from who knows where', [ 'imscp-dev', 'imscp-dev', 'running', '' ] ]
) {
    my ( $what, $container, $env ) = @{ $_ };
    my ( $project, $name, $state ) = @{ $container };

    for my $command ( 'up', 'up --recreate', 'install', 'start', 'destroy --yes', 'ps' ) {
        my ( $rc, $out, $calls ) = serverplane( $command, [ $container ], $env );
        isnt( $rc, 0, "$what: $command fails" );
        like( $out, qr/found the development server '\Q$project\E' \(container \Q$name\E, $state\)/, '  and names it' );
        like( $out, qr/^ +docker rm -f -v \Q$name\E .*\n +docker\/serverplane up$/m, '  and how to replace it' );
        unlike( $calls, $changes, '  and has changed nothing' );
    }
}

my ( $rc, $out, $calls ) = serverplane( 'up --no-install', [
    [ 'imscp-other', 'imscp-other', 'running', "$dir/elsewhere/docker" ],
    [ 'imscp', 'imscp', 'running', "$dir/elsewhere/docker" ]
] );
is( $rc, 0, 'the servers of other checkouts are left out of it' ) or diag( $out );
like( $calls, qr/^compose .* up -d/m, '  and this one is started' );

( $rc, $out ) = serverplane( 'help', [ [ 'imscp', 'imscp', 'running', $mine ] ] );
is( $rc, 0, 'help works beside an old server' );

{
    local $ENV{'FAKE_PS'} = 1;
    ( $rc, $out, $calls ) = serverplane( 'up', [] );
    isnt( $rc, 0, 'up fails when the containers cannot be listed' );
    unlike( $calls, $changes, '  and has changed nothing' );
}

# A container with the new names outside and an old installation inside
{
    local @ENV{qw/ FAKE_RUNNING FAKE_LAYOUT /} = ( 1, 'old' );
    for my $command ( 'up', 'install', 'link', 'reconfigure' ) {
        ( $rc, $out, $calls ) = serverplane( $command, [] );
        isnt( $rc, 0, "an old installation inside: $command fails" );
        like( $out, qr/'serverplane-my-checkout', with the former version.*docker\/serverplane destroy$/ms, '  and says so' );
        unlike( $calls, qr/install-|dev-tree|plugins-|reconfigure|recreate(?<!no-recreate)|\b(?:down|rm)\b/, '  and has changed nothing' );
    }
}

# The names of a new server
( $rc, $out ) = serverplane( 'info', [] );
like( $out, qr/Server +serverplane-my-checkout \(/, 'a server is named after its checkout' );
like( $out, qr/Hostname +serverplane\.docker\.local$/m, '  with the default host name' );
rename "$dir/my-checkout", "$dir/serverplane" or die $!;
$out = `bash '$dir/serverplane/docker/serverplane' info 2>&1`;
like( $out, qr/Server +serverplane \(/, 'a checkout called serverplane gives its server that name' );

done_testing();
