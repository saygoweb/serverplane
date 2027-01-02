#!/usr/bin/perl

# Tests for what the installer does with the Web folder skeletons of an
# installed server (/etc/serverplane/skel): files as ServerPlane or ServerPlane shipped
# them are replaced, and whatever the admin changed or added is kept.
#
# Run with: test/run.sh unit test/perl/unit/autoinstaller-Functions-skeleton.t

use strict;
use warnings;
use autoinstaller::Functions;
use Digest::SHA;
use File::Basename qw/ dirname /;
use File::Find qw/ find /;
use File::Path qw/ make_path /;
use File::Temp qw/ tempdir /;
use FindBin;
use ServerPlane::EventManager;
use Test::More;

my $root = "$FindBin::Bin/../../..";

# What the temporary skeletons below were shipped with, once
my %old = (
    'README'                                         => 'old readme',
    'domain/errors/401.html'                         => 'old 401, /errors/inc/errordocs.css',
    'domain/errors/404.html'                         => 'old 404, /errors/inc/errordocs.css',
    'domain/errors/inc/errordocs.css'                => 'old css, url(/errors/inc/imscp_logo90.png)',
    'domain/errors/inc/imscp_logo90.png'             => 'logo90',
    'domain/htdocs/index.html'                       => 'old index, images/imscp_logo32.png',
    'domain/htdocs/images/imscp_logo32.png'          => 'logo32',
    'domain_disabled_pages/index.html'               => 'old disabled, images/imscp_logo32.png',
    'domain_disabled_pages/images/imscp_logo32.png'  => 'logo32',
);
# Shipped once under this path, then dropped
my %dropped = ( 'domain/errors/inc/error_top.jpg' => 'top' );
my %new = (
    'README'                                            => 'new readme',
    'domain/errors/401.html'                            => 'new 401',
    'domain/errors/404.html'                            => 'new 404',
    'domain/errors/inc/errordocs.css'                   => 'new css',
    'domain/errors/inc/serverplane-mark.svg'            => 'mark',
    'domain/htdocs/index.html'                          => 'new index',
    'domain/htdocs/images/serverplane-mark.svg'         => 'mark',
    'domain_disabled_pages/index.html'                  => 'new disabled',
    'domain_disabled_pages/images/serverplane-mark.svg' => 'mark',
);

my %shipped;
for my $version ( \%old, \%dropped, \%new ) {
    $shipped{$_}->{ Digest::SHA::sha256_hex( $version->{$_} ) } = 1 for keys %{ $version };
}

my @logos = sort grep /imscp_logo/, keys %old;

# A temporary directory with the given files. A scalar reference is the target
# of a symlink.
sub tree
{
    my ( %files ) = @_;
    my $dir = tempdir( 'serverplane-skel-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    for my $file ( sort keys %files ) {
        make_path( dirname( "$dir/$file" ));
        if ( ref $files{$file} ) {
            symlink ${ $files{$file} }, "$dir/$file" or die "$file: $!";
            next;
        }
        open my $fh, '>:raw', "$dir/$file" or die "$file: $!";
        print { $fh } $files{$file};
        close $fh or die "$file: $!";
    }
    $dir;
}

# The reverse of tree()
sub files
{
    my ( $dir ) = @_;
    my %files;
    find( { no_chdir => 1, wanted => sub {
        my $path = $_;
        ( my $file = $path ) =~ s{^\Q$dir\E/?}{};
        if ( -l $path ) {
            $files{$file} = \readlink $path;
        } elsif ( -f $path ) {
            open my $fh, '<:raw', $path or die "$path: $!";
            local $/;
            $files{$file} = <$fh>;
        }
    } }, $dir );
    \%files;
}

# The skeleton an upgrade gives a server that has %installed, and the old logos
# it removes. The installed skeleton must not change before the new files are
# installed.
sub check
{
    my ( $name, $installed, $expected, $obsolete ) = @_;
    my ( $from, $to ) = ( tree( %{ $installed } ), tree( %new ));
    my @obsolete = autoinstaller::Functions::_mergeSkeleton( $from, $to, \%shipped );
    subtest $name => sub {
        is_deeply files( $to ), $expected, 'the new skeleton';
        is_deeply [ sort @obsolete ], $obsolete, 'the logos to remove';
        is_deeply files( $from ), $installed, 'the installed skeleton is left alone';
    };
}

sub without
{
    my ( $files, @names ) = @_;
    my %files = %{ $files };
    delete @files{@names};
    %files;
}

check( 'unmodified old skeleton: replaced, and the old logos removed', \%old, \%new, \@logos );
check( 'skeleton that is already current', \%new, \%new, [] );
check( 'current skeleton with the logos left behind', { %new, map { $_ => $old{$_} } @logos }, \%new, \@logos );

check(
    'customised files are kept',
    { %old, 'README' => 'mine', 'domain/htdocs/index.html' => 'mine' },
    { %new, 'README' => 'mine', 'domain/htdocs/index.html' => 'mine' },
    \@logos
);
check(
    'one changed byte makes a file customised',
    { %old, 'domain/errors/404.html' => "$old{'domain/errors/404.html'}\n" },
    { %new, 'domain/errors/404.html' => "$old{'domain/errors/404.html'}\n" },
    \@logos
);
check(
    'a shipped file put in the place of another is a customisation',
    { %old, 'domain/errors/401.html' => $old{'domain/errors/404.html'} },
    { %new, 'domain/errors/401.html' => $old{'domain/errors/404.html'} },
    \@logos
);

my %added = (
    'domain/htdocs/about.html' => 'mine', 'domain/htdocs/images/me.png' => 'me', 'mine/file' => 'mine',
    # A copy of a shipped file, in a place where none was shipped
    'domain/htdocs/old.html'   => $old{'domain/errors/401.html'}
);
check( 'files the admin added are kept', { %old, %added }, { %new, %added }, \@logos );
check( 'shipped files that were dropped stay, as pages may use them',
    { %old, %dropped }, { %new, %dropped }, \@logos );

# The logo's page folder is the folder of the pages: the parent of inc/, images/
my $page = { 'domain/htdocs/index.html' => 'mine, images/imscp_logo32.png' };
check(
    'old logo kept for a customised page that refers to it, in that page folder only',
    { %old, %{ $page } },
    { %new, %{ $page }, 'domain/htdocs/images/imscp_logo32.png' => 'logo32' },
    [ grep !m{^domain/htdocs/}, @logos ]
);
for my $file ( qw{ domain/errors/418.html domain/errors/inc/mine.css domain/errors/a/b/deep.html } ) {
    check(
        "old logo kept for the admin's own $file",
        { %old, $file => "x\nURL('/errors/inc/imscp_logo90.png')\n" },
        { %new, $file => "x\nURL('/errors/inc/imscp_logo90.png')\n", 'domain/errors/inc/imscp_logo90.png' => 'logo90' },
        [ grep !/logo90/, @logos ]
    );
}
check(
    'a logo of the admin under the old name is kept',
    { %old, 'domain/htdocs/images/imscp_logo32.png' => 'my logo' },
    { %new, 'domain/htdocs/images/imscp_logo32.png' => 'my logo' },
    [ grep !m{^domain/htdocs/}, @logos ]
);

# Symlinks are the admin's: nothing may be written or removed through them
my $elsewhere = tree( 'index.html' => 'mine, images/imscp_logo32.png' );
check(
    'a symlink in the place of a file is kept, and its target read for logos',
    { %old, 'domain/htdocs/index.html' => \"$elsewhere/index.html" },
    { %new, 'domain/htdocs/index.html' => \"$elsewhere/index.html", 'domain/htdocs/images/imscp_logo32.png' => 'logo32' },
    [ grep !m{^domain/htdocs/}, @logos ]
);
check(
    'a symlink in the place of a directory is kept instead of the new files',
    { without( \%old, grep m{^domain/htdocs/}, keys %old ), 'domain/htdocs' => \$elsewhere },
    { without( \%new, grep m{^domain/htdocs/}, keys %new ), 'domain/htdocs' => \$elsewhere },
    [ grep !m{^domain/htdocs/}, @logos ]
);

# The whole step, with the real list and the files this checkout ships

{
    local $FindBin::Bin = $root;
    my $list = autoinstaller::Functions::_getShippedSkeletonChecksums();
    cmp_ok scalar keys %{ $list }, '>', 40, 'the list of shipped files is read';
}

my $current = "$root/configs/debian/default/skel";
my %current = %{ files( $current ) };
delete $current{'install.xml'};

# Runs _savePersistentData() on a server with the given files in its
# configuration directory, or on a new server without any, then does what
# setupInstallFiles() does. Returns the files before and after that.
sub upgrade
{
    my ( $confFiles ) = @_;
    my $server = tree( %{ $confFiles || {} } );
    my $inst = tempdir( 'serverplane-inst-XXXXXX', TMPDIR => 1, CLEANUP => 1 );

    no warnings 'once';
    local $FindBin::Bin = $root;
    local $::{'INST_PREF'} = $inst;
    local %::serverplaneConfig = (
        CONF_DIR => $server, map { $_ => "$server/none" } qw/ GUI_ROOT_DIR PLUGINS_DIR ENGINE_ROOT_DIR /
    );
    ServerPlane::Dir->new( dirname => $current )->rcopy( "$inst$server/skel", { preserve => 'no' } );
    unlink "$inst$server/skel/install.xml" or die $!;

    is autoinstaller::Functions::_savePersistentData(), 0, '_savePersistentData() succeeds';
    my $before = files( $server );
    ServerPlane::Dir->new( dirname => "$inst$server" )->rcopy( $server, { preserve => 'no' } );
    is( ServerPlane::EventManager->getInstance()->trigger( 'afterSetupInstallFiles', $inst ), 0, 'files installed' );
    ( $before, files( $server ));
}

# The old files are not in the checkout any more, so list the checksums of these
# stand-ins for them
my $logo = 'domain_disabled_pages/images/imscp_logo32.png';
{
    no warnings 'redefine';
    my $real = \&autoinstaller::Functions::_getShippedSkeletonChecksums;
    local *autoinstaller::Functions::_getShippedSkeletonChecksums = sub {
        my $list = $real->();
        $list->{$logo}->{ Digest::SHA::sha256_hex( 'logo' ) } = 1;
        $list->{'README'}->{ Digest::SHA::sha256_hex( 'old' ) } = 1;
        $list;
    };
    my %in = ( 'skel/README' => 'old', "skel/$logo" => 'logo', 'skel/domain/htdocs/index.html' => 'mine' );
    my %want = (
        ( map { ( "skel/$_" => $current{$_} ) } keys %current ), 'skel/domain/htdocs/index.html' => 'mine'
    );

    my ( $before, $after ) = upgrade( \%in );
    is_deeply $before, \%in, 'upgrade: nothing is removed before the new files are installed';
    is_deeply $after, \%want, 'upgrade: shipped files replaced, old logo removed, customised page kept';

    ( undef, $after ) = upgrade( { map { s{^skel/}{apache/skel/}r => $in{$_} } keys %in } );
    delete @{ $after }{ grep m{^apache/}, keys %{ $after } };
    is_deeply $after, \%want, 'upgrade from the old apache/skel location';

    ( undef, $after ) = upgrade( { %in, 'apache/skel/domain/htdocs/index.html' => 'from 1.1' } );
    is $after->{'skel/domain/htdocs/index.html'}, 'mine',
        'a leftover apache/skel does not overwrite the skeleton in use';
}

# Apache's configuration names them, and plugins that are updated before the
# engine writes them again refuse a configuration with a fault
{
    my $server = tree( 'gui/data/certs/x.test.pem' => 'certificate' );
    my $inst = tempdir( 'serverplane-inst-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    chmod 0600, "$server/gui/data/certs/x.test.pem" or die $!;
    no warnings 'once';
    local $FindBin::Bin = $root;
    local $::{'INST_PREF'} = $inst;
    local %::serverplaneConfig = (
        GUI_ROOT_DIR => "$server/gui", map { $_ => "$server/none" } qw/ CONF_DIR PLUGINS_DIR ENGINE_ROOT_DIR /
    );
    is autoinstaller::Functions::_savePersistentData(), 0, '_savePersistentData() succeeds';
    is_deeply files( $inst ), { substr( "$server/gui/data/certs/x.test.pem", 1 ) => 'certificate' }, "customers' certificates are kept";
    is(( stat "$inst$server/gui/data/certs/x.test.pem" )[2] & 07777, 0600, 'and stay private' );
}

my ( $before, $after ) = upgrade();
is_deeply $before, {}, 'fresh install: no skeleton before the files are installed';
is_deeply $after, { map { ( "skel/$_" => $current{$_} ) } keys %current }, 'fresh install: the shipped skeleton';

done_testing();
