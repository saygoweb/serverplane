#!/usr/bin/env bash
#
# Upgrade an installed server to this checkout, in place, as an administrator
# would. A fresh install does not show what an upgrade breaks: the old Composer
# packages, for one, are still in vendor/ when Composer starts.
#
#   docker/ci/upgrade-test.sh [<image>] [<installer option>...]
#
# <image> is the CI image to upgrade (default: the published one). Installer
# options, such as --skip-composer-update, are for the upgrade itself.
#
# To start from a server that has the web tools, set OLD_CHECKOUT to a checkout
# of the version the image was built from; that version's installer adds them
# first.
#
# The installer compiles the daemon in the checkout, as root, so it leaves
# root-owned (git-ignored) files in daemon/.

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE=ghcr.io/saygoweb/serverplane-ci:trixie
case "${1:--}" in
    -*) ;;
    *) IMAGE="$1"; shift ;;
esac
CONTAINER="serverplane-upgrade-$$"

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

mounts=(-v "$ROOT:/var/www/imscp-git")
if [ -n "${OLD_CHECKOUT:-}" ]; then
    OLD_CHECKOUT="$(cd "$OLD_CHECKOUT" && pwd)"
    mounts+=(-v "$OLD_CHECKOUT:/var/www/imscp-old")
fi
ci_boot "$CONTAINER" "$IMAGE" "${mounts[@]}"

# Under both names: a version from before the rename reads only IMSCP_*
settings=()
for setting in LINK=no HOSTNAME=imscp.docker.local ADMIN_LOGIN=admin \
    ADMIN_PASSWORD=imscp1234 ADMIN_EMAIL=admin@example.com DATABASE_PASSWORD=imscp1234 \
    PANEL_HTTP_PORT=8880 PANEL_HTTPS_PORT=8443 SQL_ADMIN_TOOL_PACKAGES=PhpMyAdmin \
    WEB_MAIL_CLIENT_PACKAGES=Roundcube,RainLoop WEB_FTP_CLIENT_PACKAGES=MonstaFTP
do
    settings+=(-e "IMSCP_$setting" -e "SERVERPLANE_$setting") # old name
done

# install_from <checkout in the container> <log file> [<installer option>...]
install_from() {
    local checkout="$1" logfile="$2"
    shift 2
    # install-imscp.sh is the one name both versions have
    docker exec "${settings[@]}" \
        -e IMSCP_GIT_ROOT="$checkout" -e SERVERPLANE_GIT_ROOT="$checkout" "$CONTAINER" \
        sh "$checkout/docker/scripts/install-imscp.sh" "$@" > "$logfile" 2>&1 \
        || {
            { grep -a 'ERROR' "$logfile" | tail -n 5; tail -n 20 "$logfile"; } >&2
            die "the installer failed; see $logfile"
        }
}

# The web tools as the packages install them under the panel
check_tools() {
    local path
    for path in /phpmyadmin/ /monstaftp/ /roundcube/ /rainloop/; do
        ci_check_page "$CONTAINER" "$path" 200
    done
    log "web tools are served"
}

logs="$(mktemp -d)"
log "installer output goes to $logs"
if [ -n "${OLD_CHECKOUT:-}" ]; then
    log "adding the web tools with the old version"
    install_from /var/www/imscp-old "$logs/old.log"
    check_tools
fi

log "upgrading"
install_from /var/www/imscp-git "$logs/new.log" "$@"

log "checking"
ci_check_server "$CONTAINER"
check_tools

# Each prints what it finds, so that a command that fails is not taken for
# nothing found.
left="$(docker exec "$CONTAINER" perl -MFile::Find -e '
    my ( $dir, $seen ) = ( shift, 0 );
    find( sub {
        return unless /\.pm$/;
        $seen++;
        open my $fh, "<", $_ or die "$File::Find::name: $!";
        print "$File::Find::name\n" if grep /^package iMSCP/, <$fh>;
    }, $dir );
    die "no modules in $dir\n" unless $seen;
' /var/www/imscp/engine/PerlLib)" || die "cannot read the installed modules"
[ -z "$left" ] || die "modules of the old version are still installed: $left"

left="$(docker exec "$CONTAINER" sh -c '
    cd /var/www/imscp/gui/vendor/serverplane && cd ../imscp || exit 1
    for dir in composer-installers monsta-ftp phpmyadmin; do
        [ ! -e "$dir" ] || echo "$dir"
    done')" || die "cannot read the installed Composer packages"
[ -z "$left" ] || die "Composer packages of the old version are still installed:" $left

log "upgraded"
