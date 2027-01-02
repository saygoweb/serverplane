#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Directories.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Directories.t

use strict;
use warnings;
use FindBin;
use POSIX ();
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Step::Directories;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Directories';

# The logs are on another disk, and there is no /etc/vsftpd/imscp
sub old
{
    server(
        '/etc/imscp/imscp.conf'         => "A = 1\n",
        '/var/www/imscp/gui/index.php'  => '',
        '/srv/log/a'                    => '',
        '/var/log/imscp'                => { link => '../../srv/log' },
        '/etc/apache2/imscp/x.conf'     => 'X',
        '/etc/postfix/imscp'            => undef,
        '/etc/vsftpd'                   => undef,
        @_
    );
}

# What the kernel says when the filesystem can't exchange two names
my $exchange = \&ServerPlane::Migration::Files::_exchange;
sub unsupported { $! = POSIX::EINVAL(); 0 }
no warnings 'redefine';

subtest 'interruptions' => sub { survives( $STEP, \&old ); };
subtest 'interruptions, on a filesystem that can not exchange two names' => sub {
    local *ServerPlane::Migration::Files::_exchange = \&unsupported;
    survives( $STEP, \&old );
};

subtest 'never without a directory' => sub {
    my $s = old();
    my $exchanged = 0;
    my @wrong;
    my $look = sub {
        push @wrong, "$_ after @_" for grep { !-d $s->path( $_ ) } qw{ /etc/imscp /etc/apache2/imscp /var/www/imscp };
    };
    my ( $rename, $removing ) = ( \&ServerPlane::Migration::Files::_rename, \&ServerPlane::Migration::Files::_removing );
    local *ServerPlane::Migration::Files::_exchange = sub { my $ok = $exchange->( @_ ); $exchanged++ if $ok; $look->( @_ ); $ok };
    local *ServerPlane::Migration::Files::_rename = sub { $rename->( @_ ); $look->( @_ ) };
    local *ServerPlane::Migration::Files::_removing = sub { $removing->( @_ ); $look->( @_ ) };
    $STEP->apply( $s );
    $STEP->undo( $s );
    is_deeply \@wrong, [], 'at any time there is one by the old name';
    is $exchanged, 10, 'each of the five was exchanged, twice';
};

subtest 'applied' => sub {
    my $s = old();
    my $inode = ( stat $s->path( '/etc/apache2/imscp/x.conf' ))[1];
    $STEP->apply( $s );
    my $is = $s->contents();
    is $is->{'/etc/imscp'}, 'link serverplane', 'a relative link';
    is $is->{'/etc/serverplane/imscp.conf'}, "file 644 A = 1\n", 'to the directory with its new name';
    is $is->{'/var/log/serverplane'}, 'link ../../srv/log', "an administrator's link is renamed as a link";
    is $is->{'/var/log/imscp'}, 'link serverplane', 'and has a link, too';
    is(( stat $s->path( '/etc/apache2/serverplane/x.conf' ))[1], $inode, 'nothing is copied' );
    ok !exists $is->{'/etc/vsftpd/serverplane'} && !exists $is->{'/etc/vsftpd/imscp'}, 'nothing is made for one that is missing';
};

subtest 'what is in the way' => sub {
    my $s = old( '/etc/serverplane/x' => '' );
    like error( sub { $STEP->apply( $s ) } ), qr{/etc/serverplane exists already}, 'the new directory';
    ok -f $s->path( '/etc/imscp/imscp.conf' ), 'nothing has happened to the old one';
};

subtest 'undone' => sub {
    my $s = old();
    $STEP->apply( $s );
    spew( $s->path( '/var/cache/serverplane/a' ), 'from the installer' );
    symlink 'serverplane', $s->path( '/var/cache/imscp' );
    spew( $s->path( '/etc/serverplane/new' ), 'later' );
    $STEP->undo( $s );
    is slurp( $s->path( '/etc/imscp/new' )), 'later', 'what came later stays';
    ok !-e $s->path( '/var/cache/serverplane' ) && !-l $s->path( '/var/cache/imscp' ), 'a directory of the installer goes';

    $s = old();
    $STEP->apply( $s );
    unlink $s->path( '/etc/imscp' );
    spew( $s->path( '/etc/imscp/mine' ), '' );
    like error( sub { $STEP->undo( $s ) } ), qr{/etc/imscp is not the link}, 'a directory in place of our link';
    ok -f $s->path( '/etc/imscp/mine' ) && -f $s->path( '/etc/serverplane/imscp.conf' ), 'nothing is removed';
};

done_testing;
