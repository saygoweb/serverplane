#!/usr/bin/perl

# The docker/ci scripts ask an image which names its server was installed with.
# Plugins' workflows run these scripts on images from before the rename too.
# The docker on PATH is a fake one: for its images it runs the scripts' question
# on a directory of ours.

use strict;
use warnings;
use Cwd 'realpath';
use File::Path 'make_path';
use File::Temp;
use FindBin;
use Test::More;

my $tmp = File::Temp->newdir();
my $dir = realpath( "$tmp" );
my $ci = "$FindBin::Bin/../../docker/ci";
make_path( map { "$dir/$_" } qw{ bin old/etc/imscp new/etc/serverplane none/etc plugins/imscp-x } );

sub spew
{
    my ( $file, $content ) = @_;
    open my $h, '>', $file or die "$file: $!";
    print {$h} $content;
    close $h or die "$file: $!";
}

spew( "$dir/$_", "x\n" ) for 'old/etc/imscp/imscp.conf', 'new/etc/serverplane/serverplane.conf';
# As on a real server, where the old names are links
symlink 'serverplane', "$dir/new/etc/imscp" or die $!;
symlink 'serverplane.conf', "$dir/new/etc/serverplane/imscp.conf" or die $!;

spew( "$dir/bin/docker", <<'EOT' );
#!/bin/bash
echo "$*" >> "$FAKE_DIR/calls"
case "$*" in
    'run --rm --entrypoint sh '*)
        [ -d "$FAKE_DIR/$5" ] || exit 125
        script="${7//\/etc\//$FAKE_DIR/$5/etc/}"
        shift 7
        exec sh -c "$script" "$@" ;;
    *is-system-running*) echo running ;;
esac
EOT
chmod 0755, "$dir/bin/docker";
delete @ENV{ 'COMPOSER_CACHE_DIR', grep { /^(?:IMSCP|SERVERPLANE)_/ } keys %ENV };
@ENV{ 'FAKE_DIR', 'PATH' } = ( $dir, "$dir/bin:$ENV{'PATH'}" );

sub run
{
    my ( $command ) = @_;
    spew( "$dir/calls", '' );
    my $out = `$command 2>&1`;
    my $rc = $? >> 8;
    open my $h, '<', "$dir/calls" or die $!;
    local $/;
    ( $rc, $out, scalar <$h> );
}

for ( [ 'old', 'imscp' ], [ 'new', 'serverplane' ] ) {
    my ( $image, $name ) = @{ $_ };

    # IMSCP_CI_IMAGE is how the plugins' workflows name the image
    local $ENV{'IMSCP_CI_IMAGE'} = $image;
    my ( $rc, $out, $calls ) = run( "bash '$ci/plugin-test.sh' '$dir/plugins' imscp-x -- true" );
    is( $rc, 0, "an $image image: a plugin's test runs" ) or diag( $out );
    like( $calls, qr{^run -d .* --hostname $name .* -v \Q$dir\E/plugins:/var/www/$name-plugins $image$}m,
        '  with its host name, and the plugins where its scripts expect them' );
    like( $calls, qr{^exec \S+ sh /usr/local/lib/$name-docker/ci-attach-plugin\.sh imscp-x$}m, '  attached by its own script' );
    like( $calls, qr{^exec -w /var/www/$name-plugins/imscp-x }m, '  and run there' );
}

my ( $rc, $out, $calls ) = run( "bash '$ci/engine-test.sh' --image old --link" );
isnt( $rc, 0, 'this engine is not put into an old image' );
like( $out, qr/build-image\.sh/, '  and the message says what to do' );
unlike( $calls, qr/^(?:run -d|exec)/m, '  and nothing was started' );
is( ( run( "bash '$ci/engine-test.sh' --image new --link" ) )[0], 0, '  but it is into a new one' );

for ( [ 'none', qr/no server is installed in none/ ], [ 'missing', qr/cannot look into missing/ ] ) {
    ( $rc, $out ) = run( "bash '$ci/smoke-test.sh' $_->[0]" );
    isnt( $rc, 0, "an image that is $_->[0] fails" );
    like( $out, $_->[1], '  and says why' );
}

( $rc, $out ) = run( "bash '$ci/smoke-test.sh' old" );
isnt( $rc, 0, 'an old server does not pass for a new one' );
like( $out, qr/installed before the rename/, '  and the message says why' );

done_testing();
