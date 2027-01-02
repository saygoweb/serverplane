#!/usr/bin/perl

# Lists the files below some directories for migrate-compare.sh, one in a line:
#
#   <path> <type and mode> <owner>:<group> <modified> <checksum or target>
#
# A directory that the engine protects from being removed has "immutable" there
#
# --renamed is for a server whose names have changed: old and new names in paths,
# in links and in the text of files count as the same. But not in what customers
# have written: a migration must leave their text alone, whatever it is about.
# What changes by itself is left out everywhere.

use strict;
use warnings;
use Digest::SHA 'sha256_hex';
use Fcntl ':mode';
use File::Find;
use FindBin;
use lib map { "$FindBin::Bin/../../../engine/$_" } qw/ PerlLib PerlVendor /;
use ServerPlane::Ext2Attributes;

my $renamed = @ARGV && $ARGV[0] eq '--renamed' && shift;

# Caches and sessions, what Dovecot keeps beside the messages, and a link that
# PHP's units set to one of the versions whenever they start. Of logs, only that
# they are there counts
my $skip = qr{/gui/data/(?:cache|sessions|tmp)/|^/var/mail/virtual/.*/(?:dovecot[.-][^/]*|maildirsize)$|^/var/cache/bind/_[^/]+\.nta$|^/var/local/[^/]+/traffic_index\.db$|^/etc/alternatives/php-fpm\.sock$|/var/www/serverplane-git$};
my $log = qr{\.log$|/logs/|^/var/www/[^/]+/gui/data/logs/};

sub same
{
    $renamed ? $_[0] =~ s/i-?mscp|serverplane/serverplane/gir : $_[0];
}

# The content of a file for the comparison
sub content
{
    my ( $path, $content ) = @_;

    # Archives and pictures
    return $content if $content =~ /\0/;
    return same( $content ) unless $path =~ m{^/var/(?:www|mail)/virtual/(?!domain_disabled_pages/)};
    # The engine's own comments in a customer's file
    $content =~ s/^(### (?:START|END)) (?:i-MSCP|ServerPlane) (PROTECTION ###)$/$1 $2/gm if $renamed && $path =~ m{/\.htaccess$};
    $content;
}

my @lines;
find( { no_chdir => 1, wanted => sub {
    my $path = $File::Find::name;
    return $File::Find::prune = 1 if $path =~ $skip;
    my @stat = lstat $path or return;
    my ( $mode, $uid, $gid, $modified ) = @stat[2, 4, 5, 9];
    my $content = '';
    if ( S_ISLNK( $mode )) {
        $content = '-> ' . same( readlink $path );
    } elsif ( $path =~ $log ) {
        $content = 'a log';
    } elsif ( S_ISREG( $mode )) {
        open my $h, '<:raw', $path or die "$path: $!\n";
        local $/;
        $content = sha256_hex( content( $path, <$h> // '' ));
    } elsif ( S_ISDIR( $mode )) {
        # FS_IMMUTABLE_FL of linux/fs.h
        my $flags = 0;
        ServerPlane::Ext2Attributes::_getAttributes( $path, \$flags );
        $content = 'immutable' if $flags & 0x10;
    }
    # A mail that has been looked at is in cur/
    $path =~ s{/(?:new|cur)/([^/:]+)(?::2,)?}{/new or cur/$1};
    push @lines, join( ' ', same( $path ), sprintf( '%o', $mode ), "$uid:$gid",
        S_ISREG( $mode ) && $path !~ $log ? $modified : '-', $content ) . "\n";
} }, grep { -e } @ARGV );
@lines or die "no files in @ARGV\n";
print sort @lines;
