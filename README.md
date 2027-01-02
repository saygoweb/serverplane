## ServerPlane

ServerPlane is open source software (OSS) for shared hosting environments
management on Linux servers. It comes with a large choice of modules for various services such as Apache2, ProFTPd,
Dovecot, Courier, Bind9, and can be easily extended through plugins, or
listener files using its events-based API.

ServerPlane has been designed for professional Hosting Service Providers
(HSPs), Internet Service Providers (ISPs) and IT professionals.

ServerPlane is derived from i-MSCP (internet Multi Server Control Panel),
© 2010-2020 Laurent Declercq.

### Source & releases

* [Repository](https://github.com/saygoweb/serverplane)
* [Releases](https://github.com/saygoweb/serverplane/releases)

### Supported systems

Debian 12 and 13. Debian 10 and 11 have reached their end of life and are not
supported. Bug reports for them are accepted on a best effort basis.

### Moving a server to ServerPlane

Does your server run i-MSCP? <!-- old name -->
Don't use the installer. Follow the [migration guide](./docs/migration.md): one
command turns the server into a ServerPlane server, and sites, mail and
databases stay. What changes for plugins, listener files and scripts is in the
[errata of 1.7](./docs/1.7.x_errata.md).

### Installation instructions

* [Debian](./docs/Debian/INSTALL.md)
* [Devuan](./docs/Devuan/INSTALL.md)
* [Ubuntu](./docs/Ubuntu/INSTALL.md)

### Bug reports

[GitHub issues](https://github.com/saygoweb/serverplane/issues)

### License

Unless otherwise stated all source code is licensed under LGPL 2.1 and has the
following copyright:

```
    © 2010-2020, Laurent Declercq (i-MSCP™)
    All rights reserved
```

i-MSCP is a trademark of its owner. ServerPlane is not affiliated with it.

The product name is set in [Manrope](https://github.com/google/fonts/tree/main/ofl/manrope),
which is licensed under the SIL Open Font License 1.1. The full text is in
[design/logo/font/OFL.txt](./design/logo/font/OFL.txt).
