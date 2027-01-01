#!/usr/bin/perl

# The static pages: the panel's error pages and the pages copied into new
# customer websites carry the ServerPlane brand, and what they load is there.

use strict;
use warnings;
use File::Basename qw( dirname );
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../..";
my $skel = 'configs/debian/default/skel';
my $github = 'https://github.com/saygoweb/serverplane';

sub slurp
{
    my ( $path ) = @_;
    open my $fh, '<:raw', "$root/$path" or return undef;
    local $/;
    return <$fh>;
}

# Where a URL in $file leads. The error pages are served under /errors/ from
# $errors; everything else is relative to the file that names it.
sub local_path
{
    my ( $url, $file, $errors ) = @_;
    return "$errors/$1" if $url =~ m{^/errors/(.*)};
    return dirname( $file ) . "/$url";
}

# The URLs of the images, fonts and stylesheets that a page or a stylesheet
# uses. Links the visitor follows are not among them.
sub asset_urls
{
    my ( $content ) = @_;
    return (
        $content =~ /<link\b[^>]*\bhref=["']([^"']+)["']/g,
        $content =~ /<img\b[^>]*\bsrc=["']([^"']+)["']/g,
        $content =~ /\burl\(\s*["']?([^"')]+)["']?\s*\)/g
    );
}

my @error_pages = (
    ( map { [ "gui/public/errordocs/$_.html", 'gui/public/errordocs' ] } 400, 401, 403, 404, 405, 500, 502, 503 ),
    ( map { [ "$skel/domain/errors/$_.html", "$skel/domain/errors" ] } 401, 403, 404, 500, 503 )
);

my @default_pages = map { [ "$skel/$_" ] } qw(
    domain/htdocs/index.html alias/htdocs/index.html subdomain/htdocs/index.html
    domain_disabled_pages/index.html
);

for ( @error_pages, @default_pages ) {
    my ( $page, $errors ) = @{ $_ };

    subtest $page => sub {
        my $html = slurp( $page );
        ok( defined $html, 'exists' ) or return;

        my $names = () = $html =~ /brand-name">ServerPlane</g;
        is( $names, 1, 'names ServerPlane once beside the mark' );
        like( $html, qr/<meta name="application-name" content="ServerPlane">/, 'is the ServerPlane application' );
        is_deeply(
            [ grep { /i-MSCP/i && !/Based on i-MSCP, © 2010-2020 Laurent Declercq/ } split /\n/, $html ],
            [],
            'names i-MSCP in the attribution only'
        );

        if ( $errors ) {
            my ( $code ) = $page =~ /(\d+)\.html$/;
            like( $html, qr{<title>ServerPlane - Error $code</title>}, 'has the title' );
            like( $html, qr/<div id="inner">\s*<div class="brand-box">/, 'shows the brand first in the box' );
        } else {
            like(
                $html, qr{<a href="\Q$github\E"[^>]*>\s*Powered by ServerPlane\s*</a>\s*<br>\s*Based on i-MSCP},
                'has the footer'
            );
        }

        my @queue = map { [ $_, $page ] } asset_urls( $html );
        my %seen;
        while ( my $asset = shift @queue ) {
            my $path = local_path( @{ $asset }, $errors );
            next if $seen{ $path }++;
            ok( -f "$root/$path", "$asset->[1] uses $asset->[0], which exists" );
            push @queue, map { [ $_, $path ] } asset_urls( slurp( $path ) // '' ) if $path =~ /\.css$/;
        }
    };
}

for my $logo (
    'gui/public/errordocs/inc/imscp_logo90.png', "$skel/domain/errors/inc/imscp_logo90.png",
    map { "$skel/$_/imscp_logo32.png" } qw(
        domain/htdocs/images alias/htdocs/images subdomain/htdocs/images domain_disabled_pages/images )
) {
    ok( !-e "$root/$logo", "$logo is gone" );
}

done_testing();
