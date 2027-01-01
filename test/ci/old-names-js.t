#!/usr/bin/perl

# The panel's JavaScript objects, for plugins written for i-MSCP.

use strict;
use warnings;
use File::Temp;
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

# A plugin's page with a layout of its own, copied from an older ui.tpl, loads
# the script by its old name and defines only the old translations variable.
for my $min ( '', '.min' ) {
    is( readlink( "$theme/assets/js/imscp$min.js" ), "serverplane$min.js", "imscp$min.js is the same file" );
}

SKIP: {
    skip 'node is not available', 1 if system( 'node -e 0 >/dev/null 2>&1' ) != 0;

    my $js = File::Temp->new( SUFFIX => '.js' );
    print {$js} <<'EOT'; # the old name is what is tested
const fs = require('fs'), vm = require('vm');
const words = word => JSON.stringify({ core: { warning: word, ok: word, confirmation_required: word, yes: word, no: word } });
const pages = [
    ['only the old variable, before the script', 'imscp_i18n = ' + words('old'), '', 'old'],
    ['only the old variable, after the script', '', 'imscp_i18n = ' + words('old'), 'old'],
    ['only the old variable, with var, after the script', '', 'var imscp_i18n = ' + words('old'), 'old'],
    ['only the new variable', 'serverplane_i18n = ' + words('new'), '', 'new'],
    ['both variables', 'serverplane_i18n = ' + words('new') + '; imscp_i18n = ' + words('old'), '', 'new'],
    ['both variables, after the script', '', 'imscp_i18n = ' + words('old') + '; serverplane_i18n = ' + words('new'), 'new'],
    ['the new variable, with var, after the script', '', 'var serverplane_i18n = ' + words('new'), 'new'],
];
for (const file of process.argv.slice(2)) {
    for (const [page, before, after, expected] of pages) {
        // As much of jQuery as the dialogs need. A function given to it would
        // run when the document is ready; there is no document.
        const seen = [];
        const element = { dialog: o => { seen.push(...o.buttons.map(b => b.text)); return element; }, html: () => element };
        const jQuery = (what, attributes) => { if (attributes) seen.push(attributes.title); return element; };
        const context = vm.createContext({ jQuery });
        let got;
        try {
            vm.runInContext('var window = this;', context);
            vm.runInContext(before, context);
            vm.runInContext(fs.readFileSync(file, 'utf8'), context, { filename: file });
            vm.runInContext(after, context);
            vm.runInContext('alert("x"); jQuery.imscp.confirm("x", function () {});', context);
            got = seen.join(' ');
        } catch (e) {
            got = String(e);
        }
        const ok = got === Array(5).fill(expected).join(' ');
        console.log((ok ? 'ok' : 'not ok') + ' - ' + file.replace(/.*\//, '') + ': ' + page + (ok ? '' : ': ' + got));
    }
}
EOT
    close $js;
    my @results = `node '$js' '$theme/assets/js/imscp.js' '$theme/assets/js/imscp.min.js'`;
    is( scalar @results, 14, 'node ran both scripts' );
    chomp @results;
    ok( !/^not ok/, s/^(?:not )?ok - //r ) for @results;
}

done_testing();
