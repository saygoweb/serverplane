#!/usr/bin/perl

# The installer keeps the panel's data, customers' private keys among them, in a
# directory of its own while it replaces the panel. Nobody else may read them, at
# any moment: neither there nor where they are put back.
#
# Run with: test/run.sh unit test/perl/unit/autoinstaller-stagingDir.t

use strict;
use warnings;
use autoinstaller::Functions;
use File::Path 'make_path';
use File::Temp 'tempdir';
use FindBin;
use ServerPlane::EventManager;
use ServerPlane::File;
use ServerPlane::Service;
use Test::More;

my $root = "$FindBin::Bin/../../..";
require "$root/engine/setup/serverplane-setup-functions.pl";
umask 022;

sub mode { sprintf '%04o', ( stat $_[0] )[2] & 07777 }

{
    my $tmp = tempdir( CLEANUP => 1 );
    my $dir = autoinstaller::Functions::_makeStagingDir( $tmp );
    like $dir, qr{^\Q$tmp\E/serverplane-install-\w{10}\z}, 'its name can not be known before';
    is mode( $dir ), '0700', 'only root gets in';

    # What an installation leaves that was killed
    make_path( "$dir/var/www" );
    # What others may have put there
    mkdir "$tmp/other" or die $!;
    symlink "$tmp/other", "$tmp/serverplane-install-link" or die $!;
    my $next = autoinstaller::Functions::_makeStagingDir( $tmp );
    isnt $next, $dir, 'the next one has another';
    ok !-e $dir, 'and removes the old one';
    ok -d "$tmp/other" && -l "$tmp/serverplane-install-link", 'but follows no link';
}

{
    # What only looks like ours. The first is a release that somebody unpacked
    my $tmp = tempdir( CLEANUP => 1 );
    my %others = map { $_->[0] => $_->[1] } [ '1.7.0', 0700 ], [ 'abcdefghi', 0700 ], [ 'abcdefghijk', 0700 ], [ 'abcde.ghij', 0700 ],
        [ "abcdefghij\n", 0700 ], [ 'abcdefghij', 0755 ], [ 'bcdefghijk', 0750 ], [ 'cdefghijkl', 01700 ];
    for ( sort keys %others ) {
        my $dir = "$tmp/serverplane-install-$_";
        mkdir $dir or die $!;
        chmod $others{$_}, $dir or die $!;
    }
    mkdir "$tmp/target", 0700 or die $!;
    symlink "$tmp/target", "$tmp/serverplane-install-abcdefghiL" or die $!;
    { open my $h, '>', "$tmp/serverplane-install-abcdefghiF" or die $!; chmod 0700, $h; }
    mkdir "$tmp/serverplane-install-Abc_012xyZ", 0700 or die $!;
    SKIP: {
        skip 'only root can give a directory away', 1 if $>;
        mkdir "$tmp/serverplane-install-ofanother1", 0700 or die $!;
        chown 1, 1, "$tmp/serverplane-install-ofanother1" or die $!;
        autoinstaller::Functions::_makeStagingDir( $tmp );
        ok -d "$tmp/serverplane-install-ofanother1", "another user's directory stays";
    }
    autoinstaller::Functions::_makeStagingDir( $tmp );
    for ( sort keys %others ) {
        ok -d "$tmp/serverplane-install-$_", sprintf( '%s with mode %04o stays', s/\n/\\n/r, $others{$_} );
    }
    ok -d "$tmp/target" && -l "$tmp/serverplane-install-abcdefghiL", 'so does a link';
    ok -f "$tmp/serverplane-install-abcdefghiF", 'and a file';
    ok !-e "$tmp/serverplane-install-Abc_012xyZ", 'one of an earlier installation does not';
}

{
    my $server = tempdir( CLEANUP => 1 );
    my $staged = tempdir( CLEANUP => 1 );
    my $www = "$server/var/www/serverplane";
    make_path( "$www/gui/data/certs", "$www/engine", "$staged$www/gui/data/certs", "$staged$www/daemon" );
    # One that an interrupted installation left open
    chmod 0755, "$www/gui" or die $!;
    for ( "$www/gui/old", "$staged$www/gui/data/certs/one.test.pem", "$staged$www/daemon/new" ) {
        open my $h, '>', $_ or die "$_: $!";
    }

    no warnings qw/ once redefine /;
    local %::serverplaneConfig = ( ROOT_DIR => $www, CONF_DIR => "$server/none" );
    local $::{'INST_PREF'} = $staged;
    local *ServerPlane::Service::getInstance = sub { bless {}, 'NoService' };
    local *NoService::hasService = sub { 0 };
    local *ServerPlane::InstalledNames::createLinks = sub { 0 };
    # When a file is written, which directories are between it and others?
    my %open;
    my $copyFile = \&ServerPlane::File::copyFile;
    local *ServerPlane::File::copyFile = sub {
        $open{ $_[1] =~ s{.*/}{}r } = mode( $_[1] =~ m{(\Q$www\E/\w+)} );
        # It takes the last one for its own
        lstat $_[0]->{'filename'};
        $copyFile->( @_ );
    };
    is setupInstallFiles(), 0, 'the files are installed';
    ok -f "$www/gui/data/certs/one.test.pem" && !-e "$www/gui/old", 'the new ones, and not the old';
    is $open{'one.test.pem'}, '0750', 'nobody else got in while they were written';
    is mode( "$www/gui" ), '0750', 'nor later';
    is_deeply [ ( stat "$www/gui" )[4, 5] ], [ $>, ( stat $server )[5] ], 'for who had it before';
    ok -f "$www/daemon/new" && !-e $staged, 'what was not there is installed too, and nothing is left behind';
}

done_testing();
