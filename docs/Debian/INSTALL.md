# ServerPlane installation on Debian

## Supported Debian versions

- Debian Bookworm (12.x)
- Debian Trixie (13.x)

Debian Buster (10.x) and Debian Bullseye (11.x) have reached their end of life
and are not supported. ServerPlane can't be newly installed there, because
packages.sury.org has removed its PHP packages for both.

## Installation

### 1. Make sure that your distribution is up-to-date

```
apt-get update
apt-get --assume-yes --auto-remove --no-install-recommends dist-upgrade
```

### 2. Install the pre-required packages

```
apt-get -y --auto-remove --no-install-recommends install ca-certificates \
debconf-i18n perl whiptail wget
```

Most servers have `debconf-i18n` already. A minimal Debian 12, such as that of a
container, doesn't, and the installer fails there without it.

### 3. Download and un-tar the distribution files

Replace `<release_tag>` with a version from the
[releases page](https://github.com/saygoweb/serverplane/releases).

```
cd /usr/local/src
wget -O serverplane-<release_tag>.tar.gz \
    https://github.com/saygoweb/serverplane/archive/refs/tags/<release_tag>.tar.gz
tar -xzf serverplane-<release_tag>.tar.gz
```

### 4. Change to the newly created directory

```
cd serverplane-<release_tag>
```

### 5. Install ServerPlane by running its installer

```
perl serverplane-autoinstall -d
```

Note that by default, not all setup dialogs are displayed, that is, those for
which a default value is available. If you want force the installer to display
all setup dialogs, you need to pass the `--reconfigure` option, without any
argument, to the installer.

You can have a look at the [preseeding template file](../preseed.pl) to know
the default values used by the installer.

## ServerPlane Upgrade

**Does the server have a version before 1.7.0?** Then don't follow this section,
but the [migration guide](../migration.md).

### 1. Make sure to read the errata file

Before upgrading, you must not forget to read the
[errata file](https://github.com/saygoweb/serverplane/blob/<release_tag>/docs/<release_branch>_errata.md)

### 2. Make sure to make a backup of your data

Before any upgrade attempt it is highly recommended to make a backup of the
following directories:

```
/var/www/virtual
/var/mail/virtual
```

These directories hold the data of your customers and it is really important to
backup them for an easy recovering in case something goes wrong during upgrade.

### 3. Make sure that your distribution is up-to-date

```
apt-get update
apt-get --assume-yes --auto-remove --no-install-recommends dist-upgrade
```

### 4. Download and un-tar the distribution files

```
cd /usr/local/src
wget -O serverplane-<release_tag>.tar.gz \
    https://github.com/saygoweb/serverplane/archive/refs/tags/<release_tag>.tar.gz
tar -xzf serverplane-<release_tag>.tar.gz
```

### 5. Change to the newly created directory

```
cd serverplane-<release_tag>
```

### 6. Update ServerPlane by running its installer

```
perl serverplane-autoinstall -d
```
