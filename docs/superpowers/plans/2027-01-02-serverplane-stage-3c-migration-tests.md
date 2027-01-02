# ServerPlane Stage 3c (migration tests and guide) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: use cjp:subagent-driven-development, wave by wave per the Execution Schedule.

**Goal:** The migration is tested from both ends of the supported range on every supported Debian release, automatically, and an administrator can carry it out from the guide alone.

**Architecture:** One script makes customers on an old server and records what they have; another migrates, interrupts, resumes or rolls back, and compares. A workflow runs them on servers built from the release tags. The guide replaces nothing that the command says itself.

**Spec:** `docs/superpowers/specs/2027-01-01-serverplane-rename-design.md`, "Testing", "Release" and "Stage 3". Overall stage plan: `2027-01-02-serverplane-stage-3-installed-names.md`.

## Global constraints

- Supported: i-MSCP with database revision 287 or later (1.5.3-maintenance tip, 1.6.0 to 1.6.9), on Debian 12 and 13. Debian 10 and 11 are end of life and unsupported; bug reports are accepted on a best effort basis. No tests there.
- Tests and workflow use nothing that is not in the repository, in its release tags, or in the public images.
- The guide claims only what has been tested, and says what has not: Courier, a remote SQL server, servers with many customers.
- Old names and links are removed in 2.0.0.

## Review focus

- A test that passes although the migration lost something: each comparison must fail when a difference is planted.
- An administrator who follows the guide word for word on a server at revision 287.
- An administrator who stands before a failed verification at night: the guide says what to do next.
- A plugin author or an author of listener files who reads what changes for them, and until when.

## Execution schedule

- **Wave 1, parallel, disjoint files:** Task 8a (opus): engine and its unit tests. Task 9 (opus): documents
- **Wave 2:** Task 8 (opus): test scripts and workflow, on 8a's result
- **Checkpoint 3:** code review (medium) and spec check of the whole range and of stage 3 as a whole, one round of fixes
- **Last:** controller: all tests, CI, plugins, merge when green

### Task 8a: Faults left by 3b's fixes

**Files:** `engine/PerlLib/ServerPlane/Migration/{Checks,Panel,Services,Context}.pm`, `Migration/Step/{Backup,Close}.pm` and their unit tests

- [ ] `Step/Backup.pm:127`, `Step/Close.pm:101`: the old request manager, run after the panel is closed, can make a new `/etc/cron.d/imscp` with one entry, when a plugin or listener adds a task. Going forward then fails its verification, and `--rollback` leaves that file in place of the saved one: the panel's jobs are gone, without a word. Merge what is new in it into the saved file, remove it, and let undo put the saved file back whenever there is one
- [ ] `Panel.pm:99`: after a kill between writing nginx's files and its reload, the next `--resume` doesn't reload, and fails with a wrong reason. Reload whenever the panel still lets others in
- [ ] `Step/Close.pm:148` and `:167`: `--resume` goes on with a warning when the panel can't be closed or mail can't be protected. Stop there when going forward; only warn on the way back
- [ ] `Checks.pm`, `settle()`: the old request manager has no time limit and can't be interrupted. An interrupt or a limit of 30 minutes ends it, and the run stops with a reason that names it. The notice after an interrupt says what is running
- [ ] Each with a test that fails first, and each shown on a server

### Task 8: Migration tests

**Files:**
- Create: `docker/ci/migrate-fixture.sh`, `docker/ci/migrate-compare.sh`, `docker/ci/build-old-image.sh`, `.github/workflows/migrate.yml`
- Modify: `docker/ci/migrate-test.sh`, `docker/ci/lib.sh`, `docker/README.md`, tests of the CI scripts

**Interfaces:**
- `build-old-image.sh <version> <suite> <image:tag>`: builds a server from a release tag with that version's own `docker/ci/build-image.sh`
- `migrate-test.sh [--scenario NAME] <image>`; scenarios: `migrate` (default), `rollback`, `resume`, `kill-resume`, `kill-rollback`, `all`

- [ ] The fixture makes two resellers' customers with: a site with PHP and a database, an alias, a subdomain, a site without PHP, mailboxes, an alias address, a catch-all, an auto-responder, a custom DNS record, an FTP user, a protected area with users, a disabled customer, a listener file, a custom cron entry, and the plugins that the repository can get without secrets
- [ ] What is compared before and after: accounts and their states, files with owner, mode and content, answers of every site, logins (panel as each account type, IMAP, FTP, protected area, database), delivery to every kind of address, DNS answers, cron entries, plugins, quotas, and after a rollback also `/etc`, packages and units
- [ ] `resume` and `rollback` stop after each step in turn; the `kill-` scenarios kill inside each step and at three points of the installer. All servers of one run may share one prepared image
- [ ] A planted difference of each kind makes the comparison fail
- [ ] The workflow: 1.6.0 and 1.6.9 on Debian 12 and 13, two at a time, on pull requests that change the installer, the migration, packages or these tests, on demand, and on tags. Concurrency as in `ci-image.yml`. Old images come from the tags, kept in the registry or in a cache if that saves time without secrets for forks
- [ ] All four combinations pass locally, scenario `all`

### Task 9: Administrator guide

**Files:** `docs/migration.md` (the installer's refusal names it), `docs/1.7.x_errata.md`, `CHANGELOG`, `README.md`, and where `docs/` explains updates

- [ ] `docs/migration.md`: who can migrate and from which version; before you begin (snapshot, upgrades, `--check`, where to unpack the release, mounts, plugins); migrating, how long and what is down; after it (what has a new name, in a table); when it stops: each message kind, `--resume`, `--rollback`, what a rollback doesn't undo, where the log and the copies are; what doesn't work or is untested; removing the backup
- [ ] `docs/1.7.x_errata.md`: for administrators, plugin authors, authors of listener files and API users: what changed, what still works under the old name, what does not (template names of `onLoadTemplate`, the session cookie), and that 2.0.0 removes the old names
- [ ] `CHANGELOG` and `README.md`: the release, the supported Debian releases, a link to the guide
- [ ] Every command in the guide is run on an old server as written, and every message quoted is taken from the code
