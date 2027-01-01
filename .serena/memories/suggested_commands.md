# Commands

## Install / reinstall — the project's real build step

    perl ./imscp-autoinstall --debug --verbose                              # interactive (dialog)
    perl ./imscp-autoinstall --debug --verbose --noprompt --preseed <file>  # unattended

Reconfigure an already-installed system:

    perl /var/www/imscp/engine/setup/imscp-reconfigure --debug --verbose [--reconfigure <item>]

`--reconfigure` takes an item name such as `local_server`, `primary_ip`, `hostnames`, `all`;
the accepted values appear in the `grep` lists inside each `dialogFor*` sub.

Logs land in `/var/log/imscp/imscp-autoinstall.log`.

## Daemon

    cd daemon && make clean imscp_daemon

Object files and the binary are gitignored; the installer builds in place, as root, so they end
up root-owned in a checkout.

## Dev environments

    docker/imscp <cmd>              # container dev server — see `mem:docker/core`
    cd Vagrant && vagrant up <box>  # VM alternative; boxes listed in Vagrant/README.md

## git / gh

- `origin` = saygoweb/serverplane, a standalone repo (not a fork). Its history starts at i-MSCP 1.6.0;
  earlier history and authorship are in saygoweb/imscp.
- Long-lived branch: `main`.
- Work branch prefixes in use: `feature/`, `fix/`, `chore/`, `pr/`, `migrate/`.
