#!/usr/bin/perl

# Rename the paths, files, services and settings that i-MSCP installs to
# ServerPlane's. Run it, and tools/rename-code-names.pl before it, after merging
# a branch that was written under the old names. A second run changes nothing.
#
#   tools/rename-installed-names.pl            rename
#   tools/rename-installed-names.pl --check    change nothing; list what would
#                                              change and exit 1 if there is anything
#   --root <dir>                               a Git checkout other than this one
#
# A line that must keep an old name carries the words "old name" in a comment.
# That is how the lists of files to remove keep the names of files that only
# versions before 1.6 installed.

use strict;
use warnings;
use File::Basename 'dirname';
use File::Path 'make_path';
use FindBin;
use Getopt::Long;

my ( $check, $root ) = ( 0, "$FindBin::Bin/.." );
GetOptions( 'check' => \$check, 'root=s' => \$root ) && !@ARGV
    or die "usage: $0 [--check] [--root <dir>]\n";
chdir $root or die "$root: $!\n";
my $changes = 0;

my $SCOPE = qr{
    ^(?:\.github|autoinstaller|configs|contrib|daemon|docker|engine|gui|i18n|test/(?:ci|perl|php))/
    | ^docs/(?:Debian|Devuan|Ubuntu)/
    | ^docs/(?:preseed\.pl|[^/]+\.conf)$
    | ^test/(?:panel-sweep|run)\.sh$
    | ^(?:(?:imscp|serverplane)-autoinstall|serverplane-migrate|README\.md|\.gitignore)$
}x;

# Files of the old code names, which tools/rename-code-names.pl looks after
my $OLD_NAMES = qr{
    ^engine/PerlLib/iMSCP/
    | ^engine/PerlLib/ServerPlane/Compat\.pm$
    | ^gui/src/Autoloader/BcAutoloader\.php$
    | ^gui/include/imscp-lib\.php$
    | old-names
}x;

# Files that are someone else's, history, or about the old names. They can still
# be renamed themselves.
my $SKIP = qr{
    ^(?:engine/PerlVendor|gui/patches|gui/vendor)/
    | ^autoinstaller/skel-checksums\.
    | ^gui/src/Update/DatabaseUpdate\.php$
    | ^test/perl/unit/(?:installed-names|brand-strings|autoinstaller-Functions-obsolete)\.t$
    | ^test/perl/unit/(?:ServerPlane-(?:InstalledNames|Migration[\w-]*|Service-oldNames)|old-(?:settings|markers))\.t$
    | ^test/php/(?:DatabaseUpdate|OldSettings)Test\.php$
    | ^test/perl/unit/leftovers\.t$
    | ^docker/ci/migrate(?:-(?:compare|fixture)\.sh$|/)
    | ^test/ci/(?:brand(?:-i18n|-pages)?|composer-names|dev-server-old-stack|image-layout)\.t$
    | \.(?:png|ico|gif|jpg|svg|woff2|ttf|sfd|phar|mo|po|pot|patch)$
}x;

my %NEW = (
    'i-MSCP' => 'ServerPlane', iMSCP => 'ServerPlane', Imscp => 'Serverplane',
    'i-mscp' => 'serverplane', imscp => 'serverplane', IMSCP => 'SERVERPLANE'
);
my $NAME = join '|', map { quotemeta } sort keys %NEW;

# Lines that keep the name: licences, credits
my $KEEP_LINE = qr{
    old\ name
    | i-MSCP\ -\ internet\ Multi\ Server
    | Based\ on\ i-MSCP
    | copyright\s*(?:\(c\)|©|\d) | ©
    | trademark
    | (?:derived|renamed)\ from\ i-MSCP
}xi;

# Text that keeps the name, in a line where other names change
my $KEEP = qr{
    # Links, addresses and repositories
    https?://[^\s'"<>()]*(?:i-mscp\.net|github\.com/|transifex\.com/)[^\s'"<>()]*
    | [\w.\@-]*\bi-mscp\.net
    | (?<![\w/.-])i-MSCP/[\w-]+
    | i-mscp-3rd-party
    | saygoweb/imscp[\w-]*
    | \bimscp-(?:apache-cache|dns-external|graphql|letsencrypt|mcp|php-version|postfix-auth)\b # plugins
    | /github/official/imscp-\w+
    | \[i-MSCP\.\w+\]                           # Transifex resource

    # Composer packages
    | (?:(?<![\w/.-])|(?<=vendor/))imscp/(?:composer-installers|monsta-ftp|phpmyadmin|rainloop|roundcube)\b[\w-]*
    | (?<![\w/.-])imscp/\*

    # Credits and history
    | i-MSCP\ Team
    | (?<=for\ )i-MSCP(?=\ project)
    | i-?MSCP(?=\ (?:API\ |versions?\ )?\d)
    | i-MSCP(?=\ versions\ older)
    | (?<=previous\ )i-MSCP(?=\ versions)
    | (?<=legacy\ )i-MSCP
    | i-MSCP(?=\ (?:patched\ out|minor\ version\ \(1\.))

    # Old code names, and values that older versions wrote
    | \biMSCP(?=::|\\|/[A-Z])
    | \biMSCP_Plugin(?=_|\b)
    | \bon(?:Before|After)\w*ImscpUnixUser
    | \bimscp-lib\.php
    | (?:\$|\bo)\.imscp(?=\s*=\s*(?:\$|o)\.serverplane)
    | /imscp[_]logo
    | Welcome\ to\ i-MSCP
    | (?<=^Alias=)imscp_\w+\.service         # a unit has no comments at the end of a line
    | ^imscp-arpl(?=\ unix\ -[ ]{6}n|_destination_) # nor has Postfix: this is the second one
}x;

sub slurp { open my $h, '<:raw', $_[0] or die "$_[0]: $!"; local $/; <$h> // '' }

sub spew
{
    my ( $file, $content ) = @_;
    open my $h, '>:raw', $file or die "$file: $!";
    print {$h} $content;
    close $h or die "$file: $!";
}

sub note { $changes++; print "$_[0]\n" }

sub files
{
    my @files = split /\0/, `git ls-files -z --cached --others --exclude-standard`;
    $? == 0 or die "git ls-files failed\n";
    # A link stands in for a renamed file, and so does a small file that says so
    grep {
        $_ =~ $SCOPE && $_ !~ $OLD_NAMES && !-l $_ && -f _
            && slurp( $_ ) !~ /\A(?:<\?php\n|#![^\n]*\n)?(?:#|\/\/) Old name of /
    } @files;
}

# 1. File names
for my $old ( files() ) {
    ( my $new = $old ) =~ s/($NAME)/$NEW{$1}/g;
    next if $new eq $old;
    note( "move $old -> $new" );
    next if $check;
    die "$new exists already; merge $old into it by hand\n" if -e $new;
    make_path( dirname( $new ));
    system( 'git', 'mv', $old, $new ) == 0 or die "git mv $old failed\n";
}

# 2. Contents
for my $file ( files() ) {
    next if $file =~ $SKIP;
    my $text = slurp( $file );
    next if $text =~ /\0/;

    my $new = join '', map {
        unless ( $_ =~ $KEEP_LINE ) {
            # The markers of an entry are all in lower case
            s/# i-MSCP(?= \\?\[)/# serverplane/g;
            s/\b([Aa]n) (?=i-?MSCP\b)(?!$KEEP)/substr( $1, 0, 1 ) . ' '/ge;
            s/($KEEP)|($NAME)/defined $1 ? $1 : $NEW{$2}/ge;
        }
        $_;
    } split /(?<=\n)/, $text;

    next if $new eq $text;
    note( "rename in $file" );
    spew( $file, $new ) unless $check;
}

exit( $check && $changes ? 1 : 0 );
