# Conventions

## Perl (engine/, autoinstaller/)

- 4-space indent, no tabs. POD `=item` block above each sub documenting `Param` and `Return`.
- A new `ServerPlane/*.pm` needs two `ServerPlane::Compat` lines and an `iMSCP/*.pm` file:
  `tools/rename-code-names.pl` writes them.
- `use ServerPlane::Boolean;` supplies `TRUE`/`FALSE`.
- **Two error idioms coexist — match the surrounding file.** Older: return int, `0` = success, and
  call `error()` from `ServerPlane::Debug` first. Newer: `eval { … }; if ( $@ ) { error( $@ ); return 1; }`.
- Never use raw filesystem builtins. Go through `ServerPlane::File`, `ServerPlane::Dir`,
  `ServerPlane::Rights::setRights`, `ServerPlane::Mount`. Their symlink and ownership behaviour is relied upon
  elsewhere (see `mem:engine/core`).
- Never call `systemctl`/`service` directly — use `ServerPlane::Service`, which picks the
  Systemd / SysVinit / Upstart provider for the running system.
- Run commands via `ServerPlane::Execute::execute` / `executeNoWait` so they are logged through `ServerPlane::Debug`.
- Extension points are events: `ServerPlane::EventManager` `trigger` / `register` / `registerOne`, named
  `beforeX` / `afterX`. Prefer adding an event over adding a branch.
- Config is `%::serverplaneConfig` (from `/etc/imscp/imscp.conf`); preseed/dialog answers are
  `%::questions` via `::setupGetQuestion` / `::setupSetQuestion`.

## PHP (gui/)

- PSR-4: `ServerPlane\` → `gui/src/`, `ServerPlane\Plugin\` → `gui/plugins/`.
- `gui/src/` is the OO code. `gui/include/*.php` are procedural function libraries pulled in by
  Composer's `files` autoload — that is why they are global functions, not a lapse.
- One script per page under `gui/public/{admin,reseller,client,shared}/`.

## Commit messages

`<area>: <lowercase sentence saying what the change does>` — describe the effect, not the edit:

    courier: three faults that break all mail authentication on Debian 12+
    bind: stop replacing the distribution's named.service, and repair one we did
    ServerPlane::File: never install a file through a symlink

Area is a component (`bind`, `postfix`, `courier`, `docker`, `CustomDNS`, `ServerPlane::File`) or a
distribution (`Debian 13 (Trixie):`).
