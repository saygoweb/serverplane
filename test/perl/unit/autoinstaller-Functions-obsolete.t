#!/usr/bin/perl

# Unit tests for autoinstaller::Functions::_removeObsoleteFiles(): on a server
# that was migrated from i-MSCP the old directories are links to the new ones,
# and what is behind them is in use.

use strict;
use warnings;
use autoinstaller::Functions;
use File::Basename 'dirname';
use File::Find 'find';
use File::Path 'make_path';
use File::Temp;
use Test::More;

# A server's files in a temporary directory; "-> target" makes a link
sub server
{
    my ( %files ) = @_;
    my $root = File::Temp->newdir();
    while ( my ( $path, $content ) = each %files ) {
        make_path( dirname( "$root$path" ));
        if ( $content =~ /^-> (.+)/ ) {
            symlink $1, "$root$path" or die "$path: $!";
            next;
        }
        open my $h, '>', "$root$path" or die "$path: $!";
        print {$h} $content;
        close $h;
    }
    $root;
}

sub left
{
    my ( $root ) = @_;
    my @files;
    find( { no_chdir => 1, wanted => sub { push @files, substr( $_, length $root ) if -l || -f } }, "$root" );
    [ sort @files ];
}

# Run it with the configuration of a server whose directories have this name
sub cleanup
{
    my ( $root, $name ) = @_;
    no warnings 'once';
    local %::serverplaneConfig = (
        CACHE_DATA_DIR      => "$root/var/cache/$name",
        CONF_DIR            => "$root/etc/$name",
        LOG_DIR             => "$root/var/log/$name",
        GUI_ROOT_DIR        => "$root/var/www/$name/gui",
        SERVERPLANE_HOMEDIR => "$root/var/local/$name"
    );
    is( autoinstaller::Functions::_removeObsoleteFiles( "$root" ), 0, 'it succeeds' );
    left( $root );
}

my %live = (
    '/etc/serverplane/serverplane.conf'                         => 'x',
    '/etc/serverplane/listeners.d/mine.pl'                      => 'x',
    '/etc/serverplane/postfix/postfix.data'                     => 'x',
    '/usr/local/lib/serverplane_panel/serverplane_panel_reopenlogs' => 'x',
    '/var/local/serverplane/.composer/auth.json'                => 'x',
    '/var/local/serverplane/composer.phar'                      => 'x',
    '/var/local/serverplane/packages/mine'                      => 'x',
    '/var/local/serverplane/traffic_index.db'                   => 'x',
    '/var/log/serverplane/serverplane-rqst-mngr.log'            => 'x',
    '/var/www/serverplane/gui/data/persistent/plugins/x'        => 'x',
    '/var/www/serverplane/gui/vendor/imscp/roundcube/x'         => 'x'
);
my %links = (
    '/etc/imscp'                      => '-> serverplane',
    '/usr/local/lib/imscp_panel'      => '-> serverplane_panel',
    '/var/local/imscp'                => '-> serverplane',
    '/var/log/imscp'                  => '-> serverplane',
    '/var/www/imscp'                  => '-> serverplane'
);
my $kept = [ sort keys %live, keys %links ];

is_deeply( cleanup( server( %live, %links ), 'serverplane' ), $kept, 'nothing is removed through a link' );
is_deeply( cleanup( server( %live, %links ), 'imscp' ), $kept, '  nor with the old names in the configuration' );

my %obsolete = (
    '/etc/default/imscp_panel'                             => 'x',
    '/etc/serverplane/frontend/imscp_php.conf'             => 'x',
    '/etc/serverplane/hooks.d/x.pl'                        => 'x',
    '/etc/serverplane/imscp.old.conf'                      => 'x',
    '/etc/serverplane/vsftpd/imscp_pthread_cancel.patch'   => 'x',
    '/var/www/serverplane/gui/vendor/imscp/phpmyadmin/x'   => 'x'
);
is_deeply( cleanup( server( %live, %links, %obsolete ), 'serverplane' ), $kept,
    'obsolete files are removed by their own path' );

is_deeply(
    cleanup( server( %live,
        '/usr/local/lib/imscp_panel/imscp_panel_checkconf' => 'x',
        '/var/local/imscp/.composer/x'                     => 'x',
        '/var/local/imscp/composer.phar'                   => 'x',
        '/var/local/imscp/packages/x'                      => 'x'
    ), 'serverplane' ),
    [ sort keys %live ],
    '  and so are those of a real directory with an old name'
);

done_testing();
