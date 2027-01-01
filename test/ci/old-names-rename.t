#!/usr/bin/perl

# Nothing in the repository is left under an old code name. If this fails after
# a merge, run tools/rename-code-names.pl.

use strict;
use warnings;
use File::Copy qw/ copy /;
use File::Path qw/ make_path /;
use File::Temp;
use FindBin;
use Test::More;

my $out = `perl '$FindBin::Bin/../../tools/rename-code-names.pl' --check 2>&1`;
is( $? >> 8, 0, 'no old code name is left' ) or diag( $out );

my $gui = "$FindBin::Bin/../../gui";
for my $file ( 'include/serverplane-lib.php', map { "themes/default/assets/js/serverplane$_.js" } '', '.min' ) {
    ok( -s "$gui/$file", "$file exists" );
}

# Code merged later: run the script on a small repository of its own
{
    my $repo = File::Temp->newdir();
    make_path( "$repo/tools", "$repo/gui/public" );
    copy( "$FindBin::Bin/../../tools/rename-code-names.pl", "$repo/tools/" ) or die "copy: $!";

    my $page = "$repo/gui/public/page.php";
    open my $out, '>', $page or die "$page: $!";
    print {$out} "<?php\nrequire 'imscp-lib.php';\nrequire __DIR__ . '/../library/imscp-lib.php';\n";
    close $out;

    system( 'git', 'init', '-q', "$repo" ) == 0 or die 'git init failed';
    system( $^X, "$repo/tools/rename-code-names.pl" );
    is( $?, 0, 'the script runs on merged code' );

    open my $in, '<', $page or die "$page: $!";
    my @lines = <$in>;
    is( $lines[1], "require 'serverplane-lib.php';\n", 'the include file is renamed' );
    # FrontEnd.pm creates gui/library/ with this one name in it
    is( $lines[2], "require __DIR__ . '/../library/imscp-lib.php';\n", 'the link in gui/library/ is not' );
}

done_testing();
