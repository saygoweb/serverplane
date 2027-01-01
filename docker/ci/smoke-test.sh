#!/usr/bin/env bash
#
# Check that a CI image stands on its own: boot it with no checkout mounted and
# make sure the services, the database and the panel's bootstrap all answer.
#
#   docker/ci/smoke-test.sh <image:tag>

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

[ "$#" -eq 1 ] || die "usage: smoke-test.sh <image:tag>"
CONTAINER="imscp-ci-smoke-$$"

cleanup() {
    rc=$?
    [ "$rc" -eq 0 ] || ci_failed_units "$CONTAINER"
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    exit "$rc"
}
trap cleanup EXIT

ci_boot "$CONTAINER" "$1"

for unit in mariadb imscp_panel imscp_daemon nginx apache2; do
    docker exec "$CONTAINER" systemctl is-active --quiet "$unit" \
        || die "$unit is not running"
done
log "services up"

docker exec "$CONTAINER" sh -c \
    'mysql --batch --skip-column-names -e "SELECT COUNT(*) FROM admin" "$(sed -n "s/^DATABASE_NAME[[:space:]]*=[[:space:]]*//p" /etc/imscp/imscp.conf)"' \
    >/dev/null || die "the i-MSCP database does not answer"
log "database answers"

docker exec "$CONTAINER" sudo -u vu2000 php7.4 -r \
    'require "/var/www/imscp/gui/include/serverplane-lib.php"; echo "panel bootstrapped\n";' \
    || die "the panel does not bootstrap"

docker exec -i "$CONTAINER" sudo -u vu2000 php7.4 < "$(dirname "$0")/old-names.php" \
    || die "an i-MSCP name that plugins use is missing"
log "old names work"

# nginx passes every path that is not a file to public/plugins.php. When no
# plugin has a route for it, the answer is the panel's 404 page. PHP answers a
# fatal error in that file with a 200, so check the page too.
port=$(docker exec "$CONTAINER" \
    sed -n 's/^BASE_SERVER_VHOST_HTTP_PORT[[:space:]]*=[[:space:]]*//p' /etc/imscp/imscp.conf)
for path in /no-such-plugin-page /no-such-plugin-page.php; do
    answer=$(docker exec "$CONTAINER" \
        curl -sS -w '\nstatus %{http_code}\n' "http://127.0.0.1:$port$path") \
        || die "the panel does not answer $path"
    if [[ "$answer" != *"status 404" || "$answer" == *"Fatal error"* ]]; then
        printf '%s\n' "$answer" >&2
        die "plugins.php does not answer $path with the panel's 404 page"
    fi
done
log "plugin pages are served"

# The panel opens these server configuration files itself (SQL database and
# user pages, mail pages, PHP editor) through the i-MSCP group; see #16.
for file in mysql/mysql.data postfix/postfix.data php/php.data; do
    docker exec "$CONTAINER" sudo -u vu2000 test -r "/etc/imscp/$file" \
        || die "the panel cannot read /etc/imscp/$file"
done
log "panel can read the server configuration files"
