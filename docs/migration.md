# Moving an i-MSCP server to ServerPlane

`serverplane-migrate` turns an installed i-MSCP server into a ServerPlane
server, in place. Sites, mail, databases, passwords and plugin settings stay.

**Has it stopped? Go to [When it stops](#when-it-stops).**

- [Which servers](#which-servers)
- [Before you begin](#before-you-begin)
- [Migrate](#migrate)
- [When it stops](#when-it-stops)
- [Go back](#go-back)
- [After the migration](#after-the-migration)
- [What is not tested](#what-is-not-tested)

## Which servers

You need both of these:

- **Debian 12 or 13.** Ubuntu, Devuan and Debian 9 are refused.
- **i-MSCP 1.6.0 to 1.6.9.**

Don't go by the version that the panel shows or that is in
`/etc/imscp/imscp.conf`: servers with 1.6 that were installed from a release
archive say `Git 1.5.x` there. If you aren't sure, unpack ServerPlane
([step 2](#2-unpack-serverplane-in-root)) and run `./serverplane-migrate --check`,
which changes nothing. It looks at the database. Your i-MSCP is too old only if it
says `The database revision is …, and the migration needs 287 or later.`

**i-MSCP 1.5.3 and older**, the `1.5.3-maintenance` branch too: upgrade the
server to Debian 12, install
[i-MSCP 1.6.9](https://github.com/saygoweb/serverplane/releases/tag/1.6.9) over
the old version, and then migrate. Nobody has tried this way. The migration does
accept the database of the branch's last state (revision 287).

**Debian 10 and 11** have reached their end of life and are not supported.
Upgrade to Debian 12 first. The command does run there, with a warning. But
packages.sury.org has removed its PHP packages for both, so it only works if no
package has to be downloaded. Bug reports are accepted, but without a promise.

## Before you begin

Do steps 1 to 5 in the days before. They don't interrupt anything.

### 1. Install waiting upgrades

The migration refuses to start while there are any.

```
apt-get update
apt-get dist-upgrade
```

### 2. Unpack ServerPlane in /root

Get version 1.7.0 from the
[ServerPlane repository](https://github.com/saygoweb/serverplane) as
`serverplane-1.7.0.tar.gz`, and put it in `/root`.

```
cd /root
tar -xzf serverplane-1.7.0.tar.gz
cd serverplane-1.7.0
```

Run every command below from this directory. Keep it until you have finished.
Don't use `/tmp`, `/var/tmp`, `/run` or `/dev/shm`: the command refuses to run
from there.

### 3. Look for what the check can't see

- **Scripts and jobs of your own.** Entries in `/etc/crontab` and `/etc/cron.d`
  that run as the user `imscp` are changed for you. Scripts that name this user
  are not.
- **Backup programs.** The old paths become links, and many programs save only
  the link. Add the [new paths](#what-has-a-new-name).
- **Firewall rules** that use the chains `IMSCP_INPUT` or `IMSCP_OUTPUT`. They
  are `SERVERPLANE_INPUT` and `SERVERPLANE_OUTPUT` afterwards.

**On Debian 13, look for mailboxes over their limit.** i-MSCP gives each mailbox
1 GB there, whatever limit the panel shows. After the migration the limits of the
panel count for the first time. A mailbox that is over its limit then **refuses
new mail**: the sender gets a message that the mailbox is full. Postfix's log
still says `status=sent`, as it is Dovecot that refuses the mail.

This lists such mailboxes. Run it as root. If `DATABASE_NAME` in
`/etc/imscp/imscp.conf` isn't `imscp`, put that name in:

```
mysql -BN imscp -e "SELECT mail_addr, quota FROM mail_users
    WHERE quota > 0 AND status = 'ok' AND po_active = 'yes'" |
while read -r box limit; do
    used=$(doveadm -f tab quota get -u "$box" < /dev/null | awk -F '\t' '$2 == "STORAGE" { print $3 }')
    if [ -z "$used" ]; then
        echo "$box: unknown"
    elif [ $((used * 1024)) -gt "$limit" ]; then
        echo "$box has $((used / 1024)) MiB, its limit is $((limit / 1048576)) MiB"
    fi
done
```

If it prints nothing, there are none. Otherwise raise the limit of each in the
panel, as the customer: edit the mail account there. Or have its owner delete
mail. The limits of all mailboxes of a customer together can't be more than the
mail quota that the reseller gave the customer, so that may have to be raised
first. Mailboxes that are switched off, and those of disabled customers, are not
listed.

On Debian 12 the limits have always counted.

### 4. Check the server

```
./serverplane-migrate --check
```

This changes nothing on the server, and you can repeat it. It downloads the
packages that the installer needs to a temporary directory in `/var/tmp`, and
removes them again.

You are ready when the last line is:

```
This server can be migrated.
```

Otherwise solve what is listed under `Problems, which stop the migration:`, and
check again. These need more than the message says:

| Problem | What to do |
|---|---|
| `Something is mounted at …, so … can't be renamed.` | Unmount it, and change or remove its entry in `/etc/fstab`. With the old path in `/etc/fstab` the server may not start again. |
| `There is not enough room on the filesystem of …` | The message says how much is needed. Make room on that filesystem. |
| `… pending` or `… in error` | Look at the page of the panel that is named. Wait for what is pending; correct or delete what is in error. |
| `The plugin … has not been tested with the migration.` | These [plugins have been tested](../configs/migration/tested-plugins). Uninstall it in the panel. Or add `--allow-untested-plugins` here and in step 7, at your own risk: try it on a copy of the server first. |
| `The panel's login page can't be fetched: …` | The server must be able to open its own panel. Allowing only some addresses in the `server` block of nginx is fine. Take out a password, a redirect to another address, or a `deny` in a `location`. Put it back afterwards. |
| `The installer would stop halfway, because these packages can't be downloaded from …` | Try again later. If it stays, that repository no longer has packages for your release of Debian. |

Read the warnings too. They don't stop the migration:

| Warning | What it means |
|---|---|
| `The database has rows that belong to no account or domain any more.` | Left over from deleted accounts. They do no harm. The message has a query that shows them. |
| `The setting BACKUP_DOMAINS is 0` | Customers' domains are not backed up. See [Customer backups](#customer-backups). |
| `… contain old paths.` and the names of listener files, plugins or settings | They go on working until ServerPlane 2.0.0. Change them after the migration. |

From now until the migration has started, don't install, remove or change
plugins.

### 5. Plan the time

Nobody can use the panel from the beginning to the end. Customers' sites are
down while the installer works. FTP and DNS are interrupted too. Mail is delayed,
not lost.

On a small server with one customer and all packages installed:

| | |
|---|---|
| Whole run | under 2 minutes |
| Customers' sites down | 66 seconds |
| Panel closed | 92 seconds |

Your server will take longer. How much is not known: there are no figures for
servers with many customers. The command itself says that its longest step can
take half an hour. Choose a quiet time, and tell your customers.

Don't start while a backup is running.

## Migrate

### 6. Make a snapshot

Make a snapshot or a full backup of the **whole server**, and be sure that you
can restore it. `--rollback` brings i-MSCP back, but not the
[packages that were changed](#what-is-not-put-back).

### 7. Start it

Use `tmux`, so that you still see what happens when your connection breaks:

```
apt-get install tmux
tmux new -s migrate
```

In it:

```
cd /root/serverplane-1.7.0
./serverplane-migrate
```

It checks the server again, and asks. Type `yes`. Then leave it alone: don't
press Ctrl-C, and don't restart the server.

If your connection breaks, the migration goes on. Log in again and type
`tmux attach -t migrate`.

### 8. Wait for the last line

```
The server runs ServerPlane. Everything has been checked, and the panel is open. --rollback is not possible any more.
```

You are done. Go to [After the migration](#after-the-migration).

If this follows, it is done too, but read the lines that begin with `WARNING:`:

```
But not everything went well: see the warnings above, or in the log.
```

With any other ending, see [When it stops](#when-it-stops).

There is no pause before the end. When the check of the result passes, the
panel opens at once, and there is no way back except your snapshot.

## When it stops

**Customers' sites and mail normally work while the migration is stopped.** Only
the panel is closed. So you have time. But don't leave it like this for days:
until the end, mail to wrong addresses is put off and not refused.

Until you have finished:

- Don't delete `/var/backups/serverplane-migration`. The way back is in it.
- Don't delete `/root/serverplane-1.7.0`.
- Don't run i-MSCP's own installer. ServerPlane's installer,
  `serverplane-reconfigure` and the uninstaller refuse to run:
  `A migration has begun and is not finished, and this would destroy the way back. Nothing was changed.`

You have two ways on. Both can be repeated.

| | |
|---|---|
| `./serverplane-migrate --resume` | Goes on where it stopped. Solve the problem first. |
| `./serverplane-migrate --rollback` | Goes back to i-MSCP. **Take this one if you don't find the cause.** See [Go back](#go-back). |

If you don't know how it ended, or the server was restarted, ask:

```
cd /root/serverplane-1.7.0
./serverplane-migrate --check
```

| Answer | What to do |
|---|---|
| `Another serverplane-migrate is running, or what it started still is.` | It is still at work. Wait. |
| `A migration has begun and is not finished.` | `--resume` or `--rollback` |
| `Going back to i-MSCP is not finished.` | `--rollback` |
| `This server has been moved to ServerPlane, but the panel is still closed.` | `--resume` |
| `This server has been moved to ServerPlane already.` | Nothing. It is done. |
| `This server can be migrated.` | It runs i-MSCP. Nothing is unfinished. |

### Find your message

| It says | What to do |
|---|---|
| `Problems, which stop the migration:` | Nothing was changed. See [step 4](#4-check-the-server). |
| `The server is not as it should be:` | See [The result is not right](#the-result-is-not-right). |
| `The step … could not be taken up again:` | `--resume` can't close the panel or protect mail, and has done nothing. `nginx -t` or `systemctl status postfix` shows why. Repair it, then `--resume`. If it says `A job still holds /var/lock/imscp….lock.`, it has waited 30 minutes for a job of i-MSCP. `lslocks \| grep imscp` shows its process, and `ps -fp` with that number what it is. Wait until it has ended, or end it if it hangs. Then `--resume`. |
| `… hadn't finished after 30 minutes, and was ended.` | The panel's pending work hangs. Look in `/var/log/imscp` for the plugin or the item. Then `--resume` or `--rollback`. |
| `The step Installer failed:` | See [The installer failed](#the-installer-failed). |
| `The step … failed:` | The reason follows. Solve it, then `--resume`. Or `--rollback`. |
| `Since the server was checked there is this:` | Somebody changed something in the panel at the last moment, and it failed. `--resume` doesn't help. Run `--rollback`, correct it in the panel, and begin again. |
| `Only the panel has been closed so far. Go back with --rollback, repair that, and begin anew.` | Do that. |
| `Ended because of the interruption.` | Somebody pressed Ctrl-C or stopped the command. `--resume` or `--rollback`. If it says `Nothing was changed.`, begin again. |
| `Customers' services may not have their files back:` | Sites may be down. Run `--rollback` now. |
| `The server has been moved to ServerPlane and verified, but opening it again failed:` | Solve the reason that follows, then `--resume`. `--rollback` is not possible. |
| `Undoing the step … failed:` | Solve the reason that follows, then `--rollback` again. |

After Ctrl-C you see one of these. In both cases wait until the command has
ended:

- `Interrupted. The step that is at work is finished first`: this can take as long
  as the installer does.
- `Interrupted. This is ended now:`: this takes a few seconds. What was pending is
  done by the next `--resume`, or by the panel after `--rollback`.

### The result is not right

ServerPlane is installed, but the check of the result found a fault. For
example:

```
The server is not as it should be:
 - The service serverplane_traffic doesn't run. See systemctl status serverplane_traffic.
```

1. Look at each line of the list:

   | It says | What to do |
   |---|---|
   | `The service … doesn't run.` | `systemctl status` and `journalctl -u` with its name show why. Correct it, and start the service. |
   | `… finds a fault in its configuration:` | Correct the file that is named. |
   | `The panel's login page …` or `The panel answers, but not with its login page.` | Look in `/var/log/serverplane_panel.log` and in `/var/log/nginx`. |
   | `The number of … is …, and was … before the migration.` | Something is missing. Run `--rollback`. |
   | `The plugin … isn't enabled any more.` | [Open the panel for yourself](#open-the-panel-for-yourself), and enable it in Settings / Plugins. |
   | `… pending` or `… in error` | [Open the panel for yourself](#open-the-panel-for-yourself), and look at the page that is named. |
   | `cron ignores …, because there is no user …` | Correct the user's name in that file. |
   | `Postfix doesn't know …`, `… of version 1.6 …`, `… has the entry …`, `Couldn't check …` | Run `--resume` once. If it says the same again, run `--rollback`. |

2. Check again:

   ```
   ./serverplane-migrate --resume
   ```

   This doesn't install anything again. If all is well, the panel opens.

3. If the same line comes back and you can't solve it:

   ```
   ./serverplane-migrate --rollback
   ```

### The installer failed

1. Find its errors:

   ```
   grep -a -A3 'ERROR.*::' /var/backups/serverplane-migration/migrate.log | tail -20
   ```

2. Often it is something outside, such as a name server or a repository that
   doesn't answer. Solve it. Then:

   ```
   ./serverplane-migrate --resume
   ```

   This runs the installer again, and sites are down again for that time.

3. If you don't find the cause, run `./serverplane-migrate --rollback`.

### Open the panel for yourself

While the migration is unfinished, the panel answers `403 Forbidden` to
everybody except the server itself. You get in with a tunnel. On your own
computer:

```
ssh -L 8880:127.0.0.1:8880 root@your-server
```

Leave it open, and go to `http://localhost:8880/` in your browser.

If your panel uses HTTPS, this leads you to its public address, which answers
`403 Forbidden`. Take the port for HTTPS instead:

```
ssh -L 8443:127.0.0.1:8443 root@your-server
```

Go to `https://localhost:8443/`. The browser warns you, because the certificate is
for the panel's name and not for `localhost`. Go on all the same: the connection
goes through your tunnel.

If your panel has other ports, use those.

What you change in the panel is lost if you go back with `--rollback`.

This doesn't work if the panel listens on only one address of the server. To
see that, run `ss -ltn` on the server: it must show `0.0.0.0:8880` or `*:8880`,
or the same with `8443`.
If not, and you need the panel, go back.

### Logs and copies

All is in `/var/backups/serverplane-migration`, for root only:

| | |
|---|---|
| `migrate.log` | Everything the command and the installer said |
| `files/`, `sql/` | The old files and the panel's database |
| `replaced/` | After a rollback: files that somebody had changed in the meantime |

### Report a bug

Write to the [issue tracker](https://github.com/saygoweb/serverplane/issues).
Say which release of Debian and which version of i-MSCP you have, and quote the
message. **Don't attach `migrate.log` unread**: it has the names of customers'
domains.

## Go back

You can go back until the result has been checked and found right. After that
`--rollback` is refused, and only your snapshot helps.

```
cd /root/serverplane-1.7.0
./serverplane-migrate --rollback
```

If nginx has a fault in its configuration (`nginx -t`), repair that first.
Otherwise the way back can't be finished.

It took 17 seconds on the small server above. Once begun it can't be
interrupted. It is done when you see:

```
The server runs i-MSCP again, and the panel is open.
```

Mail that has arrived in the meantime is kept. So are customers' files and
databases.

### What is not put back

- **Packages.** The command lists those that were removed, added or changed. If
  a service or the panel needs one that was removed, install it again. This is
  likely if your panel used PHP 7.3.
- **Files that you or others have changed in the meantime.** They stay. If the
  installer had changed the same file too, you get the old one, and yours is in
  `/var/backups/serverplane-migration/replaced`. The command lists both kinds.
- **SQL users** that were made or changed in the meantime. They stay.
- **Some automatic replies.** If Postfix can't deliver them by their new
  address, they are put on hold and named. `mailq` shows them.

### Try again

Solve the cause, then begin with [step 4](#4-check-the-server). The old backup
is not deleted. It gets the date in its name, such as
`/var/backups/serverplane-migration-20270102-045121`.

## After the migration

1. Log in to the panel. Everybody has to log in again.
2. Look at a few sites, and send and receive a mail.
3. If you took rules out of nginx' configuration for the panel, put them back.
4. Change your backup program, monitoring and scripts to the
   [new names](#what-has-a-new-name).
5. Do you have plugins or listener files of your own? Read
   [what changes for them](1.7.x_errata.md).

From now on you update with `serverplane-autoinstall`, as the
[installation guide](Debian/INSTALL.md#serverplane-upgrade) says.

### What has a new name

| | Old | New |
|---|---|---|
| Configuration | `/etc/imscp/imscp.conf` | `/etc/serverplane/serverplane.conf` |
| Key of the database password | `/etc/imscp/imscp-db-keys` | `/etc/serverplane/serverplane-db-keys` |
| Program | `/var/www/imscp` | `/var/www/serverplane` |
| Logs | `/var/log/imscp` | `/var/log/serverplane` |
| Log of the panel's PHP | `/var/log/imscp_panel.log` | `/var/log/serverplane_panel.log` |
| Data | `/var/local/imscp` | `/var/local/serverplane` |
| DNS zones | `/var/cache/bind/imscp` | `/var/cache/bind/serverplane` |
| Postfix tables | `/etc/postfix/imscp` | `/etc/postfix/serverplane` |
| Dovecot additions | `/etc/dovecot/imscp.d` | `/etc/dovecot/serverplane.d` |
| Jobs | `/etc/cron.d/imscp` | `/etc/cron.d/serverplane` |
| Services | `imscp_daemon`, `imscp_panel`, `imscp_traffic`, `imscp_mountall` | `serverplane_daemon`, `serverplane_panel`, `serverplane_traffic`, `serverplane_mountall` |
| Commands | `imscp-…`, such as `imscp-reconfigure` | `serverplane-…`, such as `serverplane-reconfigure` |
| System user and group | `imscp` | `serverplane` |
| Firewall chains | `IMSCP_INPUT`, `IMSCP_OUTPUT` | `SERVERPLANE_INPUT`, `SERVERPLANE_OUTPUT` |

The old directories, the configuration and key files, the commands and the
services still work by their old names, until ServerPlane 2.0.0. These do
**not**: the system user and group, the jobs file, the panel's log and the
firewall chains.

These keep their old names:

- the panel's database and its SQL user
- RainLoop's data directory, `rainloop/imscp`

### Customer backups

If the check warned about `BACKUP_DOMAINS`, customers' domains are not backed
up. To turn that on:

```
perl /var/www/serverplane/engine/setup/serverplane-reconfigure --reconfigure backup
```

### Remove the backup

Keep it for some days. It takes space, and it has passwords in it. The release
is not needed any more either. When all is well:

```
rm -r /var/backups/serverplane-migration
rm -r /root/serverplane-1.7.0 /root/serverplane-1.7.0.tar.gz
```

If you went back and tried again, there are also directories with a date, such
as `/var/backups/serverplane-migration-20270102-045121`. Remove them too.

## What is not tested

Tested: Debian 12 and 13, with i-MSCP 1.6.0 and 1.6.9, on small servers with
Apache and PHP-FPM, Postfix, Dovecot, ProFTPD, BIND and a local SQL server.

Nobody has tried it with:

- servers with many customers
- Courier. It has no test for its configuration, so look at it yourself after
  the migration
- a remote SQL server
- vsftpd, or webmail (Roundcube, RainLoop)
- i-MSCP 1.5.3 and older, by way of Debian 12 and 1.6.9
- a panel that is reached only by IPv6
- Debian 10 and 11

If yours is one of these, try it on a copy of the server first.
