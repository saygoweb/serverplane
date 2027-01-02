#!/usr/bin/perl

# What docker/ci/migrate-test.sh and docker/ci/build-old-image.sh do with their
# arguments, with a docker of our own.
#
#   test/run.sh ci

use strict;
use warnings;
use File::Temp 'tempdir';
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../..";
my $bin = tempdir( CLEANUP => 1 );

# A docker that knows images with these servers, and can't start any
open my $h, '>', "$bin/docker" or die $!;
print {$h} <<'EOT';
#!/bin/sh
case "$*" in
    *--entrypoint*old:image*) echo imscp ;; # old name
    *--entrypoint*new:image*) echo serverplane ;;
    *--entrypoint*) exit 1 ;;
    "run -d"*) echo "starting" >&2; exit 125 ;;
    *) exit 1 ;;
esac
EOT
close $h;
chmod 0755, "$bin/docker" or die $!;

sub run
{
    my ( $script, $arguments ) = @_;
    my $output = `PATH='$bin':"\$PATH" '$root/docker/ci/$script' $arguments 2>&1`;
    ( $? >> 8, $output );
}

for ( '', '--scenario', '--scenario other old:image', '--other old:image', 'old:image old:image', '--scenario all' ) {
    my ( $status, $output ) = run( 'migrate-test.sh', $_ );
    is $status, 2, "migrate-test.sh $_: wrong use";
    like $output, qr/^usage: .*--scenario.*\nscenarios: migrate rollback resume kill-resume kill-rollback all$/m, 'and is told the right one';
}
for ( 'old:image', '--scenario all old:image', 'old:image --scenario rollback --scenario kill-rollback' ) {
    my ( $status, $output ) = run( 'migrate-test.sh', $_ );
    isnt $status, 2, "migrate-test.sh $_: right use";
    like $output, qr/booting old:image.*starting/s, 'starts a server';
}
like +( run( 'migrate-test.sh', 'new:image' ))[1], qr/has ServerPlane already/, 'a new server is refused';

for ( '', '1.6.0 trixie', '1.5.3 trixie x:y', '1.7.0 trixie x:y', '1.6.10 trixie x:y', '1.6.0 bullseye x:y', '1.6.0 trixie x:y z' ) {
    is(( run( 'build-old-image.sh', $_ ))[0], 2, "build-old-image.sh $_: wrong use" );
}

# Each scenario has its function, and each is there once
my $source = do { local ( @ARGV, $/ ) = "$root/docker/ci/migrate-test.sh"; <> };
my ( $scenarios ) = $source =~ /^SCENARIOS="(.*)"$/m;
is_deeply [ sort map { tr/_/-/r } $source =~ /^scenario_(\w+)\(\)/mg ], [ sort split ' ', $scenarios ], 'the scenarios';

# A pull request that changes anything that a migration runs is tested
{
    my $workflow = do { local ( @ARGV, $/ ) = "$root/.github/workflows/migrate.yml"; <> };
    my ( $paths ) = $workflow =~ /^  pull_request:\n    paths:\n((?:      .*\n)+)/m or die 'no paths in migrate.yml';
    my @patterns = $paths =~ /^      - (.+)$/mg;
    my $covers = join '|', map { quotemeta =~ s{\\\*\\\*}{.*}r =~ s{\\\*}{[^/]*}r } @patterns;
    my @sources = ( qw{ serverplane-autoinstall serverplane-migrate docker/ci/lib.sh .github/workflows/migrate.yml },
        map { s{^\Q$root\E/}{}r } grep { -f } map { glob "$root/$_" } qw{ autoinstaller/*.pm configs/debian/*/dovecot/* daemon/*.c
            engine/PerlLib/ServerPlane/*.pm engine/PerlLib/Modules/*.pm engine/quota/* gui/include/*.php gui/src/Plugin/*.php
            docker/ci/migrate* docker/ci/migrate/* docker/ci/build-old-image.sh } );
    cmp_ok scalar @sources, '>', 80, 'the files that it runs';
    is_deeply [ grep { !/^(?:$covers)\z/ } @sources ], [], 'the workflow starts for each of them';
    for my $pattern ( @patterns ) {
        ok !( grep { $_ ne $pattern && /\*\*$/ && index( $pattern, s/\*\*$//r ) == 0 } @patterns ), "$pattern is not said twice";
    }
}

# A log of something that couldn't be fetched is told from others
my ( $unfetched ) = $source =~ /^(unfetched\(\) \{\n.*?^\}\n)/ms or die 'no unfetched()';
for (
    [ 1, 'E: Failed to fetch http://deb.debian.org/debian/pool/x.deb  503  Service Unavailable' ],
    [ 1, "W: Failed to fetch https://packages.sury.org/php/dists/trixie/InRelease  Temporary failure resolving 'packages.sury.org'" ],
    [ 1, 'curl error 28 while downloading https://api.github.com/repos/x: Operation timed out' ],
    [ 1, 'The "https://repo.packagist.org/p2/slim/slim.json" file could not be downloaded (HTTP/1.1 502 Bad Gateway)' ],
    [ 1, "fatal: unable to access 'https://github.com/saygoweb/x/': Could not resolve host: github.com" ],
    [ 0, 'The server is not as it should be: The service nginx could not be started, and the file could not be loaded' ],
    [ 0, 'wget: ERROR 403: Forbidden.' ]
) {
    my ( $is, $text ) = @{ $_ };
    open my $log, '>', "$bin/log" or die $!;
    print {$log} "before\n$text\n";
    close $log;
    open my $shell, '|-', 'bash', '-s', "$bin/log" or die $!;
    print {$shell} $unfetched, 'unfetched "$1"';
    close $shell;
    is $? >> 8, $is ? 0 : 1, ( $is ? 'not fetched: ' : 'another failure: ' ) . $text;
}

done_testing();
