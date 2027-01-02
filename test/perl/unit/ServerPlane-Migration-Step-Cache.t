#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Cache.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Cache.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Step::Cache;
use ServerPlaneTest::Migration qw/ error server survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Cache';
my $GUI = '/var/www/serverplane/gui';

sub old
{
    server(
        '/etc/serverplane/serverplane.conf' => "GUI_ROOT_DIR = $GUI\n",
        "$GUI/data/cache/a"                 => '',
        "$GUI/data/cache/.hidden"           => '',
        "$GUI/data/cache/translations/b"    => '',
        "$GUI/data/cache/l"                 => { link => '../persistent' },
        "$GUI/data/persistent/c"            => 'kept'
    );
}

subtest 'interruptions' => sub { survives( $STEP, \&old, qr{/data/cache/} ); };

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    my $is = $s->contents();
    is_deeply [ grep { m{/data/} } sort keys %{ $is } ], [ map { "$GUI/data/$_" } qw{ cache persistent persistent/c } ],
        'the directory is empty, and nothing behind a link is removed';
};

subtest 'without the directory' => sub {
    my $s = server( '/etc/serverplane/serverplane.conf' => "GUI_ROOT_DIR = $GUI\n" );
    is error( sub { $STEP->apply( $s ) } ), 'no error', 'there is nothing to do';
};

done_testing;
