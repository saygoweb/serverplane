# Renaming i-MSCP to ServerPlane, with in-place migration — design

Date: 2027-01-01
Status: approved in conversation; awaiting review of this written spec

## Purpose

This repository is a standalone continuation of i-MSCP, called ServerPlane.
It still looks, installs and runs as `imscp`. Rename it fully, and let an
installed `imscp` server move to `serverplane` in place.

Success:

- Nothing a user sees calls the product i-MSCP, except attribution.
- A fresh install uses only `serverplane` names.
- An admin converts a supported server with one command. Customer sites, mail,
  databases, passwords and plugin settings survive.
- A migration that fails can be rolled back, within the limits stated below.
- Existing plugins and listeners keep working without changes until the
  compatibility layer is removed.

## Decisions

| Question | Decision |
|---|---|
| Product name | ServerPlane (`serverplane` in paths and identifiers) |
| Migration style | In place, on the existing server |
| Source versions | Database revision 287 or later, up to the revision the target release ships (288 today) |
| Operating systems | Debian 12 and 13 are supported. Debian 10 and 11 have reached their end of life and are best effort, with a warning and without tests; packages.sury.org no longer has their PHP packages |
| Old code names and paths | Kept as aliases until the next major release |
| Database name and SQL user | Unchanged on migrated servers |

Revision 287 covers `saygoweb/imscp` 1.6.0–1.6.2 and the tip of upstream's
`1.5.3-maintenance`. Revision 288 covers 1.6.3 onwards. Upstream's tip has
package lists for Debian 9 and 10 but nothing newer, so migrating it
is best effort, as those releases are.

## Not in scope

- Moving accounts to a different server.
- Migrating from Ubuntu, Devuan or Debian 9, or from a revision below 287.
- Upgrading the operating system. That is a separate step after migration.
- Renaming customer system users. They use the `vu` prefix.
- Updating default or error pages already copied into customer sites.
- Redesigning the panel beyond its logo, favicon and name.

## Names

| Use | Old | New |
|---|---|---|
| Product | i-MSCP | ServerPlane |
| Perl namespace | `iMSCP::` | `ServerPlane::` |
| PHP namespace | `iMSCP\` | `ServerPlane\` |
| Perl config hashes | `%::imscpConfig`, `%::imscpOldConfig` | `%::serverplaneConfig`, `%::serverplaneOldConfig` |
| PHP entry file | `imscp-lib.php` | `serverplane-lib.php` |
| JavaScript | `jQuery.imscp`, `imscp_i18n` | `jQuery.serverplane`, `serverplane_i18n` |
| Composer packages | `imscp/*` | `serverplane/*` |
| Config keys, environment | `IMSCP_*`, `BACKUP_IMSCP` | `SERVERPLANE_*`, `BACKUP_SERVERPLANE` |
| Main config, key file | `imscp.conf`, `imscp-db-keys` | `serverplane.conf`, `serverplane-db-keys` |
| Commands | `imscp-*` | `serverplane-*` |
| Services | `imscp_{daemon,panel,traffic,mountall}` | `serverplane_*` |
| System user and group | `imscp` | `serverplane` |
| Database, SQL user (fresh installs) | `imscp`, `imscp_user` | `serverplane`, `serverplane_user` |

Copyright headers, `AUTHORS`, licence files and the existing changelogs and errata keep
the i-MSCP name. The README says ServerPlane is derived from i-MSCP.

## Stage 1: brand

**Images.** The README forbids reusing i-MSCP's design material without
consent, so the images are replaced with new artwork, not edited.

- One image, the white mark without lettering (`serverplane-mark.svg`), replaces
  `imscp_logo.png`, `imscp_logo90.png` (3 copies) and `imscp_logo32.png`
  (5 copies). The panel theme, the panel error pages and the customer skeletons
  each get a copy, because each is served separately.
- The name "ServerPlane" is HTML text beside the mark, never part of an image.
  It is not translated. It is set in Manrope 700, which ships with the pages.
- `favicon.ico` is replaced in all 7 places.
- `imscp_webhosting.png` is unused and is deleted.
- `THEME_ASSETS_VERSION` is bumped so browsers fetch the new files.

Where the mark and name appear:

| Place | Today | Change |
|---|---|---|
| Panel header (`ui.tpl`) | `<img>` of the logo | Mark and name |
| Login and message page header (`simple.tpl`) | CSS background, long product name as text | Mark; the text becomes "ServerPlane" |
| Login box, message box, error pages | Logo as a CSS background | A small mark-and-name element in the markup; the background logo and the padding that made room for it go |
| Skeleton page headers | `<img>` and long product name | Mark; the text becomes "ServerPlane" |

Admins and resellers can upload their own logo for the panel header. When one is
set, it is shown alone, without the ServerPlane name. `layout_isUserLogo()`
already tells the two cases apart.

The mark has an empty `alt`, since the name is next to it as text. The logo rules
in the `ie78overrides.css` files are removed: those browsers cannot show SVG, and
they still get the name.

**Font.** Manrope is under the SIL Open Font License 1.1, which allows bundling
and subsetting, and its copyright line reserves no font name.

- One WOFF2 file, fixed at weight 700 and cut down to the letters in
  "ServerPlane", is copied beside each copy of the mark. Only the product name
  uses it; all other text keeps its current font.
- Files are served locally, never from a font service, so customers' visitors
  make no third-party requests.
- The subset keeps its copyright and licence metadata, as the licence requires.
  The full licence text goes in the repository beside the font source.
- The command that builds the subset is recorded in `design/logo/README.md`.
- `*.woff2` is marked binary in `.gitattributes`, for the same reason as `*.ico`.
- If the font fails to load, the name falls back to a bold sans-serif.

The artwork is on branch `design/serverplane-logo`, in `design/logo/`. Stage 1
uses `serverplane-mark-white.svg` and `favicon.ico`; the PNGs with lettering are
not used. The branch also marks `*.ico` as binary in `.gitattributes`. That must
land before or with the icon copies, or git's line-ending conversion corrupts
them.

Each place is checked in a browser, in all five theme colours, with and without
an uploaded logo.

**Text.** Page titles, menus, footers, error pages, email subjects, signatures
and headers, installer dialogs, daemon messages, skeleton pages, README and
install docs say ServerPlane. Links to i-mscp.net are replaced or removed.

**Translations.** Source strings are the lookup keys. The `.pot`, all 36 `.po`
files and the compiled `.mo` files change in the same commit. A test fails if a
`tr()` string containing the product name has no entry in the `.pot`.

**Update check.** `VersionUpdate.php` queries i-MSCP's GitHub releases. It will
query `saygoweb/serverplane`, with TLS verification on (it is off today).
`tag.yml` pushes tags without creating releases, and the check reads
`releases/latest`, so the workflow must also publish a release for each version.

## Stage 2: code names

Renames names used inside running code: namespaces, config hashes, JavaScript
objects and Composer packages. Installed paths, config keys, commands and
services stay `imscp` until stage 3, so servers can still upgrade normally.

The `roundcube` and `rainloop` packages keep their `imscp/*` names. They come
from their own repositories, and Composer names every branch after the default
branch, so a new branch cannot carry a new name without breaking existing
releases.

Repository tooling moves too: `docker/imscp`, test
libraries and CI variables. `plugin-test.yml` keeps accepting `imscp-ref`
beside the new `serverplane-ref`, because plugin repositories pass it.

### Compatibility layer

- **PHP:** `BcAutoloader` already maps `iMSCP_*` classes to `iMSCP\*`. It is
  extended so both old forms resolve to `ServerPlane\*`, including type hints,
  `instanceof` and parent classes. `imscp-lib.php` becomes a file that loads
  `serverplane-lib.php`.
- **Registry keys:** `iMSCP_Application` stays available beside the new key.
- **Perl:** the `iMSCP::` symbol table becomes an alias of `ServerPlane::`,
  joined with any old symbols already in use. Each module has an `iMSCP/X.pm`
  stub, because a plugin's own script may load an old name before any engine
  code runs. A module must never be loaded twice, or singletons such as the event manager
  would split in two. `%::imscpConfig` is the same hash as the new one.
- **Events:** `onBeforeAddImscpUnixUser`, `onBeforeDeleteImscpUnixUser` and
  `onAfterDeleteImscpUnixUser` get new names. Listeners registered under the
  old names still fire, once.
- **JavaScript:** the old objects are references to the new ones.

`ref($object)` and `get_class()` return the new name. Plugins that compare
class names as strings need an update; the plugin tests look for this.

A prototype ran all seven plugins' tests through this layer.

## Stage 3: installed names and migration

### Installed locations

Renamed through `imscp.conf`: `/etc/imscp`, `/var/www/imscp`,
`/var/log/imscp`, `/var/local/imscp` and `/var/cache/imscp`.

Set elsewhere, and easy to miss:

- `/var/cache/bind/imscp` (`bind.data.dist`)
- `/usr/local/sbin/imscp_panel`, `/usr/local/etc/imscp_panel`,
  `/usr/local/lib/imscp_panel`
- `/var/log/imscp_panel.log`, `/run/imscp`, `/run/imscp_daemon.pid`
- `/var/lock/imscp*.lock`
- `/usr/local/sbin/imscp-dpkg-post-invoke.pl`, `/etc/apt/apt.conf.d/90imscp`,
  `/etc/apt/preferences.d/imscp`
- `/etc/sysctl.d/imscp.conf`, `/etc/logrotate.d/imscp*`, MySQL `conf.d/imscp.cnf`
- Apache `00_imscp.conf`, the panel's nginx files, and the services certificate
  `imscp_services.pem`
- paths compiled into the C daemon (`daemon_globals.h`)
- Postfix `/etc/postfix/imscp` and the `imscp-arpl` autoreply transport, with
  its map entries
- Apache `/etc/apache2/imscp`, `fcgid_imscp` and the state files in
  `/var/lib/apache2/conf/enabled_by_admin`
- Dovecot `imscp.d` and the `imscp_sql` entries; `/etc/vsftpd/imscp`
- `/etc/netplan/99-imscp-*.yaml`, the `lo.imscp` resolvconf entry,
  `/etc/apt/keyrings/imscp-*.gpg`, `/etc/tmpfiles.d/imscp_panel.conf`, and the
  `init.d`, `rc*.d` and `/etc/init` files
- the protection markers in customers' `.htaccess` files
- the `~i-mscp-` suffix of rebuilt packages

RainLoop's data directory stays `rainloop/imscp`: its package fixes the name.

The `PORT_IMSCP_DAEMON` row in the `config` table is renamed by a normal
database update.

The settings `IMSCP_USER`, `IMSCP_GROUP`, `IMSCP_HOMEDIR` and `BACKUP_IMSCP`
become `SERVERPLANE_*` and `BACKUP_SERVERPLANE`. The old names still work in Perl
and PHP until 2.0.0. New servers use the database `serverplane`; migrated servers
keep theirs. `BACKUP_DOMAINS` may hold `0` on servers where `--reconfigure` was
used before 1.7.0: the migration says so and leaves customer backups off.

### Command

`serverplane-migrate` ships in the release archive and runs from there as root.

- `--check` reports every problem found and changes nothing.
- With no option it checks, asks for confirmation, and migrates.
- `--resume` continues an interrupted run.
- `--rollback` returns the server to `imscp`.

Ctrl-C and SIGTERM end it between two steps: the step at work, which may be the
installer, is finished first, and the command says so at once. Going back is
always finished. Every way out leaves customers' sites and mail working, or the
command says what to do. What went wrong without stopping it is a warning, and
then the exit status is 1.

It keeps a journal of completed steps, and all its backups, in
`/var/backups/serverplane-migration`, readable only by root. The journal lives
outside every directory being moved. Each step can be run twice safely. Our own
messages name no customers. The installer's output, which is in the same log for
root only, may.

### Checks

The migration refuses to start unless:

1. It is running as root on a supported Debian release.
2. An `imscp` installation is present and `serverplane` is not.
3. The live `DATABASE_REVISION` is within the supported range.
4. The last installation finished, and no item is pending or in error. Rows that
   belong to no account or domain any more, which the engine leaves out, are only
   a warning.
5. No other i-MSCP process holds a lock, and no backup is running.
6. `imscp-db-keys` decrypts the stored database password, and that password
   connects to the database.
7. Each directory to be moved can be renamed on its own filesystem, and nothing
   is mounted at or beneath it.
8. The target user, group, paths and services do not already exist.
9. There is room on each filesystem for the backup, the second copies that are
   made while the installer runs, and its packages.
10. Each installed plugin is on the tested list. An unknown plugin stops the run
    unless the admin passes `--allow-untested-plugins`.
11. The distribution has no upgrades waiting, by package lists fetched for this
    check. The installer updates the lists and stops when there are any.
12. The installed `engine`, `gui` and `daemon` are complete, so that going back is
    possible.
13. The panel's login page loads, and the services pass their config tests: both
    are asked again at the end, and on the way back. Rules for addresses in the
    panel's nginx files are no obstacle.
14. The release isn't in `/tmp`, `/var/tmp`, `/run` or `/dev/shm`, where it may be
    gone after a restart.

It also lists local listener files and database values that contain old paths.
These are warnings, because the symlinks keep them working.

### Steps

1. **Close the panel** to everybody but the server itself, whatever rules its
   nginx files have, and stop cron jobs and all four `imscp_*` services.
   Customer web, mail, FTP and DNS services keep running until the installer
   restarts them.
2. **Finish pending work** with the old engine, then **back up** the database,
   `/etc/imscp`, the affected system config, the crontab, the systemd state and
   the installed package list. Also `engine`, `gui` and `daemon` under the
   program directory, which the installer deletes and replaces.
3. **Rename the system user and group**, and the user's home directory. Numeric
   IDs stay the same, so file ownership does not change.
4. **Move directories** by renaming them, and leave a symlink at each old path.
5. **Convert the configuration**: rename the config and key files, convert the
   keys, and rewrite paths. Database name and user are carried over. Old file
   names remain as symlinks.
6. **Convert entry markers** in the cron, BIND and network files. Three styles
   exist: `# imscp [...]`, `// imscp [...]` and `# i-MSCP [...]`. Upstream's
   tip also writes `; sub [...]` in zone files. Jobs in `/etc/crontab` and
   `/etc/cron.d` that run as `imscp` get the new user.
7. **Remove old system files**: services, apt hook, sysctl, logrotate, MySQL,
   Apache and nginx. Otherwise both versions of each would be active.
8. **Clear the panel cache**, which holds old class names and the database key.
9. **Run the ServerPlane installer** without prompts, using the converted
   configuration. It applies outstanding database updates, rebuilds the daemon
   and regenerates service configuration.
10. **Verify**, then open the panel.

Engine code that looks for entry markers accepts both old and new ones until
the compatibility layer is removed.

### Verification

- All four new services are running and no old one exists.
- The panel's login page loads, and the stored database password decrypts.
- Apache, nginx, BIND, Postfix and Dovecot pass their config tests. Courier has
  none; that its services run is checked.
- No item is pending or in an error state, and no account, domain or mailbox is
  missing. More of them than before are only told.
- Each plugin that was enabled is still enabled.
- No marker is duplicated, no old cron entry remains, and no cron file names a
  user who doesn't exist.

If a check fails the panel stays closed, and the command names the failure and
offers `--resume` or `--rollback`.

### Rollback

Rollback replays the journal backwards: it removes the new services and
symlinks, moves the directories back, restores the user, files and database,
and starts the old services.

- It is offered only until verification passes. After that, restoring the
  database would discard customers' changes.
- It does not undo package changes made by the installer. This matters most for
  upstream servers, whose panel uses PHP 7.3 where this one uses 7.4. The
  command compares package lists and reports what differs.
- Mail is never touched or restored, so none that arrives meanwhile is lost.
- What somebody else has changed since the installer ended stays: files, SQL users
  and the panel's data. Of a file that both have changed there is a copy.
- A service that can't be started, or was removed, is told and stops nothing. The
  panel opens when its login page loads.

The documentation tells admins to take a full server snapshot first.

## Stage 4: plugins

- Update the seven plugins to the new names: apache-cache, dns-external,
  graphql, letsencrypt, mcp, php-version and postfix-auth. Repository and
  plugin names can change separately.

## Testing

- **Unit:** config conversion, marker conversion, journal order, each check, and
  the PHP and Perl aliases, including that no module loads twice.
- **Migration:** in Docker, install the old version, create sample accounts
  (sites, mailboxes, DNS, FTP, SQL, a protected area and plugins), migrate, and
  compare. Runs start from 1.6.0 (287) and the latest 1.6.x (288), on Debian 12
  and 13.
- **Failure:** stop the run after each step, then test both `--resume` and
  `--rollback`. After a rollback the old version must work.
- **Plugins:** all seven pass their own tests, unmodified, through the
  compatibility layer.
- **Fresh install:** no `imscp` path, user or service exists apart from the
  compatibility links.
- **Leftovers:** a CI check fails on any new use of the old name outside an
  allowed list (licences, changelogs, attribution and compatibility code).

Migration runs are slow, so they run on changes to the installer or the
migration, and before a release, not on every commit.

## Release

All four stages are built on `feat/serverplane-rebrand`. Each stage is one or
more pull requests into that branch, stacked where one builds on another.
Nothing merges to `main` until the rebrand is complete, because every merge to
`main` publishes a release.

The first rebranded release is 1.7.0. First run the Migration workflow by hand
with scenario `all` on the branch tip, and wait for it: nothing in the release
does that by itself. Then push the tag 1.7.0 on the tip of
`feat/serverplane-rebrand`, and fast-forward `main` to that commit. A merge
commit or a squash would get a version of its own. Fixes released from `main`
in the meantime are merged into the branch.

The compatibility layer and symlinks are removed in 2.0.0. Using an old name
logs nothing: a Perl warning would make a plugin fail, and PHP aliases do not
show who uses them. The release notes list the names to change.

From 1.7.0, the normal installer refuses to run on an `imscp` server and points
to `serverplane-migrate`.

## Risks

| Risk | Response |
|---|---|
| Perl aliasing breaks a plugin | All seven plugins' tests run unmodified against it |
| A hardcoded path is missed | Symlinks cover it; the CI check finds it |
| The key file is lost | Backed up, and decryption is tested before and after |
| Migration fails on a live server | `--check`, journal, resume, rollback and snapshot advice |
| Packages for Debian 10 and 11 no longer install | Both are best effort; `--check` finds packages that can't be downloaded before anything is changed |
