#!/usr/bin/perl

# Nothing in the repository is left under an old code name. If this fails after
# a merge, run tools/rename-code-names.pl.

use strict;
use warnings;
use FindBin;
use Test::More;

my $out = `perl '$FindBin::Bin/../../tools/rename-code-names.pl' --check 2>&1`;
is( $? >> 8, 0, 'no old code name is left' ) or diag( $out );

my $gui = "$FindBin::Bin/../../gui";
for my $file ( 'include/serverplane-lib.php', map { "themes/default/assets/js/serverplane$_.js" } '', '.min' ) {
    ok( -s "$gui/$file", "$file exists" );
}

done_testing();
