#!/usr/bin/env bash
#
# Turn a server from before the rename into ServerPlane with this checkout's
# serverplane-migrate, in place, as an administrator would, and compare what its
# customers have before and after.
#
#   docker/ci/migrate-test.sh [--scenario <name>]... <image>
#
# <image> has a version from 1.6.0 to 1.6.9 and is made by build-old-image.sh.
# The scenarios, each on a server of its own:
#
#   migrate        migrate. The default
#   rollback       stop after each step in turn and go back; the last time because
#                  the verification has found something
#   resume         stop after each step in turn and continue
#   kill-resume    SIGKILL in each step, more than once, and at three points of
#                  the installer, and continue
#   kill-rollback  the same, and go back; going back is killed too
#   all            all of these
#
# The customers are made once, by migrate-fixture.sh, in an image that the
# servers of all scenarios start from. migrate-compare.sh records and compares.
# After "migrate" and "rollback", plant.sh spoils the server, and the comparison
# has to find each thing that it did.
#
# Exit status: 0 passed, 1 failed, 2 wrong use, and 3 if packages or plugins
# could not be fetched, which says nothing about the migration.

set -euo pipefail

# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCENARIOS="migrate rollback resume kill-resume kill-rollback"
# The checkout in the server, and what is run from it
CHECKOUT=/var/www/serverplane-git
COMMAND="$CHECKOUT/serverplane-migrate"
COMPARE="$CHECKOUT/docker/ci/migrate-compare.sh"
STATE=/var/backups/serverplane-migration
# Made when everything has been compared
NEW_CUSTOMER=new.test

usage() {
    sed -n 's/^# *\(docker\/ci\/migrate-test.sh .*\)/usage: \1/p' "${BASH_SOURCE[0]}" >&2
    echo "scenarios: $SCENARIOS all" >&2
    exit 2
}

wanted=()
IMAGE=
while [ $# -gt 0 ]; do
    case "$1" in
        --scenario)
            [ $# -gt 1 ] || usage
            case " $SCENARIOS " in
                *" $2 "*) wanted+=("$2") ;;
                *) [ "$2" = all ] || usage; read -ra wanted <<< "$SCENARIOS" ;;
            esac
            shift 2
            ;;
        -*) usage ;;
        *) [ -z "$IMAGE" ] || usage; IMAGE="$1"; shift ;;
    esac
done
[ -n "$IMAGE" ] || usage
[ ${#wanted[@]} -gt 0 ] || wanted=(migrate)

RUN="serverplane-migrate-$$"
PREPARED="$RUN:prepared"
CONTAINER=
LOGS="$(mktemp -d)"

cleanup() {
    rc=$?
    if [ -n "$CONTAINER" ]; then
        # Only for a container that exists: not when docker run itself failed
        if [ "$rc" -ne 0 ] && docker inspect "$CONTAINER" >/dev/null 2>&1; then
            ci_failed_units "$CONTAINER"
            docker cp -q "$CONTAINER:$STATE/migrate.log" "$LOGS/migrate.log" 2>/dev/null || true
        fi
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    fi
    docker image rm -f "$PREPARED" >/dev/null 2>&1 || true
    exit "$rc"
}
trap cleanup EXIT

# --- servers

# inside <command>...: run it in the server
inside() { docker exec "$CONTAINER" "$@"; }

# unfetched <file>...: whether a log says that something could not be fetched
unfetched() {
    # Of apt, Composer, Git and wget
    grep -qaE 'Failed to fetch|Temporary failure resolving|Hash Sum mismatch|File has unexpected size|curl error [0-9]+ while downloading|The "https?:[^"]*" file could not be (fully )?(down)?loaded|unable to access .https?:|unable to resolve host address' "$@"
}

# failed <log> <message>: end, with what the log has to say
failed() {
    local log="$LOGS/$1"
    tail -n 40 "$log" >&2
    if docker cp -q "$CONTAINER:$STATE/migrate.log" "$LOGS/migrate.log" 2>/dev/null; then
        echo "--- errors in migrate.log" >&2
        grep -a 'ERROR\|FATAL' "$LOGS/migrate.log" | tail -n 10 >&2 || true
        log="$log $LOGS/migrate.log"
    fi
    # shellcheck disable=SC2086
    if unfetched $log; then
        printf '%s: PACKAGES: something could not be fetched, so this says nothing about the migration: %s. See %s\n' \
            "$(basename "$0")" "$2" "$LOGS" >&2
        exit 3
    fi
    die "$2. See $LOGS/$1"
}

# prepare: an image of the old server with its customers and this checkout
prepare() {
    CONTAINER="$RUN-prepare"
    # BIND of the server knows the customers' names. Postfix asks it
    ci_boot "$CONTAINER" "$IMAGE" --dns 127.0.0.1 --dns 8.8.8.8

    log "copying the checkout"
    inside mkdir "$CHECKOUT"
    git -C "$ROOT" ls-files -z --cached --others --exclude-standard \
        | tar -C "$ROOT" --null -T - --owner=0 --group=0 -c | docker exec -i "$CONTAINER" tar -C "$CHECKOUT" -x

    # A server with waiting upgrades is refused. And no upgrade by itself later
    log "updating the distribution"
    docker exec -e DEBIAN_FRONTEND=noninteractive "$CONTAINER" sh -c '
        systemctl mask --now apt-daily.timer apt-daily-upgrade.timer
        apt-get -q -o Acquire::Retries=3 update -o APT::Update::Error-Mode=any \
            && apt-get -qy -o Acquire::Retries=3 -o Dpkg::Options::=--force-confold dist-upgrade' > "$LOGS/update.log" 2>&1 \
        || failed update.log "the distribution can't be updated"

    log "making the customers"
    inside "$CHECKOUT/docker/ci/migrate-fixture.sh" > "$LOGS/fixture.log" 2>&1 \
        || failed fixture.log "the customers can't be made"

    docker stop -t 120 "$CONTAINER" >/dev/null
    docker commit "$CONTAINER" "$PREPARED" >/dev/null
    docker rm "$CONTAINER" >/dev/null
    CONTAINER=
}

# server <scenario>: start one from the prepared image, and record it
server() {
    CONTAINER="$RUN-$1"
    CI_NAME=imscp # old name
    ci_boot "$CONTAINER" "$PREPARED" --dns 127.0.0.1 --dns 8.8.8.8

    # In a container, a directory that comes from the image can't be renamed: the
    # kernel answers EXDEV. A copy of it can. The list is that of the steps.
    docker exec -i "$CONTAINER" bash -euo pipefail <<'EOS' || die "the server's directories can't be prepared"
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
# The engine protects customers' directories with an attribute that images lose
perl -I/var/www/serverplane-git/engine/PerlLib -I/var/www/serverplane-git/engine/PerlVendor \
    -MServerPlane::Ext2Attributes=setImmutable -ne 'BEGIN { $::serverplaneConfig{"USER_WEB_DIR"} = "/var/www/virtual" } chomp; setImmutable( $_ )' \
    /root/immutable
EOS
    record before
    inside "$COMPARE" check /root/before > "$LOGS/check.log" 2>&1 || failed check.log "the old server isn't as the customers were made"
}

STEPS=()
steps() {
    local names
    names="$(inside perl "-I$CHECKOUT/engine/PerlLib" "-I$CHECKOUT/engine/PerlVendor" -MServerPlane::Migration \
        -e 'print map { $_->name() . "\n" } ServerPlane::Migration->steps()')"
    mapfile -t STEPS <<< "$names"
    [ "${#STEPS[@]}" -gt 2 ] && [ "${STEPS[-1]}" = Installer ] || die "the migration has other steps than this test knows: ${STEPS[*]}"
}

# --- running the command

OUTPUT=
STATUS=0
# run <log> <argument for StopAt.pm, or -> <option>...: sets OUTPUT and STATUS
run() {
    local stop=()
    OUTPUT="$1.log"
    [ "$2" = - ] || stop=("-I$CHECKOUT/docker/ci/migrate" "-MStopAt=$2")
    shift 2
    STATUS=0
    inside perl "${stop[@]}" "$COMMAND" "$@" > "$LOGS/$OUTPUT" 2>&1 || STATUS=$?
}

MIGRATE=(--yes --allow-untested-plugins)

# again <log> <StopAt> <option>: run it as soon as nothing of a killed one is at work
again() {
    local _
    for _ in $(seq 90); do
        run "$@"
        grep -q 'is running, or what it started' "$LOGS/$OUTPUT" || return 0
        sleep 2
    done
    failed "$OUTPUT" "what a killed command had started doesn't end"
}

succeeded() { [ "$STATUS" -eq 0 ] || failed "$OUTPUT" "$1"; }

# went_on_back <message>: as succeeded, after going back was killed. The files of a
# step are half undone then, and if nginx can't read its own, the command only
# warns that it can't be sure that the panel is closed
went_on_back() {
    if [ "$STATUS" -eq 1 ] && grep -q '^The server runs .* again, and the panel is open' "$LOGS/$OUTPUT" \
        && ! grep -qP '^WARNING: (?!The panel may be open to others.* nginx finds faults)' "$LOGS/$OUTPUT"
    then
        log "it went back, and warned that nginx had faults in its configuration meanwhile"
    else
        succeeded "$1"
    fi
}

# journal <entry>: whether it is the last one
journal() { [ "$(inside tail -n 1 "$STATE/journal" | cut -d' ' -f2-)" = "$1" ]; }

# stopped_after <step>
stopped_after() {
    [ "$STATUS" -eq 1 ] && journal "done $1" && grep -q '^Ended because of the interruption' "$LOGS/$OUTPUT" \
        || failed "$OUTPUT" "the migration didn't stop after the step $1"
}

killed() { [ "$STATUS" -eq 137 ] || failed "$OUTPUT" "$1 wasn't killed"; }

# kill_installer <point> <log> <option>...
#
# SIGKILL for the command and the installer
#   program  while the new program is put in the place of the old one
#   pools    when customers have no PHP pool: their sites are down
#   late     when nearly everything is done
kill_installer() {
    local point="$1"
    OUTPUT="$2.log"
    shift 2
    # The command isn't among the arguments, where pkill would find it
    docker exec -i -e COMMAND="$COMMAND" "$CONTAINER" bash -euo pipefail -s "$point" "$@" > "$LOGS/$OUTPUT" 2>&1 <<'EOS' \
        || failed "$OUTPUT" "the installer wasn't killed at the point \"$point\""
point="$1"
shift
touch /run/before
"$COMMAND" "$@" &
pid=$!
now() {
    # The entry may be that of a killed installer. None of its processes is left
    grep -q ' started Installer$' <(tail -n 1 /var/backups/serverplane-migration/journal 2> /dev/null) || return 1
    pgrep -x serverplane-aut > /dev/null || return 1
    case "$point" in
        program) [ -e /var/www/serverplane ] && [ ! -e /var/www/serverplane/gui/plugins ] ;;
        pools) ! ls /etc/php/*/fpm/pool.d/one.test.conf > /dev/null 2>&1 ;;
        late) [ -s /etc/cron.d/serverplane ] && [ /etc/cron.d/serverplane -nt /run/before ] && sleep 2 ;;
    esac
}
until now; do
    kill -0 "$pid" 2> /dev/null || { echo "it ended before that"; exit 1; }
    sleep 0.03
done
pkill -KILL -f 'serverplane-(migrate|autoinstall)'
status=0
wait "$pid" || status=$?
echo "status $status"
[ "$status" -eq 137 ]
EOS
}

# --- looking at the server

record() { inside "$COMPARE" record "/root/$1" > "$LOGS/record-$1.log" 2>&1 || failed "record-$1.log" "the server can't be recorded"; }

# same migrated|back <name>: record the server and compare it with "before"
same() {
    record "$2"
    inside "$COMPARE" compare "$1" /root/before "/root/$2" > "$LOGS/$2.differences" \
        || { cat "$LOGS/$2.differences" >&2; die "the server isn't as it was ($2). See $LOGS/$2.differences"; }
    log "all is there ($2)"
}

# planted migrated|back: does the comparison see what is missing?
planted() {
    local name expression lost=0 count=0
    inside "$CHECKOUT/docker/ci/migrate/plant.sh" "$1" /root/planted > "$LOGS/plant.log" 2>&1 \
        || failed plant.log "the differences can't be planted"
    record spoiled
    ! inside "$COMPARE" compare "$1" /root/before /root/spoiled > "$LOGS/spoiled.differences" \
        || die "the comparison finds nothing in a server that was spoiled"
    while IFS=$'\t' read -r name expression; do
        count=$((count + 1))
        grep -qE -- "$expression" "$LOGS/spoiled.differences" || { echo "not found: $name ($expression)" >&2; lost=1; }
    done < <(inside cat /root/planted)
    [ "$count" -gt 0 ] && [ "$lost" -eq 0 ] || die "the comparison misses what was planted. See $LOGS/spoiled.differences"
    log "the comparison finds all $count differences that were planted"
}

# panel_for_others <status>: what somebody gets who isn't on the server itself
panel_for_others() {
    local status
    # shellcheck disable=SC2016
    status="$(inside sh -c 'curl -sS -o /dev/null -w "%{http_code}" "http://$(hostname -I | cut -d" " -f1):8880/"')"
    [ "$status" = "$1" ] || die "the panel answers others with $status instead of $1"
}

# customers_served: sites and mail work, also while the panel is closed
customers_served() {
    docker exec -i "$CONTAINER" bash -euo pipefail <<'EOS' || die "a customer's site or mail doesn't work"
address="$(hostname -I | cut -d' ' -f1)"
for site in one.test/index.php sub.one.test/ two.test/; do
    curl -sSf --max-time 20 -o /dev/null --connect-to "::$address:" "http://$site"
done
subject="served $RANDOM$RANDOM"
printf 'Subject: %s\n\nx\n' "$subject" | sendmail -f '<>' box@one.test
for _ in $(seq 30); do
    file="$(grep -rlsx "Subject: $subject" /var/mail/virtual/one.test/box/new || true)"
    # The records have no mail of this test
    [ -z "$file" ] || { rm "$file"; exit 0; }
    sleep 1
done
echo "no mail" >&2
exit 1
EOS
}

# new_customer: the engine, old or new, can still make one
new_customer() {
    docker exec -i "$CONTAINER" bash -euo pipefail -s "$CI_NAME" "$NEW_CUSTOMER" <<'EOS' || die "the engine can't make a customer any more"
mysql "$(sed -n 's/^DATABASE_NAME *= *//p' "/etc/$1/$1.conf")" <<SQL
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    SELECT '$2', '', 'user', admin_id, 'c@$2', UNIX_TIMESTAMP(), 'toadd' FROM admin WHERE admin_name = 'res-one';
SET @customer = LAST_INSERT_ID();
INSERT INTO domain (domain_name, domain_admin_id, domain_created, domain_status, domain_ip_id, domain_php, domain_cgi)
    VALUES ('$2', @customer, UNIX_TIMESTAMP(), 'toadd', 1, 'yes', 'no');
SET @domain = LAST_INSERT_ID();
INSERT INTO php_ini (admin_id, domain_id, domain_type) VALUES (@customer, @domain, 'dmn');
INSERT INTO mail_users (mail_acc, mail_pass, mail_forward, domain_id, mail_type, sub_id, status, po_active, quota, mail_addr)
    VALUES ('box', '', '_no_', @domain, 'normal_mail', 0, 'toadd', 'yes', 0, 'box@$2');
SQL
perl "/var/www/$1/engine/$1-rqst-mngr"
echo '<?php echo "customer on PHP ", PHP_MAJOR_VERSION;' > "/var/www/virtual/$2/htdocs/index.php"
curl -sSf --max-time 20 -H "Host: $2" "http://$(hostname -I | cut -d' ' -f1)/index.php" | grep '^customer on PHP'
# One of its processes may have the old table of domains for one more message,
# which it then tries to send to another server
postfix reload 2> /dev/null
printf 'Subject: first\n\nx\n' | sendmail -f '<>' "box@$2"
for _ in $(seq 30); do
    ! grep -rqsx 'Subject: first' "/var/mail/virtual/$2/box/new" || exit 0
    sleep 1
done
echo "no mail" >&2
exit 1
EOS
    log "the engine makes a new customer, whose site and mail work"
}

migrated() {
    panel_for_others 200
    same migrated "$1"
    CI_NAME=serverplane
}

went_back() {
    panel_for_others 200
    same back "$1"
}

# --- scenarios

scenario_migrate() {
    run untested - --yes
    [ "$STATUS" -eq 1 ] && grep -q 'CiMigrate has not been tested' "$LOGS/$OUTPUT" && ! inside test -e "$STATE/journal" \
        || failed "$OUTPUT" "a plugin that nobody has tested isn't refused"
    log "migrating"
    # The shell stands in a directory that is renamed and then replaced
    local directory=/var/www/imscp/gui # old name
    OUTPUT=migrate.log
    docker exec -w "$directory" "$CONTAINER" "$COMMAND" "${MIGRATE[@]}" > "$LOGS/$OUTPUT" 2>&1 \
        || failed "$OUTPUT" "the migration failed"
    migrated after
    run refused - --rollback
    [ "$STATUS" -eq 1 ] && grep -q 'There is no way back' "$LOGS/$OUTPUT" || failed "$OUTPUT" "going back is possible after the verification"
    log "checking"
    ci_check_server "$CONTAINER"
    new_customer
    planted migrated
}

scenario_rollback() {
    local step
    for step in "${STEPS[@]:0:${#STEPS[@]}-1}"; do
        log "stopping after $step, and going back"
        run "stop-$step" "$step" "${MIGRATE[@]}"
        stopped_after "$step"
        panel_for_others 403
        customers_served
        run "back-$step" - --rollback
        succeeded "going back after $step failed"
        went_back "after-$step"
    done

    log "migrating, with a mailbox too few at the end"
    docker exec -i "$CONTAINER" sh -c 'cat > /root/spoil' <<'EOS'
mysql "$(sed -n 's/^DATABASE_NAME *= *//p' /etc/serverplane/serverplane.conf)" -e "DELETE FROM mail_users WHERE mail_addr = 'box@two.test'"
EOS
    run spoiled-end spoiled,/root/spoil "${MIGRATE[@]}"
    [ "$STATUS" -eq 1 ] && grep -q '^ - The number of mail accounts is' "$LOGS/$OUTPUT" && journal 'done Installer' \
        || failed "$OUTPUT" "the verification has not found the missing mailbox"
    [ "$(grep -c '^ - ' <(sed -n '/^The server is not/,$p' "$LOGS/$OUTPUT"))" -eq 1 ] || failed "$OUTPUT" "the verification has found something else too"
    panel_for_others 403
    customers_served
    run back-Installer - --rollback
    succeeded "going back after the installer failed"
    went_back after-Installer
    new_customer
    planted back
}

scenario_resume() {
    local step next=("${MIGRATE[@]}")
    for step in "${STEPS[@]}"; do
        log "stopping after $step"
        run "stop-$step" "$step" "${next[@]}"
        stopped_after "$step"
        panel_for_others 403
        customers_served
        next=(--resume)
    done
    log "continuing to the end"
    run end - --resume
    succeeded "continuing failed"
    migrated after
    new_customer
}

scenario_kill_resume() {
    local step number point kills next=("${MIGRATE[@]}")
    for step in "${STEPS[@]:0:${#STEPS[@]}-1}"; do
        number=1
        kills=0
        # Before the 1st change, then the 2nd, 4th and so on of what is left, until
        # the step has fewer
        while :; do
            again "kill-$step-$number" "$step,$number" "${next[@]}"
            [ "$STATUS" -eq 137 ] || break
            next=(--resume)
            kills=$((kills + 1))
            number=$((number * 2))
        done
        stopped_after "$step"
        next=(--resume)
        # Each step changes something. If this kills none, it tests nothing
        [ "$kills" -gt 0 ] || die "$step was not killed"
        log "killed $kills times in $step"
        customers_served
    done
    for point in program pools late; do
        log "killing the installer ($point)"
        nothing_runs
        kill_installer "$point" "kill-Installer-$point" --resume
        if [ "$point" = pools ]; then
            log "restarting the server"
            docker restart -t 60 "$CONTAINER" >/dev/null
            ci_wait_booted "$CONTAINER"
            customers_served
        fi
    done
    again end - --resume
    succeeded "continuing failed"
    migrated after
    new_customer
}

scenario_kill_rollback() {
    local step point changes undoing
    log "counting changes"
    run count count,/root/counts "${MIGRATE[@]}"
    stopped_after "${STEPS[-2]}"
    run count-back count,/root/counts --rollback
    succeeded "going back failed"

    for step in "${STEPS[@]:0:${#STEPS[@]}-1}"; do
        changes="$(inside sed -n "s/^$step //p" /root/counts)"
        undoing="$(inside sed -n "s/^-$step //p" /root/counts)"
        [ -n "$changes" ] || die "$step has no change that can be interrupted"
        log "killing $step before change $((changes / 2 + 1)) of $changes, and going back"
        run "kill-$step" "$step,$((changes / 2 + 1))" "${MIGRATE[@]}"
        killed "$step"
        customers_served
        # Early, as a step that was killed has less to undo than one that was done
        again "kill-back-$step" "-$step,$((undoing / 4 + 1))" --rollback
        # Of a backup that isn't complete there is nothing to undo
        if [ "$step" != Backup ]; then
            killed "undoing $step"
            log "killed while undoing it"
            again "back-$step" - --rollback
        fi
        went_on_back "going back from $step failed"
        went_back "after-$step"
    done

    for point in program pools late; do
        log "killing the installer ($point), and going back"
        nothing_runs
        kill_installer "$point" "kill-Installer-$point" "${MIGRATE[@]}"
        again "kill-back-Installer-$point" "-Installer,$([ "$point" = program ] && echo 2 || echo 5)" --rollback
        killed "going back from the installer"
        again "back-Installer-$point" - --rollback
        went_on_back "going back from the installer failed"
        went_back "after-Installer-$point"
    done
    new_customer
}

# nothing_runs: wait for what a killed command had started
nothing_runs() {
    local _
    for _ in $(seq 90); do
        inside pgrep -f 'serverplane-(migrate|autoinstall)' >/dev/null || return 0
        sleep 2
    done
    die "what a killed command had started doesn't end"
}

# --- main

ci_layout "$IMAGE"
[ "$CI_NAME" != serverplane ] || die "$IMAGE has ServerPlane already"
log "output goes to $LOGS"

LOGS_OF_ALL="$LOGS"
SECONDS=0
prepare
times="prepared in $((SECONDS / 60))m$((SECONDS % 60))s"
for scenario in "${wanted[@]}"; do
    SECONDS=0
    log "scenario $scenario"
    LOGS="$LOGS_OF_ALL/$scenario"
    mkdir "$LOGS"
    server "$scenario"
    [ "${#STEPS[@]}" -gt 0 ] || steps
    "scenario_${scenario//-/_}"
    docker rm -f "$CONTAINER" >/dev/null
    CONTAINER=
    times+=", $scenario passed in $((SECONDS / 60))m$((SECONDS % 60))s"
done
log "$times"
