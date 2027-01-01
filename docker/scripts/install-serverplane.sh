#!/bin/sh
# Install ServerPlane inside the running container, from the mounted checkout.
#
# How this differs from an installation on a server:
#
#   * The installer is run from /var/www/serverplane-git (the bind mount) rather than
#     from a copy, so it installs exactly the tree you are editing.
#   * The preseed file is docker/preseed.pl in that checkout, which reads its
#     values from the environment rather than needing to be edited.
#   * Afterwards the installed tree is linked back to the checkout by
#     link-dev-tree.sh, which is where the development part actually happens.
#     SERVERPLANE_LINK=no skips that, for the CI image.
#
# Called by `docker/serverplane install`. Expect 20-40 minutes on a first run: it is a
# full hosting stack coming down from the Debian and sury archives.

set -eu

. "$(dirname "$0")/env-names.sh"

GIT_ROOT="${SERVERPLANE_GIT_ROOT:-/var/www/serverplane-git}"
PRESEED="${SERVERPLANE_PRESEED:-$GIT_ROOT/docker/preseed.pl}"
HERE="$(dirname "$0")"

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8

log() { printf '\n\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\ninstall-serverplane: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "must run as root"
[ -f "$GIT_ROOT/serverplane-autoinstall" ] || die "$GIT_ROOT does not look like a ServerPlane checkout"
[ -f "$PRESEED" ] || die "preseed file $PRESEED not found"

log "waiting for systemd to finish booting"
i=0
while ! systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'; do
    i=$(( i + 1 ))
    [ "$i" -gt 60 ] && die "systemd did not finish booting; try 'docker/serverplane journal'"
    sleep 2
done

# DebianAdapter::preinstall runs `apt-get --simulate dist-upgrade` and aborts
# the whole install if anything is still pending, so the distribution has to be
# brought fully up to date first. The image did this at build time, but the
# archives will have moved on since.
log "bringing the distribution up to date"
apt-get update
apt-get --assume-yes dist-upgrade
apt-get --assume-yes install ca-certificates perl
dpkg --configure -a

# Not a fresh install: take the links down so the installer only ever sees real
# directories under /var/www/serverplane.
if [ -f /etc/serverplane/serverplane.conf ]; then
    log "removing development links before reinstalling"
    sh "$HERE/unlink-dev-tree.sh"
fi

log "running the ServerPlane installer"
# --noprompt with --preseed is what makes this unattended; --debug --verbose
# make the transcript worth keeping when something fails halfway through.
cd "$GIT_ROOT"
perl ./serverplane-autoinstall --debug --verbose --noprompt --preseed "$PRESEED" "$@"

# A CI image wants the opposite: a self-contained installation that can be
# committed and run with no checkout behind it, so it skips the link. See
# docker/ci/build-image.sh.
if [ "${SERVERPLANE_LINK:-yes}" = no ]; then
    log "leaving the installed tree self-contained (SERVERPLANE_LINK=no)"
else
    log "linking the installed tree back to the checkout"
    sh "$HERE/link-dev-tree.sh"
fi

log "ServerPlane installed"
