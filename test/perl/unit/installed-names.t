#!/usr/bin/perl

# Unit tests for tools/rename-installed-names.pl, on a small repository of its
# own: one line for each thing it renames, and one for each that it keeps.

use strict;
use warnings;
use File::Basename 'dirname';
use File::Path 'make_path';
use File::Temp;
use FindBin;
use Test::More;

my $script = "$FindBin::Bin/../../../tools/rename-installed-names.pl";
my $root = File::Temp->newdir();

# test/ci/brand.t lets nothing refer to the old logos
my $oldLogo = 'imscp' . '_logo';
my $licence = '# i-MSCP - internet Multi Server Control Panel';

# Path => [ content before, path after, content after ]. Without the last two,
# the file stays as it is.
my %files = (
    # Renamed
    'configs/debian/default/imscp.conf'                  => [
        <<'EOT', 'configs/debian/default/serverplane.conf', <<'EOT'
# i-MSCP daemon
IMSCP_USER = imscp
IMSCP_HOMEDIR = /var/local/imscp
BACKUP_IMSCP = yes
CONF_DIR = /etc/imscp
EOT
# ServerPlane daemon
SERVERPLANE_USER = serverplane
SERVERPLANE_HOMEDIR = /var/local/serverplane
BACKUP_SERVERPLANE = yes
CONF_DIR = /etc/serverplane
EOT
    ],
    'configs/debian/default/systemd/imscp_panel.service' => [
        "PIDFile=/run/imscp/imscp_panel.pid\nAlias=imscp_panel.service\n",
        'configs/debian/default/systemd/serverplane_panel.service',
        "PIDFile=/run/serverplane/serverplane_panel.pid\nAlias=imscp_panel.service\n"
    ],
    'configs/debian/default/postfix/master.cf'           => [
        "imscp-arpl unix - n\n user={UID}:{IMSCP_GROUP}\n", undef,
        "serverplane-arpl unix - n\n user={UID}:{SERVERPLANE_GROUP}\n"
    ],
    'engine/tools/imscp-net-traffic-logger'              => [
        "for my \$chain ( qw/ IMSCP_INPUT IMSCP_OUTPUT / ) {\n",
        'engine/tools/serverplane-net-traffic-logger',
        "for my \$chain ( qw/ SERVERPLANE_INPUT SERVERPLANE_OUTPUT / ) {\n"
    ],
    'engine/PerlLib/Servers/some.pm'                     => [
        <<'EOT', undef, <<'EOT'
# imscp [x] entry BEGIN
// imscp [x] entry ENDING
# i-MSCP [x] entry BEGIN
qr/# i-MSCP \[x\] entry ENDING/
### START i-MSCP PROTECTION ###
$::imscpDBKey, $::imscpDBiv, $ENV{'IMSCP_SETUP'}
my $iMSCP_FH = $self->_setupIsImscpDatabase( 'imscp_user' );
 i-MSCP server. Made by an i-MSCP user
'~i-mscp-'
require 'engine/setup/imscp-setup-functions.pl';
"$dir/frontend/imscp_fastcgi.nginx" "/etc/imscp/*"
EOT
# serverplane [x] entry BEGIN
// serverplane [x] entry ENDING
# serverplane [x] entry BEGIN
qr/# serverplane \[x\] entry ENDING/
### START ServerPlane PROTECTION ###
$::serverplaneDBKey, $::serverplaneDBiv, $ENV{'SERVERPLANE_SETUP'}
my $ServerPlane_FH = $self->_setupIsServerplaneDatabase( 'serverplane_user' );
 ServerPlane server. Made by a ServerPlane user
'~serverplane-'
require 'engine/setup/serverplane-setup-functions.pl';
"$dir/frontend/serverplane_fastcgi.nginx" "/etc/serverplane/*"
EOT
    ],
    'gui/src/Assertion/AdminCanViewImscpUpdates.php'     => [
        "class AdminCanViewImscpUpdates // \@package iMSCP\n'iMSCP_Session', 'uri' => '/admin/imscp_updates.php'\n",
        'gui/src/Assertion/AdminCanViewServerplaneUpdates.php',
        "class AdminCanViewServerplaneUpdates // \@package ServerPlane\n"
            . "'ServerPlane_Session', 'uri' => '/admin/serverplane_updates.php'\n"
    ],
    'i18n/iMSCP.pot'                                     => [
        "msgid \"/etc/imscp/imscp.conf\"\n", 'i18n/ServerPlane.pot', "msgid \"/etc/imscp/imscp.conf\"\n"
    ],
    'i18n/.tx/config'                                    => [
        "[i-MSCP.1_5_x]\nsource_file = iMSCP.pot\n", undef, "[i-MSCP.1_5_x]\nsource_file = ServerPlane.pot\n"
    ],
    'imscp-autoinstall'                                  => [
        "$licence\n imscp-autoinstall - i-MSCP installer\n", 'serverplane-autoinstall',
        "$licence\n serverplane-autoinstall - ServerPlane installer\n"
    ],

    # Kept: licences, credits and history
    'engine/PerlLib/Servers/credits.pm'                  => [ <<"EOT" ],
$licence
# Copyright (C) 2010-2019 by i-MSCP Team
# Portions created by the i-MSCP Team are Copyright (C) 2010-2017 by
 * \@copyright 2010-2015 by i-MSCP | http://i-mscp.net
 * \@author i-MSCP Team
 i-MSCP Team <team\@i-mscp.net>
Based on i-MSCP, © 2010-2020 Laurent Declercq
i-MSCP is a trademark of its owner.
ServerPlane is derived from i-MSCP
Re-written by Laurent Declercq for i-MSCP project.
# Limit released since i-MSCP 1.4.4, \@since iMSCP 1.0.1.6
# requires the i-MSCP API 1.0.7, from i-MSCP version 1.3.8
# Due to a mistake in previous i-MSCP versions
# an i-MSCP 1.5 plugin, legacy i-MSCP classes
EOT
    'AUTHORS'                                            => [ "i-MSCP Team\n" ],
    'CHANGELOG'                                          => [ "Fixed: imscp_panel\n" ],
    'docs/Changelog-1.4.x'                               => [ "Fixed: imscp_panel\n" ],

    # Renamed: the Docker tooling and CI. Kept there: the plugins' repositories
    'docker/ci/some.sh'                                  => [
        "SCRIPTS=/usr/local/lib/imscp-docker\nCONTAINER=imscp-ci-x # IMSCP_X: old name\ntest .. imscp-php-version\n", undef,
        "SCRIPTS=/usr/local/lib/serverplane-docker\nCONTAINER=imscp-ci-x # IMSCP_X: old name\ntest .. imscp-php-version\n"
    ],
    '.github/workflows/some.yml'                         => [
        "- imscp-autoinstall\n# ghcr.io/saygoweb/imscp-ci\n", undef,
        "- serverplane-autoinstall\n# ghcr.io/saygoweb/imscp-ci\n"
    ],
    'test/run.sh'                                        => [
        "MARKER=/etc/imscp/ci-image\n", undef, "MARKER=/etc/serverplane/ci-image\n"
    ],

    # Kept: packages, links and repositories
    'engine/PerlLib/Package/Webmail.pm'                  => [ <<'EOT' ],
$composer->require( 'imscp/roundcube' ); 'imscp/rainloop'
"$GUI_ROOT_DIR/vendor/imscp/roundcube/src" "$GUI_ROOT_DIR/vendor/imscp/rainloop/src"
$composer->update( 'serverplane/*', 'imscp/*' );
# The i-MSCP/phpmyadmin repository, i-mscp-3rd-party/monsta-ftp
# See http://youtrack.i-mscp.net/issue/IP-1503 and i18n@i-mscp.net
# See https://github.com/i-MSCP/imscp/commit/39185a and saygoweb/imscp-sgw
url => '/github/official/imscp-roundcube',
EOT
    'gui/composer.json'                                  => [
        "\"iMSCP\\\\Plugin\\\\\": \"plugins/\",\n\"imscp/composer-installers\": true,\n"
    ],

    # Kept: the old code names, and what says that it is an old name
    'engine/PerlLib/iMSCP/File.pm'                       => [ "use ServerPlane::Compat; # imscp\n" ],
    'engine/PerlLib/ServerPlane/Compat.pm'               => [ "_joinHash( 'imscpConfig', 'serverplaneConfig' );\n" ],
    'gui/src/Autoloader/BcAutoloader.php'                => [ "'iMSCP_Registry' => 1\n" ],
    'gui/include/imscp-lib.php'                          => [ "<?php // imscp\n" ],
    'gui/public/plugin.php'                              => [ <<'EOT' ],
require __DIR__ . '/../library/imscp-lib.php';
strpos($class, 'iMSCP_Plugin_'); iMSCP\Registry::get(); iMSCP::File
onBeforeAddImscpUnixUser => 1,
$.imscp = $.serverplane = {
EOT
    'test/perl/unit/old-names.t'                         => [ "use iMSCP::File; # imscp\n" ],
    'gui/public/admin/imscp_debugger.php'                => [
        "<?php\n// Old name of serverplane_debugger.php.\nheader('imscp');\n"
    ],

    # Kept: what removes files of older versions, by a comment; and data
    'autoinstaller/Functions.pm'                         => [
        <<"EOT", undef, <<"EOT"
        "\$::serverplaneConfig{'CONF_DIR'}/imscp.old.conf", # old name
        '/var/local/imscp/packages', # old name
        "\$::serverplaneConfig{'IMSCP_HOMEDIR'}/packages/.composer",
                if ( \$file =~ m{/${oldLogo}(?:32|90)\\.png\\z} ) {
EOT
        "\$::serverplaneConfig{'CONF_DIR'}/imscp.old.conf", # old name
        '/var/local/imscp/packages', # old name
        "\$::serverplaneConfig{'SERVERPLANE_HOMEDIR'}/packages/.composer",
                if ( \$file =~ m{/${oldLogo}(?:32|90)\\.png\\z} ) {
EOT
    ],
    'autoinstaller/skel-checksums.txt'                   => [ "6677  alias/htdocs/images/${oldLogo}32.png\n" ],
    'engine/PerlLib/Servers/ftpd.pm'                     => [ "\$value eq 'Welcome to i-MSCP FTP server'\n" ],
    'gui/patches/001.patch'                              => [ "+imscp\n" ],
    'gui/src/Update/DatabaseUpdate.php'                  => [ "WHERE name = 'PORT_IMSCP_DAEMON'\n" ],

    # Kept: not this script's to change
    'docker/imscp'                                       => [ "#!/bin/sh\n# Old name of docker/serverplane\n/etc/imscp\n" ],
    'docs/superpowers/plan.md'                           => [ "/etc/imscp\n" ],
    'test/ci/brand.t'                                    => [ "/etc/imscp\n" ]
);

sub slurp { open my $h, '<', $_[0] or return "$_[0]: $!"; local $/; <$h> // '' }

sub tree { my %tree; $tree{$_} = slurp( "$root/$_" ) for split /\0/, `git -C '$root' ls-files -zco`; \%tree }

while ( my ( $path, $file ) = each %files ) {
    make_path( dirname( "$root/$path" ));
    open my $h, '>', "$root/$path" or die "$path: $!";
    print {$h} $file->[0];
    close $h;
}
make_path( "$root/gui/themes/default/assets/js" );
symlink 'serverplane.js', "$root/gui/themes/default/assets/js/imscp.js" or die "symlink: $!";
system( 'git', 'init', '-q', "$root" ) == 0 or die 'git init failed';
system( 'git', '-C', "$root", 'add', '.' ) == 0 or die 'git add failed';

my $before = tree();
my $out = `$^X '$script' --check --root '$root' 2>&1`;
is( $? >> 8, 1, '--check exits 1 when there is something to rename' ) or diag( $out );
like( $out, qr{^move imscp-autoinstall -> serverplane-autoinstall$}m, '  and lists it' );
is_deeply( tree(), $before, '  and changes nothing' );

$out = `$^X '$script' --root '$root' 2>&1`;
is( $?, 0, 'the script runs' ) or diag( $out );

my $after = tree();
for my $path ( sort keys %files ) {
    my ( $old, $newPath, $new ) = @{ $files{$path} };
    $newPath //= $path;
    is( delete $after->{$newPath}, $new // $old, $newPath eq $path ? $path : "$path -> $newPath" );
}
is( readlink( "$root/gui/themes/default/assets/js/imscp.js" ), 'serverplane.js', 'a link by an old name stays' );
delete $after->{'gui/themes/default/assets/js/imscp.js'};
is_deeply( [ sort keys %{ $after } ], [], 'no other file is left or made' );

$before = tree();
is( `$^X '$script' --root '$root' 2>&1`, '', 'a second run has nothing to do' );
is_deeply( tree(), $before, '  and changes nothing' );
is( `$^X '$script' --check --root '$root' 2>&1`, '', '--check lists nothing' );
is( $? >> 8, 0, '  and exits 0' );

# A merge can bring a file back under its old name
open my $h, '>', "$root/imscp-autoinstall" or die $!;
print {$h} "x\n";
close $h;
like( `$^X '$script' --root '$root' 2>&1`, qr/serverplane-autoinstall exists already/, 'it does not overwrite a file' );
isnt( $?, 0, '  but fails' );

done_testing();
