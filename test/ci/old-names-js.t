#!/usr/bin/perl

# The panel's JavaScript objects, for plugins written for i-MSCP.

use strict;
use warnings;
use FindBin;
use Test::More;

my $theme = "$FindBin::Bin/../../gui/themes/default";

sub slurp { open my $h, '<', $_[0] or die "$_[0]: $!"; local $/; <$h> }

like( slurp( "$theme/assets/js/serverplane.js" ), qr/\$\.imscp = \$\.serverplane = \{/, 'serverplane.js' );
like( slurp( "$theme/assets/js/serverplane.min.js" ), qr/o\.imscp=o\.serverplane=\{/, 'serverplane.min.js' );
for my $layout ( qw/ ui simple / ) {
    like( slurp( "$theme/shared/layouts/$layout.tpl" ),
        qr/serverplane_i18n = \{JS_TRANSLATIONS\};\s+imscp_i18n = serverplane_i18n;/, "$layout.tpl" );
}

done_testing();
