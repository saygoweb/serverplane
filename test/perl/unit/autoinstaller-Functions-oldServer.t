#!/usr/bin/perl

# Unit tests for autoinstaller::Functions::isOldServer(): the installer must
# refuse a server that runs i-MSCP (old name), which it would otherwise take for
# an empty one, and must accept a server that serverplane-migrate has moved.
#
# Run with: test/run.sh unit test/perl/unit/autoinstaller-Functions-oldServer.t

use strict;
use warnings;
use autoinstaller::Functions;
use File::Basename 'dirname';
use File::Path 'make_path';
use File::Temp;
use Test::More;

# A server's files in a temporary directory; "-> target" makes a link
sub server
{
    my ( %files ) = @_;
    my $root = File::Temp->newdir();
    for my $path ( sort keys %files ) {
        make_path( dirname( "$root$path" ));
        if ( $files{$path} =~ /^-> (.+)/ ) {
            symlink $1, "$root$path" or die "$path: $!";
            next;
        }
        open my $h, '>', "$root$path" or die "$path: $!";
        print {$h} $files{$path};
        close $h;
    }
    $root;
}

sub isOld
{
    my $root = server( @_ );
    autoinstaller::Functions::isOldServer( "$root" );
}

my $conf    = "BuildDate = 1\n";
my $OLD_ETC = '/etc/imscp';       # old name
my $CONF    = 'imscp.conf';       # old name
my $BACKUP  = 'imscpOld.conf';    # old name

ok !isOld(), 'nothing installed';
ok isOld( "$OLD_ETC/$CONF" => $conf ), 'an old server';
ok isOld( "$OLD_ETC/$BACKUP" => $conf ), 'an interrupted old installation';
ok isOld( "$OLD_ETC/$CONF" => $conf, "$OLD_ETC/$BACKUP" => $conf ),
    'an interrupted old update';
ok !isOld( '/etc/serverplane/serverplane.conf' => $conf ), 'a ServerPlane server';
ok !isOld(
    '/etc/serverplane/serverplane.conf' => $conf,
    "/etc/serverplane/$CONF"            => '-> serverplane.conf',
    $OLD_ETC                            => '-> serverplane'
), 'a migrated server, with links under the old names';
ok !isOld(
    '/etc/serverplane/serverplane.conf' => $conf,
    "/etc/serverplane/$CONF"            => $conf,
    $OLD_ETC                            => '-> serverplane'
), 'a migration that has converted the configuration';
ok isOld( "/etc/serverplane/$CONF" => $conf, $OLD_ETC => '-> serverplane' ),
    'a migration that has not yet converted the configuration';
ok isOld( "/etc/serverplane/$BACKUP" => $conf, $OLD_ETC => '-> serverplane' ),
    'the same, of an interrupted installation';
ok !isOld(
    "/etc/serverplane/$CONF"   => '-> serverplane.conf',
    "/etc/serverplane/$BACKUP" => '-> serverplane.conf',
    $OLD_ETC                   => '-> serverplane'
), 'the links of a migrated server, dangling without serverplane.conf';
# Relative, to stay under the temporary directory
ok isOld( $OLD_ETC => '-> ../srv/imscp-conf', "/srv/imscp-conf/$CONF" => $conf ), # old name
    "an old server whose directory is the administrator's own link";
ok !isOld( "$OLD_ETC/$CONF" => '-> gone.conf' ), 'a dangling configuration file';
ok !isOld( $OLD_ETC => '-> serverplane' ), 'a dangling link for the old directory';
ok isOld( "$OLD_ETC/$CONF" => $conf, '/etc/serverplane/serverplane.conf' => '-> gone.conf' ),
    'a dangling serverplane.conf is no ServerPlane installation';
ok !isOld( "$OLD_ETC/plugins.conf" => $conf ), 'an old directory without a configuration';

done_testing();
