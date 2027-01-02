#!/usr/bin/env bash
#
# Turn a server from before the rename into ServerPlane with this checkout's
# serverplane-migrate, in place, as an administrator would, and check it.
#
#   docker/ci/migrate-test.sh <image>
#
# <image> is a CI image with a version before 1.7.0.
#
# The installer compiles the daemon in the checkout, as root, so it leaves
# root-owned (git-ignored) files in daemon/.

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ $# -eq 1 ] || die "usage: docker/ci/migrate-test.sh <image>"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="$1"
CONTAINER="serverplane-migrate-$$"

cleanup() {
    rc=$?
    # Only for a container that exists: not when docker run itself failed
    if [ "$rc" -ne 0 ] && docker inspect "$CONTAINER" >/dev/null 2>&1; then
        ci_failed_units "$CONTAINER"
    fi
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    exit "$rc"
}
trap cleanup EXIT

ci_layout "$IMAGE"
[ "$CI_NAME" != serverplane ] || die "$IMAGE has ServerPlane already"
ci_boot "$CONTAINER" "$IMAGE" -v "$ROOT:/var/www/serverplane-git"

logs="$(mktemp -d)"
log "output goes to $logs"

# A server with waiting upgrades is refused
log "updating the distribution"
docker exec -e DEBIAN_FRONTEND=noninteractive "$CONTAINER" sh -c \
    'apt-get -q update && apt-get -qy -o Dpkg::Options::=--force-confold dist-upgrade' > "$logs/update.log" 2>&1 \
    || { tail -n 20 "$logs/update.log" >&2; die "the distribution can't be updated"; }

# In a container, a directory that comes from the image can't be renamed: the
# kernel answers EXDEV. A copy of it can. The list is that of the steps.
log "copying the directories out of the image's layers"
docker exec -i "$CONTAINER" bash -euo pipefail <<'EOT' || die "the directories can't be copied"
systemctl stop imscp_daemon imscp_panel # old name
directories="$(perl -I/var/www/serverplane-git/engine/PerlLib -I/var/www/serverplane-git/engine/PerlVendor \
    -MServerPlane::Migration -e 'print map { "$_->[0]\n" } ServerPlane::Migration->directories()')"
[ -n "$directories" ]
for dir in $directories; do
    [ -d "$dir" ] && [ ! -L "$dir" ] || continue
    cp -a "$dir" "$dir.copy"
    rm -r "$dir"
    mv -T "$dir.copy" "$dir"
done
systemctl start imscp_panel imscp_daemon # old name
EOT

# The shell stands in a directory that is renamed and then replaced
log "migrating"
gui=/var/www/imscp/gui # old name
docker exec -w "$gui" "$CONTAINER" /var/www/serverplane-git/serverplane-migrate --yes \
    > "$logs/migrate.log" 2>&1 || {
        tail -n 40 "$logs/migrate.log" >&2
        docker exec "$CONTAINER" grep -a 'ERROR\|FATAL' /var/backups/serverplane-migration/migrate.log | tail -n 10 >&2 || true
        die "the migration failed; see $logs/migrate.log"
    }

log "checking"
CI_NAME=serverplane
ci_check_server "$CONTAINER"

log "migrated"
