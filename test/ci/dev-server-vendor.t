#!/usr/bin/perl

# docker/serverplane: a server whose gui/ is a link to the checkout runs the
# checkout's code with the gui/vendor of its last installation. `link` and `up`
# say so when that predates the rename to ServerPlane, as no page works then.
#
# Nothing here calls the real docker: the one on PATH answers as an installed
# server would, and runs the check of gui/vendor itself on a directory of ours.

use strict;
use warnings;
use File::Copy qw/ copy /;
use File::Path qw/ make_path /;
use File::Temp;
use FindBin;
use Test::More;

my $dir = File::Temp->newdir();
make_path( map { "$dir/$_" } qw{ bin checkout/docker/scripts checkout/gui/vendor/composer server } );
for ( qw{ serverplane docker-compose.yml scripts/env-names.sh } ) {
    copy( "$FindBin::Bin/../../docker/$_", "$dir/checkout/docker/$_" ) or die "$_: $!";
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
    *' ps -q '*|*' ps -aq '*) echo id ;;
    inspect*) echo true ;;
    *is-system-running*) echo running ;;
    *autoload_psr4*)
        while [ "$1" != serverplane ]; do shift; done
        shift
        for arg; do
            shift
            set -- "$@" "$(printf '%s' "$arg" | sed "s#/var/www/serverplane/gui#$FAKE_DIR/server/gui#g")"
        done
        exec "$@" ;;
    *'install-'*) exit "${FAKE_INSTALL:-0}" ;;
esac
EOT
chmod 0755, "$dir/bin/docker";

$ENV{'FAKE_DIR'} = "$dir";
$ENV{'PATH'} = "$dir/bin:$ENV{'PATH'}";

sub serverplane
{
    unlink "$dir/calls";
    my $out = `bash '$dir/checkout/docker/serverplane' @_ 2>&1`;
    my $rc = $? >> 8;
    open my $h, '<', "$dir/calls" or return ( $rc, $out, '' );
    local $/;
    ( $rc, $out, scalar <$h> );
}

my $psr4 = "$dir/checkout/gui/vendor/composer/autoload_psr4.php";
my $other = "    'ServerPlane\\\\Composer\\\\' => array(\$vendorDir . '/serverplane/composer-installers/src'),\n";
my $notice = qr{docker/serverplane install};

symlink "$dir/checkout/gui", "$dir/server/gui" or die $!;
for (
    [ 'an old vendor tree', "    'iMSCP\\\\' => array(\$baseDir . '/src'),\n" ], # old name
    [ 'a half updated one', $other ],
    [ 'none', undef ]
) {
    my ( $what, $line ) = @{ $_ };
    defined $line ? spew( $psr4, $line ) : unlink $psr4;

    my ( $rc, $out, $calls ) = serverplane( 'link' );
    isnt( $rc, 0, "$what: link fails" );
    like( $calls, qr/link-dev-tree\.sh/, '  after linking' );
    like( $out, qr/$notice[^\n]*\n\z/, '  and ends by saying what to run' );

    ( $rc, $out, $calls ) = serverplane( 'up' );
    isnt( $rc, 0, "$what: up fails" );
    like( $calls, qr/link-dev-tree\.sh/, '  after linking' );
    like( $out, qr/Control panel.*$notice[^\n]*\n\z/s, '  and the summary, and ends by saying what to run' );
}

isnt( ( serverplane( 'up', '--no-install' ) )[0], 0, 'up --no-install fails too' );

# `install` links as well. Its own result counts, and the plugins go back.
{
    local $ENV{'FAKE_INSTALL'} = 3;
    my ( $rc, $out, $calls ) = serverplane( 'install' );
    isnt( $rc, 0, 'a failed install fails' );
    like( $calls, qr/link-dev-tree\.sh.*plugins-reattach\.sh/s, '  after linking and restoring the plugins' );
    like( $out, qr/the installer failed \(exit 3\)/, '  and says why' );
}

spew( $psr4, $other . "    'ServerPlane\\\\' => array(\$baseDir . '/src'),\n" );
for ( 'link', 'up', 'up --no-install', 'install' ) {
    my ( $rc, $out ) = serverplane( $_ );
    is( $rc, 0, "a renamed vendor tree: $_ succeeds" ) or diag( $out );
    unlike( $out, $notice, '  and says nothing' );
}

# Not linked: the installed code is a copy that came with its own vendor tree
unlink "$dir/server/gui", $psr4;
make_path( "$dir/server/gui" );
is( ( serverplane( 'up', '--no-install' ) )[0], 0, 'a server that is not linked is left alone' );

done_testing();
