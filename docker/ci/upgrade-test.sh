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
# A server from before the rename to ServerPlane has to be migrated, not
# upgraded. Given an image of one, this checks that the installer refuses to run
# and leaves the server as it was.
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

mounts=(-v "$ROOT:/var/www/serverplane-git")
if [ -n "${OLD_CHECKOUT:-}" ]; then
    OLD_CHECKOUT="$(cd "$OLD_CHECKOUT" && pwd)"
    mounts+=(-v "$OLD_CHECKOUT:/var/www/old-checkout")
fi
ci_boot "$CONTAINER" "$IMAGE" "${mounts[@]}"

# Under both names: a version from before the rename reads only IMSCP_* # old name
settings=()
for setting in LINK=no HOSTNAME="$CI_NAME.docker.local" ADMIN_LOGIN=admin \
    ADMIN_PASSWORD=serverplane1234 ADMIN_EMAIL=admin@example.com DATABASE_PASSWORD=serverplane1234 \
    PANEL_HTTP_PORT=8880 PANEL_HTTPS_PORT=8443 SQL_ADMIN_TOOL_PACKAGES=PhpMyAdmin \
    WEB_MAIL_CLIENT_PACKAGES=Roundcube,RainLoop WEB_FTP_CLIENT_PACKAGES=MonstaFTP
do
    settings+=(-e "IMSCP_$setting" -e "SERVERPLANE_$setting") # old name
done

# The name of the script that both versions have
INSTALL=install-imscp.sh # old name

# install_from <checkout in the container> <log file> [<installer option>...]
install_from() {
    local checkout="$1" logfile="$2"
    shift 2
    local root=(-e "IMSCP_GIT_ROOT=$checkout" -e "SERVERPLANE_GIT_ROOT=$checkout") # old name
    docker exec "${settings[@]}" "${root[@]}" \
        "$CONTAINER" sh "$checkout/docker/scripts/$INSTALL" "$@" > "$logfile" 2>&1 \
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
    install_from /var/www/old-checkout "$logs/old.log"
    check_tools
fi

# What a refused installation must not change: the packages, the services, the
# files of the system and of the panel, and what has the new name anywhere.
snapshot() {
    docker exec -i "$CONTAINER" bash -euo pipefail <<'EOT'
echo '== packages'
dpkg-query -W -f '${Package} ${Version} ${db:Status-Abbrev}\n'
echo '== services'
systemctl list-unit-files --type=service --no-legend --plain
systemctl list-units --type=service --state=running --no-legend --plain
echo '== files'
find /etc /usr/local /var/www/imscp -printf '%y %m %U:%G %p %l\n' | sort # old name
find /etc /usr/local /var/www/imscp -type f -print0 | sort -z | xargs -0 sha256sum # old name
echo '== the new name'
find / -xdev -path /proc -prune -o -name '*serverplane*' -print | sort
EOT
}

if [ "$CI_NAME" != serverplane ]; then
    log "a server from before the rename: the installer must refuse it"
    snapshot > "$logs/before" || die "cannot record the state of the server"
    [ "$(grep -c . "$logs/before")" -gt 1000 ] || die "the recorded state of the server is not complete"

    # The installer itself: install-serverplane.sh updates the packages first
    rc=0
    docker exec -w /var/www/serverplane-git "$CONTAINER" perl ./serverplane-autoinstall \
        --debug --verbose --noprompt --preseed docker/preseed.pl "$@" > "$logs/new.log" 2>&1 || rc=$?
    cat "$logs/new.log"
    [ "$rc" -eq 1 ] || die "the installer exited with status $rc, not 1"
    message='This server runs i-MSCP. Run /var/www/serverplane-git/serverplane-migrate to move it' # old name
    grep -qF "$message" "$logs/new.log" || die "the installer does not say why it refuses"

    snapshot > "$logs/after" || die "cannot record the state of the server"
    diff "$logs/before" "$logs/after" >&2 || die "the refused installation changed the server"
    log "refused, and nothing changed ($(grep -c . "$logs/before") lines of state compared)"
    exit 0
fi

log "upgrading"
install_from /var/www/serverplane-git "$logs/new.log" "$@"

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
        print "$File::Find::name\n" if grep /^package iMSCP/, <$fh>; # old name
    }, $dir );
    die "no modules in $dir\n" unless $seen;
' /var/www/serverplane/engine/PerlLib)" || die "cannot read the installed modules"
[ -z "$left" ] || die "modules of the old version are still installed: $left"

left="$(docker exec "$CONTAINER" sh -c '
    cd /var/www/serverplane/gui/vendor/serverplane && cd ../imscp || exit 1 # old name
    for dir in composer-installers monsta-ftp phpmyadmin; do
        [ ! -e "$dir" ] || echo "$dir"
    done')" || die "cannot read the installed Composer packages"
[ -z "$left" ] || die "Composer packages of the old version are still installed:" $left

# Composer patches a package that is there already only by installing it again,
# and not at all when it is not to run
if [[ " $* " != *" --skip-composer-update "* ]]; then
    docker exec "$CONTAINER" grep -qF 'rainloop/001-delete-mail.patch' \
        /var/www/serverplane/gui/vendor/composer/installed.json || die "RainLoop has not been patched"
fi

log "upgraded"
