# ServerPlane development server in Docker

A complete ServerPlane server — nginx, apache2, php-fpm, postfix, dovecot,
proftpd, bind9, MariaDB and the ServerPlane daemon, all under systemd — running in one
container, installed from *this* checkout and then linked back to it, so that
editing `gui/` or `engine/` on the host changes what the running server does.

It is installed the way a server is: unattended from a preseed file, with the
distribution's own packages.

```shell
docker/serverplane init          # pick host ports that are free on this machine
docker/serverplane up --build    # build, boot, install ServerPlane  (20-40 min first time)
docker/serverplane info          # where it is and how to log in
```

Then open the control panel at the URL `info` prints and log in with the
credentials it prints. Run `docker/serverplane help` for everything else.

## Requirements

- Docker Engine with the `compose` plugin (v2).
- A cgroup v2 host — every current Linux distribution. Check with
  `stat -fc %T /sys/fs/cgroup`; it should say `cgroup2fs`.
- About 4 GB of disk for the installed image, and an hour of patience the first
  time.

The container runs privileged. It has to: systemd needs a writable cgroup tree,
the traffic logger installs iptables rules, and ServerPlane bind-mounts customer web
directories. This is a development tool for your own machine, not something to
expose.

## How the development tree is wired up

This checkout is bind-mounted at `/var/www/serverplane-git`, and the installer is run
straight out of it — so what gets installed is exactly what you have committed
and uncommitted. Afterwards `docker/serverplane link` (which `up` runs for you)
replaces the installed code with symlinks back to it:

```
/var/www/serverplane/engine             -> /var/www/serverplane-git/engine
/var/www/serverplane/gui                -> /var/www/serverplane-git/gui
/var/www/serverplane/gui/plugins/<Name> -> /var/www/serverplane-plugins/<checkout>
```

Editing `gui/` on the host changes what the panel serves on the next request.

### Generated files land in your checkout

`link` also moves what the installer produced — `gui/vendor/`, `gui/library/`,
`gui/bin/composer.phar`, the tool links under `gui/public/tools/`, and the state
under `gui/data/` — into the checkout, beside the source.

That is not tidiness; it is required. `gui/include/serverplane-lib.php` reaches its
autoloader with

```php
include __DIR__ . '/../vendor/autoload.php';
```

and PHP's `__DIR__` is always the *resolved* path. Link only the source
directories and leave `vendor/` in the installation, and `__DIR__` becomes
`/var/www/serverplane-git/gui/include`, so the panel looks for the autoloader inside
the checkout and dies with `Class 'ServerPlane\Application' not found`. Source and
generated content have to sit in the same tree, because the code reaches from
one to the other by relative path — which is also why `gui/` is one link rather
than a link per entry.

The repository already expects this: `gui/vendor/`, `gui/library/` and
`gui/data/*` were gitignored long before this stack existed, so that a checkout
can be run in place. The docker stack adds ignores for `gui/bin/composer.phar`,
`gui/public/tools/*` and `gui/plugins/*`. `git status` stays clean.

It makes the old names of the engine's commands in `engine/` as well, which
plugins call. They are links, and ignored too.

`link` hands all of it back to your uid and opens the modes the panel needs —
read on `vendor/`, write on `data/` — so you can still index `vendor/` in an
editor and still `git clean` the tree.

### open_basedir

The panel's PHP-FPM pool pins `open_basedir` to the installed tree, and PHP
tests resolved paths, so `link` adds `/var/www/serverplane-git/` and
`/var/www/serverplane-plugins/` to it in `/usr/local/etc/serverplane_panel/php-fpm.conf` and
restarts `serverplane_panel`. If you reconfigure the frontend by hand and the panel
starts throwing `open_basedir restriction in effect`, run `docker/serverplane link`
again.

### Ownership

Nothing chowns through a link: `ServerPlane::Rights::setRights` walks with `File::Find`
without `follow` and uses `lchown`, so a recursive permission fix retags the
symlink and stops there.

One thing does write into the checkout as root, by design: the installer builds
the daemon in place (`make clean serverplane_daemon` in `daemon/`), so `daemon/*.o`
and `daemon/serverplane_daemon` come back owned by root. They are gitignored, but a
`make clean` run from the host will fail on them. `docker/serverplane perms` hands the
whole checkout back to you, and is the answer whenever anything else gets
through too.

## Plugins

Plugins are developed in sibling checkouts. The directory holding them — by
default the one this repository sits in — is mounted whole at
`/var/www/serverplane-plugins`. Which of those checkouts are actually plugins is a
separate question, answered in `docker/.env`:

```shell
SERVERPLANE_PLUGINS="imscp-php-version imscp-letsencrypt"
```

Each named checkout is linked into `gui/plugins/<Name>`, where `<Name>` is the
name the plugin gives itself in its `makefile.json` — so `../imscp-php-version`
arrives as `/var/www/serverplane/gui/plugins/SGW_PhpVersion`, which is what the panel
expects. `docker/serverplane plugins` shows what will be linked, and
`docker/serverplane link` applies a change to the list.

Those links land in `gui/plugins/` inside your checkout, since `gui/` *is* the
checkout; `.gitignore` covers them. The plugin sources stay outside it, under
`/var/www/serverplane-plugins`, so each remains its own repository.

The split between one fixed mount and a list resolved at link time is what makes
that last sentence true. A bind mount per plugin would put the list into the
service definition, and Docker's answer to a changed service definition is to
recreate the container — which here means discarding the installed server and
spending another half hour reinstalling it, because a plugin was added to a
list. With the mount fixed, adding a plugin costs a symlink.

Set `SERVERPLANE_PLUGINS_ROOT` if your plugin checkouts live somewhere other than
beside this one; it is what gets mounted, so keep it as narrow as you can.

Installing and activating a plugin is still done in the panel, under
*System tools → Plugin management*: hit the update/sync action there and the
linked plugins appear, ready to install, exactly as on a real server.

## Plugin CI

The same server backs the plugins' GitHub Actions, as an image with ServerPlane
already installed: `ghcr.io/saygoweb/serverplane-ci:trixie`, which is what
plugins get by default.

- `docker/ci/build-image.sh <tag>` boots the development image, installs ServerPlane
  into it with `SERVERPLANE_LINK=no` — so the installation is self-contained rather
  than linked to a checkout that a commit could not capture — stops it cleanly
  and `docker commit`s it. `.github/workflows/ci-image.yml` runs it on every
  change to `main` that could change the installation, weekly, and for pull
  requests (as `:pr-<number>`), then pushes the result.
- `docker/ci/install-start-test.sh [<suite>]...` starts the installation in a
  clean Debian 12 and 13, with the packages that `docs/Debian/INSTALL.md` names
  and no others, and ends it at the installer's first question. `test.yml` runs
  it for every pull request.
- `docker/ci/upgrade-test.sh [<image>] [<installer option>...]` upgrades a server
  of the published image to this checkout, in place, and checks that it still
  works. `ci-image.yml` runs it before it pushes an image. Given an image from
  before the rename, which has to be migrated instead, it checks that the
  installer refuses to run and changes nothing.
- `docker/ci/migrate-test.sh` turns a server from before the rename into
  ServerPlane with `serverplane-migrate`: see "Tests of the migration" below.
- `docker/ci/engine-test.sh [--image <ref>]` runs the engine's integration tests
  on an image with the new names.
- `docker/ci/prune-images.sh` keeps the registry from growing without end:
  after every build it deletes untagged versions, `pr-<n>` images of closed
  pull requests and all but the newest three `<suite>-<sha>` per suite; the
  moving `<suite>` tags are never touched. A closing pull request's `pr-<n>`
  goes at once. Try it with `--dry-run`, or run `CI image` by hand with the dry-run box ticked.
- `docker/ci/plugin-test.sh` boots that image with a directory of plugin
  checkouts mounted at `/var/www/serverplane-plugins`, attaches one plugin with
  `docker/scripts/ci-attach-plugin.sh` (link, install and enable through the
  panel's plugin manager, fail unless it ends up enabled), and runs the
  plugin's test command in its directory.
- `.github/workflows/plugin-test.yml` is the reusable workflow a plugin calls:

  ```yaml
  jobs:
    test:
      uses: saygoweb/serverplane/.github/workflows/plugin-test.yml@main
      with:
        test: cd test/backend && perl all.t
  ```

The scripts ask an image which names it was installed with, and use those, so
plugins can be tested on images from before the rename too. In a newer image
the old paths `/var/www/imscp-plugins` and `/usr/local/lib/imscp-docker` are <!-- old name -->
links to the new ones, for the workflows that name them.

Reproduce a plugin's CI run locally from this checkout, against the published
image or one you built:

```shell
docker/ci/build-image.sh serverplane-ci:local       # optional, 20-40 minutes
docker/ci/plugin-test.sh --image serverplane-ci:local .. imscp-php-version -- 'cd test/backend && perl all.t'
```

Add `--keep` to leave the container running for a look inside.

## Tests of the migration

`serverplane-migrate` changes a server with customers on it, so its tests do too:

```shell
docker/ci/build-old-image.sh 1.6.9 trixie old:1.6.9-trixie      # once, about 15 minutes
docker/ci/migrate-test.sh old:1.6.9-trixie                      # --scenario migrate
docker/ci/migrate-test.sh --scenario all old:1.6.9-trixie       # about 50 minutes
```

- `docker/ci/build-old-image.sh <version> <suite> <image:tag>` builds a server
  from the tag of a version from 1.6.0 to 1.6.9, with that version's own
  `build-image.sh`, on `bookworm` or `trixie`.
- `docker/ci/migrate-test.sh [--scenario <name>]... <image>` makes customers on
  it once, and starts a server for each scenario from the result:

  | Scenario | What happens | Time |
  | --- | --- | --- |
  | `migrate` | The server is migrated. | 5 minutes |
  | `rollback` | The migration is stopped after each step in turn and rolled back; the last time because its verification finds a mailbox missing. | 14 minutes |
  | `resume` | It is stopped after each step in turn and continued. | 4 minutes |
  | `kill-resume` | It is killed several times in each step and at three points of the installer, once with a restart of the server, and continued. | 6 minutes |
  | `kill-rollback` | It is killed in each step and at three points of the installer, and rolled back. That is killed too. | 16 minutes |

  Making the customers takes 3 minutes more, once. These are the times of a
  laptop.

- `docker/ci/migrate-fixture.sh` makes the customers of two resellers: sites with
  and without PHP, aliases, subdomains, mail addresses of each kind, FTP, a
  database, protected areas, DNS records, a disabled customer, and what
  administrators add by hand. It installs the plugins of
  `docker/ci/migrate/plugins`, which are public, and a small one of its own.
- `docker/ci/migrate-compare.sh` records what the server has and does for them:
  answers of the sites, logins, delivery of mail, DNS zones, files, the panel's
  rows, jobs, mounts and services. Before and after must be equal, except for the
  differences that `expected()` in the script names. After a rollback nothing is
  excepted but what it says there, and `/etc`, packages, units, users and rights
  in the database count too.
- `docker/ci/migrate/plant.sh` then takes away or changes one thing of each kind,
  and the comparison has to find every one. If you add a kind to the comparison,
  add it there.
- `docker/ci/migrate/StopAt.pm` is loaded into the command from outside to stop or
  kill it at a chosen place.

Exit status 3 means that packages or plugins could not be fetched, which says
nothing about the migration. The script names the directory with its logs.

`.github/workflows/migrate.yml` runs this on GitHub, for 1.6.0 and 1.6.9 on
Debian 12 and 13. Its beginning says when it runs which scenarios.

## Everyday use

| | |
|---|---|
| `docker/serverplane up` | boot, and install ServerPlane if it isn't yet |
| `docker/serverplane up --recreate` | start over from a clean container (discards the installation) |
| `docker/serverplane stop` / `start` | stop and start, keeping the installation |
| `docker/serverplane destroy` | throw the whole server away |
| `docker/serverplane shell` | root shell, in `/var/www/serverplane-git` |
| `docker/serverplane logs panel` | follow the panel log |
| `docker/serverplane logs install` | follow `serverplane-autoinstall.log` |
| `docker/serverplane journal -u serverplane_daemon` | journalctl inside the container |
| `docker/serverplane services` | what is running |
| `docker/serverplane mysql` | mysql client as root |
| `docker/serverplane reconfigure` | `serverplane-reconfigure`, unlinking and relinking around it |

Editing `gui/` on the host takes effect on the next request. Editing `engine/`
takes effect on the next backend run; `docker/serverplane exec systemctl restart
serverplane_daemon` if you want it sooner.

After changing anything the installer generates — a template under `configs/`,
an `install.xml`, the package lists — you need a real install rather than a
reload: `docker/serverplane install`.

## Settings

`docker/serverplane init` writes `docker/.env` with host ports that are free on your
machine. Everything else that can go in that file is listed, commented, in
`.env.example`: the Debian release (`DEBIAN_SUITE`, `trixie` (the default) or `bookworm`), the
server's host name, the panel credentials, the plugin list, and the install-time
choices passed through to `preseed.pl`.

The variables were named `IMSCP_*`, and the command `docker/imscp`, before the <!-- old name -->
rename to ServerPlane. Both still work until ServerPlane 2.0.0, and a new name
wins over its old one. An existing `docker/.env` needs no change:
`docker/serverplane` translates the old names, and `docker-compose.yml` accepts
them too, so a bare `docker compose` does not fall back to the default host name.

`preseed.pl` here is tracked and needs no editing:
it reads its values from the environment. It differs from a production preseed
in ways a container forces or a development box wants: services listen on
`0.0.0.0` because Docker assigns the address; bind9 is installed but is not made
the local resolver, since Docker owns `/etc/resolv.conf`; SSL is off, because a
self-signed certificate on `localhost:8880` only adds a click-through; and the
optional package sets (AWStats, webmail, rootkit scanners) default to off
because they add minutes to an install you will re-run. The header of the file
explains each choice.

## A development server from before the rename

Up to version 1.6 the paths, services and settings in the container had i-MSCP's <!-- old name -->
names. Such a server cannot be upgraded in place, and a new container would take
its place, so `docker/serverplane` stops when it finds one that belongs to this
checkout, whether it runs or not. It names the server and prints the commands that
replace it, but runs none of them itself. Until you do, run
`docker/serverplane` from a checkout of the old version to go on using it.

A `docker/.env` from that time still works for the new server. If it sets the
project or host name, the new server keeps those.

## Ports

The container's ports are published on the host, remapped where the real port is
privileged or likely to be taken:

| Service | In the container | On the host (default) |
|---|---|---|
| Control panel | the same as on the host | `PANEL_HTTP_PORT` 8880 / `PANEL_HTTPS_PORT` 8443 |
| Client web sites | 80 / 443 | `HTTP_PORT` 8080 / `HTTPS_PORT` 8444 |
| FTP | 21 | `FTP_PORT` 2121 |
| FTP passive | the same as on the host | `FTP_PASSIVE_PORTS` 32768-32777 |
| SMTP / submission | 25 / 587 | `SMTP_PORT` 2525 / `SUBMISSION_PORT` 5587 |
| IMAP / IMAPS | 143 / 993 | `IMAP_PORT` 1143 / `IMAPS_PORT` 9993 |
| POP3 / POP3S | 110 / 995 | `POP3_PORT` 1110 / `POP3S_PORT` 9995 |
| DNS | 53 | `DNS_PORT` 15353 |

Two kinds of port are not remapped, so host and container use the same number.
The FTP passive range cannot be: proftpd tells the client which port to connect
to. The panel's ports are what the installer configures nginx with, and the
panel builds its own URLs from them. Both are therefore fixed when ServerPlane is
installed: changing one in `.env` afterwards needs a re-install.

`init` picks every port, and a 10-port passive range, that is free on the host
and not already picked for another service, so a second stack (for a worktree,
say) comes up beside the first.

Client web sites are name-based, so reaching one through `HTTP_PORT` means
sending the right `Host:` header — either add the name to your `/etc/hosts`
pointing at `127.0.0.1`, or `curl -H 'Host: example.com' http://localhost:8080/`.
The control panel is the default vhost and answers to any name.

## Troubleshooting

**The install fails at "Your distribution is not up to date".** The installer
refuses to run when `apt-get dist-upgrade` still has work to do. `install-serverplane.sh`
upgrades first, so this means the upgrade itself failed — look above it in the
output.

**systemd never finishes booting.** Check `stat -fc %T /sys/fs/cgroup` says
`cgroup2fs`, then `docker/serverplane logs boot`.

**The panel returns `open_basedir restriction in effect`.** Run
`docker/serverplane link`; see the open_basedir note above.

**`up` or `link` ends with "the panel cannot start".** `gui/` runs from your
checkout, but `gui/vendor/` is what the last installation put there. After you
update the checkout across the rename to ServerPlane, or when Composer did not
finish, that autoloader does not know the panel's classes, and every page fails.
Run `docker/serverplane install`, which updates the PHP packages.

**A port is already in use.** `docker/serverplane init --force` re-probes and rewrites
the port block in `docker/.env`, keeping anything else you put there.

**A settings change did not take effect.** Ports, host name and the Debian
release are baked into the container, and `up` deliberately will not recreate an
installed one — that would throw the server away. `docker/serverplane up --recreate`
does it, and reinstalls from scratch. The plugin list is the exception: it is
applied by `docker/serverplane link` and needs no recreation.

**Several checkouts at once.** Each gets its own container, named after its
directory (`serverplane-<directory>`, or just `serverplane` for a directory of that
name), as long as each has run `docker/serverplane init` so their host ports do
not collide.
