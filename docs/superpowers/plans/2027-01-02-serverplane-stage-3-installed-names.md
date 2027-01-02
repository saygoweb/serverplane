# ServerPlane Stage 3 (Installed Names and Migration) Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use cjp:subagent-driven-development, wave by wave per the Execution Schedule.

**Goal:** New servers install as `serverplane` throughout, and `serverplane-migrate` converts an installed `imscp` server in place, with resume and rollback.

**Architecture:** Four stacked PRs into `feat/serverplane-rebrand`. A first PR fixes failures that are already there. 3a changes the installed names and adds the old-name links. 3b adds the migration command, which prepares the server and then runs the normal installer. 3c tests it on real old servers.

**Spec:** `docs/superpowers/specs/2027-01-01-serverplane-rename-design.md`, "Stage 3" and "Testing". The tasks of each PR are written out in full when that PR starts, because they build on the interfaces of the one before.

## What I tried

On a throwaway trixie server with no customers or plugins, I renamed the user and group, and moved five of the six directories behind links (`/var/cache/imscp` did not exist there).

- IDs and group members stayed the same. All four panel services, nginx, Apache, BIND, Postfix and Dovecot were running afterwards, and the panel answered 200.
- `imscp-srv-traff` exits 1 on that image, but it does so before the move too, so the fault is older than this stage. Task 0 fixes it before anything else starts.
- The only old name in that server's database was the `PORT_IMSCP_DAEMON` row.

## Decisions to check

- **Setting names change too:** `IMSCP_USER`, `IMSCP_GROUP`, `IMSCP_HOMEDIR` and `BACKUP_IMSCP` become `SERVERPLANE_*` and `BACKUP_SERVERPLANE`. The old names still work in Perl and PHP until 2.0.0.
- **Old names kept as links on every server, new ones included:** the main directories, the config and key files, the four service names and the commands that plugins or admins call. Without them, today's plugins fail.
- **Databases:** migrated servers keep their database name and user. New servers default to `serverplane` and `serverplane_user`.
- **The installer's refusal ships in 3a, not last.** Without it, the renamed installer would treat an `imscp` server as empty and install over it.
- **Old servers cannot be upgraded on the rebrand branch between 3a and 3b.** `main` is unaffected.
- **Docker dev servers are recreated, not migrated.** Container, volume and image names change, and `docker/imscp` stays as a link.
- **Panel sessions:** the cookie name changes, so everyone signs in again after migrating.
- **Ubuntu, Devuan and upstart files** are renamed but not tested. Migration refuses anything except Debian 11 to 13. Debian 12 and 13 are supported; Debian 11 has reached its end of life and is best effort, with a warning and without tests.

## Gaps in the spec this plan covers

- Postfix: `/etc/postfix/imscp` and the `imscp-arpl` autoreply transport, including its map entries
- Apache `/etc/apache2/imscp`, `fcgid_imscp` and Apache's `enabled_by_admin` state
- Dovecot `imscp.d` and its `imscp_sql` entries; `/etc/vsftpd/imscp`
- `99-imscp-*.yaml` in netplan, the `lo.imscp` resolvconf entry, the apt keyring, `tmpfiles.d`, and the `init.d`, `rc*.d` and `/etc/init` files
- `.htaccess` protection markers in customer sites
- Rainloop's data directory, and the `~i-mscp-` suffix on rebuilt packages

## Global constraints

- Failures from earlier stages are fixed first. No renaming starts until Task 0 is finished and every check passes.
- Old directories are renamed, never copied or deleted. Numeric IDs never change.
- Cleanup code must not reach live data through an old-name link. `_removeObsoleteFiles` names `/var/local/imscp/packages` literally, for example.
- Stop using the old names, but read both marker styles until 2.0.0.
- Mail is never touched. Backups and the journal are root-only.
- Keep the vendor packages `imscp/roundcube` and `imscp/rainloop`, licences, credits and old changelogs.
- Keep the load average below 10; check it before each batch. No merge to `main`, no tags.

## Review focus

- Autoreply mail queued before the migration must still be delivered afterwards (Task 7).
- A local listener that searches for `// imscp [...] entry BEGIN` must still match (Task 2).
- A directory that is missing, already a link, or on its own mount must be handled or refused, never half moved (Task 5).
- A lost SSH connection or reboot during the installer step must leave a server that `--resume` completes (Tasks 6 and 8).
- Rollback after the database update must restore revision 287 or 288, which the old panel needs (Task 7).

## Execution schedule

- **Wave 0:** Task 0 (opus), then its own PR. Nothing else starts until its checks are green
- **Wave 1:** Task 1 (opus), stacked on Task 0
- **Wave 2, parallel:** Task 2 (opus), Task 3 (sonnet)
- **Wave 3:** Task 4 (sonnet), then **Checkpoint 1:** code review and spec check of 3a, then its PR
- **Wave 4:** Task 5 (opus), which sets the journal and step interface
- **Wave 5, in order:** Task 6 (opus), Task 7 (opus)
- **Checkpoint 2:** code review and spec check of 3b, then its PR
- **Wave 6:** Task 8 (opus), then Task 9 (sonnet)
- **Checkpoint 3:** full stage 3 review, one round of fixes, then the 3c PR
- **Last:** I run every test again. Each PR merges only when you say so.

## First PR: fix what already fails

### Task 0: `imscp-srv-traff` and a clean starting point
**Files:** `engine/traffic/imscp-srv-traff` and whatever the cause points to, `test/perl/`, `docker/ci/smoke-test.sh`
- [ ] Find the cause of exit code 1, and whether it affects real servers or only the container; check if 1.6.9 has it too
- [ ] Write a test that fails because of it, then fix the cause, not the exit code
- [ ] Run every other scheduled or boot-time engine script on a fresh install and an upgraded server; fix any that fail
- [ ] Add those script runs to the smoke test, so CI catches this kind of failure
- [ ] Fix the known leftovers: the changelog's PHP 7.3 requirement (it is 7.4), and the test reseller with no `reseller_props` row
- [ ] All tests, fresh install, upgrade and plugin runs pass; this is the baseline for stage 3

## PR 3a: installed names

### Task 1: Rename paths, files, services and settings

**Files:**
- Create: `tools/rename-installed-names.pl`, `test/perl/unit/installed-names.t`
- Modify: everything in `autoinstaller/ configs/ contrib/ daemon/ engine/ gui/ i18n/ docs/preseed.pl docs/*.conf test/perl test/php imscp-autoinstall README.md` that carries an old name. Not `docker/`, `.github/`, `test/ci`, `test/run.sh`: those are Task 4.
- Modify by hand: `gui/src/Update/DatabaseUpdate.php`, `configs/debian/default/database/database.sql`, the obsolete-file lists in `autoinstaller/Functions.pm`

**Produces:** the installed layout every later task relies on:
- `/etc/serverplane/serverplane.conf`, `serverplaneOld.conf`, `serverplane-db-keys`, `serverplane_services.pem`
- `/var/www/serverplane`, `/var/log/serverplane`, `/var/local/serverplane`, `/var/cache/serverplane`, `/var/cache/bind/serverplane`, `/run/serverplane`, `/var/lock/serverplane*.lock`
- services `serverplane_daemon`, `serverplane_mountall`, `serverplane_panel`, `serverplane_traffic`
- settings `SERVERPLANE_USER`, `SERVERPLANE_GROUP`, `SERVERPLANE_HOMEDIR`, `BACKUP_SERVERPLANE`; values `serverplane`
- `$::serverplaneDBKey`, `$::serverplaneDBiv`; `SERVERPLANE_CONF`, `SERVERPLANE_SETUP` and the other `SERVERPLANE_*` environment variables
- markers `# serverplane [...] entry BEGIN|ENDING`, `// serverplane [...] entry BEGIN|ENDING`, `### START|END ServerPlane PROTECTION ###`
- Postfix transport `serverplane-arpl`, chains `SERVERPLANE_INPUT` and `SERVERPLANE_OUTPUT`
- engine commands `serverplane-rqst-mngr`, `serverplane-srv-traff` and so on, and `serverplane-autoinstall`

**Rules of the script** (same shape as `tools/rename-code-names.pl`: idempotent, `--check`, moves then contents, a line with "old name" in a comment is left alone):
- `imscp` becomes `serverplane`, `IMSCP` becomes `SERVERPLANE`, `Imscp` becomes `Serverplane` where it is part of a name
- `i-MSCP` and `iMSCP` in comments, POD and descriptions become `ServerPlane`
- file names follow the same rule
- kept, each with a test:
  - licence headers (`i-MSCP - internet Multi Server Control Panel`), copyright, AUTHORS, old changelogs, `Based on i-MSCP`
  - Composer packages `imscp/roundcube` and `imscp/rainloop`, and their paths under `vendor/`
  - links to i-mscp.net, GitHub repositories and the Transifex resource name
  - stage 2's old-name layer: `engine/PerlLib/iMSCP/`, `Compat.pm`, `BcAutoloader.php`, `imscp-lib.php`, `old-names*`
  - `gui/patches/`, and entries in cleanup lists that name files of versions before 1.6
  - database updates up to 288

- [ ] Write `installed-names.t`: copy a small fixture tree (one line per rule and per kept case) to a temporary directory, run the script there with `--root <dir>`, compare; run again, expect no change; `--check` exits 1 before and 0 after
- [ ] Run it, see it fail; write the script; see it pass
- [ ] Run the script over the tree. Commit the script and its result separately, the result with no edits by hand
- [ ] By hand: add update 289 and set `$lastUpdate = 289`. It renames the `PORT_IMSCP_DAEMON` row to `PORT_SERVERPLANE_DAEMON` and its `i-MSCP-Daemon` label to `ServerPlane-Daemon`; when both rows exist it keeps the new one. Same in `database.sql`, whose `DATABASE_REVISION` follows. Test it in `test/php`
- [ ] By hand: review every path in `_removeObsoleteFiles`, `_savePersistentData`, `setupInstallFiles`, the uninstallers and `DebianAdapter`. None may delete live data when `/etc/imscp`, `/var/www/imscp` or `/var/local/imscp` is a link to the new directory. Add a unit test that runs `_removeObsoleteFiles` on a tree with such links
- [ ] By hand: `gui/public/admin/imscp_updates.php` and `imscp_debugger.php` stay as redirects to the renamed pages
- [ ] `sh test/run.sh unit`, `test/php/run.sh`, `perl -c` on every changed Perl file and `php -l` on every changed PHP file pass

### Task 2: Keep old names working

**Files:**
- Create: `engine/PerlLib/ServerPlane/InstalledNames.pm`, its stub, `test/perl/unit/ServerPlane-InstalledNames.t`, `test/perl/unit/old-settings.t`, `test/perl/unit/old-markers.t`, `test/php/OldSettingsTest.php`
- Modify: `engine/PerlLib/ServerPlane/{Config,TemplateParser,Bootstrapper}.pm`, `gui/src/Config/{FileConfig,DbConfig}.php`, systemd units, `engine/setup/serverplane-setup-functions.pl`, `engine/setup/serverplane-uninstaller`

**Produces:**
- `ServerPlane::InstalledNames::directories()`, `files()`, `services()`, `commands()`: lists of `[ $old, $new ]` absolute paths (names for services)
- `ServerPlane::InstalledNames::settings()`: hashref, old setting name to new
- `ServerPlane::InstalledNames::createLinks()` and `removeLinks()`: 0 on success. A link is relative, is only made when nothing is there, and only removed when it points at the new name

- [ ] Old setting names: `FETCH`, `STORE`, `EXISTS` in `ServerPlane::Config` and the `offsetGet`, `offsetSet`, `offsetExists` of the two PHP classes answer for the new name. They are not listed when iterating, and are never written to the file. An old key found in a file (a config not yet converted) is read as the new one
- [ ] `$::imscpDBKey` and `$::imscpDBiv` are aliases of the new variables (one glob), set before any plugin loads
- [ ] `getBloc` and `replaceBloc` treat `imscp [`, `i-MSCP [` and `serverplane [` in a marker as the same, and the two PROTECTION spellings. What they write is what the caller passed. The engine always passes the new one. The Ifupdown code and `bind/installer.pm`, which match by themselves, do the same
- [ ] `createLinks` runs after files are installed on every installation; units carry `Alias=imscp_<name>.service`; `removeLinks` runs in the uninstaller
- [ ] Tests: each old setting read, written and absent, in Perl and PHP; each marker pair in both directions; links made twice, over an existing real directory (refused, nothing changed), and removed

### Task 3: Installer refusal

**Files:**
- Modify: `autoinstaller/Functions.pm` (`loadConfig`), `serverplane-autoinstall`
- Create: `test/perl/unit/autoinstaller-Functions-oldServer.t`

**Produces:** `autoinstaller::Functions::isOldServer( [ $root = '' ] )`, true when `$root/etc/imscp/imscp.conf` or `imscpOld.conf` exists, `$root/etc/imscp` is not a link, and `$root/etc/serverplane/serverplane.conf` does not exist

- [ ] The installer stops before it loads the old configuration or touches packages, exits 1, and says: `This server runs i-MSCP. Run serverplane-migrate to move it to ServerPlane; see docs/migration.md.`
- [ ] Test each case: nothing installed, old server, interrupted old installation (`imscpOld.conf` only), ServerPlane server, migrated server with links, migration in progress (directories moved, config converted)

### Task 4: Docker, CI and the leftovers check

**Files:**
- Modify: `docker/`, `.github/workflows/`, `test/ci/`, `test/run.sh`, `docker/ci/upgrade-test.sh`, `docker/ci/lib.sh`, `docker/README.md`
- Create: `test/perl/unit/leftovers.t`

- [ ] Rename the checkout, plugins mount, helper directory, container, volume and host names. `docker/imscp` and `install-imscp.sh` stay as they are. Plugins' CI calls `plugin-test.yml` and `plugin-test.sh` with the old names and must not need a change: `/var/www/imscp-plugins` and `IMSCP_*` keep working
- [ ] An existing dev stack is not silently replaced: `docker/serverplane up` says what it found and that it must be recreated
- [ ] `upgrade-test.sh` on a published old image expects the refusal and an unchanged server, and on an image with the new names upgrades it as now
- [ ] The integration job must not link this engine into an image with the old layout: it builds the image when the published one has no `/etc/serverplane`
- [ ] `ci_check_server` also fails on any `imscp` path, user, group or service that is not in `ServerPlane::InstalledNames`
- [ ] `leftovers.t` fails on `i-?mscp` (any case) in a tracked file outside an allowed list of files and line patterns, each with its reason
- [ ] Build the image; fresh install, smoke, integration, browser check and all seven plugins, unmodified, pass

## PR 3b: `serverplane-migrate`

### Task 5: Command, journal and checks
**Files:** `serverplane-migrate`, `ServerPlane/Migration/{Journal,Checks,Step}.pm` (all new), unit tests
- [ ] `--check`, `--resume`, `--rollback` and `--allow-untested-plugins`; a lock prevents two runs
- [ ] The journal records each step's start and end on disk before the next step begins
- [ ] One failing and one passing test for each of the spec's ten checks
- [ ] `--check` changes nothing: compare the file list and database before and after

### Task 6: Forward steps
**Files:** `ServerPlane/Migration/Steps/*.pm`, unit tests
- [ ] Steps 1 to 9 of the spec, each safe to run twice and each with its undo
- [ ] Back up the panel database and its SQL users, affected `/etc` files, service states and the package list
- [ ] Convert Postfix, Dovecot, Apache, network and customer `.htaccess` names from the gaps list

### Task 7: Verify and roll back
**Files:** `ServerPlane/Migration/{Verify,Rollback}.pm`, unit tests
- [ ] The spec's verification list, with the panel kept closed on any failure
- [ ] Rollback in reverse order, offered only until verification passes, with a package comparison
- [ ] Keep an `imscp-arpl` transport so queued autoreplies are delivered

## PR 3c: proof on real servers

### Task 8: Migration tests
**Files:** `docker/ci/migrate-test.sh`, `docker/ci/migrate-fixture.sh` (new), workflow
- [ ] Build old servers from 1.6.0 and 1.6.9 on Debian 12 and 13, with sites, mail, DNS, FTP, SQL, a protected area and plugins
- [ ] Migrate each, then compare accounts, files, owners, page contents, logins and mail delivery
- [ ] Stop after each step and kill the run inside the installer step; test resume and rollback each time
- [ ] Run on installer or migration changes and before a release, two servers at a time

### Task 9: Administrator guide
**Files:** `docs/`, `CHANGELOG`, `README.md`
- [ ] Snapshot advice, commands, what rollback cannot undo, old names and their removal in 2.0.0

## Not in this stage

Plugin renames and Debian 10 (stage 4), PR #3, and the 1.7.0 tag.
