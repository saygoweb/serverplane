# Shared by the docker/ci scripts. Sourced, not run.

log() { printf '\n\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '%s: %s\n' "$(basename "$0")" "$*" >&2; exit 1; }

# ci_layout <image>
#
# Find out which names the server in an image was installed with, and set CI_NAME
# to "serverplane" or, for a version before 1.7.0, "imscp". Everything whose # old name
# place depends on it follows from that name:
#
#   /etc/$CI_NAME/$CI_NAME.conf     the configuration
#   /var/www/$CI_NAME               the installed tree
#   /var/www/$CI_NAME-plugins       where plugin checkouts are mounted
#   /var/www/$CI_NAME-git           where this checkout is mounted
#   /usr/local/lib/$CI_NAME-docker  docker/scripts
#   $CI_NAME.docker.local           the host name
#
# The published image has the old names until a release with the new ones has
# been built from main, and a plugin can pin an older image at any time. So the
# scripts ask the image. In a new one the old names are links to the new.
ci_layout() {
    # shellcheck disable=SC2016
    CI_NAME="$(docker run --rm --entrypoint sh "$1" -c '
        for name; do
            [ ! -e "/etc/$name/$name.conf" ] || { echo "$name"; exit; }
        done' sh serverplane imscp)" || die "cannot look into $1" # old name
    [ -n "$CI_NAME" ] || die "no server is installed in $1"
}

# ci_boot <container> <image> [docker run args...]
#
# Start a container of the CI image and wait for systemd to finish booting.
# Host name and domain are the ones the image was installed with: ServerPlane
# keys its configuration on the FQDN. Sets CI_NAME, unless ci_layout has.
ci_boot() {
    local container="$1" image="$2"
    shift 2

    [ -n "${CI_NAME:-}" ] || ci_layout "$image"
    log "booting $image"
    docker run -d --name "$container" \
        --privileged \
        --hostname "$CI_NAME" --domainname docker.local \
        --tmpfs /run:exec,mode=755 --tmpfs /run/lock:mode=1777 \
        "$@" \
        "$image" >/dev/null

    ci_wait_booted "$container"
}

# ci_wait_booted <container>: after a start or a restart
ci_wait_booted() {
    local waited=0
    until docker exec "$1" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'; do
        waited=$((waited + 2))
        [ "$waited" -lt 180 ] || die "systemd did not finish booting within 180s"
        sleep 2
    done
    log "booted in ${waited}s"
}

# ci_failed_units <container>: what systemd could not start, for a failed job.
ci_failed_units() {
    printf '\n--- failed units\n' >&2
    docker exec "$1" systemctl --failed --no-pager >&2 2>/dev/null || true
}

# ci_check_page <container> <path> <status>
#
# Die unless the panel answers the path, redirects followed, with that status.
# PHP answers a fatal error in the panel with a 200, so check the page too.
ci_check_page() {
    local container="$1" path="$2" status="$3" port answer
    port="$(docker exec "$container" \
        sed -n 's/^BASE_SERVER_VHOST_HTTP_PORT[[:space:]]*=[[:space:]]*//p' "/etc/$CI_NAME/$CI_NAME.conf")"
    answer="$(docker exec "$container" \
        curl -sS -L -w '\nstatus %{http_code}\n' "http://127.0.0.1:$port$path")" \
        || die "the panel does not answer $path"
    if [[ "$answer" != *"status $status" || "$answer" == *"Fatal error"* ]]; then
        printf '%s\n' "$answer" | tail -n 40 >&2
        die "the panel does not answer $path with a working page and status $status"
    fi
}

# ci_check_scripts <container>
#
# Die unless the scripts that cron and apt run succeed. Cron sends their output
# to a log file, so a failure goes unseen on a server.
ci_check_scripts() {
    local container="$1" script output
    for script in traffic/serverplane-srv-traff traffic/serverplane-vrl-traff quota/serverplane-dsk-quota \
        backup/serverplane-backup-all backup/serverplane-backup-serverplane tools/serverplane-disable-accounts \
        serverplane-rqst-mngr
    do
        output="$(docker exec "$container" perl "/var/www/serverplane/engine/$script" 2>&1)" || {
            printf '%s\n' "$output" | tail -n 40 >&2
            die "$script fails"
        }
    done
    docker exec "$container" perl /usr/local/sbin/serverplane-dpkg-post-invoke.pl >/dev/null \
        || die "the apt hook fails"
    log "scheduled scripts run"
}

# ci_check_server <container>
#
# Die unless the installed server works: the services, the database, the panel,
# and the i-MSCP names that plugins use. For a fresh install and for an upgrade. # old name
ci_check_server() {
    local container="$1" unit path file

    [ "$CI_NAME" = serverplane ] \
        || die "this server was installed before the rename; check it with that version's docker/ci"

    for unit in mariadb serverplane_panel serverplane_daemon nginx apache2; do
        docker exec "$container" systemctl is-active --quiet "$unit" \
            || die "$unit is not running"
    done
    log "services up"

    docker exec "$container" sh -c \
        'mysql --batch --skip-column-names -e "SELECT COUNT(*) FROM admin" "$(sed -n "s/^DATABASE_NAME[[:space:]]*=[[:space:]]*//p" /etc/serverplane/serverplane.conf)"' \
        >/dev/null || die "the ServerPlane database does not answer"
    log "database answers"

    docker exec "$container" sudo -u vu2000 php7.4 -r \
        'require "/var/www/serverplane/gui/include/serverplane-lib.php"; echo "panel bootstrapped\n";' \
        || die "the panel does not bootstrap"

    docker exec -i "$container" sudo -u vu2000 php7.4 \
        < "$(dirname "${BASH_SOURCE[0]}")/old-names.php" \
        || die "an old name that plugins use is missing"
    docker exec -i "$container" perl - \
        < "$(dirname "${BASH_SOURCE[0]}")/installed-old-names.pl" \
        || die "the old names on the server are not those of ServerPlane::InstalledNames"
    log "old names work, and only those that are meant to be there"

    ci_check_page "$container" / 200
    log "login page is served"

    # nginx passes every path that is not a file to public/plugins.php. When no
    # plugin has a route for it, the answer is the panel's 404 page.
    for path in /no-such-plugin-page /no-such-plugin-page.php; do
        ci_check_page "$container" "$path" 404
    done
    log "plugin pages are served"

    # Plugins' pages with a layout of their own load the script by its old name
    for path in imscp.js imscp.min.js; do # old name
        ci_check_page "$container" "/themes/default/assets/js/$path" 200
    done
    log "scripts are served by their old names"

    # The panel opens these server configuration files itself (SQL database and
    # user pages, mail pages, PHP editor) through the ServerPlane group; see #16.
    for file in mysql/mysql.data postfix/postfix.data php/php.data; do
        docker exec "$container" sudo -u vu2000 test -r "/etc/serverplane/$file" \
            || die "the panel cannot read /etc/serverplane/$file"
    done
    log "panel can read the server configuration files"

    ci_check_scripts "$container"
}
