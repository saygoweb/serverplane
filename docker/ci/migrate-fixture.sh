#!/usr/bin/env bash
#
# Fill an i-MSCP server with what a migration must not lose. Runs inside the
# server, as root; docker/ci/migrate-test.sh calls it.
#
#   docker/ci/migrate-fixture.sh
#
# The password of every account is its name and "-pw": one.test-pw.
#
#   res-one   one.test       a site with PHP, a database, a custom DNS record, FTP,
#                            protected areas and every kind of mail address
#             one-alias.test, relay.test   its aliases; another server has the
#                            second one's mail
#             sub.one.test, shop.one-alias.test   its subdomains
#             off.test       disabled
#   res-two   two.test       a site without PHP, with a certificate; mail, FTP
#
# And what an administrator has added by hand: see the second half.
# What is written here is what the panel of 1.6.0 writes.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f /etc/imscp/ci-image ] || { echo "This server is not a CI image: its customers may be real." >&2; exit 1; }

sql() { mysql --batch --skip-column-names imscp "$@"; }
engine() { perl /var/www/imscp/engine/imscp-rqst-mngr; }
# As the panel hashes the passwords of accounts and protected areas, and of mail and FTP
apr1() { openssl passwd -apr1 "$1-pw"; }
sha512() { openssl passwd -6 "$1-pw"; }

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=two.test \
    -addext 'subjectAltName=DNS:two.test,DNS:www.two.test' -keyout /tmp/two.key -out /tmp/two.crt 2>/dev/null

echo "customers, sites, mail and DNS"
sql <<SQL
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, fname, admin_status)
    VALUES ('res-one', '$(apr1 res-one)', 'reseller', 1, 'res-one@one.test', UNIX_TIMESTAMP(), 'Renée', 'ok');
SET @res_one = LAST_INSERT_ID();
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('res-two', '$(apr1 res-two)', 'reseller', 1, 'res-two@two.test', UNIX_TIMESTAMP(), 'ok');
SET @res_two = LAST_INSERT_ID();
INSERT INTO reseller_props (reseller_id, reseller_ips, max_dmn_cnt, max_mail_cnt, max_disk_amnt)
    VALUES (@res_one, '1;', 20, 200, 20000), (@res_two, '1;', 0, 0, 0);
INSERT INTO hosting_plans (reseller_id, name, props, description, status)
    VALUES (@res_one, 'small', '_yes_;_no_;5;5;5;5;5;5;1000;500', 'A small site', 1);

INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('one.test', '$(apr1 one.test)', 'user', @res_one, 'admin@one.test', UNIX_TIMESTAMP(), 'toadd');
SET @one = LAST_INSERT_ID();
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('off.test', '$(apr1 off.test)', 'user', @res_one, 'admin@off.test', UNIX_TIMESTAMP(), 'toadd');
SET @off = LAST_INSERT_ID();
INSERT INTO admin (admin_name, admin_pass, admin_type, created_by, email, domain_created, admin_status)
    VALUES ('two.test', '$(apr1 two.test)', 'user', @res_two, 'admin@two.test', UNIX_TIMESTAMP(), 'toadd');
SET @two = LAST_INSERT_ID();
INSERT INTO user_gui_props (user_id, lang, layout)
    VALUES (@res_one, 'auto', 'default'), (@res_two, 'de_DE', 'default'), (@one, 'auto', 'default'),
           (@off, 'auto', 'default'), (@two, 'auto', 'default');

INSERT INTO domain (domain_name, domain_admin_id, domain_created, domain_expires, domain_status, domain_ip_id,
        domain_php, domain_cgi, domain_dns, domain_mailacc_limit, domain_ftpacc_limit, domain_sqld_limit,
        domain_disk_limit, domain_traffic_limit, mail_quota)
    VALUES ('one.test', @one, UNIX_TIMESTAMP(), 2145916800, 'toadd', 1, 'yes', 'yes', 'yes', 20, 5, 3, 500, 1000, 104857600);
SET @one_domain = LAST_INSERT_ID();
INSERT INTO domain (domain_name, domain_admin_id, domain_created, domain_status, domain_ip_id, domain_php, domain_cgi)
    VALUES ('off.test', @off, UNIX_TIMESTAMP(), 'toadd', 1, 'yes', 'no');
SET @off_domain = LAST_INSERT_ID();
INSERT INTO domain (domain_name, domain_admin_id, domain_created, domain_status, domain_ip_id, domain_php, domain_cgi)
    VALUES ('two.test', @two, UNIX_TIMESTAMP(), 'toadd', 1, 'no', 'no');
SET @two_domain = LAST_INSERT_ID();

INSERT INTO domain_aliasses (domain_id, alias_name, alias_status, alias_mount, alias_ip_id)
    VALUES (@one_domain, 'one-alias.test', 'toadd', '/one-alias', 1);
SET @alias = LAST_INSERT_ID();
INSERT INTO domain_aliasses (domain_id, alias_name, alias_status, alias_mount, alias_ip_id, external_mail)
    VALUES (@one_domain, 'relay.test', 'toadd', '/relay', 1, 'on');
SET @relay = LAST_INSERT_ID();
INSERT INTO subdomain (domain_id, subdomain_name, subdomain_mount, subdomain_status)
    VALUES (@one_domain, 'sub', '/sub', 'toadd');
SET @sub = LAST_INSERT_ID();
INSERT INTO subdomain_alias (alias_id, subdomain_alias_name, subdomain_alias_mount, subdomain_alias_status)
    VALUES (@alias, 'shop', '/one-alias/shop', 'toadd');
SET @shop = LAST_INSERT_ID();
INSERT INTO php_ini (admin_id, domain_id, domain_type, memory_limit, upload_max_filesize)
    VALUES (@one, @one_domain, 'dmn', 200, 7), (@one, @alias, 'als', 128, 10), (@one, @relay, 'als', 128, 10),
           (@one, @sub, 'sub', 128, 10), (@one, @shop, 'subals', 128, 10), (@off, @off_domain, 'dmn', 128, 10),
           (@two, @two_domain, 'dmn', 128, 10);
INSERT INTO ssl_certs (domain_id, domain_type, private_key, certificate, ca_bundle, status)
    VALUES (@two_domain, 'dmn', '$(cat /tmp/two.key)', '$(cat /tmp/two.crt)', '', 'toadd');

INSERT INTO domain_dns (domain_id, alias_id, domain_dns, domain_class, domain_type, domain_text, domain_dns_status)
    VALUES (@one_domain, 0, 'note.one.test.\t3600', 'IN', 'TXT', '"kept by the customer"', 'toadd'),
           (@one_domain, @alias, 'extra.one-alias.test.\t600', 'IN', 'A', '192.0.2.7', 'toadd');

INSERT INTO mail_users (mail_acc, mail_pass, mail_forward, domain_id, mail_type, sub_id, status, po_active, quota, mail_addr)
VALUES
    ('box', '$(sha512 box@one.test)', '_no_', @one_domain, 'normal_mail', 0, 'toadd', 'yes', 52428800, 'box@one.test'),
    ('away', '$(sha512 away@one.test)', '_no_', @one_domain, 'normal_mail', 0, 'toadd', 'yes', 0, 'away@one.test'),
    ('both', '$(sha512 both@one.test)', 'box@two.test', @one_domain, 'normal_mail,normal_forward', 0, 'toadd', 'yes', 0, 'both@one.test'),
    ('alias', '_no_', 'box@one.test,box@two.test', @one_domain, 'normal_forward', 0, 'toadd', 'no', 0, 'alias@one.test'),
    ('box', '$(sha512 box@sub.one.test)', '_no_', @one_domain, 'subdom_mail', @sub, 'toadd', 'yes', 0, 'box@sub.one.test'),
    ('box', '$(sha512 box@one-alias.test)', '_no_', @one_domain, 'alias_mail', @alias, 'toadd', 'yes', 0, 'box@one-alias.test'),
    ('box@one.test', '_no_', '_no_', @one_domain, 'alias_catchall', @alias, 'toadd', 'no', 0, '@one-alias.test'),
    ('box', '$(sha512 box@off.test)', '_no_', @off_domain, 'normal_mail', 0, 'toadd', 'yes', 0, 'box@off.test'),
    ('box', '$(sha512 box@two.test)', '_no_', @two_domain, 'normal_mail', 0, 'toadd', 'yes', 0, 'box@two.test');
UPDATE mail_users SET mail_auto_respond = 1, mail_auto_respond_text = 'Ich bin bis nächsten Montag nicht da'
    WHERE mail_addr = 'away@one.test';
SQL
engine

echo "FTP, protected areas and databases"
for customer in one.test two.test; do
    read -r id uid gid < <(sql -e "SELECT admin_id, admin_sys_uid, admin_sys_gid FROM admin WHERE admin_name = '$customer'")
    sql <<SQL
INSERT INTO ftp_users (userid, admin_id, passwd, uid, gid, shell, homedir, status)
    VALUES ('ftp@$customer', $id, '$(sha512 "ftp@$customer")', $uid, $gid, '/bin/sh', '/var/www/virtual/$customer', 'toadd');
INSERT INTO ftp_group (groupname, gid, members) VALUES ('$customer', $gid, 'ftp@$customer');
INSERT INTO quotalimits (name, quota_type, per_session, limit_type, bytes_in_avail)
    VALUES ('$customer', 'group', 'false', 'hard', (SELECT domain_disk_limit * 1048576 FROM domain WHERE domain_name = '$customer'));
SQL
done

site=/var/www/virtual/one.test
mkdir "$site"/htdocs/{private,members}
cat > "$site/htdocs/index.php" <<'PHP'
<?php
$shop = new mysqli('localhost', 'one_shop', 'one_shop-pw', 'one_shop');
echo 'one.test, PHP ', PHP_MAJOR_VERSION, '.', PHP_MINOR_VERSION, ', ', get_current_user(), ', ', ini_get('memory_limit'),
    ', sells ', $shop->query('SELECT name FROM goods')->fetch_row()[0], "\n";
PHP
echo 'for visitors' > "$site/htdocs/private/index.html"
echo 'for members' > "$site/htdocs/members/index.html"
# The customer's own words, which no migration may change
echo 'This shop runs on i-MSCP, see /var/www/imscp' > "$site/htdocs/about.html"
printf "# the customer's own line, for i-MSCP\nOptions -Indexes\n" > "$site/htdocs/private/.htaccess"
echo 'a secret of the customer' > "$site/htdocs/settings.ini"
chmod 600 "$site/htdocs/settings.ini"
ln -s index.php "$site/htdocs/start.php"
rm -f "$site/htdocs/index.html"
# shellcheck disable=SC2028
echo '<?php echo "sub.one.test ", PHP_MAJOR_VERSION, "\n";' > "$site/sub/htdocs/index.php"
# shellcheck disable=SC2028
echo '<?php echo "one-alias.test ", PHP_SAPI, "\n";' > "$site/one-alias/htdocs/index.php"
echo 'shop.one-alias.test' > "$site/one-alias/shop/htdocs/index.html"
for dir in "$site"/{sub,one-alias}/htdocs; do rm -f "$dir/index.html"; done
chown -R --reference="$site/htdocs" "$site"/htdocs/* "$site"/{sub,one-alias,one-alias/shop}/htdocs/index.*
chown -h --reference="$site/htdocs" "$site/htdocs/start.php" "$site/htdocs/private/.htaccess"

site=/var/www/virtual/two.test
echo 'two.test' > "$site/htdocs/index.html"
echo '<?php echo "must not run";' > "$site/htdocs/code.php"
chown --reference="$site/htdocs" "$site"/htdocs/{index.html,code.php}

sql <<SQL
SET @one_domain = (SELECT domain_id FROM domain WHERE domain_name = 'one.test');
INSERT INTO htaccess_users (dmn_id, uname, upass, status) VALUES (@one_domain, 'visitor', '$(apr1 visitor)', 'toadd');
SET @visitor = LAST_INSERT_ID();
INSERT INTO htaccess_users (dmn_id, uname, upass, status) VALUES (@one_domain, 'member', '$(apr1 member)', 'toadd');
SET @member = LAST_INSERT_ID();
INSERT INTO htaccess_groups (dmn_id, ugroup, members, status) VALUES (@one_domain, 'club', @member, 'toadd');
SET @club = LAST_INSERT_ID();
INSERT INTO htaccess (dmn_id, user_id, group_id, auth_type, auth_name, path, status)
    VALUES (@one_domain, @visitor, '0', 'Basic', 'Visitors', '/htdocs/private', 'toadd'),
           (@one_domain, '0', @club, 'Basic', 'Members', '/htdocs/members', 'toadd');

CREATE DATABASE one_shop CHARACTER SET utf8mb4;
CREATE TABLE one_shop.goods (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50), picture BLOB);
INSERT INTO one_shop.goods (name, picture) VALUES ('tea and čaj', UNHEX('00FF27225C0A1A'));
INSERT INTO one_shop.goods (name) VALUES ('a book about i-MSCP');
CREATE TRIGGER one_shop.named BEFORE INSERT ON one_shop.goods FOR EACH ROW SET NEW.name = TRIM(NEW.name);
CREATE USER one_shop@localhost IDENTIFIED BY 'one_shop-pw';
GRANT ALL ON one_shop.* TO one_shop@localhost;
INSERT INTO sql_database (domain_id, sqld_name) VALUES (@one_domain, 'one_shop');
INSERT INTO sql_user (sqld_id, sqlu_name, sqlu_host) VALUES (LAST_INSERT_ID(), 'one_shop', 'localhost');
SQL
engine

echo "first mail"
for address in box@one.test box@sub.one.test box@one-alias.test box@off.test box@two.test; do
    printf 'Subject: an old message\n\nIt is for %s.\n' "$address" | sendmail -f '<>' "$address"
done
for try in $(seq 30); do
    [ "$(find /var/mail/virtual -path '*/new/*' -type f | wc -l)" -lt 5 ] || break
    [ "$try" -lt 30 ] || { echo "the first mail didn't arrive" >&2; exit 1; }
    sleep 1
done

echo "a disabled customer"
sql <<'SQL'
SET @off = (SELECT domain_id FROM domain WHERE domain_name = 'off.test');
UPDATE mail_users SET po_active = 'no' WHERE domain_id = @off;
UPDATE domain SET domain_status = 'todisable' WHERE domain_id = @off;
SQL
engine

echo "what the administrator added"
cat > /etc/imscp/listeners.d/10_local.pl <<'PERL'
package Listener::Local;

use strict;
use warnings;
use iMSCP::EventManager;

iMSCP::EventManager->getInstance()->register( 'afterHttpdBuildConf', sub {
    my ( $template, $name ) = @_;
    ${ $template } =~ s/^(\s*)(?=ServerAlias)/$1Header always set X-Listener works\n$1/mg if $name eq 'domain.tpl';
    0;
} );
1;
PERL
# The messenger of auto-replies reads it as the panel's user
chgrp imscp /etc/imscp/listeners.d/10_local.pl
chmod 640 /etc/imscp/listeners.d/10_local.pl
echo 'Header always set X-Everywhere works' > /etc/apache2/imscp/before/local.conf
echo 'Header always set X-Custom works' >> /etc/apache2/imscp/one.test.conf
a2enmod -q headers

cat >> /etc/cron.d/imscp <<'CRON'

# imscp [Plugin::Local] entry BEGIN
15 3 * * * root /usr/bin/test -d /var/www/imscp # of a plugin
# imscp [Plugin::Local] entry ENDING

17 4 * * * root /usr/bin/true # by hand
CRON
echo '*/5 * * * * imscp /usr/bin/test -d /var/www/imscp' > /etc/cron.d/local-job
customer="$(sql -e "SELECT admin_sys_name FROM admin WHERE admin_name = 'one.test'")"
echo '5 5 * * * /usr/bin/true of one.test' | crontab -u "$customer" -
echo '6 6 * * * /usr/bin/true of the panel' | crontab -u imscp -

install -d -o vu2000 -g vu2000 -m 750 /var/www/imscp/gui/data/persistent/ispLogos
echo 'a logo' > /var/www/imscp/gui/data/persistent/ispLogos/logo.png
chown vu2000:vu2000 /var/www/imscp/gui/data/persistent/ispLogos/logo.png
chmod 640 /var/www/imscp/gui/data/persistent/ispLogos/logo.png
sql -e "UPDATE user_gui_props SET logo = 'logo.png' WHERE user_id = (SELECT admin_id FROM admin WHERE admin_name = 'res-one');
    UPDATE config SET value = '25' WHERE name = 'DOMAIN_ROWS_PER_PAGE'"

echo "plugins"
install_plugin() {
    local name dir
    name="$(sed -n "s/^ *'name' *=> *'\(.*\)'.*/\1/p" "$1/info.php")"
    dir="/var/www/imscp/gui/plugins/$name"
    # A copy, as the panel makes it from the uploaded archive
    cp -a "$1" "$dir"
    rm -rf "$dir/.git" "$dir/test"
    [ ! -f "$dir/composer.json" ] || (cd "$dir" && COMPOSER_ALLOW_SUPERUSER=1 php7.4 /var/www/imscp/gui/bin/composer.phar \
        install --no-dev --no-interaction --no-progress --quiet)
    chown -R vu2000:vu2000 "$dir"
    # As every installer leaves them
    find "$dir" -type d -exec chmod 750 {} + -o -type f -exec chmod 640 {} +
    sudo -u vu2000 php7.4 /usr/local/lib/imscp-docker/plugin-ctl.php sync
    sudo -u vu2000 php7.4 /usr/local/lib/imscp-docker/plugin-ctl.php install "$name"
    for _ in $(seq 10); do
        engine || true
        [ -z "$(sql -e "SELECT 1 FROM plugin WHERE plugin_name = '$name' AND plugin_status = 'enabled' AND plugin_error IS NULL")" ] \
            || return 0
        sleep 2
    done
    sql -e "SELECT plugin_name, plugin_status, plugin_error FROM plugin" >&2
    return 1
}
install_plugin "$HERE/migrate/plugin"
# No Git that asks for a password: a plugin that isn't public must fail here
export GIT_TERMINAL_PROMPT=0
while read -r repository commit; do
    checkout="$(mktemp -d)"
    git init -q "$checkout"
    git -C "$checkout" fetch -q --depth 1 "https://github.com/saygoweb/$repository" "$commit"
    git -C "$checkout" checkout -q FETCH_HEAD
    install_plugin "$checkout"
    rm -rf "$checkout"
done < <(grep -v '^#' "$HERE/migrate/plugins")

# Something for each to do: sub.one.test on another PHP version, a cache for
# two.test, and signed mail from one.test
sql <<'SQL'
INSERT INTO php_version (admin_id, domain_type, domain_id, domain_name, php_version, status)
    SELECT domain_admin_id, 'sub', subdomain_id, 'sub.one.test', '8.2', 'toadd' FROM subdomain JOIN domain USING (domain_id);
UPDATE subdomain SET subdomain_status = 'tochange';
INSERT INTO apache_cache (admin_id, domain_type, domain_id, domain_name, enabled, status)
    SELECT domain_admin_id, 'dmn', domain_id, domain_name, 1, 'toadd' FROM domain WHERE domain_name = 'two.test';
INSERT INTO postfix_auth (admin_id, domain_type, domain_id, main_domain_id, domain_name, dkim_enabled, status)
    SELECT domain_admin_id, 'dmn', domain_id, domain_id, domain_name, 1, 'toadd' FROM domain WHERE domain_name = 'one.test';
SQL
for _ in 1 2 3; do engine; done

apache2ctl -t 2>/dev/null
systemctl restart apache2

unfinished="$(sql <<'SQL'
SELECT 'domain', domain_name, domain_status FROM domain WHERE domain_status NOT IN ('ok', 'disabled')
UNION SELECT 'alias', alias_name, alias_status FROM domain_aliasses WHERE alias_status <> 'ok'
UNION SELECT 'subdomain', subdomain_name, subdomain_status FROM subdomain WHERE subdomain_status <> 'ok'
UNION SELECT 'subdomain', subdomain_alias_name, subdomain_alias_status FROM subdomain_alias WHERE subdomain_alias_status <> 'ok'
UNION SELECT 'mail', mail_addr, status FROM mail_users WHERE status <> 'ok'
UNION SELECT 'DNS', domain_dns, domain_dns_status FROM domain_dns WHERE domain_dns_status <> 'ok'
UNION SELECT 'FTP', userid, status FROM ftp_users WHERE status <> 'ok'
UNION SELECT 'area', path, status FROM htaccess WHERE status <> 'ok'
UNION SELECT 'certificate', domain_id, status FROM ssl_certs WHERE status <> 'ok'
UNION SELECT 'PHP version', domain_name, status FROM php_version WHERE status <> 'ok'
UNION SELECT 'cache', domain_name, status FROM apache_cache WHERE status <> 'ok'
UNION SELECT 'signing', domain_name, status FROM postfix_auth WHERE status <> 'ok';
SQL
)"
[ -z "$unfinished" ] || { printf 'The engine could not make this:\n%s\n' "$unfinished" >&2; exit 1; }

# An image doesn't keep this attribute, so migrate-test.sh sets it again
perl "$HERE/migrate/files.pl" /var/www/virtual | sed -n 's/ 40[0-7]* .* immutable$//p' > /root/immutable
[ -s /root/immutable ] || { echo "The engine hasn't protected any directory" >&2; exit 1; }
