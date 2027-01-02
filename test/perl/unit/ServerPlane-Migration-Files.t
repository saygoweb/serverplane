#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Files.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Files.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Files qw/
    copy expand isThere linkTo load makeDir putBack putLink readLink remove rewrite save saved survey swap
/;
use ServerPlaneTest::Migration qw/ contents error server slurp spew /;
use Test::More;

subtest 'files of the migration' => sub {
    my $s = server();
    my $file = $s->backup( 'x.json' );
    is load( $file ), undef, 'no such file';
    save( $file, '{"a":1}' );
    is_deeply load( $file ), { a => 1 }, 'written and read';
    is sprintf( '%o', ( stat $file )[2] & 07777 ), '600', 'for root only';
    spew( "$file.serverplane-migrate", 'left by an earlier run' );
    save( $file, '{}', 0644 );
    is slurp( $file ), '{}', 'replaced';
    is sprintf( '%o', ( stat $file )[2] & 07777 ), '644', 'for everybody';
    ok !isThere( "$file.serverplane-migrate" ), 'nothing is left over';
};

subtest 'rewriting' => sub {
    my $s = server( '/etc/a' => "old\n", '/etc/link' => { link => 'a' } );
    my $file = $s->path( '/etc/a' );
    chmod 0640, $file;
    utime 1000, 1000, $file;
    ok !rewrite( $s, $file, sub { $_[0] } ), 'without a change';
    is(( stat $file )[9], 1000, 'the file is not touched' );
    ok rewrite( $s, $s->path( '/etc/link' ), sub { "new\n" }, keepTime => 1 ), 'through a link';
    is slurp( $file ), "new\n", 'the file has the content';
    is readLink( $s->path( '/etc/link' )), 'a', 'the link is still one';
    is(( stat $file )[9], 1000, 'the time stays' );
    is sprintf( '%o', ( stat $file )[2] & 07777 ), '640', 'the mode too';
};

subtest 'copies, links and removal' => sub {
    my $s = server( '/a/d/f' => '1', '/a/d/l' => { link => '/outside' }, '/b/d/g' => '2', '/outside/x' => 'x', '/c/f' => '3' );
    swap( $s, $s->path( '/a/d' ), $s->path( '/b/d' ));
    my $is = $s->contents();
    is_deeply [ grep { m{^/b} } sort keys %{ $is } ], [ qw{ /b /b/d /b/d/f /b/d/l } ], 'a directory in place of another';
    putLink( 'new', $s->path( '/c/f' ));
    ok linkTo( $s->path( '/c/f' ), $s->path( '/c/new' )), 'a link in place of a file';
    ok !linkTo( $s->path( '/c/f' ), $s->path( '/b/new' )), 'a link to another directory';
    copy( $s, $s->path( '/a/d/f' ), $s->path( '/c/f' ));
    is $s->contents()->{'/c/f'} =~ s/^file \d+ //r, '1', 'a file in place of a link';
    remove( $s->path( '/b/d' ));
    ok isThere( $s->path( '/outside/x' )), 'removing a directory does not follow its links';
    remove( $s->path( '/none' ));
    putLink( '/nowhere', $s->path( '/c/l' ));
    ok isThere( $s->path( '/c/l' )), 'a link to nowhere is there';
};

subtest 'from the backup' => sub {
    my $s = server( '/etc/a' => 'changed', '/etc/new' => 'n' );
    spew( saved( $s, '/etc/a' ), 'saved', 0600 );
    putBack( $s, $_ ) for '/etc/a', '/etc/new', '/etc/none';
    is $s->contents()->{'/etc/a'}, 'file 600 saved', 'put back';
    ok !isThere( $s->path( '/etc/new' )), 'what is not in the backup goes';

    $s = server( '/etc/same/a' => '1', '/etc/other/a' => '1', '/etc/other/more' => '' );
    spew( saved( $s, "/etc/$_/a" ), '1' ) for qw/ same other gone /;
    my $inode = ( stat $s->path( '/etc/same' ))[1];
    putBack( $s, "/etc/$_" ) for qw/ same other gone /;
    is(( stat $s->path( '/etc/same' ))[1], $inode, 'a directory that is the same is left alone' );
    is_deeply [ grep { m{^/etc/(?:other|gone)/} } sort keys %{ $s->contents() } ], [ '/etc/gone/a', '/etc/other/a' ], 'another is put back';
};

subtest 'wildcards' => sub {
    my $s = server( '/etc/rc2.d/S01a b' => '', '/etc/rc3.d/x' => '', '/etc/l' => { link => '/nowhere' } );
    is_deeply [ expand( $s, '/etc/rc?.d/*', '/etc/l', '/etc/none', '/etc/rc3.d/x' ) ],
        [ '/etc/l', '/etc/rc2.d/S01a b', '/etc/rc3.d/x' ], 'what there is, once';
};

subtest 'survey' => sub {
    my $s = server( '/e/a' => 'x', '/e/d/b' => '', '/e/l' => { link => 'a' }, '/top' => { link => 'e' } );
    my $is = survey( $s->path( '/e' ));
    is_deeply [ sort keys %{ $is } ], [ '', '/a', '/d', '/d/b', '/l' ], 'everything';
    is_deeply survey( $s->path( '/top' )), $is, 'through a link at the top';
    is_deeply survey( $s->path( '/none' )), {}, 'nothing';
    spew( $s->path( '/e/a' ), 'y' );
    isnt survey( $s->path( '/e' ))->{'/a'}, $is->{'/a'}, 'another content';
    chmod 0600, $s->path( '/e/d/b' );
    isnt survey( $s->path( '/e' ))->{'/d/b'}, $is->{'/d/b'}, 'another mode';
    my $where = sub { $_[0] eq '/a' ? undef : $s->path( '/e' . $_[0] =~ s{^/l}{/d}r ) };
    is_deeply [ sort keys %{ survey( $s->path( '/e' ), $where ) } ], [ '', '/d', '/d/b', '/l', '/l/b' ], 'elsewhere';
};

done_testing;
