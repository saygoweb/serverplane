=head1 NAME

 ServerPlane::Migration::Names - What has an old name on the server that is being migrated

=cut

# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

package ServerPlane::Migration::Names;

use strict;
use warnings;
use ServerPlane::Compat;
use ServerPlane::InstalledNames;
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ expand isThere linkTo slurp /;

=head1 DESCRIPTION

 ServerPlane::InstalledNames has the names that stay, as links. Here are those
 that only version 1.6 has, and the conversion of what is in files.

=cut

# The system user and its group
use constant {
    OLD_USER => 'imscp', # old name
    NEW_USER => 'serverplane',
    OLD_CONF => '/etc/imscp', # old name
    OLD_ROOT => '/var/www/imscp', # old name
    OLD_HOME => '/var/local/imscp', # old name
    OLD_CRON => '/etc/cron.d/imscp', # old name
    NEW_CRON => '/etc/cron.d/serverplane'
};

# Jobs whose locks the installer of 1.6 takes, too. That of the engine has no
# further name.
my @JOBS = (
    'imscp', # old name
    ( map { "imscp-$_" } # old name
        qw/ backup-all backup-imscp disable-accounts dsk-quota rkhunter-cron srv-traff vrl-traff / ), # old name
    'awstats_updateall.pl'
);

# Files of the system that the installer writes under the new name. They are
# renamed, and not removed, because the services that customers use need some of
# them when the server is restarted before the installer has run.
my @RENAMED = (
    '/etc/apt/preferences.d/imscp', # old name
    '/etc/logrotate.d/imscp', # old name
    '/etc/mysql/conf.d/imscp.cnf', # old name
    '/etc/netplan/99-imscp-*.yaml', # old name
    '/etc/nginx/conf.d/imscp_php.conf', # old name
    '/etc/sysctl.d/imscp.conf', # old name
    '/etc/systemd/system/*.service.d/imscp-postfix-chroot.conf', # old name
    '/var/lib/apache2/conf/enabled_by_admin/00_imscp', # old name
    '/var/lib/apache2/module/enabled_by_admin/fcgid_imscp' # old name
);

# The same, with a link in another directory that enables them: [ directory of
# the files, directory of the links, name ]
my @ENABLED = (
    [ '/etc/apache2/conf-available', '/etc/apache2/conf-enabled', '00_imscp.conf' ], # old name
    [ '/etc/apache2/mods-available', '/etc/apache2/mods-enabled', 'fcgid_imscp.conf' ], # old name
    [ '/etc/apache2/mods-available', '/etc/apache2/mods-enabled', 'fcgid_imscp.load' ] # old name
);

# What belongs to the panel and to nothing else, and is removed
my @REMOVED = (
    '/etc/apt/apt.conf.d/90imscp', # old name
    '/etc/logrotate.d/imscp_panel', # old name
    '/etc/tmpfiles.d/imscp_panel.conf', # old name
    ( map { my $service = $_->[0]; (
        "/etc/rc?.d/???$service",
        "/etc/init.d/$service",
        "/etc/default/$service",
        "/etc/init/$service.conf",
        "/etc/init/$service.override",
        "/etc/systemd/system/*.wants/$service.service",
        "/etc/systemd/system/$service.service"
    ) } ServerPlane::InstalledNames::services()),
    '/usr/local/etc/imscp_panel', # old name
    '/usr/local/lib/imscp_panel', # old name
    '/usr/local/sbin/imscp_panel', # old name
    '/usr/local/sbin/imscp-dpkg-post-invoke.pl' # old name
);

# What other files include or name until the installer has written these anew. It
# goes only then.
my @REPLACED = (
    '/etc/apache2/.imscp_awstats', # old name
    '/etc/nginx/imscp_monstaftp.conf', # old name
    '/etc/nginx/imscp_pma.conf', # old name
    '/etc/imscp/apache/00_imscp.conf', # old name
    '/etc/imscp/cron/imscp', # old name
    '/etc/imscp/frontend/imscp_fastcgi.nginx', # old name
    '/etc/imscp/frontend/imscp_php.nginx', # old name
    '/etc/imscp/mysql/imscp.cnf', # old name
    '/etc/imscp/dovecot/working/imscp-dovecot-quota.sh' # old name
);

# Paths that only ServerPlane has and that are in no directory with the old name.
# What is written in the directories of the backup isn't here.
my @NEW = (
    '/usr/local/etc/serverplane_panel',
    '/usr/local/lib/serverplane_panel',
    '/usr/local/sbin/serverplane_panel',
    '/usr/local/sbin/serverplane-dpkg-post-invoke.pl',
    '/run/serverplane',
    '/run/serverplane_daemon.pid'
);

=head1 PUBLIC FUNCTIONS

=over 4

=item jobs( ), newJobs( )

 Return list Paths of the locks of the engine and of its scripts

=cut

sub jobs
{
    map { "/var/lock/$_.lock" } @JOBS;
}

sub newJobs
{
    map { s/imscp/serverplane/gr } jobs(); # old name
}

=item renamed( $context )

 Return list of [ $old, $new ], the files to rename that have either name now

=cut

sub renamed
{
    my ( $context ) = @_;

    my %new = map { $_ => _new( $_ ) } expand( $context, @RENAMED );
    for my $pattern ( @RENAMED ) {
        $new{ s{serverplane(?=[^/]*\z)}{imscp}r } = $_ for expand( $context, _new( $pattern )); # old name
    }
    map { [ $_, $new{$_} ] } sort keys %new;
}

=item enabled( )

 Return list of [ $oldFile, $newFile, $oldLink, $newLink ]

=cut

sub enabled
{
    map {
        my ( $files, $links, $name ) = @{ $_ };
        [ map { ( $_, _new( $_ )) } "$files/$name", "$links/$name" ];
    } @ENABLED;
}

=item renamable( ), removed( ), replaced( ), added( )

 Return list Absolute paths, in the first two some with wildcards

=cut

sub renamable
{
    @RENAMED;
}

sub removed
{
    @REMOVED;
}

sub replaced
{
    @REPLACED;
}

sub added
{
    @NEW;
}

=item found( $context, $path )

 Where a directory of the backup is now. By its old name there is only a link,
 once the step Directories has renamed it

 Param string $path Absolute path of anything on the server
 Return string|undef What to look at for it. undef for a directory that is found
                     by its old name

=cut

sub found
{
    my ( $context, $path ) = @_;

    for ( ServerPlane::Migration->directories()) {
        my ( $old, $new ) = @{ $_ };
        next unless $path eq $old || $path eq $new;
        my ( $link, $directory ) = map { $context->path( $_ ) } $old, $new;
        next unless linkTo( $link, $directory ) && isThere( $directory );
        return $path eq $old ? $directory : undef;
    }
    $context->path( $path );
}

=item account( $context, $database, $name )

 Not with getpwnam(): only what is in the files can be renamed

 Param string $database passwd or group
 Return arrayref|undef The fields of its line

=cut

sub account
{
    my ( $context, $database, $name ) = @_;

    my ( $line ) = slurp( $context->path( "/etc/$database" )) =~ /^(\Q$name\E:.*)$/m or return undef;
    [ split /:/, $line, -1 ];
}

=item convertPath( $value )

 Param string $value Value of a setting
 Return string The value with the new name of a directory, if it is a path that
               begins with an old one

=cut

sub convertPath
{
    my ( $value ) = @_;

    for ( ServerPlane::Migration->directories()) {
        my ( $old, $new ) = @{ $_ };
        return $value if $value =~ s{^\Q$old\E(?=/|\z)}{$new};
    }
    $value;
}

=item convertSettings( $content )

 Param string $content Content of a configuration file: lines with "NAME = value"
 Return string The same with the new names of the settings, of the directories at
               the beginning of values, and of the system user and group

=cut

sub convertSettings
{
    my ( $content ) = @_;

    my $settings = ServerPlane::InstalledNames::settings();
    $content =~ s{^([ \t]*)([A-Za-z0-9_]+)([ \t]*=[ \t]*)(.*?)([ \t\r]*)$}{
        my ( $indent, $name, $equals, $value, $end ) = ( $1, $2, $3, $4, $5 );
        $name = $settings->{$name} // $name;
        $value = $name =~ /^SERVERPLANE_(?:USER|GROUP)\z/ && $value eq OLD_USER ? NEW_USER : convertPath( $value );
        "$indent$name$equals$value$end";
    }gme;
    $content;
}

=item convertMarkers( $content ), revertMarkers( $content [, $name ] )

 The comments that the engine puts around its entries in files of the system and
 of customers. Both are for the files of the cron service, of BIND and of the
 network, and for .htaccess files.

 Param string $name OPTIONAL What the markers of 1.6 have in this file
 Return string

=cut

my $ENTRY = qr{ \[[^\]\n]*\] entry (?:BEGIN|ENDING)\b};

sub convertMarkers
{
    my ( $content ) = @_;

    $content =~ s{^([ \t]*(?:\#|//) )(?:imscp|i-MSCP)(?=$ENTRY)}{$1serverplane}gm; # old name
    $content =~ s{^([ \t]*\#\#\# (?:START|END) )i-MSCP(?= PROTECTION \#\#\#)}{$1ServerPlane}gm; # old name
    # In zone files of the last version of the original project
    $content =~ s{^; sub (\[[^\]\n]*\]) entry (BEGIN|ENDING)\b}{; subdomain $1 records $2}gm;
    $content;
}

sub revertMarkers
{
    my ( $content, $name ) = @_;
    $name //= 'imscp'; # old name

    $content =~ s{^([ \t]*(?:\#|//) )serverplane(?=$ENTRY)}{$1$name}gm;
    $content =~ s{^([ \t]*\#\#\# (?:START|END) )ServerPlane(?= PROTECTION \#\#\#)}{$1i-MSCP}gm; # old name
    $content;
}

=item isCrontab( $path )

 Return bool Whether it is a file of cron whose entries name a user

=cut

sub isCrontab
{
    $_[0] =~ m{^/etc/(?:crontab|cron\.d/[^/]+)\z};
}

=item cronUsers( $content ), convertCron( $content ), revertCron( $content )

 The same as convertMarkers() and revertMarkers() for such a file, and with the
 system user: cron ignores a file as a whole when it names one that doesn't exist

=cut

# A minus at the beginning keeps an entry out of Debian's log
my $WHEN = qr{^[ \t]*-?(?:\@[a-z]+|[\d*]\S*(?:[ \t]+\S+){4})[ \t]+}m;

sub cronUsers
{
    $_[0] =~ /$WHEN(\S+)[ \t]/g;
}

sub convertCron
{
    convertMarkers( $_[0] ) =~ s/($WHEN)${\OLD_USER}(?=[ \t])/$1${\NEW_USER}/gr;
}

sub revertCron
{
    revertMarkers( $_[0] ) =~ s/($WHEN)${\NEW_USER}(?=[ \t])/$1${\OLD_USER}/gr;
}

=item mergeCron( $saved, $new )

 When the engine of version 1.6 adds a job and there is no file, it makes one with
 that job only. What such a file has is added to the one with all the others

 Param string $saved The file with all jobs
 Param string $new The other one
 Return string The first one, with the entries and lines of the second. An entry
               takes the place of the one with the same name

=cut

sub mergeCron
{
    my ( $saved, $new ) = @_;

    my $add = sub {
        $saved .= "\n" if length $saved && $saved !~ /\n\z/;
        $saved .= $_[0];
    };
    $new =~ s{^(# \S+ (\[[^\]\n]*\]) entry )BEGIN\n.*?^\1ENDING(?:\n|\z)}{
        my ( $entry, $id ) = ( $&, $2 );
        $saved =~ s/^(# \S+ \Q$id\E entry )BEGIN\n.*?^\1ENDING(?:\n|\z)/$entry/ms or $add->( "\n$entry" );
        '';
    }gmse;
    my %known = map { $_ => 1 } split /\n/, $saved;
    # Without the head that the engine gives a new file
    my @lines = grep { !/^\s*(?:#|\z)|^PATH=/ && !$known{$_} } split /\n/, $new;
    $add->( join '', "\n", map { "$_\n" } @lines ) if @lines;
    $saved;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _new( $path )

 Return string The path with the new name in its last part

=cut

sub _new
{
    $_[0] =~ s{imscp(?=[^/]*\z)}{serverplane}r; # old name
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
