#!/usr/bin/perl

# The old names on an installed server: docker/ci/lib.sh runs this in one, as
# root. Every name that ServerPlane::InstalledNames lists must be there and lead
# to the new one, and nothing else may have an old name.
#
# A server that serverplane-migrate has turned into ServerPlane keeps a few more.
#
# The lists come from the module that is installed on the server.

use strict;
use warnings;
use Cwd 'realpath';
use File::Basename 'dirname';
use File::Find 'find';
use lib '/var/www/serverplane/engine/PerlLib', '/var/www/serverplane/engine/PerlVendor';
use ServerPlane::InstalledNames;

my $name = qr/i-?mscp/i;
my $www = '/var/www/serverplane';
my ( @wrong, %allowed );

# 1. What the module lists

my @services = ServerPlane::InstalledNames::services();
my @links = (
    ServerPlane::InstalledNames::directories(),
    ServerPlane::InstalledNames::files(),
    ServerPlane::InstalledNames::commands(),
    map { [ "/etc/init.d/$_->[0]", "/etc/init.d/$_->[1]" ] } @services
);
@services && @links > @services or die "ServerPlane::InstalledNames lists nothing\n";

my $migrated = -d '/var/backups/serverplane-migration';

# Plugins' CI needs these two. They are the image's, not the installer's: see
# docker/Dockerfile. An image from before the rename has them by the old name.
push @links, map { [ "$_->[0]/imscp-$_->[1]", "$_->[0]/serverplane-$_->[1]" ] } # old name
    [ '/var/www', 'plugins' ], [ '/usr/local/lib', 'docker' ] unless $migrated;

# What local files may lead to, on a server that had it
push @links, map { [ "$_/imscp", "$_/serverplane" ] } grep { -d "$_/serverplane" } '/etc/apache2', '/etc/vsftpd' # old name
    if $migrated;

# And this one in the directory of the second
$allowed{'/usr/local/lib/serverplane-docker/install-imscp.sh'} = 1; # old name

# What is not on every server: the installer's cache directory, and the
# certificate of the mail and FTP services, which the CI image has without SSL
my %optional = ( '/var/cache/imscp' => 1 ); # old name
open my $conf, '<', '/etc/serverplane/serverplane.conf' or die "serverplane.conf: $!";
$optional{'/etc/serverplane/imscp_services.pem'} = 1 # old name
    if grep /^SERVICES_SSL_ENABLED\s*=\s*no\s*$/, <$conf>;
close $conf;

for ( @links ) {
    my ( $old, $new ) = @{ $_ };
    $allowed{$old} = 1;
    next if $optional{$old} && !-e $new && !-l $old;
    my ( $is, $want ) = ( realpath( $old ), realpath( $new ));
    push @wrong, "$old is missing" and next unless -l $old;
    push @wrong, "$old does not lead to $new" unless -e $new && ( $is // '' ) eq ( $want // '' );
}

for ( @services ) {
    my ( $old, $new ) = @{ $_ };
    # The links that systemd makes for the Alias= line of an enabled unit
    $allowed{"/etc/systemd/system/$old.service"} = 1;
    my ( $id ) = `systemctl show --property=Id $old.service` =~ /^Id=(.*)$/m;
    push @wrong, "the service $old is not $new" unless ( $id // '' ) eq "$new.service";
}

# The external webmail packages, where they are installed, have files of their
# own by the old name: path => package. RainLoop's directory is not searched.
my %package = (
    '/etc/cron.d/imscp_roundcube'             => 'roundcube', # old name
    '/etc/logrotate.d/imscp_roundcube'        => 'roundcube', # old name
    '/etc/nginx/imscp_roundcube.conf'         => 'roundcube', # old name
    '/etc/nginx/imscp_rainloop.conf'          => 'rainloop', # old name
    "$www/gui/data/persistent/rainloop/imscp" => 'rainloop' # old name
);
for ( keys %package ) {
    $allowed{$_} = 1 if -d "$www/gui/vendor/imscp/$package{$_}"; # old name
}

# So has the plugin SGW_ApacheCache, which migrate-fixture.sh installs
my @cacheUnits = map { "imscp-htcacheclean.$_" } qw/ service timer /; # old name
if ( -d "$www/gui/plugins/SGW_ApacheCache" ) {
    $allowed{$_} = 1 for '/usr/local/sbin/imscp-htcacheclean', '/var/cache/apache2/imscp', # old name
        map { ( "/etc/systemd/system/$_", "/etc/systemd/system/timers.target.wants/$_" ) } @cacheUnits;
} else {
    @cacheUnits = ();
}

# 2. What else has an old name

# The databases keep their names and the old logs stay where they are. The image
# has the checkout and the scripts of its version, and /run is empty after a
# restart.
my $kept = $migrated ? qr{
    ^(?:
        /var/lib/mysql/imscp(?:_pma|_rainloop|_roundcube)?  # old name
        | /var/log/(?:serverplane/)?imscp[^/]*              # old name
        | /var/www/imscp-(?:git|plugins)                    # old name
        | /usr/local/lib/imscp-docker(?:/.*)?               # old name
        | /run/imscp                                        # old name
        | /run/lock/imscp[^/]*\.lock                        # old name
        | /run/systemd/units/invocation:imscp_\w+\.service  # old name
    )$
}x : qr/(?!)/;

my $seen = 0;
sub check
{
    my ( $path ) = @_;
    $seen++;
    return if $allowed{$path} || $path =~ $kept || ( split '/', $path )[-1] !~ $name;
    push @wrong, "$path has an old name";
}

# Not through links: what is behind one is found under its own name
find(
    { no_chdir => 1, wanted => sub { check( $_ ); } },
    qw{ /etc /usr/local /run /var/log /var/lib /var/cache /var/local }
);
check( $_ ) for glob '/var/www/* /var/www/.[!.]*';

# The old names of the code, kept for plugins until ServerPlane 2.0.0
my $stub = qr{
    ^\Q$www\E/(?:
        engine/PerlLib/iMSCP                                # old name
        | gui/include/imscp-lib\.php                        # old name
        | gui/library/imscp-lib\.php                        # old name
        | gui/public/admin/imscp_(?:debugger|updates)\.php  # old name
        | gui/themes/default/assets/js/imscp(?:\.min)?\.js  # old name
    )$
}x;
my %stubs;
find( {
    no_chdir => 1,
    wanted   => sub {
        if ( $_ eq "$www/gui/vendor" || $_ eq "$www/gui/data/persistent/.composer/cache" ) {
            # Composer's, with the packages imscp/roundcube and imscp/rainloop # old name
            $File::Find::prune = 1;
        } elsif ( $_ =~ $stub ) {
            $stubs{$_} = 1;
            $File::Find::prune = 1 if -d;
        } else {
            check( $_ );
            $File::Find::prune = 1 if $allowed{$_} && -d; # RainLoop's
        }
    }
}, $www );
push @wrong, "the old names of the code are missing from $www" unless %stubs;
$seen > 1000 or die "only $seen files found\n";

for ( [ 'passwd', 'user' ], [ 'group', 'group' ] ) {
    my ( $database, $what ) = @{ $_ };
    my @entries = `getent $database` or die "getent $database failed\n";
    push @wrong, "the $what $_ has an old name" for grep { $_ =~ $name } map { /^([^:]+)/ } @entries;
}

my %service = map { ( $_ => 1 ) } @cacheUnits, map { "$_->[0].service" } @services;
my %units;
for my $list ( 'list-unit-files', 'list-units --all' ) {
    my @units = `systemctl $list --no-legend --plain` or die "systemctl $list failed\n";
    $units{$_}++ for grep { $_ =~ $name && !$service{$_} } map { /^(\S+)/ } @units;
}
push @wrong, "the unit $_ has an old name" for sort keys %units;

print "$_\n" for @wrong;
printf "%d old names checked, %d files searched\n", @links + @services, $seen;
exit( @wrong ? 1 : 0 );
