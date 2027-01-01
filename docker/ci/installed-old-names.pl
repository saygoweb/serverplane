#!/usr/bin/perl

# The old names on an installed server: docker/ci/lib.sh runs this in one, as
# root. Every name that ServerPlane::InstalledNames lists must be there and lead
# to the new one, and nothing else may have an old name.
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

# Plugins' CI needs these two. They are the image's, not the installer's: see
# docker/Dockerfile.
push @links, map { [ "$_->[0]/imscp-$_->[1]", "$_->[0]/serverplane-$_->[1]" ] } # old name
    [ '/var/www', 'plugins' ], [ '/usr/local/lib', 'docker' ];

for ( @links ) {
    my ( $old, $new ) = @{ $_ };
    $allowed{$old} = 1;
    # The installer's cache directory is not on every server
    next if $old eq '/var/cache/imscp' && !-e $new && !-l $old; # old name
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

# 2. What else has an old name

my $seen = 0;
sub check
{
    my ( $path ) = @_;
    $seen++;
    return if $allowed{$path} || ( split '/', $path )[-1] !~ $name;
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
        if ( $_ eq "$www/gui/vendor" ) {
            # Composer's, with the packages imscp/roundcube and imscp/rainloop # old name
            $File::Find::prune = 1;
        } elsif ( $_ =~ $stub ) {
            $stubs{$_} = 1;
            $File::Find::prune = 1 if -d;
        } else {
            check( $_ );
        }
    }
}, $www );
push @wrong, "the old names of the code are missing from $www" unless %stubs;
$seen > 1000 or die "only $seen files found\n";

for ( [ 'passwd', 'user' ], [ 'group', 'group' ] ) {
    my ( $database, $what ) = @{ $_ };
    my @entries = `getent $database` or die "getent $database failed\n";
    /^([^:]*)/ && $1 =~ $name && push @wrong, "the $what $1 has an old name" for @entries;
}

my %service = map { ( "$_->[0].service" => 1 ) } @services;
my %units;
for my $list ( 'list-unit-files', 'list-units --all' ) {
    my @units = `systemctl $list --no-legend --plain` or die "systemctl $list failed\n";
    /^(\S+)/ && $1 =~ $name && !$service{$1} && $units{$1}++ for @units;
}
push @wrong, "the unit $_ has an old name" for sort keys %units;

print "$_\n" for @wrong;
printf "%d old names checked, %d files searched\n", @links + @services, $seen;
exit( @wrong ? 1 : 0 );
