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
    make_path( "$repo/tools", "$repo/gui/public", "$repo/engine/PerlLib/iMSCP",
        "$repo/gui/themes/default/assets/js" );
    copy( "$FindBin::Bin/../../tools/rename-code-names.pl", "$repo/tools/" ) or die "copy: $!";

    my $page = "$repo/gui/public/page.php";
    open my $out, '>', $page or die "$page: $!";
    print {$out} "<?php\nrequire 'imscp-lib.php';\nrequire __DIR__ . '/../library/imscp-lib.php';\n";
    close $out;

    my $module = "$repo/engine/PerlLib/iMSCP/New.pm";
    open $out, '>', $module or die "$module: $!";
    print {$out} "package iMSCP::New;\n\nuse strict;\nuse warnings;\n\nsub x { 1 }\n\n1;\n__END__\n";
    close $out;

    my $js = "$repo/gui/themes/default/assets/js";
    open $out, '>', "$js/serverplane.js" or die "$js: $!";
    print {$out} "window.imscp_i18n; // old name\n";
    close $out;
    symlink 'serverplane.js', "$js/imscp.js" or die "$js: $!";

    system( 'git', 'init', '-q', "$repo" ) == 0 or die 'git init failed';
    system( 'git', '-C', "$repo", 'add', '.' ) == 0 or die 'git add failed';
    system( $^X, "$repo/tools/rename-code-names.pl" );
    is( $?, 0, 'the script runs on merged code' );

    open my $in, '<', $page or die "$page: $!";
    my @lines = <$in>;
    is( $lines[1], "require 'serverplane-lib.php';\n", 'the include file is renamed' );
    # FrontEnd.pm creates gui/library/ with this one name in it
    is( $lines[2], "require __DIR__ . '/../library/imscp-lib.php';\n", 'the link in gui/library/ is not' );

    my $slurp = sub { open my $h, '<', $_[0] or return "$_[0]: $!"; local $/; <$h> };
    is( $slurp->( "$repo/engine/PerlLib/ServerPlane/New.pm" ), <<'EOT', 'an engine module is renamed, and records its old name' );
package ServerPlane::New;

use strict;
use warnings;
use ServerPlane::Compat;

sub x { 1 }

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
EOT
    like( $slurp->( $module ), qr/^# Old name of ServerPlane::New,.*^require ServerPlane::New;$/ms, 'its old file loads the new one' );

    is( readlink( "$js/imscp.js" ), 'serverplane.js', 'the old name of a script stays' );
    is( $slurp->( "$js/serverplane.js" ), "window.imscp_i18n; // old name\n", '  and what it points to' );

    is( `$^X '$repo/tools/rename-code-names.pl' --check`, '', 'a second run has nothing to do' );
}

done_testing();
