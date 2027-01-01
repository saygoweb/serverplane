#!/usr/bin/perl

# The brand assets: every place that shows the logo holds the same copies.

use strict;
use warnings;
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../..";
my @dirs = (
    'gui/themes/default/assets/images', 'gui/public/errordocs/inc',
    map { "configs/debian/default/skel/$_" } qw(
        domain/errors/inc domain/htdocs/images alias/htdocs/images
        subdomain/htdocs/images domain_disabled_pages/images )
);

sub slurp
{
    my ( $path ) = @_;
    open my $fh, '<:raw', "$root/$path" or return undef;
    local $/;
    return <$fh>;
}

for my $asset ( 'serverplane-mark.svg', 'serverplane-name.woff2' ) {
    my $first = slurp( "$dirs[0]/$asset" );
    for my $dir ( @dirs ) {
        my $copy = slurp( "$dir/$asset" );
        ok( defined $copy, "$dir/$asset exists" );
        ok( defined $copy && defined $first && $copy eq $first, "and matches the one in $dirs[0]" );
    }
}

my $font = slurp( "$dirs[0]/serverplane-name.woff2" );
is( substr( $font // '', 0, 4 ), 'wOF2', 'the font is WOFF2' );
ok( defined $font && length( $font ) < 10 * 1024, 'and is under 10 KB' );

my $favicon = slurp( 'design/logo/favicon.ico' );
ok( defined $favicon, 'design/logo/favicon.ico exists' );
for my $dir ( @dirs ) {
    my $copy = slurp( "$dir/favicon.ico" );
    ok( defined $copy && defined $favicon && $copy eq $favicon, "$dir/favicon.ico is the ServerPlane one" );
}

done_testing();
