#!/usr/bin/env bash
#
# Changes one thing of each kind on a server, as a bad migration would lose it.
# migrate-test.sh then requires that migrate-compare.sh finds every one. Runs
# inside the server, which is of no use afterwards.
#
#   docker/ci/migrate/plant.sh migrated|back <file>
#
# The file gets a line for each change, "<name><tab><extended regular expression>":
# the expression matches a line of the comparison that is there because of this
# change and of no other. Lines begin with "<kind> -" for what is missing, and
# with "<kind> +" for what is new.

set -euo pipefail

WHAT="$1"
PLANTED="$2"
NAME=imscp # old name
[ ! -e /etc/serverplane/serverplane.conf ] || NAME=serverplane
DATABASE="$(sed -n 's/^DATABASE_NAME *= *//p' "/etc/$NAME/$NAME.conf")"
: > "$PLANTED"

# planted <name> <expression>: what the commands before it have done. The
# expression has the new names, and gets the server's
planted() { printf '%s\t%s\n' "$1" "${2//serverplane/$NAME}" >> "$PLANTED"; }
# sql <statement>: it must change something
sql() { [ "$(mysql "$DATABASE" -N -e "$1; SELECT ROW_COUNT()" | tail -n 1)" -gt 0 ] || { echo "no row: $1" >&2; exit 1; }; }
# without <file> <expression>: take the lines away. There must be one
without() { grep -qE -- "$2" "$1" || { echo "$1 has no $2" >&2; exit 1; }; sed -i -E "\\,$2,d" "$1"; }

# Accounts and what belongs to them
sql "UPDATE domain_aliasses SET alias_status = 'disabled' WHERE alias_name = 'relay.test'"
planted 'the state of an alias' '^data \+domain_aliasses [0-9]+ alias_status: disabled$'
sql "DELETE FROM htaccess_groups WHERE ugroup = 'club'"
planted 'a group of a protected area' '^data -htaccess_groups [0-9]+ ugroup: club$'
sql "UPDATE domain SET domain_disk_limit = 1 WHERE domain_name = 'two.test'"
planted "a customer's limit" '^data \+domain [0-9]+ domain_disk_limit: 1$'
sql "UPDATE mail_users SET quota = 1048576 WHERE mail_addr = 'box@two.test'"
planted "a mailbox' quota" '^data \+mail_users [0-9]+ quota: 1048576$'
# On Debian 13 the old version doesn't keep to it
[ "$WHAT" = back ] || planted "a mailbox' quota, for Dovecot" '^mailboxes \+\* QUOTA .*\(STORAGE [0-9]+ 1024\)'
sql "UPDATE config SET value = '286' WHERE name = 'DATABASE_REVISION'"
planted 'the revision of the database' '^data \+config DATABASE_REVISION value: 286$'

# Files
perl -I"$(dirname "$0")/../../../engine/PerlLib" -I"$(dirname "$0")/../../../engine/PerlVendor" \
    -MServerPlane::Ext2Attributes=clearImmutable -e '$::serverplaneConfig{"USER_WEB_DIR"} = "/var/www/virtual"; clearImmutable( "/var/www/virtual/one.test" )'
planted 'the protection of a directory' '^customers -/var/www/virtual/one\.test 40750 .* immutable$'
file=/var/www/virtual/two.test/htdocs/index.html
touch -r "$file" /tmp/time
echo x >> "$file"
touch -r /tmp/time "$file"
planted 'the content of a file' '^customers \+/var/www/virtual/two\.test/htdocs/index\.html '
# rewritten <file>: with the new name in it, and the time it had
rewritten() {
    touch -r "$1" /tmp/time
    grep -q i-MSCP "$1"
    sed -i 's/i-MSCP/ServerPlane/' "$1"
    touch -r /tmp/time "$1"
}
rewritten /var/www/virtual/one.test/htdocs/about.html
planted "a customer's text about i-MSCP" '^customers \+/var/www/virtual/one\.test/htdocs/about\.html '
sed -i "s/own line, for i-MSCP/own line, for ServerPlane/" /var/www/virtual/one.test/htdocs/private/.htaccess
planted "a customer's line in .htaccess" '^customers \+/var/www/virtual/one\.test/htdocs/private/\.htaccess '
chown root /var/www/virtual/one.test/htdocs/index.php
planted 'the owner of a file' '^customers \+/var/www/virtual/one\.test/htdocs/index\.php [0-7]+ 0:'
chmod 666 /var/www/virtual/one.test/htdocs/settings.ini
planted 'the mode of a file' '^customers \+/var/www/virtual/one\.test/htdocs/settings\.ini 100666 '
touch /var/www/virtual/one.test/sub/htdocs/index.php
planted 'the time of a file' '^customers \+/var/www/virtual/one\.test/sub/htdocs/index\.php '
rm "/var/www/$NAME/gui/data/persistent/ispLogos/logo.png"
planted "a reseller's logo" '^customers -/var/www/serverplane/gui/data/persistent/ispLogos/logo\.png '
without "/etc/$NAME/listeners.d/10_local.pl" '^1;$'
planted 'a listener file' '^customers \+/etc/serverplane/listeners\.d/10_local\.pl '
rm "$(find /var/mail/virtual/one.test/box/new /var/mail/virtual/one.test/box/cur -type f | head -n 1)"
planted 'a message, as a file' '^customers -/var/mail/virtual/one\.test/box/new or cur/'
planted 'a message, with IMAP' '^mailboxes -\* STATUS .*MESSAGES 1 '

# Sites
without "/etc/apache2/$NAME/before/local.conf" X-Everywhere
planted 'a header that the administrator added' '^sites -X-Everywhere'
sed -i 's/^member:.*/member:x/' /var/www/virtual/one.test/.htpasswd
planted 'the password of a protected area' '^sites \+HTTP/1\.1 401'
rm /var/www/virtual/one.test/htdocs/start.php
echo '<?php echo "other";' > /var/www/virtual/one.test/htdocs/start.php
planted 'what a site answers' '^sites \+other'
apache2ctl configtest 2> /dev/null
systemctl reload apache2

# Logins
for account in admin res-two two.test; do
    sql "UPDATE admin SET admin_pass = 'x' WHERE admin_name = '$account'"
done
planted "the administrator's login" '^panel -200 http://[^ ]*/admin/users\.php .*logout'
planted "a reseller's login" '^panel -200 http://[^ ]*/reseller/users\.php .*logout.* two\.test'
planted "a customer's login" '^panel -200 http://[^ ]*/client/ftp_accounts\.php .*logout.* two\.test'
sql "UPDATE mail_users SET mail_pass = 'x' WHERE mail_addr = 'box@sub.one.test'"
planted 'the login of a mailbox' '^mailboxes \+curl: \(67\)'
sql "UPDATE ftp_users SET passwd = 'x' WHERE userid = 'ftp@two.test'"
planted 'an FTP login' '^ftp -/var/www/virtual/two\.test/htdocs/upload\.txt '
mysql -e "SET PASSWORD FOR 'one_shop'@'localhost' = PASSWORD('x')"
planted 'the login to a database' "^databases -.*GRANT ALL PRIVILEGES ON .one_shop"
mysql one_shop -e 'DELETE FROM goods WHERE id = 1'
planted 'a row of a database' '^databases -\(1,'
mysql one_shop -e "UPDATE goods SET name = 'a book about ServerPlane' WHERE id = 2"
planted "a customer's text about i-MSCP in a database" '^databases \+.*a book about ServerPlane'

# Mail. One of the tables for each kind of address
tables="/etc/postfix/$NAME"
without "$tables/aliases" '^alias@one\.test[[:space:]]'
planted 'delivery to an alias address' '^mail -arrived in two\.test/box: to alias@one\.test'
without "$tables/aliases" '^@one-alias\.test[[:space:]]'
planted 'delivery to a catch-all address' '^mail -arrived in one\.test/box: to anybody@one-alias\.test'
without "$tables/aliases" '^box@one-alias\.test[[:space:]]'
without "$tables/mailboxes" '^box@one-alias\.test[[:space:]]'
planted 'delivery to a mailbox' '^mail -arrived in one-alias\.test/box: to box@one-alias\.test'
without "$tables/transport" '-arpl\.one\.test'
planted 'an auto-responder' '^mail -arrived in two\.test/box: .*auto-reply'
for table in aliases mailboxes transport; do postmap "$tables/$table"; done
postfix reload 2> /dev/null

# DNS, jobs, plugins, mounts and services
zone="/var/cache/bind/$NAME/master/one.test.db"
named-compilezone -q -f raw -F text -o /tmp/zone one.test "$zone"
without /tmp/zone '^note\.one\.test'
named-compilezone -q -f text -F raw -o "$zone" one.test /tmp/zone
systemctl restart named
planted 'a DNS record' '^dns -note\.one\.test\. '
without "/etc/cron.d/$NAME" '# by hand'
planted 'a job that was added by hand' '^cron -/etc/cron\.d/serverplane:.*# by hand'
without "/etc/cron.d/$NAME" '# of a plugin'
planted "a plugin's job" '^cron -/etc/cron\.d/serverplane:.*# of a plugin'
crontab -r -u "$(stat -c %U /var/www/virtual/one.test/htdocs)"
planted "a customer's job" '^cron -/var/spool/cron/crontabs/'
sql 'DELETE FROM ci_migrate'
planted "a plugin's data" '^data -ci_migrate '
planted "a plugin's page" '^panel -hello, kept by the plugin'
sql "UPDATE plugin SET plugin_status = 'disabled' WHERE plugin_name = 'SGW_GraphQL'"
planted 'a plugin that is off' '^data \+plugin [0-9]+ plugin_status: disabled$'
umount /var/www/virtual/one.test/logs/one.test
planted 'a mount' '^mounts -.* /var/www/virtual/one\.test/logs/one\.test '
systemctl stop opendkim
planted 'a service' '^services -opendkim\.service active running'
planted 'the signature' '^mail -arrived in two\.test/box: to box@two\.test, signed'

[ "$WHAT" = back ] || exit 0

# What only going back brings back
echo '# x' >> /etc/nginx/nginx.conf
planted 'a file of the system' '^system \+/etc/nginx/nginx\.conf '
echo '# x' >> /etc/dovecot/dovecot.conf
planted "Dovecot's configuration" '^system \+/etc/dovecot/dovecot\.conf '
chmod 644 /etc/dovecot/dovecot-sql.conf
planted "the mode of Dovecot's passwords" '^system \+/etc/dovecot/dovecot-sql\.conf 100644 '
mkdir /etc/left-over
planted 'something new that is left' '^system \+/etc/left-over '
usermod -c changed "$NAME"
planted 'a user' '^users \+serverplane:.*changed'
systemctl disable --quiet nginx
planted 'a unit that is off' '^units \+nginx\.service disabled'
mysql -e "GRANT SELECT ON mysql.* TO 'one_shop'@'localhost'"
planted 'a right in the database' '^sql \+GRANT SELECT ON .mysql'
mysql -e 'CREATE DATABASE left_over'
planted 'a database' '^sql \+left_over'
dpkg --remove --force-depends --no-triggers ntpsec > /dev/null 2>&1
planted 'a package' '^packages -ntpsec '
