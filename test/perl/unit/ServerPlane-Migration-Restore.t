#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Restore: which files go back to what
# they are in the backup.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Restore.t

use strict;
use warnings;
use FindBin;
use JSON::PP;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ expand save saved survey /;
use ServerPlane::Migration::Restore;
use ServerPlaneTest::Migration qw/ server slurp spew /;
use Test::More;

# A server with a backup, and with two directories renamed since
sub migrated
{
    my $s = server(
        '/etc/apache2/a.conf'          => 'a',
        '/etc/apache2/mods/m'          => 'm',
        '/etc/apache2/l'               => { link => 'a.conf' },
        '/etc/apache2/imscp/c.conf'    => 'c',
        '/etc/imscp/imscp.conf'        => 'conf',
        '/etc/hosts'                   => 'h',
        '/var/www/imscp/gui/index.php' => 'old',
        '/var/www/imscp/gui/data/p'    => 'persistent',
        '/var/www/imscp/engine/e'      => 'old',
        '/var/www/imscp/backups/b'     => 'b'
    );
    my %before;
    for ( expand( $s, ServerPlane::Migration->backupPaths())) {
        ServerPlaneTest::Migration::spew( saved( $s, $_ ), '' );
        unlink saved( $s, $_ );
        system( 'cp', '-a', $s->path( $_ ), saved( $s, $_ )) == 0 or die;
        $before{$_} = survey( $s->path( $_ ));
    }
    save( $s->backup( 'before.json' ), encode_json( \%before ));
    $s->{'before'} = $s->contents();
    for ( [ '/etc/apache2/imscp', '/etc/apache2/serverplane' ], [ '/etc/imscp', '/etc/serverplane' ], [ '/var/www/imscp', '/var/www/serverplane' ] ) {
        rename $s->path( $_->[0] ), $s->path( $_->[1] );
        symlink $_->[1] =~ s{.*/}{}r, $s->path( $_->[0] );
    }
    $s;
}

# What it is after the directories have their old names again
sub contents
{
    my ( $s ) = @_;
    for ( '/etc/apache2', '/etc', '/var/www' ) {
        unlink $s->path( "$_/imscp" );
        rename $s->path( "$_/serverplane" ), $s->path( "$_/imscp" );
    }
    $s->contents();
}

sub installed
{
    my ( $s ) = @_;
    spew( $s->path( '/etc/apache2/a.conf' ), 'by the installer' );
    spew( $s->path( '/etc/apache2/new/n' ), 'new' );
    spew( $s->path( '/etc/apache2/serverplane/d.conf' ), 'new' );
    spew( $s->path( '/etc/apt/sources.list' ), 'new' );
    unlink $s->path( '/etc/apache2/l' );
    unlink $s->path( '/etc/apache2/mods/m' );
    rmdir $s->path( '/etc/apache2/mods' );
    rename $s->path( '/etc/serverplane/imscp.conf' ), $s->path( '/etc/serverplane/serverplane.conf' );
    symlink 'serverplane.conf', $s->path( '/etc/serverplane/imscp.conf' );
    spew( $s->path( '/var/www/serverplane/gui/index.php' ), 'new' );
    unlink $s->path( '/var/www/serverplane/gui/data/p' );
    rename $s->path( '/var/www/serverplane/engine' ), $s->path( '/var/www/gone' );
    system( 'rm', '-r', $s->path( '/var/www/gone' ));
}

subtest 'nothing has changed' => sub {
    my $s = migrated();
    is_deeply ServerPlane::Migration::Restore::restore( $s, undef ), { kept => [], replaced => [] }, 'nothing is said';
    is_deeply [ $s->ran( qr/./ ) ], [], 'nothing is copied';
};

subtest 'after the installer' => sub {
    my $s = migrated();
    installed( $s );
    my $after = ServerPlane::Migration::Restore::look( $s );
    my $done = ServerPlane::Migration::Restore::restore( $s, $after );
    is_deeply $done, { kept => [], replaced => [] }, 'only the installer has changed anything';
    is_deeply [ $s->ran( qr/./ ) ] > 0, 1, 'files are copied';
    my $is = contents( $s );
    delete $is->{'/etc/apt'};
    is_deeply $is, $s->{'before'}, 'everything is as before';
    is_deeply ServerPlane::Migration::Restore::restore( $s, $after ), { kept => [], replaced => [] }, 'a second time';
};

subtest 'what somebody else has changed since' => sub {
    my $s = migrated();
    installed( $s );
    my $after = ServerPlane::Migration::Restore::look( $s );
    spew( $s->path( '/etc/hosts' ), 'administrator' );
    spew( $s->path( '/etc/apache2/new/mine' ), 'administrator' );
    spew( $s->path( '/etc/apache2/a.conf' ), 'both' );
    my $done = ServerPlane::Migration::Restore::restore( $s, $after );
    is_deeply $done, { kept => [ '/etc/apache2/new/mine', '/etc/hosts' ], replaced => [ '/etc/apache2/a.conf' ] }, 'is told';
    is slurp( $s->path( '/etc/hosts' )), 'administrator', 'a file that the installer had left alone stays';
    is slurp( $s->path( '/etc/apache2/new/mine' )), 'administrator', 'so does a new one';
    ok !-e $s->path( '/etc/apache2/new/n' ), "but not the installer's";
    is slurp( $s->path( '/etc/apache2/a.conf' )), 'a', 'a file that both have changed goes back';
    is slurp( $s->backup( 'replaced/etc/apache2/a.conf' )), 'both', 'and is kept in the backup';
};

subtest "the panel's data" => sub {
    my $s = migrated();
    my $data = '/var/www/serverplane/gui/data';
    spew( $s->path( "$data/mine/both" ), '1' );
    installed( $s );
    spew( $s->path( "$data/p" ), 'persistent' );
    my $after = ServerPlane::Migration::Restore::look( $s );
    spew( $s->path( "$data/new/file" ), 'somebody' );
    spew( $s->path( "$data/p" ), 'changed' );
    spew( $s->path( "$data/mine/both" ), '2' );
    spew( $s->path( "$data/cache/x" ), 'cache' );
    my $done = ServerPlane::Migration::Restore::restore( $s, $after );
    my $old = '/var/www/imscp/gui/data';
    is_deeply $done, { kept => [ "$old/new/file", "$old/p" ], replaced => [ "$old/mine/both" ] }, 'what was written since is told';
    is slurp( $s->path( "$data/new/file" )), 'somebody', 'a new file stays';
    is slurp( $s->path( "$data/p" )), 'changed', 'so does one that the installer had left alone';
    is slurp( $s->backup( "replaced$old/mine/both" )), '2', 'what both have written is kept in the backup';
    ok !-e $s->path( "$data/$_" ), "$_ is gone" for 'mine', 'cache';
    is slurp( $s->path( '/var/www/serverplane/gui/index.php' )), 'old', 'the program is the old one';
};

subtest 'the installer was killed' => sub {
    my $s = migrated();
    installed( $s );
    my $done = ServerPlane::Migration::Restore::restore( $s, undef );
    my $is = contents( $s );
    delete $is->{'/etc/apt'};
    is_deeply $is, $s->{'before'}, 'everything is as before';
    is slurp( $s->backup( "replaced$_" )), $_ =~ /a\.conf/ ? 'by the installer' : 'new', "$_ is kept in the backup"
        for '/etc/apache2/a.conf', '/etc/apache2/new/n';
    ok !-e $s->backup( 'replaced/var/www' ), 'the program is not';
    spew( $s->path( '/var/www/imscp/gui/data/new' ), 'x' );
    ServerPlane::Migration::Restore::restore( $s, undef );
    is slurp( $s->backup( 'replaced/var/www/imscp/gui/data/new' )), 'x', "the panel's data is";
    is_deeply $done->{'kept'}, [], 'nothing stays';
};

subtest 'another kind of file' => sub {
    my $s = migrated();
    unlink $s->path( '/etc/apache2/a.conf' );
    spew( $s->path( '/etc/apache2/a.conf/x' ), '' );
    unlink $s->path( '/etc/apache2/mods/m' );
    rmdir $s->path( '/etc/apache2/mods' );
    symlink '/srv', $s->path( '/etc/apache2/mods' );
    chmod 0700, $s->path( '/etc/apache2' );
    ServerPlane::Migration::Restore::restore( $s, undef );
    is_deeply contents( $s ), $s->{'before'}, 'directory, file, link and mode';
};

done_testing;
