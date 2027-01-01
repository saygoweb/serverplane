# Shared by the docker/ci scripts. Sourced, not run.

log() { printf '\n\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '%s: %s\n' "$(basename "$0")" "$*" >&2; exit 1; }

# ci_boot <container> <image> [docker run args...]
#
# Start a container of the CI image and wait for systemd to finish booting.
# Host name and domain are the ones the image was installed with: i-MSCP keys
# its configuration on the FQDN.
ci_boot() {
    local container="$1" image="$2"
    shift 2

    log "booting $image"
    docker run -d --name "$container" \
        --privileged \
        --hostname imscp --domainname docker.local \
        --tmpfs /run:exec,mode=755 --tmpfs /run/lock:mode=1777 \
        "$@" \
        "$image" >/dev/null

    local waited=0
    until docker exec "$container" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'; do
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
        sed -n 's/^BASE_SERVER_VHOST_HTTP_PORT[[:space:]]*=[[:space:]]*//p' /etc/imscp/imscp.conf)"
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
    for script in traffic/imscp-srv-traff traffic/imscp-vrl-traff quota/imscp-dsk-quota \
        backup/imscp-backup-all backup/imscp-backup-imscp tools/imscp-disable-accounts \
        imscp-rqst-mngr
    do
        output="$(docker exec "$container" perl "/var/www/imscp/engine/$script" 2>&1)" || {
            printf '%s\n' "$output" | tail -n 40 >&2
            die "$script fails"
        }
    done
    docker exec "$container" perl /usr/local/sbin/imscp-dpkg-post-invoke.pl >/dev/null \
        || die "the apt hook fails"
    log "scheduled scripts run"
}

# ci_check_server <container>
#
# Die unless the installed server works: the services, the database, the panel,
# and the i-MSCP names that plugins use. For a fresh install and for an upgrade.
ci_check_server() {
    local container="$1" unit path file

    for unit in mariadb imscp_panel imscp_daemon nginx apache2; do
        docker exec "$container" systemctl is-active --quiet "$unit" \
            || die "$unit is not running"
    done
    log "services up"

    docker exec "$container" sh -c \
        'mysql --batch --skip-column-names -e "SELECT COUNT(*) FROM admin" "$(sed -n "s/^DATABASE_NAME[[:space:]]*=[[:space:]]*//p" /etc/imscp/imscp.conf)"' \
        >/dev/null || die "the i-MSCP database does not answer"
    log "database answers"

    docker exec "$container" sudo -u vu2000 php7.4 -r \
        'require "/var/www/imscp/gui/include/serverplane-lib.php"; echo "panel bootstrapped\n";' \
        || die "the panel does not bootstrap"

    docker exec -i "$container" sudo -u vu2000 php7.4 \
        < "$(dirname "${BASH_SOURCE[0]}")/old-names.php" \
        || die "an i-MSCP name that plugins use is missing"
    log "old names work"

    ci_check_page "$container" / 200
    log "login page is served"

    # nginx passes every path that is not a file to public/plugins.php. When no
    # plugin has a route for it, the answer is the panel's 404 page.
    for path in /no-such-plugin-page /no-such-plugin-page.php; do
        ci_check_page "$container" "$path" 404
    done
    log "plugin pages are served"

    # Plugins' pages with a layout of their own load the script by its old name
    for path in imscp.js imscp.min.js; do
        ci_check_page "$container" "/themes/default/assets/js/$path" 200
    done
    log "scripts are served by their old names"

    # The panel opens these server configuration files itself (SQL database and
    # user pages, mail pages, PHP editor) through the i-MSCP group; see #16.
    for file in mysql/mysql.data postfix/postfix.data php/php.data; do
        docker exec "$container" sudo -u vu2000 test -r "/etc/imscp/$file" \
            || die "the panel cannot read /etc/imscp/$file"
    done
    log "panel can read the server configuration files"

    ci_check_scripts "$container"
}
