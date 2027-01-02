#!/usr/bin/perl

# The former name of the product is in no tracked file, and in no file's name,
# except where a list below allows it and says why. An allowance that nothing
# needs any more fails too, so that the lists stay as short as they can be.
#
# A line that has to keep an old name says so in a comment: "old name". Do that,
# rather than add to the lists, where a comment is possible.

use strict;
use warnings;
use FindBin;
use Test::More;

my $name = qr/i-?mscp/i;

# Files that may have it anywhere in their text. [ pattern of the path, reason ]
my @files = (
    [ qr{^engine/PerlLib/ServerPlane/Compat\.pm$}, 'makes the old names of the engine work' ],
    [ qr{^gui/src/Autoloader/BcAutoloader\.php$}, 'makes the old names of the panel work' ],
    [ qr{^gui/include/BcAutoload\.php$},    'registers that autoloader' ],
    [ qr{^(?:docker|test)/.*old-names[^/]*$}, 'tests that the old names work' ],
    [ qr{^test/perl/unit/ServerPlane-(?:InstalledNames|Service-oldNames)\.t$}, 'tests that the old names work' ],
    [ qr{^test/perl/unit/ServerPlane-Migration[\w-]*\.t$}, 'tests what serverplane-migrate does with an old server' ],
    [ qr{^docker/ci/migrate-(?:compare|fixture)\.sh$|^docker/ci/migrate/}, 'works on an old server that is then migrated' ],
    [ qr{^test/perl/unit/old-(?:settings|markers)\.t$}, 'tests that the old names work' ],
    [ qr{^test/php/OldSettingsTest\.php$},  'tests that the old names work' ],
    [ qr{^test/ci/(?:dev-server-old-stack|image-layout)\.t$}, 'tests what the Docker tools do with an old server' ],
    [ qr{^test/perl/unit/autoinstaller-Functions-(?:obsolete|oldServer|skeleton)\.t$}, 'tests what the installer does with an old server' ],
    [ qr{^test/(?:perl/unit/brand-strings|ci/brand(?:-i18n|-pages)?|ci/composer-names)\.t$}, 'looks for the old name' ],
    [ qr{^test/perl/unit/(?:installed-names|leftovers)\.t$}, 'looks for the old name' ],
    [ qr{^tools/rename-(?:code|installed)-names\.pl$}, 'looks for the old name' ],
    [ qr{^autoinstaller/skel-checksums\.(?:txt|sh)$}, 'describes files that older versions installed' ],
    [ qr{^gui/src/Update/DatabaseUpdate\.php$}, 'changes databases of older versions' ],
    [ qr{^test/php/DatabaseUpdateTest\.php$}, 'tests that' ],
    [ qr{^gui/patches/},                    'patches for files of other projects' ],
    [ qr{^configs/ubuntu/default/vsftpd/patches/}, 'patches for files of other projects' ],
    [ qr{^gui/composer-packages/[^/]+/README\.md$}, 'says where the package comes from' ],
    [ qr{^(?:AUTHORS|CHANGELOG)$},          'credits and history' ],
    [ qr{^docs/(?:Changelog-1\.\d\.x|1\.\d\.x_errata\.md)$}, 'history' ],
    [ qr{^docs/migration\.md$},             'tells administrators how to leave the old version' ],
    [ qr{^docs/superpowers/},               'designs and plans, some of them for the rename' ],
    [ qr{^\.serena/},                       'notes of a developer tool, not part of the product' ]
);

# Text that may be in any file, or in those that the third item names. What is
# left of a line without it is searched. [ pattern, reason, pattern of the path ]
my $translation = qr{^i18n/.*\.pot?$};
my @text = (
    # A minified script is one long line
    [ qr{^.*\bold name\b.*$}i,              'the line says that it keeps an old name', qr{(?<!\.min\.js)$} ],
    [ qr{\bimscp_i18n/\* old name \*/},     'the same, minified' ],

    # Licences and credits
    [ qr{i-MSCP - internet Multi Server Control Panel}, 'licence header' ],
    [ qr{Based on i-MSCP, (?:©|\(c\)) 2010}, 'the attribution' ],
    [ qr{© 2010-20\d\d, Laurent Declercq \(i-MSCP™\)}, 'copyright' ],
    [ qr{by i-MSCP(?: Team)? \|},           'copyright' ],
    [ qr{i-MSCP is a trademark of its owner}, 'trademark' ],
    [ qr{ServerPlane is derived from i-MSCP}, 'attribution' ],
    [ qr{i-MSCP Team},                      'copyright and authors' ],
    [ qr{for i-MSCP project},               'author of a script' ],
    [ qr{[\w.\@/:-]*\bi-mscp\.net\b},       'addresses in credits and of old issues' ],
    [ qr{https?://github\.com/i-MSCP/[\w/#.-]+}, 'links to the original repositories' ],
    [ qr{Last-Translator: i-MSCP\b},        'credits of a translation', $translation ],

    # History
    [ qr{[Ss]ince i-?MSCP \d[\d.]+},        'the version that made a change' ],
    [ qr{i-MSCP API 1\.0\.7},               'the version that made a change' ],
    [ qr{previous i-MSCP versions},         'what older versions did' ],
    [ qr{next i-MSCP minor version \(1\.5},  'what older versions announced' ],

    # Packages and repositories of others
    [ qr{(?<![\w.-])imscp/(?:roundcube(?:-plugin-installer)?|rainloop|composer-installers|phpmyadmin|monsta-ftp|\*)}, 'Composer packages' ],
    [ qr{/github/official/imscp-(?:roundcube|rainloop)\b}, 'local clones of those packages' ],
    [ qr{\bi-MSCP/(?:phpmyadmin|rainloop) repository}, 'says where a package came from' ],
    [ qr{\bi-mscp-3rd-party/monsta-ftp},    'says where a package came from' ],
    [ qr{\bsaygoweb/imscp(?:-ci)?\b},       'the repository before this one, and its image' ],
    [ qr{\bimscp-(?:php-version|letsencrypt)\b}, 'repositories of plugins' ],

    # Translations
    [ qr{^\[i-MSCP\.1_5_x\]$},              'name of the Transifex resource' ],
    [ qr{transifex\.com/i-mscp/},           'address of the Transifex project' ],
    [ qr{Project-Id-Version: i-MSCP },      'header that Transifex wrote', $translation ],
    [ qr{/etc/imscp/i[mn]scp\.conf\b},      'a message that the panel no longer has', $translation ],

    # Old names that plugins use, on lines that cannot have a comment, or that
    # explain themselves
    [ qr{\bimscp-lib\.php\b},               'the library by the name that plugins include' ],
    [ qr{"iMSCP\\\\Plugin\\\\"},            'namespace of plugins; JSON has no comments' ],
    [ qr{['"]iMSCP_Plugin_},                'class names of plugins' ],
    [ qr{\bon(?:Before|After)\w+ImscpUnixUser\b}, 'events that were renamed' ],
    [ qr{Events renamed from i-MSCP},       'heads the list of those' ],
    [ qr{\$\.imscp(?=\s*=\s*\$\.serverplane)}, 'the JavaScript object by its old name' ],
    [ qr{\bo\.imscp(?=\s*=\s*o\.serverplane)}, 'the same, minified' ],
    [ qr{^imscp-arpl(?:_destination_\w+)?(?= )}, 'the autoreply transport by its old name; Postfix has no comments at the end of a line' ],
    [ qr{^Alias=imscp_\w+\.service$},       'old name of a service; a unit has no comments at the end of a line' ],

    # What older versions left on a server
    [ qr{/imscp[_]logo},                    'images of older versions, to be removed' ],
    [ qr{'Welcome to i-MSCP\b},              'default value of older versions, to be replaced' ],
    [ qr{'iMSCP/Validate/'},                'in code that is commented out' ]
);

# Files that may have it in their own names
my @names = (
    [ qr{^engine/PerlLib/iMSCP/},           'loads each engine module by its old name, for plugins' ],
    [ qr{^gui/include/imscp-lib\.php$},     'the library by the name that plugins include' ],
    [ qr{^gui/public/admin/imscp_(?:debugger|updates)\.php$}, 'old address of a page, forwards to the new one' ],
    [ qr{^gui/themes/default/assets/js/imscp(?:\.min)?\.js$}, 'link, for the pages of plugins' ],
    [ qr{^docker/(?:imscp|scripts/install-imscp\.sh)$}, 'old name of a command, runs the new one' ]
);

my $root = "$FindBin::Bin/../../..";

# A worktree that is mounted in a container without its repository has no list of
# tracked files. CI has a whole checkout.
if ( -f "$root/.git" ) {
    open my $h, '<', "$root/.git" or die "$root/.git: $!";
    my ( $dir ) = <$h> =~ /^gitdir: (.+)$/;
    $dir = "$root/$dir" unless $dir =~ m{^/};
    plan( skip_all => "the repository of this worktree is not here ($dir)" ) unless -d $dir;
}

# The checkout may belong to another user, as in the unit test's container
sub git
{
    open my $h, '-|', 'git', '-c', 'safe.directory=*', '-C', $root, @_ or die "git: $!";
    local $/;
    my $out = <$h>;
    close $h or die "git $_[0] failed\n";
    $out // '';
}

my ( %used, @left );

sub allowed
{
    my ( $list, $path ) = @_;
    my @found = grep { $path =~ $_->[0] } @{ $list };
    $used{$_}++ for @found;
    scalar @found;
}

my @tracked = split /\0/, git( 'ls-files', '-z' );
cmp_ok( scalar @tracked, '>', 1000, 'git lists the files' );
for ( grep { $_ =~ $name } @tracked ) {
    push @left, "$_: the file's name" unless allowed( \@names, $_ );
}

# -I: not in binary files. -z ends the path with a NUL.
for ( split /\n/, git( 'grep', '-zIniE', 'i-?mscp' )) {
    my ( $path, $number, $line ) = split /\0/, $_, 3;
    next if allowed( \@files, $path );
    for my $text ( @text ) {
        next if $text->[2] && $path !~ $text->[2];
        $line =~ s/$text->[0]//g and $used{$text}++;
    }
    push @left, "$path:$number: " . substr( $line, 0, 160 ) if $line =~ $name;
}

is( scalar @left, 0, 'the old name is only where it is allowed' )
    or diag( map { "  $_\n" } @left );
my @unused = grep { !$used{$_} } @files, @text, @names;
is( scalar @unused, 0, 'every allowance is used' )
    or diag( map { "  $_->[0] ($_->[1])\n" } @unused );

done_testing();
