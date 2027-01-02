# ServerPlane Stage 3b (serverplane-migrate) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use cjp:subagent-driven-development, wave by wave per the Execution Schedule.

**Goal:** One command turns an installed i-MSCP server into a ServerPlane server in place, can continue after an interruption, and can go back until it has verified the result.

**Architecture:** A runner works through a fixed list of steps and writes each start and end to a journal on disk. Each step can apply and undo itself, and both can be repeated. The steps prepare the server; the normal installer does the rest.

**Spec:** `docs/superpowers/specs/2027-01-01-serverplane-rename-design.md`, "Stage 3", from "Command" to "Rollback". The overall stage plan is `2027-01-02-serverplane-stage-3-installed-names.md`.

## Facts about an old server

- `SERVER_HOSTNAME` can contain `imscp`, and `DATABASE_NAME` is usually `imscp`. Settings are converted by key and by path prefix, never by replacing text.
- The installer deletes and replaces `daemon`, `engine` and `gui` under the program directory. Going back needs a copy of them. The spec's backup list lacks this; Task 5 adds it there.
- The installer stops when the distribution has upgrades waiting. `--check` must find that first.
- The installer refuses on a server it takes for an old one (`autoinstaller::Functions::isOldServer`). Once `serverplane.conf` exists it runs.
- `/var/cache/imscp` may not exist. An administrator may have made any of the directories a link.
- `usermod` refuses while a process runs as the user.
- nginx includes `/etc/nginx/conf.d/*.conf` inside `http {}`.

## Global constraints

- Those of the overall plan: rename directories, never copy or delete them; never change a numeric ID; never touch mail; backups and journal readable by root only; no customer data in any log: our own messages name no customers, the installer's log, for root only, may.
- Nothing is changed before all checks pass and the administrator confirms.
- Every command runs as a list of arguments, without a shell. Passwords never appear in an argument, a log or the journal.
- It runs with what an i-MSCP 1.6 server has installed, on Debian 12 and 13. Debian 10 and 11 have reached their end of life and are best effort, with a warning and without tests; packages.sury.org no longer has their PHP packages.
- RainLoop's `data/persistent/rainloop/imscp` keeps its name.

## Review focus

- Killed at any moment, between or inside steps, including inside the installer: `--resume` completes, or `--rollback` returns a working old server.
- Rollback when customers' mail arrived in the meantime: none is lost.
- A server with customers, plugins, local listeners, custom Apache files and custom cron entries: all still there and working.
- Output to a closed terminal (lost SSH): the run goes on.
- A failing undo: it says what is left to do and can be repeated.

## Execution schedule

- **Wave 1:** Task 5 (opus): runner, journal, checks. Sets the interfaces
- **Wave 2:** Task 6 (opus): the steps and their undo
- **Wave 3:** Task 7 (opus): verification, rollback as a whole, autoreplies. Same server image and files as Task 6, so after it
- **Checkpoint 2:** code review (medium) and spec check of the whole range, one round of fixes, then the PR
- **Last:** controller: all tests, CI, plugins, merge when green

### Task 5: Command, journal and checks

**Files:**
- Create: `serverplane-migrate`, `engine/PerlLib/ServerPlane/Migration.pm`, `engine/PerlLib/ServerPlane/Migration/{Journal,Context,Checks}.pm`, `configs/migration/tested-plugins`
- Test: `test/perl/unit/ServerPlane-Migration.t`, `ServerPlane-Migration-Journal.t`, `ServerPlane-Migration-Checks.t`
- Modify: the spec (backup list; waiting upgrades as a check), `tools/rename-installed-names.pl` and `test/perl/unit/leftovers.t` for the new files

**Produces:**
- `ServerPlane::Migration::Context->new( root => '', backupDir => '/var/backups/serverplane-migration' )` with `path( $absolute )` (under root), `config()` (old main configuration, read before and after conversion), `dbh()`, `run( \@command, %options )` (dies with the command's stderr), `backup( $name )`, `log( $text )`, `say( $text )`
- `ServerPlane::Migration::Journal->new( $file )` with `start( $step )`, `done( $step )`, `undoing( $step )`, `undone( $step )`, `state( $step )` (one of `none started done undoing`), `verified( [ $set ] )`. Each entry is appended, flushed and synced before the method returns. A half-written last line is ignored
- a step is a class under `ServerPlane::Migration::Step::` with `name`, `description`, `apply( $context )`, `undo( $context )`; they die on failure. `ServerPlane::Migration->steps()` returns them in order
- `ServerPlane::Migration->new( $context, $journal )->migrate()`, `->resume()`, `->rollback()`
- `ServerPlane::Migration::Checks->new( $context )->run( allowUntestedPlugins => 0 )` returns `{ problems => [...], warnings => [...] }`, every problem in one run

- [ ] Options: `--check`, `--resume`, `--rollback`, `--allow-untested-plugins`, `--yes` (no question, for automation), `--help`. Two of the first three together are refused. Exit status: 0 done, 1 problems or failure, 2 wrong use
- [ ] A lock in `/run` stops a second run. A new run is refused when the journal has an unfinished one, and says `--resume` or `--rollback`
- [ ] SIGHUP is ignored, also by what it starts, and failing output to the terminal does not stop it. Everything is logged to the backup directory
- [ ] The ten checks of the spec, and: no upgrades are waiting; the installed `engine`, `gui` and `daemon` are complete, so that going back is possible. Check 4 reads every status column that the panel's own debugger page reads. Check 5 takes the old lock files (`/var/lock/imscp*.lock`). Check 9 measures what Task 6 backs up
- [ ] Warnings: local listener files and plugin settings that contain an old path; `BACKUP_DOMAINS = 0`; the panel runs on PHP 7.3, whose packages a rollback does not bring back
- [ ] `configs/migration/tested-plugins`: `SGW_ApacheCache`, `SGW_DnsExternal`, `SGW_GraphQL`, `SGW_LetsEncrypt`, `SGW_Mcp`, `SGW_PhpVersion`, `SGW_PostfixAuth`, each with its lowest tested version. Only installed plugins count
- [ ] Tests: each check with a passing and a failing case; journal order, torn last line, repeated methods; the runner with fake steps: failure in step n, kill between start and done, resume, rollback order, rollback of a step that had only started, failing undo
- [ ] On an old server (`ghcr.io/saygoweb/serverplane-ci:trixie`): `--check` passes and changes nothing (files, packages, services, database compared), and each problem made there by hand is reported

### Task 6: The steps

**Files:**
- Create: `engine/PerlLib/ServerPlane/Migration/Step/{Close,Backup,User,Directories,Configuration,Markers,SystemFiles,Cache,Installer}.pm`, `engine/PerlLib/ServerPlane/Migration/Names.pm` (old system files, markers, conversions), `test/perl/unit/ServerPlane-Migration-Step-*.t`, `docker/ci/migrate-test.sh` (first version: one old image, migrate, `ci_check_server`)

**Consumes:** Task 5's context, journal and step interface; `ServerPlane::InstalledNames`; the list "1.6 files that the installer no longer manages" in Task 1's report

Each step: what it does; what its undo does.

- [ ] **Close:** write `/etc/nginx/conf.d/00_serverplane_migration.conf` with `allow 127.0.0.1; allow ::1; deny all;` and reload nginx, so that the panel answers only this server until the end; move `/etc/cron.d/imscp` to the backup; take and hold the old locks; stop the four services; wait until nothing runs as the user. Undo: the reverse, services started last
- [ ] **Backup:** everything the next steps and the installer change. The panel database as a dump, SQL users and their grants, the directories under `/etc` of every managed service and of systemd, cron, apt, logrotate, sysctl, tmpfiles and network, `/etc/default`, init files; `engine`, `gui` and `daemon` of the program directory; `/var/local/imscp`, `/usr/local/{sbin,lib,etc}/imscp_panel*`, `/var/cache/bind/imscp`, Apache's state directory, crontabs; service states and the package list. Permissions, owners, ACLs, attributes and links are kept. Each part is written under a temporary name and renamed when complete. Undo: nothing; the backup stays
- [ ] **User:** rename user, group, home entry and crontab file; other groups' membership follows. Undo: the reverse. Either may find it done already
- [ ] **Directories:** rename each directory of `InstalledNames::directories()` and the further ones of the 1.6 list (`/etc/apache2/imscp`, `/etc/vsftpd/imscp`), and leave a relative link. A missing one is skipped; one that is a link is renamed as a link. Undo: only remove a link that is ours, then rename back
- [ ] **Configuration:** rename config and key files, leave links; rename settings; convert values that start with an old directory, and the user and group settings, in `serverplane.conf` and every `*.data` file. `DATABASE_NAME`, `DATABASE_USER`, host names and anything else stay. Write a new file, then rename it over the old. Undo: put the saved files back
- [ ] **Markers:** in cron, BIND and network files, customers' `.htaccess` files and `; sub [...]` in zone files. Immutable directories and the files' owner, mode and time stay. Undo converts back, because the installer writes new markers into `.htaccess` files that are not in the backup
- [ ] **SystemFiles:** disable and remove what the 1.6 list names, and change the keyring name in apt's sources. Undo: put them back from the backup, reload systemd, enable what was enabled
- [ ] **Cache:** empty the panel's cache directory. Undo: the same
- [ ] **Installer:** run `serverplane-autoinstall --noprompt --verbose --debug` with its output in the log. An interrupted run is run again. Undo: stop the new services; put the saved directories and files back exactly, removing what is new in them; reload the database dump and the SQL users; remove what only ServerPlane installed
- [ ] Unit tests for each step on a directory tree: apply, apply twice, undo, undo twice, undo after half an apply
- [ ] On the old image with a customer, a mailbox, a protected directory and the web tools: migrate; `ci_check_server` passes; the customer's site, login to the protected directory and the mailbox work

### Task 7: Verification, rollback and autoreplies

**Files:**
- Create: `engine/PerlLib/ServerPlane/Migration/Verify.pm`, `test/perl/unit/ServerPlane-Migration-Verify.t`
- Modify: `ServerPlane/Migration.pm`, the Postfix server module and `engine/messenger/serverplane-arpl-msgr`, `docker/ci/migrate-test.sh`

**Produces:** `ServerPlane::Migration::Verify->new( $context )->run()` returns a list of failures; `snapshot()` stores the counts to compare, called by the Backup step

- [ ] The spec's verification list. The login page is fetched from the server itself while the panel is still closed to others. Counts: accounts, domains, aliases, subdomains, mailboxes, FTP users, SQL databases and users
- [ ] When it passes: mark the journal as verified, remove the nginx file, reload nginx, and only then say so. When it fails: the panel stays closed, the failures are named, and both ways on are offered
- [ ] `--rollback` is refused once verified. It undoes in reverse order, compares the package lists and prints what differs, checks that the old panel answers, and opens it
- [ ] Mail already queued for `user@imscp-arpl.<domain>` is answered after the migration: the transport table, the old transport name and the messenger accept both names
- [ ] On the old image: migrate, break something before verification, see the panel closed to others, then `--resume`; and on another server `--rollback`, after which the OLD version's own checks pass: services, panel login, customer's site, mail, request manager, cron scripts, plugins
- [ ] Mail that arrives during the migration and before a rollback is still there afterwards
