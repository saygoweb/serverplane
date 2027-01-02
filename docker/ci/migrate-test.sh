#!/usr/bin/env bash
#
# Turn a server from before the rename into ServerPlane with this checkout's
# serverplane-migrate, in place, as an administrator would, and check it. First
# something goes wrong, which the verification has to find, and it goes back.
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

log "making a customer"
docker exec -i "$CONTAINER" bash -euo pipefail <<'EOT' || die "the customer can't be made"
mysql "$(sed -n 's/^DATABASE_NAME *= *//p' /etc/imscp/imscp.conf)" <<'SQL' # old name
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('ci-reseller', '', 'reseller', 1, 'r@ci.test', UNIX_TIMESTAMP(), 'ok');
SET @reseller = LAST_INSERT_ID();
INSERT INTO reseller_props (reseller_id, reseller_ips) VALUES (@reseller, '1;');
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('ci.test', '', 'user', @reseller, 'c@ci.test', UNIX_TIMESTAMP(), 'toadd');
SET @customer = LAST_INSERT_ID();
INSERT INTO domain (domain_name, domain_admin_id, domain_created, domain_status, domain_ip_id, domain_php, domain_cgi)
    VALUES ('ci.test', @customer, UNIX_TIMESTAMP(), 'toadd', 1, 'yes', 'no');
SET @domain = LAST_INSERT_ID();
INSERT INTO php_ini (admin_id, domain_id, domain_type) VALUES (@customer, @domain, 'dmn');
INSERT INTO mail_users (mail_acc, mail_pass, mail_forward, domain_id, mail_type, sub_id, status, po_active, quota, mail_addr)
    VALUES ('box', '', '_no_', @domain, 'normal_mail', 0, 'toadd', 'yes', 0, 'box@ci.test');
SQL
perl /var/www/imscp/engine/imscp-rqst-mngr # old name
echo '<?php echo "customer on PHP ", PHP_MAJOR_VERSION;' > /var/www/virtual/ci.test/htdocs/index.php
EOT

# check_customer <subject>: the site, and that new mail is delivered
check_customer() {
    docker exec -i "$CONTAINER" bash -euo pipefail -s "$1" <<'EOT' || die "the customer's site or mail doesn't work"
curl -sSf --max-time 20 -H 'Host: ci.test' "http://$(hostname -I | cut -d' ' -f1)/index.php" | grep '^customer on PHP'
printf 'Subject: %s\n\nx\n' "$1" | sendmail -f '<>' box@ci.test
for _ in $(seq 30); do
    ! grep -rqsx "Subject: $1" /var/mail/virtual/ci.test/box/new || exit 0
    sleep 1
done
echo "no mail" >&2
exit 1
EOT
    log "the customer's site and mail work ($1)"
}

# panel_for_others <status>: what somebody gets who isn't on the server itself
panel_for_others() {
    local status
    status="$(docker exec "$CONTAINER" sh -c \
        'curl -sS -o /dev/null -w "%{http_code}" "http://$(hostname -I | cut -d" " -f1):8880/"')"
    [ "$status" = "$1" ] || die "the panel answers others with $status instead of $1"
}

# migrate <log> <option>...
# The shell stands in a directory that is renamed and then replaced
migrate() {
    local output="$logs/$1"
    shift
    docker exec -w /var/www/imscp/gui "$CONTAINER" /var/www/serverplane-git/serverplane-migrate "$@" > "$output" 2>&1 # old name
}
failed() {
    tail -n 40 "$logs/$1" >&2
    docker exec "$CONTAINER" grep -a 'ERROR\|FATAL' /var/backups/serverplane-migration/migrate.log | tail -n 10 >&2 || true
    die "$2; see $logs/$1"
}

check_customer before

log "migrating, with an account too many at the end"
docker exec -i "$CONTAINER" sh -c 'cat > /etc/imscp/listeners.d/99_ci.pl' <<'EOT' # old name
package Listener::Ci;
use strict;
use warnings;
use iMSCP::Database; # old name
use iMSCP::EventManager; # old name
iMSCP::EventManager->getInstance()->register( 'afterInstall', sub { # old name
    my $db = iMSCP::Database->factory(); # old name
    $db->useDatabase( ::setupGetQuestion( 'DATABASE_NAME' ));
    $db->getRawDb()->do(
        "INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, admin_status) VALUES ('ci-extra', '', 'admin', 0, 'ok')"
    );
    0;
} );
1;
EOT
! migrate broken.log --yes || failed broken.log "the verification has found nothing"
grep -q '^ - The number of accounts is' "$logs/broken.log" || failed broken.log "the migration failed for another reason"
panel_for_others 403
log "found, and the panel is closed"

log "going back"
migrate rollback.log --rollback || failed rollback.log "going back failed"
docker exec "$CONTAINER" sh -ec '
    rm /etc/imscp/listeners.d/99_ci.pl # old name
    for unit in imscp_panel imscp_daemon imscp_traffic apache2 nginx; do systemctl is-active --quiet "$unit"; done # old name
    perl /var/www/imscp/engine/imscp-rqst-mngr' || die "the old version doesn't work any more" # old name
panel_for_others 200
check_customer back

log "migrating"
migrate migrate.log --yes || failed migrate.log "the migration failed"
panel_for_others 200
check_customer after
! migrate refused.log --rollback || die "going back is possible after the verification"

log "checking"
CI_NAME=serverplane
ci_check_server "$CONTAINER"

log "migrated"
