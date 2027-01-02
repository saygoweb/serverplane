#!/usr/bin/env bash
#
# Record what a server has and does for its customers, and compare two records.
# docker/ci/migrate-test.sh calls it inside the server. The customers are those of
# docker/ci/migrate-fixture.sh.
#
#   docker/ci/migrate-compare.sh record <directory>
#   docker/ci/migrate-compare.sh check <directory>
#   docker/ci/migrate-compare.sh compare migrated|back <before> <after>
#
# Recording leaves the server as it was: it deletes the mail that it sends.
#
# A record is a directory with a file for each kind of thing:
#
#   sites       what each site answers, with and without a password
#   panel       what each account sees after its login, and the plugins' pages
#   mail        who may hand in mail for which address, and where it arrives
#   mailboxes   logins with IMAP and POP3, the number of messages and the quota
#   ftp         logins, a list, a download and an upload
#   dns         the answers for each name
#   data        all rows of the panel's database
#   databases   the customers' databases, with what the panel's users may do there
#   cron        all jobs
#   customers   the files of customers and plugins, and what the administrator
#               added: owner, mode, time and content
#   mounts      the mounts in customers' directories
#   services    what is active, of what customers use
#   system      files of /etc and of the program
#   packages, units, users, sql   for a server that went back
#
# check says whether a record of the server before the migration has what the
# customers were made for: two servers on which nothing works are equal too.
# compare prints every difference, "<kind> -<line of before>" or "<kind> +<line of
# after>", and exits with 1 if there is any. Differences
# that a migration is meant to make are named in expected() below. After a
# rollback, "back", everything must be as it was.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The kinds that only a rollback brings back: a migration changes them
BACK_ONLY="system packages units users sql"
# The database revision of this release
REVISION="$(sed -n 's/^ *protected \$lastUpdate = \([0-9]*\);$/\1/p' "$HERE/../../gui/src/Update/DatabaseUpdate.php")"
[ -n "$REVISION" ] || { echo "DatabaseUpdate.php has no revision" >&2; exit 1; }

usage() { sed -n '7,9s/^# *//p' "${BASH_SOURCE[0]}" >&2; exit 2; }

# --- recording

NAME=imscp
IP=
PANEL=

# ask <curl option>...: an answer without what is different each time. Apache
# gives its headers in any order
ask() {
    curl -sSk -i --max-time 30 --connect-to "::$IP:" "$@" 2>&1 \
        | sed -E 's/\r$//; /^(Date|Transfer-Encoding|Expires):/d; s/^(Set-Cookie: [^=]*)=.*/\1/' \
        | sed -E "s/^(X-Cache:) [A-Z]+/\\1 yes/; /^Age:/d; s/$IP/SERVER/g" \
        | perl -e '($status, @lines) = <STDIN>; push @headers, shift @lines while @lines && $lines[0] ne "\n"; print $status, sort(@headers), @lines'
}

sites() {
    local url
    for url in one.test/ one.test/start.php one.test/settings.ini one.test/nothing-here www.one.test/ \
        sub.one.test/ one-alias.test/ shop.one-alias.test/ relay.test/ two.test/ two.test/code.php \
        one.test/private/ one.test/members/
    do
        echo "== http://$url"
        ask "http://$url"
    done
    # A disabled customer, and nobody's: the page for both is the panel's, and
    # each version has its own
    for url in off.test/ unknown.test/; do
        echo "== http://$url"
        ask "http://$url" | grep -E '^HTTP|<title>'
    done
    for url in two.test/ www.two.test/; do
        echo "== https://$url"
        ask "https://$url"
    done
    echo '== the certificate of two.test'
    openssl s_client -connect "$IP:443" -servername two.test < /dev/null 2>/dev/null | openssl x509 -noout -subject -fingerprint -sha256
    for url in visitor:visitor-pw@one.test/private/ visitor:wrong@one.test/private/ visitor:visitor-pw@one.test/members/ \
        member:member-pw@one.test/members/
    do
        echo "== http://$url"
        ask "http://$url" | sed -n '1p;$p'
    done
}

# page <cookies> <address> [<curl option>...]: status and address, and which of the
# customers' names and of the administrator's additions the page shows
page() {
    local cookies="$1" address="$2"
    shift 2
    curl -sS -L --max-time 30 -b "$cookies" -c "$cookies" -H 'Host: panel.docker.local' --connect-to "::127.0.0.1:" \
        -o "$cookies.page" -w '%{http_code} %{url_effective}' "$@" "$PANEL$address" 2>&1 || true
    { grep -oE '[A-Za-z0-9@_.-]+\.test\b|\bres-(one|two)\b|\bone_shop\b|192\.0\.2\.7|ispLogos/[a-z.]+|/private\b|/members\b|\b(visitor|member|club)\b|SGW_[A-Za-z]+|CiMigrate|An unexpected error|action=logout' "$cookies.page" || true; } \
        | sort -u | sed 's/^/ /' | tr -d '\n'
    echo
}

panel() {
    local account password path cookies
    cookies="$(mktemp)"
    for account in admin res-one res-two one.test two.test off.test; do
        password="$account-pw"
        [ "$account" != admin ] || password=imscp1234
        # Or the panel keeps an address out after a few failures
        mysql "$NAME_OF_DATABASE" -e 'DELETE FROM login'
        : > "$cookies"
        echo "== $account"
        echo "with a wrong password: $(page "$cookies" /index.php -d "action=login&uname=$account&upass=wrong")"
        page "$cookies" /index.php -d "action=login&uname=$account&upass=$password"
        case "$account" in
            admin) set -- /admin/users.php /admin/settings_plugins.php ;;
            res-*) set -- /reseller/users.php /reseller/hosting_plan.php /reseller/user_statistics.php ;;
            *) set -- /client/domains_manage.php /client/mail_accounts.php /client/ftp_accounts.php /client/sql_manage.php \
                /client/protected_areas.php /client/protected_user_manage.php ;;
        esac
        for path; do page "$cookies" "$path"; done
    done
    mysql "$NAME_OF_DATABASE" -e 'DELETE FROM login'
    rm -f "$cookies" "$cookies.page"

    echo '== plugins'
    curl -sS "$PANEL/ci-migrate"
    curl -sS -d '{"query":"{ me { id } }"}' -H 'Content-Type: application/json' "$PANEL/api/graphql"
    echo
    curl -sS "$PANEL/api/graphql/schema" | sha256sum
}

# Dovecot answers an address later and later when it has used wrong passwords, so
# each login comes from another one
LOGINS=0
read_mail() {
    LOGINS=$((LOGINS + 1))
    curl -sS --max-time 20 --interface "127.0.1.$LOGINS" -u "$1:$2" --login-options AUTH=PLAIN "$3://127.0.0.1/${4:-}" "${@:5}" 2>&1 \
        | tr -d '\r' || true
}

mailboxes() {
    local box
    # mail.pl has deleted files without Dovecot's knowledge
    doveadm quota recalc -A 2>/dev/null || true
    for box in box@one.test away@one.test both@one.test box@sub.one.test box@one-alias.test box@two.test; do
        echo "== $box"
        read_mail "$box" "$box-pw" imap '' -X 'STATUS INBOX (MESSAGES UIDVALIDITY)'
        read_mail "$box" "$box-pw" imap '' -X 'GETQUOTAROOT INBOX'
        read_mail "$box" "$box-pw" pop3 1 | sed -n '/^Subject:/,$p'
    done
    echo '== a wrong password, a customer who is disabled, and an address without a mailbox'
    read_mail box@one.test wrong imap '' -X 'STATUS INBOX (MESSAGES)'
    read_mail box@off.test box@off.test-pw imap '' -X 'STATUS INBOX (MESSAGES)'
    read_mail alias@one.test alias@one.test-pw imap '' -X 'STATUS INBOX (MESSAGES)'
}

ftp() {
    local customer
    for customer in one.test two.test; do
        echo "== ftp@$customer"
        curl -sS --max-time 30 -u "ftp@$customer:ftp@$customer-pw" --list-only "ftp://$IP/" 2>&1 | tr -d '\r' | sort || true
        curl -sS --max-time 30 -u "ftp@$customer:ftp@$customer-pw" "ftp://$IP/htdocs/{index.html,settings.ini}" 2>&1 || true
        echo upload | curl -sS --max-time 30 -u "ftp@$customer:ftp@$customer-pw" -T - "ftp://$IP/htdocs/upload.txt" 2>&1 || true
        stat -c '%n %U:%G %a' "/var/www/virtual/$customer/htdocs/upload.txt" 2>&1 || true
        rm -f "/var/www/virtual/$customer/htdocs/upload.txt"
        echo "with a wrong password"
        curl -sS --max-time 30 -u "ftp@$customer:wrong" "ftp://$IP/" 2>&1 || true
    done
}

dns() {
    local zone name
    # Whole zones, which the server gives to itself. Their serial numbers grow
    for zone in one.test one-alias.test relay.test off.test two.test; do
        echo "== the zone $zone"
        dig +noall +answer +time=5 @127.0.0.1 "$zone" AXFR | tr -s ' \t' ' ' | sed -E 's/^(.* SOA \S+ \S+) [0-9]+/\1 SERIAL/' | sort -u
    done
    for name in one.test note.one.test extra.one-alias.test nothing.one.test unknown.test; do
        echo "== a question for $name"
        dig +time=5 +norecurse @127.0.0.1 "$name" ANY | sed -nE 's/.*(status: [A-Z]+),.*flags: ([a-z ]+);.*/\1 \2/p; s/.*(status: [A-Z]+),.*/\1/p; s/^;; flags: ([a-z ]+);.*/\1/p'
    done
}

# A line for each value: <table> <value of the first column> <column>: <value>
data() {
    local table
    for table in $(mysql -N "$NAME_OF_DATABASE" -e 'SHOW TABLES' | sort); do
        # Without traffic, the log and the sessions
        case "$table" in log | login | server_traffic | domain_traffic | httpd_vlogger | autoreplies_log | quotatallies) continue ;; esac
        echo "== $table"
        mysql -E "$NAME_OF_DATABASE" -e "SELECT * FROM \`$table\` ORDER BY 1, 2" 2>/dev/null \
            || mysql -E "$NAME_OF_DATABASE" -e "SELECT * FROM \`$table\` ORDER BY 1"
    done | awk '
        /^== / { table = $2; next }
        /^\*+ [0-9]+\. row \*+$/ { first = 1; next }
        { sub(/^ +/, "") }
        first { key = $0; sub(/^[^:]*: /, "", key); first = 0 }
        { print table, key, $0 }'
}

databases() {
    mysqldump --skip-dump-date --skip-comments --hex-blob --routines --triggers --order-by-primary one_shop | grep -v '^/\*M!'
    echo '== with its own user'
    mysql -u one_shop -pone_shop-pw one_shop -N -e 'SHOW GRANTS; SELECT * FROM goods' 2>&1 || true
    mysql -u one_shop -pwrong one_shop -N -e 'SELECT 1' 2>&1 || true
}

cron() {
    local file
    for file in /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/*; do
        grep -HvE '^[[:space:]]*(#|$)' "$file" || true
    done
}

customers() {
    perl "$HERE/migrate/files.pl" "$@" /var/www/virtual /var/mail/virtual "/var/www/$NAME/gui/plugins" \
        "/var/www/$NAME/gui/data/persistent" "/var/www/$NAME/gui/data/certs" "/etc/$NAME/listeners.d" \
        "/etc/apache2/$NAME" /var/spool/cron
}

mounts() { awk '$5 ~ "/virtual/" {print $4, $5, $6}' /proc/self/mountinfo | sort; }

services() {
    local units _
    # Jobs restart one of them each half hour. What is looked at and what is
    # recorded is the same list, or it could begin in between
    for _ in $(seq 120); do
        units="$(systemctl list-units --all --no-legend --plain --type=service,socket,timer \
            | awk '{print $1, $3, $4}' | grep -E "^(apache2|bind9|named|cron|dovecot|mariadb|nginx|opendkim|php|postfix|proftpd|vsftpd|${NAME}_)" | sort)"
        grep -qE ' (activating|deactivating|reloading) ' <<< "$units" || break
        sleep 1
    done
    echo "$units"
}

system() {
    perl "$HERE/migrate/files.pl" /etc /var/www /usr/local /var/local /var/spool/cron /var/mail /var/cache/bind /var/lib/apache2
}

users() {
    sort /etc/passwd
    sort /etc/group
    sort /etc/shadow
    sort /etc/gshadow
}

sql() {
    mysql -N -e "SELECT CONCAT('SHOW CREATE USER ', QUOTE(user), '@', QUOTE(host), '; SHOW GRANTS FOR ', QUOTE(user), '@', QUOTE(host), ';')
        FROM mysql.user WHERE host <> '' ORDER BY 1" | mysql -N
    mysql -N -e 'SHOW DATABASES'
}

record() {
    local to="$1" kind
    mkdir -p "$to"
    if [ -e /etc/serverplane/serverplane.conf ]; then NAME=serverplane; fi
    IP="$(hostname -I | cut -d' ' -f1)"
    PANEL=http://127.0.0.1:8880
    NAME_OF_DATABASE="$(sed -n 's/^DATABASE_NAME *= *//p' "/etc/$NAME/$NAME.conf")"

    sites > "$to/sites"
    panel > "$to/panel"
    perl "$HERE/migrate/mail.pl" "$IP" > "$to/mail"
    mysql "$NAME_OF_DATABASE" -e "DELETE FROM autoreplies_log"
    for kind in mailboxes ftp dns data databases cron mounts services; do "$kind" > "$to/$kind"; done
    customers > "$to/customers"
    customers --renamed > "$to/customers.renamed"
    for kind in system users sql; do "$kind" > "$to/$kind"; done
    # shellcheck disable=SC2016
    dpkg-query -W -f '${binary:Package} ${Version} ${db:Status-Abbrev}\n' > "$to/packages"
    systemctl list-unit-files --no-legend --plain | tr -s ' ' | sort > "$to/units"
}

# --- checking

check() {
    local record="$1" failed=0
    # has <number> <kind> <expression>: so many lines of the record match
    has() {
        local number
        number="$(grep -acE -- "$3" "$record/$2" || true)"
        [ "$number" = "$1" ] || { echo "$2: $number instead of $1 of \"$3\""; failed=1; }
    }
    has 15 sites '^HTTP/1\.1 200'
    has 15 sites '^X-Everywhere: works'
    has 15 sites '^X-Listener: works'
    has 15 sites '^X-Plugin: works'
    has 7 sites '^X-Custom: works'
    has 4 sites '^HTTP/1\.1 401'
    has 3 sites 'sells tea'
    has 1 sites '^sha256 Fingerprint='
    has 3 panel '/admin/.*logout'
    has 8 panel '/reseller/.*logout'
    has 14 panel '/client/.*logout'
    has 1 panel '^hello, kept by the plugin$'
    has 0 panel 'An unexpected error'
    has 13 mail '^arrived in '
    has 1 mail 'auto-reply, signed'
    has 4 mailboxes '^\* STATUS INBOX \(MESSAGES 1 '
    has 2 mailboxes '^\* STATUS INBOX \(MESSAGES 0 '
    # Of one mailbox on Debian 12, and of each on Debian 13: see corrected()
    grep -qE '^\* QUOTA .*\(STORAGE 1 [1-9]' "$record/mailboxes" || { echo 'mailboxes: no quota'; failed=1; }
    has 4 mailboxes '^It is for '
    has 3 mailboxes 'Login denied'
    has 2 ftp '/htdocs/upload\.txt vu'
    has 1 ftp 'a secret of the customer'
    has 5 dns ' SOA '
    has 1 databases 'GRANT ALL PRIVILEGES ON `one_shop`'
    has 2 cron '/crontabs/'
    has 1 cron '# by hand$'
    has 1 cron '# of a plugin$'
    has 7 customers ' immutable$'
    has 7 mounts '/logs/'
    has 5 data '^plugin .* plugin_status: enabled$'
    return "$failed"
}

# --- comparing

KINDS="sites panel mail mailboxes ftp dns data databases cron customers mounts services"

# without_time <expression for paths>: for files that are written again
without_time() { sed -E "\\#^($1)#s/ [0-9]+ ([0-9a-f]{64})\$/ - \\1/"; }

# What the engine writes again when the installer has it make all customers anew,
# as after each update
WRITTEN='/etc/apache2/[^/]+/cache/|/var/www/virtual/[^/]+/\.ht|/var/www/virtual/.*/\.htaccess |/var/mail/.*/(subscriptions|\.dovecot\.svbin) |/var/www/virtual/domain_disabled_pages/'

# expected <kind>: reads a record, and leaves out what is meant to be different
expected() {
    case "$WHAT $1" in
        # Other names, another order
        migrated\ cron | migrated\ services) sort ;;
        # The new version has more columns and translations. The engine fills
        # mail_disk_usage once in an hour
        migrated\ data) sort | sed -E '/ (mail_disk_usage|domain_disk_usage_time): /d; /^config AVAILABLE_LANGUAGES value: /d' ;;
        # What the panel brings with it, and the times of its own files
        migrated\ customers) sed -E '\#^/var/www/virtual/domain_disabled_pages/|/data/persistent/\.composer|^/etc/serverplane/listeners\.d/README\.md #d' \
            | without_time "$WRITTEN|/var/www/serverplane/" ;;
        back\ customers) without_time "$WRITTEN" ;;
        # Going back writes some files again, as they were. The users are in
        # another order then: see the kind "users"
        back\ system) without_time '' | sed -E 's#^(/etc/(passwd|group|shadow|gshadow)-? .*) - .*#\1#' ;;
        *) cat ;;
    esac
}

# corrected <kind>: the old server's record as a migration has to change it
corrected() {
    case "$WHAT $1" in
        # To the revision of this release, whatever it was
        migrated\ data) sed -E "s/^(config DATABASE_REVISION value:) 28[789]\$/\\1 $REVISION/" ;;
        # On Debian 13 the old versions gave each mailbox 1 GB, whatever its limit
        # was. That of box@one.test is 50 MB, and the others have none
        migrated\ mailboxes) awk '/^== / { box = $2 }
            box != "box@one.test" && /^\* QUOTA(ROOT INBOX)? user_quota/ { next }
            { sub(/^\* QUOTA user_quota \(STORAGE 1 1048576\)/, "* QUOTA user_quota (STORAGE 1 51200)"); print }' ;;
        *) cat ;;
    esac
}

# names <kind>: everything by its new name, for a comparison of old and new. A
# customer's database keeps its text
names() {
    if [ "$WHAT $1" != 'migrated databases' ] && [ "$WHAT" = migrated ]; then sed -E 's/i-?mscp|serverplane/serverplane/gI'; else cat; fi
}

compare() {
    local WHAT="$1" before="$2" after="$3" kind file failed=0 kinds="$KINDS"
    [ "$WHAT" = migrated ] || kinds+=" $BACK_ONLY"
    for kind in $kinds; do
        file="$kind"
        [ "$WHAT$kind" != migratedcustomers ] || file=customers.renamed
        # Nothing is equal to nothing
        if [ ! -s "$before/$file" ] || [ ! -s "$after/$file" ]; then
            echo "$kind: not recorded"
            failed=1
            continue
        fi
        # The titles of a file's parts are kept, to tell where a line belongs
        diff -U0 <(names "$kind" < "$before/$file" | corrected "$kind" | expected "$kind") <(names "$kind" < "$after/$file" | expected "$kind") \
            | sed -E "1,2d; /^@@/d; s/^/$kind /" > "$after/$kind.differences" || true
        [ ! -s "$after/$kind.differences" ] || { cat "$after/$kind.differences"; failed=1; }
    done
    return "$failed"
}

case "${1:-}$#" in
    record2) record "$2" ;;
    check2) check "$2" ;;
    compare4) case "$2" in migrated | back) compare "$2" "$3" "$4" ;; *) usage ;; esac ;;
    *) usage ;;
esac
