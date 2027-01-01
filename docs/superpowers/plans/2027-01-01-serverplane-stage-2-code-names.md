# ServerPlane Stage 2 (Code Names) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use cjp:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task, wave by wave per the Execution Schedule. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** All running code uses ServerPlane names, and plugins and listeners written for i-MSCP work unmodified.

**Architecture:** A committed, repeatable script does the mechanical rename, so branches written under the old names can be renamed after merging. Small compatibility layers then make each old name the same thing as the new one: a shared Perl symbol table plus one stub file per module, PHP class aliases declared when a class loads, and references for the JavaScript objects.

**Tech Stack:** Perl 5.32–5.40, PHP 7.4 (panel), Composer 2.2, jQuery, bash and sh, GitHub Actions.

**Spec:** `docs/superpowers/specs/2027-01-01-serverplane-rename-design.md`, "Stage 2: code names".

## Decisions to check

- **Roundcube and RainLoop keep their internal package names** (`imscp/roundcube`, `imscp/rainloop`). The spec originally wanted new names on a new branch of each fork. Composer names every branch after the default branch, so that cannot work, and renaming the default branch would break installs of every existing release. Nothing is pushed to the forks. No user sees these names.
- **No deprecation notices.** The spec originally had old names log one. In Perl, `Modules/Plugin.pm` turns a plugin's warning into a failure. In PHP the alias is declared when a class loads, so nothing shows whether a plugin used it.
- **Old names go in 2.0.0.**
- **Kept until stage 3:** installed paths, services, commands, `imscp.conf` and its keys, `IMSCP_CONF`, `IMSCP_SETUP`, `IMSCP_PKG_DEVELOPMENT`, `IMSCP_DIALOG_FORCE_WHIPTAIL`, cache and session ids, page names such as `imscp_updates.php`, and the container, image, service and mount names of the development stack.
- **PR #3 (`feat/tool-php-versions`) stays out.** It will be dealt with later. When it comes back, merge it, run `tools/rename-code-names.pl`, and run the tests.

## Global Constraints

- New names, exactly: Perl `ServerPlane::`; PHP `ServerPlane\`; `%::serverplaneConfig`, `%::serverplaneOldConfig`; `serverplane-lib.php`; `jQuery.serverplane`, `serverplane_i18n`; Composer `serverplane/*`; `SERVERPLANE_*`.
- A module or class must never be loaded twice. Old and new names are the same package, class, hash or object.
- `ref()` and `get_class()` return the new name.
- The seven plugins are not edited in this stage. They must pass their own tests unmodified.
- A line that must keep an old name has "old name" in a comment, so that the rename script leaves it alone.
- Do not rename anything in `docs/`, `CHANGELOG*`, `AUTHORS`, licences, `gui/patches/` or `i18n/`.
- Commits end with a `Co-Authored-By:` line naming the model that wrote them.
- Keep the 1-minute load average below 10. Do not commit `.serena/project.yml` or `.claude/`.

## Review Focus

- A plugin's own cron script loads `iMSCP/File.pm` before any engine code: it must get the real module (Task 1, `old-names.t`).
- Code that names `iMSCP::Debug::getMessageByType` before the engine is loaded must still reach it. The first prototype failed here with SGW_LetsEncrypt (Task 1, `old-names-early.t`).
- Upgrading a server that has the old Composer packages must work. The first prototype stopped with "blocked by your allow-plugins config"; a fresh install does not show it (Tasks 4 and 6).
- A listener registered under both names of an event must run once (Task 3, `old-names-events.t`).
- An existing `docker/.env` with `IMSCP_*` names must keep working (Task 5, `old-names-env.t`).

## Execution Schedule

| Wave | Tasks | Model | Notes |
|------|-------|-------|-------|
| 1 | Task 1 | sonnet | Alone: it touches about 600 files that everything else builds on |
| 2 | Tasks 2, 3, 4, 5 | sonnet | Parallel in separate worktrees: no shared files. Tasks 2 and 4 do not both edit `gui/composer.json`; Task 1 makes Task 2's change there |
| CP1 | — | — | plan base..end of wave 2. Code review (medium) and spec check of "Stage 2: code names". Not concurrent with wave 3, which tests what it reviews |
| 3 | Task 6 | opus | Upgrade test, docs; needs everything above |
| CP2 | — | — | plan base..end of wave 3. Code review (medium) and the full stage 2 spec |
| 4 | Controller | — | All tests, all seven plugins, a browser check, then push and open the PR into `feat/serverplane-rebrand`. Merge only as the user asks |

The code below ran in a prototype: unit, PHP and CI tests, a fresh install, an upgrade from the current version, and all seven plugins' tests. Task 5 is the exception: only its renaming command and `env-names.sh` were tried, not the forwarders, the fallbacks or the workflow input.

---

### Task 1: Rename script, rename, and the Perl names

**Files:**
- Create: `tools/rename-code-names.pl` (mode 755), `engine/PerlLib/ServerPlane/Compat.pm`
- Create (by the script): `engine/PerlLib/iMSCP/**/*.pm`
- Modify: about 550 files (by the script); `engine/PerlLib/ServerPlane/Bootstrapper.pm`, `engine/PerlLib/ServerPlane/EventManager.pm`, `gui/composer.json`
- Test: `test/perl/unit/old-names.t`, `test/perl/unit/old-names-early.t`, `test/ci/old-names-rename.t`

**Interfaces:**
- Produces: `tools/rename-code-names.pl [--check]` (exit 1 when anything would change); `ServerPlane::Compat`, loaded for its effect; the renamed files `gui/include/serverplane-lib.php`, `gui/themes/default/assets/js/serverplane.js` and `serverplane.min.js`, `test/perl/lib/ServerPlaneTest/`; registry key `ServerPlane_Application`.

- [ ] **Step 1: Write the tests**

`test/perl/unit/old-names.t`:

```perl
#!/usr/bin/perl

# The engine's i-MSCP names: the same packages, loaded once, by either name.
# The old name comes first here, as it does in a plugin's own script.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use File::Find 'find';
use Test::More;
use iMSCP::File;
use iMSCP::Debug qw/ debug /;
use iMSCP::EventManager;
use ServerPlane::EventManager;

my $file = iMSCP::File->new( filename => '/nonexistent' );
is( ref $file, 'ServerPlane::File', 'ref() gives the new name' );
ok( $file->isa( $_ ), "isa $_" ) for qw/ iMSCP::File ServerPlane::File /;
ok( ServerPlane::File->new( filename => 'x' )->isa( 'iMSCP::File' ), 'a new object is an old one' );
is( \&debug, \&ServerPlane::Debug::debug, 'imports are the same functions' );

{
    no warnings 'once';
    %::serverplaneConfig = ( CONF_DIR => '/nonexistent' );
    is( $::imscpConfig{'CONF_DIR'}, '/nonexistent', 'one configuration hash' );
    $::imscpOldConfig{'Version'} = '1.6.9';
    is( $::serverplaneOldConfig{'Version'}, '1.6.9', 'one old configuration hash' );
}

is( iMSCP::EventManager->getInstance(), ServerPlane::EventManager->getInstance(), 'one event manager' );

{
    package iMSCP::Mine;
    our @ISA = ( 'iMSCP::File' );
}
ok( iMSCP::Mine->new( filename => 'x' )->isa( 'ServerPlane::File' ), 'a subclass by the old name' );

{
    no warnings qw/ redefine once /;
    local *iMSCP::File::save = sub { 'replaced' };
    is( ServerPlane::File->new( filename => 'x' )->save(), 'replaced', 'replacing an old-named method' );
}

# Every module, by its old name
my $lib = "$FindBin::Bin/../../../engine/PerlLib";
my @modules;
find( { no_chdir => 1, wanted => sub {
    push @modules, $1 if m{^\Q$lib\E/ServerPlane/(.+\.pm)$} && $1 ne 'Compat.pm';
} }, $lib );
cmp_ok( scalar @modules, '>', 50, 'found the modules' );
for my $module ( sort @modules ) {
    ok( eval { require "iMSCP/$module" }, "iMSCP/$module loads" ) or diag( $@ );
    ok( $INC{"ServerPlane/$module"}, '  and is the new one' );
}

done_testing();
```

`test/perl/unit/old-names-early.t`:

```perl
#!/usr/bin/perl

# Code compiled before the engine is loaded may already name old things. Loading
# the engine afterwards must connect them. SGW_LetsEncrypt's tests do this.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use Test::More;

{
    package iMSCP::Early;
    our @ISA = ( 'iMSCP::File' );
    our $VALUE = 7;
    sub hi { 'hi' }
}
my $early = bless {}, 'iMSCP::Early';

sub message { scalar iMSCP::Debug::getMessageByType( 'error' ) }
sub config { no warnings 'once'; $main::imscpConfig{'X'} }
sub file { iMSCP::File->new( filename => 'x' ) }

require ServerPlane::EventManager;
require ServerPlane::File;
require ServerPlane::Debug;

open my $stderr, '>&', \*STDERR or die $!;
close STDERR;
open STDERR, '>', '/dev/null' or die $!;
ServerPlane::Debug::error( 'boom' );
open STDERR, '>&', $stderr or die $!;

like( message(), qr/boom/, 'a function named before it existed' );
{ no warnings 'once'; $::serverplaneConfig{'X'} = 5; }
is( config(), 5, 'the configuration hash, named before' );
isa_ok( file(), 'ServerPlane::File' );
is( $iMSCP::Early::VALUE, 7, 'a variable in an early package survives' );
is( $early->hi(), 'hi', 'an early object keeps its methods' );
ok( $early->can( 'save' ), 'and inherits from a class loaded later' );

done_testing();
```

`test/ci/old-names-rename.t`:

```perl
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
```

- [ ] **Step 2: Run them and see them fail**

```bash
unit() { docker run --rm --user 65534:65534 -e HOME=/tmp --entrypoint sh -v "$PWD:/src:ro" -w /src ghcr.io/saygoweb/serverplane-ci:trixie test/run.sh unit "$@"; }
unit test/perl/unit/old-names.t test/perl/unit/old-names-early.t
sh test/run.sh ci
```

Expected: both unit tests fail with "Can't locate ServerPlane/EventManager.pm"; `old-names-rename.t` fails because the script does not exist.

- [ ] **Step 3: Write `tools/rename-code-names.pl`**

```perl
#!/usr/bin/perl

# Rename i-MSCP's code names to ServerPlane's. Run it after merging a branch
# that was written under the old names. A second run changes nothing.
#
#   tools/rename-code-names.pl            rename, and write the iMSCP/*.pm stubs
#   tools/rename-code-names.pl --check    change nothing; list what would change
#                                         and exit 1 if there is anything
#
# A line that must keep an old name carries the words "old name" in a comment.

use strict;
use warnings;
use File::Basename qw/ dirname /;
use File::Path qw/ make_path /;
use FindBin;

chdir "$FindBin::Bin/.." or die "chdir: $!";
my $check = ( $ARGV[0] // '' ) eq '--check';
my $changes = 0;

# Files that are about the old names, or that are history
my $SKIP = qr{
    ^(?:docs|i18n|design|gui/patches|gui/vendor|\.serena)/
    | ^(?:CHANGELOG|AUTHORS|LICENSE)
    | ^tools/rename-code-names\.pl$
    | ^engine/PerlLib/ServerPlane/Compat\.pm$
    | ^gui/src/Autoloader/BcAutoloader\.php$
    | ^gui/include/imscp-lib\.php$
    | old-names
    | \.(?:png|ico|gif|jpg|svg|woff2|ttf|sfd|phar|mo|po|pot)$
}x;

my @MOVES = (
    [ qr{^engine/PerlLib/iMSCP/}, 'engine/PerlLib/ServerPlane/' ],
    [ qr{^test/perl/lib/iMSCPTest(?=/|\.pm$)}, 'test/perl/lib/ServerPlaneTest' ],
    [ qr{^test/perl/unit/iMSCP(?=Test-|-)}, 'test/perl/unit/ServerPlane' ],
    [ qr{^test/perl/integration/iMSCP(?=Test-|-)}, 'test/perl/integration/ServerPlane' ],
    [ qr{^gui/include/imscp-lib\.php$}, 'gui/include/serverplane-lib.php' ],
    [ qr{^test/php/stubs/imscp-lib\.php$}, 'test/php/stubs/serverplane-lib.php' ],
    [ qr{^gui/themes/default/assets/js/imscp(?=(?:\.min)?\.js$)}, 'gui/themes/default/assets/js/serverplane' ]
);

sub slurp { open my $h, '<:raw', $_[0] or die "$_[0]: $!"; local $/; <$h> // '' }

sub spew
{
    my ( $file, $content ) = @_;
    make_path( dirname( $file ));
    open my $h, '>:raw', $file or die "$file: $!";
    print {$h} $content;
    close $h or die "$file: $!";
}

sub note { $changes++; print "$_[0]\n" }

sub files { split /\0/, `git ls-files -z --cached --others --exclude-standard` }

# The small files that stand in for a renamed one
sub is_stub { slurp( $_[0] ) =~ /^(?:<\?php\n)?(?:#|\/\/) Old name of / }

# 1. File names
for my $old ( files() ) {
    next unless -f $old;
    my $new = $old;
    $new =~ s/$_->[0]/$_->[1]/ for @MOVES;
    next if $new eq $old || is_stub( $old );
    note( "move $old -> $new" );
    next if $check;
    die "$new exists already; merge $old into it by hand\n" if -e $new;
    make_path( dirname( $new ));
    system( 'git', 'mv', $old, $new ) == 0 or die "git mv $old failed";
}

# 2. Contents
for my $file ( files() ) {
    next if $file =~ $SKIP || -l $file || !-f $file;
    my $text = slurp( $file );
    next if $text =~ /\0/ || is_stub( $file );
    my $panel = $file =~ m{^(?:gui|test/php|docker|engine/setup)/|^test/panel-sweep\.sh$};

    my $new = join '', map {
        unless ( /old name/i || /"iMSCP\\\\Plugin\\\\"/ ) {
            # Perl packages and files, PHP namespaces
            s/\biMSCPTest\b/ServerPlaneTest/g;
            s/\biMSCP(?=::|\\)/ServerPlane/g;
            s{\biMSCP/(?=[A-Z]\w*(?:/\w+)*\.pm\b)}{ServerPlane/}g;
            s{\biMSCP(?=(?:Test)?-[\w-]+\.t\b)}{ServerPlane}g;
            s{PerlLib/iMSCP\b}{PerlLib/ServerPlane}g;
            s/\bnamespace iMSCP(?=[;\s])/namespace ServerPlane/g;
            # Configuration hashes
            s/::imscp((?:Old)?)Config\b/::serverplane${1}Config/g;
            if ( $panel ) {
                s/\bimscp-lib\.php\b/serverplane-lib.php/g;
                s/'iMSCP_Application'/'ServerPlane_Application'/g;
                s/\bimscp_i18n\b/serverplane_i18n/g;
                # not in `$.imscp = $.serverplane`, which defines the old name
                s/(\$|\bjQuery|\bo)\.imscp\b(?!\s*=\s*(?:\$|o)\.serverplane)/$1.serverplane/g;
                s{/imscp(?=(?:\.min)?\.js\b)}{/serverplane}g;
            }
        }
        $_;
    } split /(?<=\n)/, $text;

    next if $new eq $text;
    note( "rename in $file" );
    spew( $file, $new ) unless $check;
}

# 3. A file for each old module name: a plugin's own script may load
#    iMSCP/File.pm before anything of ours has run.
for my $file ( files() ) {
    my ( $module ) = $file =~ m{^engine/PerlLib/ServerPlane/(.+)\.pm$} or next;
    next if $module eq 'Compat' || !-f $file;
    ( my $package = "ServerPlane::$module" ) =~ s{/}{::}g;
    my $stub = <<"EOT";
# Old name of $package, kept until ServerPlane 2.0.0.
# Written by tools/rename-code-names.pl.
use ServerPlane::Compat ();
require $package;
1;
EOT
    my $old = "engine/PerlLib/iMSCP/$module.pm";
    next if -f $old && slurp( $old ) eq $stub;
    note( "stub $old" );
    spew( $old, $stub ) unless $check;
}

exit( $check && $changes ? 1 : 0 );
```

- [ ] **Step 4: Run it**

```bash
chmod +x tools/rename-code-names.pl
tools/rename-code-names.pl | cut -d' ' -f1 | sort | uniq -c
tools/rename-code-names.pl --check; echo "exit $?"
git diff --stat | tail -1
```

Expected: about 83 moves, 548 renames and 60 stubs; then no output and `exit 0`.

- [ ] **Step 5: Write `engine/PerlLib/ServerPlane/Compat.pm`**

```perl
=head1 NAME

 ServerPlane::Compat - Keeps the i-MSCP names of the engine working

=cut

package ServerPlane::Compat;

use strict;
use warnings;
use File::Basename 'dirname';
use File::Find 'find';

=head1 DESCRIPTION

 Makes iMSCP:: the same symbol table as ServerPlane::, and %::imscpConfig and
 %::imscpOldConfig the same hashes as the new ones, for plugins and listeners
 written for i-MSCP. iMSCP/X.pm, which each module has, loads this first.

 Kept until ServerPlane 2.0.0.

=head1 PRIVATE FUNCTIONS

=over 4

=item _join( $old, $new )

 Share every symbol of the package $old with the package $new

 Code compiled before this module was loaded may already refer to old names.
 It holds on to the old symbols, which replacing the symbol table would leave
 orphaned. Once shared, both see what is defined later.

 Param string $old Package, with its trailing ::
 Param string $new Package, with its trailing ::
 Return void

=cut

sub _join
{
    my ( $old, $new ) = @_;

    no strict 'refs';
    for my $name ( keys %{$old} ) {
        if ( $name =~ /::$/ ) {
            _join( $old . $name, $new . $name );
        } elsif ( exists ${$new}{$name} ) {
            *{$old . $name} = *{$new . $name};
        } else {
            *{$new . $name} = *{$old . $name};
        }
    }
}

=item _joinHash( $old, $new )

 Make $old another name of the global variable $new

 The globs are aliased, not only the hashes in them: `local` and the assignment
 of a reference put another hash in the glob, and both names must see it.
 Values that were set under the old name stay, unless the new name has them too.

 Param string $old Variable of main::, without its sigil
 Param string $new Variable of main::, without its sigil
 Return void

=cut

sub _joinHash
{
    my ( $old, $new ) = map { "main::$_" } @_;

    no strict 'refs';
    no warnings 'once';
    for my $key ( keys %{$old} ) {
        ${$new}{$key} = ${$old}{$key} unless exists ${$new}{$key};
    }
    *{$old} = *{$new};
}

=back

=cut

BEGIN {
    no strict 'refs';
    no warnings 'once';

    # Perl names a package for good when it is first mentioned. Mention each one
    # by its new name now, so that ref() gives the new name from then on.
    my $dir = dirname( __FILE__ );
    find( {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.pm$/;
            ( my $package = substr( $_, length( $dir ) + 1, -3 ) ) =~ s{/}{::}g;
            \%{"ServerPlane::${package}::"};
        }
    }, $dir );

    _join( 'main::iMSCP::', 'main::ServerPlane::' ) if exists $main::{'iMSCP::'};
    *{'main::iMSCP::'} = *{'main::ServerPlane::'};
    _joinHash( 'imscpConfig', 'serverplaneConfig' );
    _joinHash( 'imscpOldConfig', 'serverplaneOldConfig' );
}

1;
__END__
```

Add `use ServerPlane::Compat ();` on the line after `use warnings;` in `engine/PerlLib/ServerPlane/Bootstrapper.pm` and `engine/PerlLib/ServerPlane/EventManager.pm`. Every engine program loads one of them.

- [ ] **Step 6: Fix by hand what the script leaves**

- `gui/composer.json`, `autoload.psr-4`: add `"ServerPlane\\Plugin\\": "plugins/",` above the `"iMSCP\\Plugin\\"` line, which stays.
- `gui/src/Autoloader/BcAutoloader.php`, which the script skips: its namespace, and the values (not the keys) of `$map`:

```bash
perl -pi -e "s/=> 'iMSCP(?=\\\\\\\\)/=> 'ServerPlane/" gui/src/Autoloader/BcAutoloader.php
sed -i "s/^namespace iMSCP/namespace ServerPlane/; s/@package iMSCP/@package ServerPlane/" gui/src/Autoloader/BcAutoloader.php
```

- `engine/PerlLib/ServerPlane/Composer.pm`: user agent `"iMSCP/$::…"` becomes `"ServerPlane/$::…"`.
- `engine/PerlLib/ServerPlane/SystemUser.pm`: default comment `'iMSCP user'` becomes `'ServerPlane user'`.
- Run `git grep -nP 'iMSCP(?!_)|imscp(Old)?Config' -- engine autoinstaller gui contrib test docker imscp-autoinstall ':!engine/PerlLib/iMSCP' ':!gui/src/Autoloader'`. What remains must be a comment (`@package iMSCP`, `@since iMSCP`), a Composer keyword, or the psr-4 line above.

- [ ] **Step 7: Run all tests**

Run: `unit; test/php/run.sh; sh test/run.sh ci`
Expected: all pass, the two unit tests included.

- [ ] **Step 8: Commit**

```bash
git add -A tools engine autoinstaller gui contrib test docker imscp-autoinstall configs
git status --short | grep -v '^[AMRD] ' ; git commit -m "Rename the code from iMSCP to ServerPlane, keeping the Perl names working"
```

Expected from `git status`: only `.serena/project.yml` and `.claude/`, if present.

---

### Task 2: PHP and JavaScript names

**Files:**
- Create: `gui/include/imscp-lib.php`, `docker/ci/old-names.php`
- Modify: `gui/src/Autoloader/BcAutoloader.php`, `gui/src/Plugin/PluginManager.php` (`pluginGet()`), `gui/src/Application.php` (constructor), `gui/src/Exception/BrowserExceptionWriter.php`, `gui/themes/default/shared/layouts/{ui,simple}.tpl`, `gui/themes/default/assets/js/serverplane{,.min}.js`, `configs/debian/*/imscp.conf` (`THEME_ASSETS_VERSION`), `docker/ci/smoke-test.sh`
- Test: `docker/ci/old-names.php` (in the CI image), `test/ci/old-names-js.t`

**Interfaces:**
- Consumes: the file and registry names from Task 1.
- Produces: `iMSCP\X` and `iMSCP_X` for every class in `gui/src`; `imscp-lib.php`; `$.imscp`; `imscp_i18n`.

- [ ] **Step 1: Write the tests**

`docker/ci/old-names.php`:

```php
<?php
/**
 * The panel's i-MSCP names, on an installed server: docker/ci/smoke-test.sh runs
 * this. Exits 1 if a name a plugin may use is missing or is a second class.
 */

require '/var/www/imscp/gui/include/imscp-lib.php';

$failed = 0;
$check = function ($ok, $what) use (&$failed) {
    echo $ok ? 'ok' : 'NOT OK', " - $what\n";
    $failed += $ok ? 0 : 1;
};

$app = ServerPlane\Registry::get('ServerPlane_Application');
$check($app === iMSCP\Registry::get('iMSCP_Application'), 'the application, under both registry keys');
$check($app instanceof iMSCP\Application, 'instanceof, for a class loaded before the autoloader');

// PHP does not autoload for a type hint, so these fail if nothing declared the
// old names when the class was loaded.
$event = new ServerPlane\Event\Event('x');
try {
    (function (iMSCP\Event\Event $a, iMSCP_Events_Event $b) {})($event, $event);
    $check(true, 'type hints');
} catch (TypeError $e) {
    $check(false, 'type hints: ' . $e->getMessage());
}

$check(iMSCP_Events_Aggregator::getInstance() === ServerPlane\Event\EventAggregator::getInstance(), 'one event aggregator');
$check(get_class(new iMSCP\Event\Event('x')) === 'ServerPlane\Event\Event', 'get_class() gives the new name');
$check(!class_exists('iMSCP\NoSuchClass'), 'an unknown class is still unknown');

$src = '/var/www/imscp/gui/src/';
$files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($src, FilesystemIterator::SKIP_DOTS));
$missing = [];
$count = 0;
foreach ($files as $file) {
    if ($file->getExtension() !== 'php') {
        continue;
    }
    $count++;
    $class = 'iMSCP\\' . strtr(substr($file->getPathname(), strlen($src), -4), '/', '\\');
    if (!class_exists($class) && !interface_exists($class) && !trait_exists($class)) {
        $missing[] = $class;
    }
}
$check($count > 50 && !$missing, "$count classes by their old names " . implode(', ', $missing));

exit($failed ? 1 : 0);
```

In `docker/ci/smoke-test.sh`, after the "the panel does not bootstrap" check:

```bash
docker exec -i "$CONTAINER" sudo -u vu2000 php7.4 < "$(dirname "$0")/old-names.php" \
    || die "an i-MSCP name that plugins use is missing"
log "old names work"
```

`test/ci/old-names-js.t`:

```perl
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
```

- [ ] **Step 2: Run the JavaScript test and see it fail**

Run: `sh test/run.sh ci`
Expected: 4 failures in `old-names-js.t`.

- [ ] **Step 3: Write `gui/include/imscp-lib.php`**

```php
<?php
// Old name of serverplane-lib.php, kept for plugins until ServerPlane 2.0.0.

require_once __DIR__ . '/serverplane-lib.php';
```

Leave `_createSymlinkForBcCompatibility()` in `Package/FrontEnd.pm` alone: `library/imscp-lib.php` keeps pointing at this file.

- [ ] **Step 4: Rewrite `BcAutoloader`**

Remove `use ArrayObject;`. Replace everything from the docblock of `register()` to the end of the class with:

```php
    /**
     * Attach the autoloader that makes core classes known under their old names.
     *
     * PHP does not autoload for type hints and instanceof, so an old name must
     * exist as soon as its class does: whenever a core class is loaded, its
     * aliases are declared with it. It is prepended, to run before Composer's.
     *
     * @return void
     */
    public static function register(): void
    {
        $classLoader = self::getClassLoader();
        $srcDir = realpath(__DIR__ . '/..') . DIRECTORY_SEPARATOR;
        $legacy = [];
        foreach (self::$map as $old => $new) {
            $legacy[$new][] = $old;
        }

        spl_autoload_register(
            function (string $class) use ($classLoader, $srcDir, $legacy) {
                if (isset(self::$map[$class])) {
                    class_exists(self::$map[$class]);
                    return;
                }

                if (strncmp($class, 'iMSCP\\', 6) === 0) {
                    $new = 'ServerPlane\\' . substr($class, 6);
                    // Classes of a plugin are its own, under the name it uses
                    if (self::isCore($classLoader, $srcDir, $new)) {
                        class_exists($new);
                    }
                    return;
                }

                if (strncmp($class, 'ServerPlane\\', 12) !== 0
                    || !self::isCore($classLoader, $srcDir, $class)
                ) {
                    return;
                }

                $classLoader->loadClass($class);
                self::alias($class, $legacy[$class] ?? []);
            },
            true,
            true
        );

        // The classes that brought us here were loaded before the autoloader
        foreach (array_merge(
            get_declared_classes(), get_declared_interfaces(), get_declared_traits()
        ) as $class) {
            if (strncmp($class, 'ServerPlane\\', 12) === 0
                && self::isCore($classLoader, $srcDir, $class)
            ) {
                self::alias($class, $legacy[$class] ?? []);
            }
        }
    }

    /**
     * Declare the old names of a loaded core class.
     *
     * @param string $class
     * @param string[] $legacy iMSCP_* names of the class
     * @return void
     */
    private static function alias(string $class, array $legacy): void
    {
        $legacy[] = 'iMSCP\\' . substr($class, 12);
        foreach ($legacy as $old) {
            if (!class_exists($old, false) && !interface_exists($old, false)
                && !trait_exists($old, false)
            ) {
                class_alias($class, $old);
            }
        }
    }

    /**
     * Is the given class one of the panel's own?
     *
     * @param ClassLoader $classLoader
     * @param string $srcDir
     * @param string $class
     * @return bool
     */
    private static function isCore(
        ClassLoader $classLoader, string $srcDir, string $class
    ): bool
    {
        $file = $classLoader->findFile($class);

        return $file !== false
            && strncmp((string)realpath($file), $srcDir, strlen($srcDir)) === 0;
    }

    /**
     * Get composer autoloader.
     *
     * @return ClassLoader
     * @throws RuntimeException
     */
    private static function getClassLoader()
    {
        if (file_exists(__DIR__ . '/../../vendor/autoload.php')) {
            return include __DIR__ . '/../../vendor/autoload.php';
        }

        throw new RuntimeException("Couldn't get composer autoloader.");
    }
}
```

- [ ] **Step 5: Find plugins under either namespace**

In `PluginManager::pluginGet()`, between the `ServerPlane\Plugin` and the `iMSCP_Plugin_` attempts:

```php
            if (!class_exists($pluginClass, true)) {
                $pluginClass = "iMSCP\\Plugin\\$pluginName\\$pluginName"; // old name
            }
```

In `Application::__construct()`, after setting `ServerPlane_Application`:

```php
        Registry::set('iMSCP_Application', $this); // old name
```

- [ ] **Step 6: JavaScript**

- `ui.tpl` and `simple.tpl`, after `serverplane_i18n = {JS_TRANSLATIONS};`: `imscp_i18n = serverplane_i18n; // old name`
- `serverplane.js`: replace `$.serverplane = {` with

```js
    // $.imscp is the old name, kept for plugins until ServerPlane 2.0.0
    $.imscp = $.serverplane = {
```

- `serverplane.min.js`: replace `o.serverplane={` with `o.imscp=o.serverplane={`. There is no build step for this file.
- `BrowserExceptionWriter.php`: delete the line calling `iMSCP.initApplication('simple')`. No such function exists, so it only raises an error in the browser.
- Set `THEME_ASSETS_VERSION = 2027010200` in all four `configs/debian/*/imscp.conf`.

- [ ] **Step 7: Run the tests**

```bash
for f in gui/src/Autoloader/BcAutoloader.php gui/src/Plugin/PluginManager.php gui/src/Application.php gui/include/imscp-lib.php docker/ci/old-names.php; do php -l $f; done
node --check gui/themes/default/assets/js/serverplane.js && node --check gui/themes/default/assets/js/serverplane.min.js
sh test/run.sh ci; test/php/run.sh; tools/rename-code-names.pl --check
```

Expected: no syntax errors, all tests pass, and the script prints nothing.

`old-names.php` needs an installed panel. Task 6 runs it.

- [ ] **Step 8: Commit**

```bash
git add gui docker/ci configs test/ci/old-names-js.t
git commit -m "Keep the panel's i-MSCP class, file and JavaScript names working"
```

---

### Task 3: Renamed events

**Files:**
- Modify: `engine/PerlLib/ServerPlane/EventManager.pm`, `engine/PerlLib/Modules/User.pm`
- Test: `test/perl/unit/old-names-events.t`

**Interfaces:**
- Produces: events `onBeforeAddServerPlaneUnixUser`, `onBeforeDeleteServerPlaneUnixUser` and `onAfterDeleteServerPlaneUnixUser`, with the parameters of the old ones.

- [ ] **Step 1: Write the test**

`test/perl/unit/old-names-events.t`:

```perl
#!/usr/bin/perl

# Events renamed from i-MSCP: a listener under either name runs, once.

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor";
use Test::More;
use File::Temp 'tempdir';
use ServerPlane::EventManager;

$::serverplaneConfig{'CONF_DIR'} = tempdir( CLEANUP => 1 );
my $em = ServerPlane::EventManager->getInstance();

for my $moment ( qw/ BeforeAdd BeforeDelete AfterDelete / ) {
    my ( $old, $new ) = ( "on${moment}ImscpUnixUser", "on${moment}ServerPlaneUnixUser" );
    my @got;
    my $listener = sub { push @got, "@_"; 0 };

    is( $em->register( $old, $listener ), 0, "$old can be registered" );
    ok( $em->hasListener( $_, $listener ), "$_ has the listener" ) for $old, $new;
    $em->trigger( $new, 'x' );
    is( "@got", 'x', "triggering $new runs the listener of $old once" );
    $em->trigger( $old, 'y' );
    is( "@got", 'x y', "triggering $old runs it too" );

    $em->unregister( $listener, $old );
    ok( !$em->hasListener( $new, $listener ), "unregistering from $old works" );

    @got = ();
    $em->register( [ $old, $new ], $listener );
    $em->trigger( $new, 'z' );
    is( "@got", 'z', 'a listener registered under both names runs once' );
    $em->clearListeners( $old );
    ok( !$em->hasListener( $new, $listener ), "clearing $old clears $new" );
}

{
    package Old; sub new { bless { got => [] }, shift }
    sub onBeforeAddImscpUnixUser { push @{ $_[0]{got} }, $_[1]; 0 }
    package New; sub new { bless { got => [] }, shift }
    sub onBeforeAddServerPlaneUnixUser { push @{ $_[0]{got} }, $_[1]; 0 }
}
my ( $o, $n ) = ( Old->new(), New->new() );
$em->register( 'onBeforeAddImscpUnixUser', $o );
$em->registerOne( 'onBeforeAddServerPlaneUnixUser', $n );
$em->trigger( 'onBeforeAddServerPlaneUnixUser', $_ ) for 1, 2;
is( "@{ $o->{got} }", '1 2', 'an object listener is called by the old method name' );
is( "@{ $n->{got} }", '1', 'registerOne runs once under the new name' );

done_testing();
```

- [ ] **Step 2: Run it and see it fail**

Run: `unit test/perl/unit/old-names-events.t` (`unit` as in Task 1)
Expected: FAIL at "triggering onBeforeAddServerPlaneUnixUser runs the listener of onBeforeAddImscpUnixUser once".

- [ ] **Step 3: Change `EventManager.pm`**

After `use parent 'Common::SingletonClass';`:

```perl
# Events renamed from i-MSCP. The names on the left are accepted wherever an
# event is named, until ServerPlane 2.0.0.
my %RENAMED = (
    onBeforeAddImscpUnixUser    => 'onBeforeAddServerPlaneUnixUser',
    onBeforeDeleteImscpUnixUser => 'onBeforeDeleteServerPlaneUnixUser',
    onAfterDeleteImscpUnixUser  => 'onAfterDeleteServerPlaneUnixUser'
);
```

In `hasListener()`, after the `defined $event` check; in `unregister()`, before `return unless $self->{'events'}->{$event};`; and in `trigger()`, before `return 0 unless …`:

```perl
    $event = $RENAMED{$event} // $event;
```

In `clearListeners()`, before the two `delete` lines:

```perl
    $eventName = $RENAMED{$eventName} // $eventName;
```

In `register()`, the array branch:

```perl
            # A listener that names an event both ways must not run twice
            my %seen;
            for ( grep { !$seen{ $RENAMED{$_} // $_ }++ } @{ $events } ) {
```

and the single event, down to `addListener`:

```perl
        # An object has a method for the name it gave, old or new
        my $method = $events;
        $events = $RENAMED{$events} // $events;

        unless ( exists $self->{'events'}->{$events} ) {
            $self->{'events'}->{$events} =
                ServerPlane::EventManager::ListenerPriorityQueue->new();
        }

        if ( blessed $listener ) {
            my $object = $listener;
            $listener = sub { $object->$method( @_ ) };
        }

        $self->{'events'}->{$events}->addListener( $listener, $priority );
```

- [ ] **Step 4: Trigger the new names**

In `Modules/User.pm`, replace `ImscpUnixUser` with `ServerPlaneUnixUser` in the three `trigger()` calls.

- [ ] **Step 5: Run the tests**

Run: `unit`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add engine/PerlLib/ServerPlane/EventManager.pm engine/PerlLib/Modules/User.pm test/perl/unit/old-names-events.t
git commit -m "Rename the unix user events, still accepting the old names"
```

---

### Task 4: Composer packages

**Files:**
- Rename: `gui/composer-packages/composer-installers/src/ImscpInstaller.php` → `ServerPlaneInstaller.php`
- Modify: `gui/composer.json`, `gui/composer.lock`, `gui/composer-packages/*/{composer.json,README.md}`, `gui/composer-packages/{phpmyadmin,monsta-ftp}/src/Handler.pm`, `gui/composer-packages/composer-installers/src/Installer.php`, `engine/PerlLib/Package/SqlAdminTools/PhpMyAdmin/PhpMyAdmin.pm`, `engine/PerlLib/Package/WebFtpClients/MonstaFTP/MonstaFTP.pm`, `engine/PerlLib/Package/FrontEnd.pm`, `autoinstaller/Functions.pm`
- Test: `test/ci/composer-names.t`

**Interfaces:**
- Produces: packages `serverplane/composer-installers`, `serverplane/phpmyadmin`, `serverplane/monsta-ftp`. `imscp/roundcube` and `imscp/rainloop` keep their names.

- [ ] **Step 1: Write the test**

`test/ci/composer-names.t`:

```perl
#!/usr/bin/perl

# Composer package names. imscp/roundcube and imscp/rainloop keep theirs: they
# come from their own repositories, and Composer names every branch of a
# repository after its default branch, which existing releases depend on.

use strict;
use warnings;
use FindBin;
use JSON::PP 'decode_json';
use Test::More;

my $gui = "$FindBin::Bin/../../gui";

sub json { open my $h, '<', "$gui/$_[0]" or die "$_[0]: $!"; local $/; decode_json( <$h> ) }

my $root = json( 'composer.json' );
is( $root->{'name'}, 'serverplane/serverplane-frontend', 'the panel' );

for my $name ( qw/ composer-installers phpmyadmin monsta-ftp / ) {
    is( json( "composer-packages/$name/composer.json" )->{'name'}, "serverplane/$name", $name );
}

# What a server being upgraded still has in vendor/ has to be allowed to load,
# or Composer refuses to run at all.
ok( $root->{'config'}->{'allow-plugins'}->{"$_/composer-installers"}, "$_/composer-installers may run" )
    for qw/ serverplane imscp /;

# Roundcube and RainLoop require it by its old name
ok( json( 'composer-packages/composer-installers/composer.json' )->{'replace'}->{'imscp/composer-installers'},
    'composer-installers stands in for the old one' );

# Every installer class it names exists
my $src = "$gui/composer-packages/composer-installers/src";
open my $h, '<', "$src/Installer.php" or die "Installer.php: $!";
my @classes = do { local $/; <$h> =~ /=> '(\w+Installer)'/g };
cmp_ok( scalar @classes, '>=', 3, 'found the installer classes' );
ok( -s "$src/$_.php", "$_.php exists" ) for @classes;

my @locked = map { $_->{'name'} } @{ json( 'composer.lock' )->{'packages'} };
is_deeply( [ grep { m{^(?:imscp|serverplane)/} } @locked ], [ 'serverplane/composer-installers' ], 'composer.lock' );

done_testing();
```

- [ ] **Step 2: Run it and see it fail**

Run: `sh test/run.sh ci`
Expected: failures in `composer-names.t`, the first being "the panel".

- [ ] **Step 3: Rename the packages**

```bash
git grep -lE 'imscp/(composer-installers|phpmyadmin|monsta-ftp|imscp-frontend)' -- gui engine \
    | xargs perl -pi -e 's#\bimscp/(composer-installers|phpmyadmin|monsta-ftp)\b#serverplane/$1#g; s#imscp/imscp-frontend#serverplane/serverplane-frontend#'
sed -i 's/"imscp-tool"/"serverplane-tool"/' gui/composer-packages/phpmyadmin/composer.json gui/composer-packages/monsta-ftp/composer.json
git mv gui/composer-packages/composer-installers/src/ImscpInstaller.php gui/composer-packages/composer-installers/src/ServerPlaneInstaller.php
sed -i 's/class ImscpInstaller/class ServerPlaneInstaller/' gui/composer-packages/composer-installers/src/ServerPlaneInstaller.php
```

- [ ] **Step 4: Accept the old names where they still arrive**

`gui/composer.json`, `config.allow-plugins`:

```json
      "cweagans/composer-patches": true,
      "imscp/composer-installers": true,
      "serverplane/composer-installers": true
```

`gui/composer-packages/composer-installers/composer.json`:

```json
  "replace": {
    "imscp/composer-installers": "1.0.1",
    "roundcube/plugin-installer": "*"
  },
```

`Installer.php`, `$supportedTypes`:

```php
        'serverplane' => 'ServerPlaneInstaller',
        // The Roundcube and RainLoop packages
        'imscp'       => 'ServerPlaneInstaller',
        'roundcube'   => 'RoundcubeInstaller'
```

`Package/FrontEnd.pm`: the update call becomes

```perl
            $composer->update( TRUE, FALSE, '--with-dependencies', 'serverplane/*', 'imscp/*' );
```

and the comment above it says `serverplane/* and imscp/*`.

- [ ] **Step 5: Remove what the upgrade leaves**

Composer does not track the old copies of the two tools, so they stay in `vendor/`. In `_removeObsoleteFiles()` in `autoinstaller/Functions.pm`, add to the directories:

```perl
        "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor/imscp/monsta-ftp",
        "$::serverplaneConfig{'GUI_ROOT_DIR'}/vendor/imscp/phpmyadmin",
```

- [ ] **Step 6: Refresh the lock file**

```bash
docker run --rm -e COMPOSER_ALLOW_SUPERUSER=1 --entrypoint sh -v "$PWD:/src" -w /src/gui ghcr.io/saygoweb/serverplane-ci:trixie \
    -c 'php7.4 /var/www/imscp/gui/bin/composer.phar update --no-install --no-scripts serverplane/composer-installers; chown --reference=composer.json composer.lock'
git diff --stat gui/composer.lock
```

Expected: only the `composer-installers` entry and `content-hash` change. If other packages move, restore the file and edit that entry by hand, then run `composer.phar update --lock --no-install`.

- [ ] **Step 7: Run the tests**

Run: `sh test/run.sh ci; unit`
Expected: all pass.

- [ ] **Step 8: Commit**

```bash
git add gui engine autoinstaller test/ci/composer-names.t
git commit -m "Rename the in-tree Composer packages to serverplane/*"
```

---

### Task 5: Development and CI tooling

**Files:**
- Rename: `docker/imscp` → `docker/serverplane`, `docker/scripts/install-imscp.sh` → `docker/scripts/install-serverplane.sh`
- Create: `docker/imscp`, `docker/scripts/install-imscp.sh` (forwarders), `docker/scripts/env-names.sh`
- Modify: `docker/{.env.example,docker-compose.yml,Dockerfile,preseed.pl,README.md}`, `docker/scripts/*.sh`, `docker/ci/{build-image,engine-test,plugin-test}.sh`, `test/run.sh`, `test/perl/lib/ServerPlaneTest/Engine.pm`, `test/perl/lib/ServerPlaneTest/Stub/Config.pm`, `.github/workflows/{test,ci-image,plugin-test}.yml`, `.gitignore`
- Test: `test/ci/old-names-env.t`

**Interfaces:**
- Produces: `docker/serverplane`; `SERVERPLANE_*` tooling variables, with each `IMSCP_*` name still accepted; `serverplane-ref` input of `plugin-test.yml`.

- [ ] **Step 1: Write the test**

`test/ci/old-names-env.t`:

```perl
#!/usr/bin/perl

# The tooling's variables: an old IMSCP_* name still works, the new one wins.

use strict;
use warnings;
use FindBin;
use Test::More;

my $file = "$FindBin::Bin/../../docker/scripts/env-names.sh";

sub value
{
    my ( $shell, $name, %env ) = @_;
    local @ENV{ keys %env } = values %env;
    open my $out, '-|', $shell, '-euc', ". '$file'; printf '%s' \"\${$name-unset}\"" or die "$shell: $!";
    local $/;
    my $value = <$out>;
    close $out;
    is( $?, 0, "$shell exits 0" );
    $value // '';
}

for my $shell ( qw/ sh bash / ) {
    is( value( $shell, 'SERVERPLANE_DOMAIN', IMSCP_DOMAIN => 'a.test' ), 'a.test', "$shell: old name" );
    is( value( $shell, 'SERVERPLANE_DOMAIN', IMSCP_DOMAIN => 'a.test', SERVERPLANE_DOMAIN => 'b.test' ),
        'b.test', "$shell: the new name wins" );
    is( value( $shell, 'SERVERPLANE_PUBLIC_IP', IMSCP_PUBLIC_IP => '1.1.1.1', SERVERPLANE_PUBLIC_IP => '' ),
        '', "$shell: also when it is empty" );
    is( value( $shell, 'SERVERPLANE_PLUGINS', IMSCP_PLUGINS => q{a b $(id) "c" 'd'} ),
        q{a b $(id) "c" 'd'}, "$shell: a value is never evaluated" );
    is( value( $shell, 'SERVERPLANE_CONF', IMSCP_CONF => '/etc/x' ), 'unset', "$shell: IMSCP_CONF is left alone" );
    is( value( $shell, 'SERVERPLANE_DOMAIN' ), 'unset', "$shell: nothing set, nothing made up" );
}

done_testing();
```

- [ ] **Step 2: Run it and see it fail**

Run: `sh test/run.sh ci`
Expected: FAIL, `env-names.sh` not found.

- [ ] **Step 3: Write `docker/scripts/env-names.sh`**

```sh
# Sourced, not run. The development and test variables were named IMSCP_*.
# Give each one that is set its new name, unless that is set too. Existing
# docker/.env files and plugin workflows use the old names.
#
# IMSCP_CONF is not one of them: it names the installed configuration file.
for _name in $(env | sed -n 's/^IMSCP_\([A-Z0-9_]*\)=.*/\1/p'); do
    [ "$_name" = CONF ] && continue
    eval "if [ -z \"\${SERVERPLANE_$_name+set}\" ]; then export SERVERPLANE_$_name=\"\${IMSCP_$_name-}\"; fi"
done
unset _name
```

- [ ] **Step 4: Rename the variables**

```bash
git mv docker/imscp docker/serverplane
git mv docker/scripts/install-imscp.sh docker/scripts/install-serverplane.sh
git ls-files docker test .github | grep -v 'old-names' | xargs perl -pi -e 's/\bIMSCP_(?!CONF\b|SETUP\b)(?=[A-Z])/SERVERPLANE_/g; s#docker/imscp\b#docker/serverplane#g; s#install-imscp\.sh#install-serverplane.sh#g' 
git diff -U0 -- docker test .github | grep '^+' | grep -n 'IMSCP_'
```

`env-names.sh` is not committed yet, so the command leaves it alone. The last line must list only `IMSCP_CONF` and `IMSCP_SETUP`. Update `docker/imscp` in `.gitignore` by hand.

Then source the old names:

- `docker/serverplane`, right after the block that loads `$ENV_FILE`:

```bash
# shellcheck source=scripts/env-names.sh
. "$DOCKER_DIR/scripts/env-names.sh"
```

- each `docker/scripts/*.sh` that reads a `SERVERPLANE_*` variable, before the first one:

```sh
. "$(dirname "$0")/env-names.sh"
```

- `docker/ci/engine-test.sh` and `plugin-test.sh`, which plugin repositories check out without `docker/scripts`:

```bash
IMAGE="${SERVERPLANE_CI_IMAGE:-${IMSCP_CI_IMAGE:-ghcr.io/saygoweb/serverplane-ci:trixie}}"
```

- `docker/preseed.pl`, `env()`:

```perl
    my ( $name, $default ) = @_;
    ( my $old = $name ) =~ s/^SERVERPLANE_/IMSCP_/;
    my $value = $ENV{$name} // $ENV{$old};
```

- `test/run.sh`: `engine="${SERVERPLANE_ENGINE_DIR:-${IMSCP_ENGINE_DIR:-/var/www/imscp/engine}}"`, and the same fallback in `Engine.pm` and `Stub/Config.pm` with `||`.

- [ ] **Step 5: Forwarders**

`docker/imscp` (mode 755):

```bash
#!/usr/bin/env bash
# Old name of docker/serverplane, kept until ServerPlane 2.0.0.
exec "$(dirname "${BASH_SOURCE[0]}")/serverplane" "$@"
```

`docker/scripts/install-imscp.sh`:

```sh
#!/bin/sh
# Old name of install-serverplane.sh, kept until ServerPlane 2.0.0.
exec sh "$(dirname "$0")/install-serverplane.sh" "$@"
```

- [ ] **Step 6: The reusable workflow**

In `.github/workflows/plugin-test.yml`, add beside `imscp-ref`, and use it:

```yaml
      serverplane-ref:
        description: The saygoweb/serverplane ref whose docker/ci scripts drive the run
        type: string
        default: ''
      imscp-ref:
        description: Old name of serverplane-ref
        type: string
        default: main
```

```yaml
          ref: ${{ inputs.serverplane-ref || inputs.imscp-ref }}
```

- [ ] **Step 7: Run the tests**

```bash
sh test/run.sh ci; unit
for f in docker/serverplane docker/imscp docker/ci/*.sh; do bash -n "$f" || echo "$f"; done
for f in docker/scripts/*.sh; do sh -n "$f" || echo "$f"; done
docker/imscp help >/dev/null && IMSCP_DOMAIN=old.test docker compose -f docker/docker-compose.yml config >/dev/null && echo ok
```

Expected: all pass, no file named, `ok`.

- [ ] **Step 8: Commit**

```bash
git add docker test .github .gitignore
git commit -m "Rename the development and CI tooling, still accepting the old names"
```

---

### Task 6: Upgrade test and documentation

**Files:**
- Create: `docker/ci/upgrade-test.sh`
- Modify: `CHANGELOG`, `docs/1.7.x_errata.md` (create if missing), `.serena/memories/**/*.md`, `.github/workflows/ci-image.yml`

**Interfaces:**
- Consumes: everything above; `ci_boot` from `docker/ci/lib.sh`; `docker/ci/old-names.php`.
- Produces: `docker/ci/upgrade-test.sh [<image to upgrade>]`, exit 0 when the upgrade works.

- [ ] **Step 1: Write `docker/ci/upgrade-test.sh`** (mode 755)

```bash
#!/usr/bin/env bash
#
# Upgrade an installed server to this checkout, in place, as an administrator
# would. A fresh install does not show what an upgrade breaks: the old Composer
# packages, for one, are still in vendor/ when Composer starts.
#
#   docker/ci/upgrade-test.sh [<image>]
#
# <image> is the CI image to upgrade (default: the published one). To start from
# a server that has the web tools, set OLD_CHECKOUT to a checkout of the version
# it was built from; that version's installer adds them first.

set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${1:-ghcr.io/saygoweb/serverplane-ci:trixie}"
CONTAINER="serverplane-upgrade-$$"
trap 'docker rm -f "$CONTAINER" >/dev/null 2>&1 || true' EXIT

mounts=(-v "$ROOT:/var/www/imscp-git")
[ -z "${OLD_CHECKOUT:-}" ] || mounts+=(-v "$OLD_CHECKOUT:/var/www/imscp-old")
ci_boot "$CONTAINER" "$IMAGE" "${mounts[@]}"

settings=()
for setting in LINK=no HOSTNAME=imscp.docker.local ADMIN_LOGIN=admin \
    ADMIN_PASSWORD=imscp1234 ADMIN_EMAIL=admin@example.com DATABASE_PASSWORD=imscp1234 \
    PANEL_HTTP_PORT=8880 PANEL_HTTPS_PORT=8443 SQL_ADMIN_TOOL_PACKAGES=PhpMyAdmin \
    WEB_MAIL_CLIENT_PACKAGES=Roundcube,RainLoop WEB_FTP_CLIENT_PACKAGES=MonstaFTP
do
    settings+=(-e "IMSCP_$setting" -e "SERVERPLANE_$setting")
done

install_from() {
    docker exec "${settings[@]}" -e IMSCP_GIT_ROOT="$1" -e SERVERPLANE_GIT_ROOT="$1" "$CONTAINER" \
        sh "$1/docker/scripts/install-imscp.sh" > "$2" 2>&1 \
        || { grep -a 'ERROR' "$2" | tail -5 >&2; die "the installer failed; see $2"; }
}

logs="$(mktemp -d)"
if [ -n "${OLD_CHECKOUT:-}" ]; then
    log "adding the web tools with the old version"
    install_from /var/www/imscp-old "$logs/old.log"
fi
log "upgrading"
install_from /var/www/imscp-git "$logs/new.log"

log "checking"
for unit in mariadb imscp_panel imscp_daemon nginx apache2; do
    docker exec "$CONTAINER" systemctl is-active --quiet "$unit" || die "$unit is not running"
done
for path in / /phpmyadmin/ /monstaftp/ /roundcube/ /rainloop/; do
    code="$(docker exec "$CONTAINER" curl -s -L -o /dev/null -w '%{http_code}' \
        -H 'Host: panel.imscp.docker.local:8880' "http://127.0.0.1:8880$path")"
    [ "$code" = 200 ] || die "$path answers $code"
done
docker exec -i "$CONTAINER" php7.4 < "$ROOT/docker/ci/old-names.php" || die "an old name is missing"
! docker exec "$CONTAINER" grep -rqE '^package iMSCP' /var/www/imscp/engine/PerlLib \
    || die "a module of the old version is still installed"
for dir in composer-installers monsta-ftp phpmyadmin; do
    ! docker exec "$CONTAINER" test -e "/var/www/imscp/gui/vendor/imscp/$dir" \
        || die "vendor/imscp/$dir is still installed"
done
log "upgraded"
```

- [ ] **Step 2: Run it both ways, and a fresh install**

```bash
git worktree add --detach ../old-version origin/main
OLD_CHECKOUT="$(cd ../old-version && pwd)" docker/ci/upgrade-test.sh
docker/ci/upgrade-test.sh
docker/ci/build-image.sh serverplane-ci:stage-2 && docker/ci/smoke-test.sh serverplane-ci:stage-2 && docker/ci/engine-test.sh --image serverplane-ci:stage-2
git worktree remove ../old-version
```

Expected: `upgraded` twice; the smoke test prints `old names work`; the integration tests pass.

- [ ] **Step 3: Run all seven plugins on the new image**

Run each plugin's own tests, unmodified, from a copy of its default branch, with `docker/ci/plugin-test.sh --image serverplane-ci:stage-2`, and again on `ghcr.io/saygoweb/serverplane-ci:trixie`. Setup and test commands are in each plugin's `.github/workflows/test.yml`.

Expected: the same result on both images for every plugin. Report the counts.

- [ ] **Step 4: Add the upgrade to CI**

In `.github/workflows/ci-image.yml`, after the integration tests on the new image and before it is published, add a step:

```yaml
      - name: Upgrade the published version
        run: docker/ci/upgrade-test.sh ghcr.io/saygoweb/serverplane-ci:trixie
```

- [ ] **Step 5: Document it**

`CHANGELOG`, under the unreleased version, in its own format:

```
    Changed: Code names from iMSCP to ServerPlane (Perl, PHP, JavaScript, Composer)
    Changed: docker/imscp is now docker/serverplane, and its variables SERVERPLANE_*
    Added: tools/rename-code-names.pl, to rename branches written under the old names
```

`docs/1.7.x_errata.md`, for plugin and listener authors:

```markdown
## Code names

i-MSCP's names still work and will be removed in 2.0.0. Change them in your
plugins and listeners:

| Old | New |
|---|---|
| `iMSCP::` (Perl), `iMSCP\` and `iMSCP_*` (PHP) | `ServerPlane::`, `ServerPlane\` |
| `%::imscpConfig`, `%::imscpOldConfig` | `%::serverplaneConfig`, `%::serverplaneOldConfig` |
| `imscp-lib.php` | `serverplane-lib.php` |
| `iMSCP_Application` (registry) | `ServerPlane_Application` |
| `jQuery.imscp`, `imscp_i18n` | `jQuery.serverplane`, `serverplane_i18n` |
| `on…ImscpUnixUser` (events) | `on…ServerPlaneUnixUser` |

`ref()` and `get_class()` already return the new names. Code that compares them
with a string must change now.
```

In `.serena/memories`, replace `docker/imscp` with `docker/serverplane`, and the old Perl, PHP and variable names with the new ones.

- [ ] **Step 6: Run all tests and commit**

```bash
unit; test/php/run.sh; sh test/run.sh ci
git add docker/ci/upgrade-test.sh .github docs CHANGELOG .serena/memories
git commit -m "Test upgrades from the previous version; document the new code names"
```
