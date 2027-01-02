#!/usr/bin/perl

# The panel, closed and open (ServerPlane::Migration::Panel).

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Panel;
use ServerPlaneTest::Migration qw/ error server slurp spew /;
use Test::More;

my $PANEL = 'ServerPlane::Migration::Panel';
my $GUARD = '/etc/nginx/conf.d/00_serverplane_migration.conf';
my $SITE = '/etc/nginx/sites-available/00_master.conf';
my $SSL = '/etc/nginx/sites-available/00_master_ssl.conf';
my $RULES = "server {\n    listen 0.0.0.0:8880;\n    allow 192.0.2.1;\n    deny all;\n}\n";

sub old
{
    my $s = server(
        '/etc/imscp/imscp.conf' => "BASE_SERVER_VHOST = panel.test\nBASE_SERVER_VHOST_PREFIX = http://\nBASE_SERVER_VHOST_HTTP_PORT = 8880\n"
            . "BASE_SERVER_VHOST_HTTPS_PORT = 8443\nPANEL_SSL_ENABLED = yes\nBASE_SERVER_IP = 192.0.2.5\n",
        '/etc/nginx/conf.d' => undef,
        $SITE => $RULES,
        $SSL  => "# server {\nserver {\n    listen 0.0.0.0:8443 ssl;\n}\n",
        '/etc/nginx/sites-enabled/00_master.conf' => { link => '../sites-available/00_master.conf' }
    );
    $s->{'active'}->{'nginx'} = 1;
    $s;
}

my $answer = sub { my ( $status, $text ) = @_; sub { ${ $_[2]->{'stderr'} } = $text; $status } };
my $forbidden = $answer->( 8, "x ERROR 403: Forbidden.\n" );

subtest 'closed and open' => sub {
    my $s = old();
    my %before = %{ $s->contents() };
    $PANEL->close( $s );
    my $site = slurp( $s->path( $SITE ));
    like $site, qr/\Aserver \{\n    # serverplane-migrate BEGIN.*return 403;.*allow 127\.0\.0\.1;\n    allow ::1;\n    # serverplane-migrate END\n\n    listen/s,
        "our rules come before the administrator's";
    is( () = slurp( $s->path( $SSL )) =~ /serverplane-migrate BEGIN/g, 1, 'in each server block' );
    like slurp( $s->path( $GUARD )), qr/^deny all;$/m, 'and for all sites';
    my ( $asked ) = $s->ran( qr/^wget/ );
    like $asked, qr{--bind-address=192\.0\.2\.5 .*http://192\.0\.2\.5:8880/}, "others are refused: asked from the server's own address";

    my $reloads = () = $s->ran( qr/reload nginx/ );
    $PANEL->close( $s );
    is slurp( $s->path( $SITE )), $site, 'closed again, the lines are there once';
    is scalar( () = $s->ran( qr/reload nginx/ )), $reloads, 'and nginx is left alone';

    $PANEL->open( $s );
    is_deeply $s->contents(), \%before, 'open, everything is as it was';
};

subtest 'ended before nginx was told' => sub {
    for ( [ 'let in', sub { ( 0, 'page' ) } ], [ "can't be asked", $answer->( 4, "failed: Connection refused.\n" ) ] ) {
        my ( $name, $open ) = @{ $_ };
        my $s = old();
        $PANEL->close( $s );
        my $closed = $s->contents();
        $s->{'commands'} = [];
        $s->{'answers'}->{'wget'} = sub { ( $s->ran( qr/reload nginx/ ) ? $forbidden : $open )->( @_ ) };
        is error( sub { $PANEL->close( $s ) } ), 'no error', "$name: closed";
        is scalar( () = $s->ran( qr/reload nginx/ )), 1, 'nginx reads its files';
        is_deeply $s->contents(), $closed, 'which stay as they are';
    }
};

subtest "what isn't closed" => sub {
    my $s = old();
    my %before = %{ $s->contents() };
    no warnings 'once';
    local $ServerPlane::Migration::Panel::PATIENCE = 0;
    $s->{'answers'}->{'wget'} = sub { ( 0, 'page' ) };
    like error( sub { $PANEL->close( $s ) } ), qr/still lets others in/, 'is a failure';
    is_deeply $s->contents(), \%before, 'and the files are as they were';

    $s->{'answers'}->{'wget'} = $answer->( 4, "failed: Connection refused.\n" );
    $PANEL->close( $s );
    ok -f $s->path( $GUARD ), "what nobody reaches is closed";
};

subtest 'the installer writes the files anew' => sub {
    my $s = old();
    is $PANEL->carryOver( $RULES, "server {\n    new;\n}\n" ), "server {\n    new;\n}\n", 'in an ordinary upgrade nothing is added';
    $PANEL->close( $s );
    like $PANEL->carryOver( slurp( $s->path( $SITE )), "server {\n    new;\n}\n" ), qr/\Aserver \{\n    # serverplane-migrate BEGIN.*END\n\n    new;/s, 'the lines stay';
};

subtest 'the login page' => sub {
    my $s = old();
    is $PANEL->problem( $s ), undef, 'works';
    my ( $asked ) = $s->ran( qr/^wget/ );
    like $asked, qr{--bind-address=127\.0\.0\.1 --header=Host: panel\.test http://192\.0\.2\.5:8880/index\.php\?admin=1$}, 'also in maintenance mode';

    my $works = '<input name="uname">';
    $s->{'answers'}->{'wget'} = sub { $_[1]->[-1] =~ /^https/ ? ( 0, $works ) : $answer->( 8, "0 redirections exceeded.\n" )->( @_ ) };
    is $PANEL->problem( $s ), undef, 'everybody is sent to HTTPS';
    for ( [ "0 redirections exceeded.\n", 'it sends everybody to another address' ], [ "x\nUsername/Password Authentication Failed.\n", 'it asks for a password' ],
        [ "failed: Connection refused.\n", 'failed: Connection refused' ] ) {
        $s->{'answers'}->{'wget'} = $answer->( 8, $_->[0] );
        is $PANEL->problem( $s ), "The panel's login page can't be fetched: $_->[1].", $_->[1];
    }

    $s->{'answers'}->{'wget'} = $forbidden;
    like $PANEL->problem( $s ), qr/ERROR 403/, 'addresses are refused';
    is $PANEL->problemWhenClosed( $s ), undef, 'not when our rules come first';
    spew( $s->path( $SITE ), "server {\n    location / {\n        deny all;\n    }\n}\n" );
    like $PANEL->problemWhenClosed( $s ), qr/ERROR 403/, 'but those of a location count';
};

done_testing;
