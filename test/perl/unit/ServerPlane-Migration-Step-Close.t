#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Close.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Close.t

use strict;
use warnings;
use Fcntl ':flock';
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Step::Close;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Close';
my $GUARD = '/etc/nginx/conf.d/00_serverplane_migration.conf';
my $WANTS = '/etc/systemd/system/multi-user.target.wants';

sub old
{
    my $s = server(
        '/etc/passwd'       => "imscp:x:1000:1000::/var/local/imscp:/bin/false\n",
        '/etc/cron.d/imscp' => "* * * * * root x\n",
        '/etc/nginx/conf.d' => undef,
        '/etc/imscp/imscp.conf' => "BASE_SERVER_VHOST = panel.test\nBASE_SERVER_VHOST_PREFIX = http://\nBASE_SERVER_VHOST_HTTP_PORT = 8880\nBASE_SERVER_IP = 0.0.0.0\n",
        '/etc/postfix/main.cf' => "myhostname = x\n",
        ( map { ( "/etc/systemd/system/$_.service" => "[Unit]\n", "$WANTS/$_.service" => { link => "/etc/systemd/system/$_.service" } ) }
            qw/ imscp_daemon imscp_mountall imscp_panel imscp_traffic / ),
        @_
    );
    $s->{'active'} = { map { $_ => 1 } qw/ nginx imscp_daemon imscp_mountall imscp_panel imscp_traffic / };
    $s;
}

subtest 'interruptions' => sub { survives( $STEP, \&old ); };

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    my $guard = slurp( $s->path( $GUARD ));
    like $guard, qr/^allow 127\.0\.0\.1;\nallow ::1;\ndeny all;$/m, 'the panel is closed to others';
    like $guard, qr/^real_ip_header X-Forwarded-For;$/m, 'also through a proxy on the server';
    ok !-e $s->path( '/etc/cron.d/imscp' ), 'cron has no jobs';
    is slurp( $s->backup( 'cron' )), "* * * * * root x\n", 'they are in the backup';
    is_deeply [ grep { $s->{'active'}->{$_} } sort keys %{ $s->{'active'} } ], [ qw/ imscp_mountall nginx / ],
        "the services are stopped, but customers' mounts stay";
    ok !-l $s->path( "$WANTS/imscp_daemon.service" ), 'nor do they start at boot';
    ok -l $s->path( "$WANTS/imscp_mountall.service" ), 'the mounts do';
    my $other = ServerPlane::Migration::Context->new( root => $s->{'root'} );
    ok !$other->lock( '/var/lock/imscp.lock' ), 'the lock of the engine is held';

    $STEP->undo( $s );
    ok $other->lock( '/var/lock/imscp.lock' ), 'and is free again';
    is_deeply [ sort grep { $s->{'active'}->{$_} } keys %{ $s->{'active'} } ],
        [ qw/ imscp_daemon imscp_mountall imscp_panel imscp_traffic nginx / ], 'the services run again';
    my @commands = @{ $s->{'commands'} };
    my ( $start ) = grep { $commands[$_] eq 'systemctl start imscp_panel.service' } 0 .. $#commands;
    my ( $open ) = grep { $commands[$_] eq 'systemctl reload nginx.service' } reverse 0 .. $#commands;
    cmp_ok $open, '>', $start, 'the panel opens when it runs';
    $s->{'commands'} = [];
    $STEP->undo( $s );
    ok $s->ran( qr/^systemctl reload nginx/ ), 'nginx is told again, in case that it was not';
};

subtest 'the way back' => sub {
    my $s = old();
    $STEP->apply( $s );
    like slurp( $s->path( '/etc/postfix/main.cf' )), qr/^soft_bounce = yes$/m, 'mail is never refused for good meanwhile';
    $s->{'answers'}->{'wget'} = sub { ${ $_[2]->{'stderr'} } = "http://127.0.0.1:8880/:\n2027-01-02 10:00:00 ERROR 502: Bad Gateway.\n"; 8 };
    like error( sub { $STEP->undo( $s ) } ), qr/login page can't be fetched: ERROR 502: Bad Gateway\. It stays closed to others until it works/, 'the old panel does not answer';
    ok -e $s->path( $GUARD ), 'so it stays closed';
    is slurp( $s->path( '/etc/postfix/main.cf' )), "myhostname = x\n", 'but mail is as before';
    ok $s->{'active'}->{'imscp_daemon'}, 'and the services run';
    delete $s->{'answers'}->{'wget'};
    $STEP->undo( $s );
    ok !-e $s->path( $GUARD ), 'it answers, and is open';
    is slurp( $s->path( '/etc/postfix/main.cf' )), "myhostname = x\n", 'mail is as before';

    $s = old();
    $s->{'active'}->{'imscp_panel'} = 0;
    $STEP->apply( $s );
    $s->{'answers'}->{'wget'} = sub { 4 };
    $STEP->undo( $s );
    ok !-e $s->path( $GUARD ), 'a panel that did not run before need not answer';
};

subtest 'finished' => sub {
    my $s = old();
    $s->{'active'}->{'postfix'} = 1;
    $STEP->apply( $s );
    $STEP->finish( $s );
    ok !-e $s->path( $GUARD ), 'the panel is open';
    is slurp( $s->path( '/etc/postfix/main.cf' )), "myhostname = x\n", 'mail is as before';
    ok $s->ran( qr/^postqueue -f$/ ), 'what has waited is tried';
    ok $s->ran( qr/^systemctl reload nginx/ ), 'nginx knows';

    $s->{'active'}->{'nginx'} = 1;
    my $asked = 0;
    $s->{'answers'}->{'wget'} = sub { ${ $_[2]->{'stderr'} } = "x ERROR 403: Forbidden.\n"; $asked++ ? 0 : 8 };
    $STEP->finish( $s );
    is $asked, 2, 'it is awaited until others are let in';
    ok $s->ran( qr/^wget .*X-Forwarded-For: 192\.0\.2\.1/ ), 'as one of them';
    no warnings 'once';
    local $ServerPlane::Migration::Panel::PATIENCE = 0;
    $s->{'answers'}->{'wget'} = sub { ${ $_[2]->{'stderr'} } = "x ERROR 403: Forbidden.\n"; 8 };
    $STEP->finish( $s );
    like $s->{'said'}->[-1], qr/403 Forbidden/, 'or that is said';
};

subtest 'nginx' => sub {
    my $s = old();
    $s->{'answers'}->{'nginx'} = sub { slurp( $_[0]->path( $GUARD )) =~ /real_ip/ ? 1 : 0 };
    $STEP->apply( $s );
    unlike slurp( $s->path( $GUARD )), qr/real_ip/, 'addresses of a proxy are left out when they are known already';
    like slurp( $s->path( $GUARD )), qr/^deny all;$/m, 'the panel is closed';

    $s = old();
    $s->{'answers'}->{'nginx'} = sub { 1 };
    like error( sub { $STEP->apply( $s ) } ), qr/couldn't be closed/, 'a broken configuration';
    ok !-e $s->path( $GUARD ), 'is not made worse';
};

subtest 'what runs' => sub {
    my $s = old( '/proc/77/status' => "Name:\tphp\nUid:\t1000\t1000\t1000\t1000\n", '/proc/78/status' => "Name:\tx\nUid:\t10001\t0\t0\t0\n" );
    no warnings 'once';
    local $ServerPlane::Migration::Step::Close::PATIENCE = -1;
    open my $fh, '>', $s->path( '/var/lock/imscp-backup-all.lock' ) or die;
    flock $fh, LOCK_EX or die;
    like error( sub { $STEP->apply( $s ) } ), qr{still holds /var/lock/imscp-backup-all\.lock}, 'a job';
    ok $s->{'active'}->{'imscp_daemon'}, 'nothing was stopped in the middle of it';
    close $fh;

    is_deeply [ ServerPlane::Migration::Step::Close::_commandsOf( $s, 1000 ) ], [ 'php (77)' ], 'commands of the user';
};

subtest 'later' => sub {
    my $s = old();
    $STEP->apply( $s );
    unlink $s->path( $GUARD );
    my $other = ServerPlane::Migration::Context->new( root => $s->{'root'} );
    $s->unlock( $_ ) for ServerPlane::Migration::Names::jobs();
    $s->{'active'}->{'imscp_daemon'} = 1;
    $STEP->resume( $s );
    ok -f $s->path( $GUARD ), 'closed again';
    ok !$other->lock( '/var/lock/imscp.lock' ), 'locked again';
    ok !$s->{'active'}->{'imscp_daemon'}, 'stopped again';

    unlink $s->path( '/etc/systemd/system/imscp_panel.service' );
    symlink 'serverplane_panel.service', $s->path( '/etc/systemd/system/imscp_panel.service' );
    $s->{'active'}->{'imscp_panel'} = 1;
    $STEP->resume( $s );
    ok $s->{'active'}->{'imscp_panel'}, 'the new service by its old name is left alone';
};

my $ONE = "# CRON(8) configuration file - auto-generated by i-MSCP\n\nPATH=/bin\n\n\n# imscp [P] entry BEGIN\n\@daily root p\n# imscp [P] entry ENDING\n";
my $BOTH = "* * * * * root x\n\n# imscp [P] entry BEGIN\n\@daily root p\n# imscp [P] entry ENDING\n";

subtest 'the old engine makes a new file with jobs' => sub {
    my $s = old();
    chmod 0640, $s->path( '/etc/cron.d/imscp' );
    $STEP->apply( $s );
    spew( $s->path( '/etc/cron.d/imscp' ), $ONE );
    $STEP->undo( $s );
    is slurp( $s->path( '/etc/cron.d/imscp' )), $BOTH, 'undone, all jobs are there, and the new one';
    is sprintf( '%o', ( stat $s->path( '/etc/cron.d/imscp' ))[2] & 07777 ), '640', 'with the permissions of the old file';
    spew( $s->path( '/etc/cron.d/imscp' ), "changed since\n" );
    $STEP->undo( $s );
    is slurp( $s->path( '/etc/cron.d/imscp' )), "changed since\n", 'undone again, what came after that stays';

    # It is at work when the panel is closed, and is waited for
    $s = old();
    open my $fh, '>', $s->path( '/var/lock/imscp.lock' ) or die;
    flock $fh, LOCK_EX or die;
    no warnings 'redefine';
    my $say = \&ServerPlaneTest::Migration::say;
    local *ServerPlaneTest::Migration::say = sub {
        $say->( @_ );
        return unless $_[1] =~ /^Waiting for/;
        spew( $s->path( '/etc/cron.d/imscp' ), $ONE );
        close $fh;
    };
    $STEP->apply( $s );
    ok !-e $s->path( '/etc/cron.d/imscp' ), 'while it is waited for: cron has no jobs';
    is slurp( $s->backup( 'cron' )), $BOTH, 'and all are in the backup';

    spew( $s->path( '/etc/cron.d/imscp' ), $ONE );
    $STEP->apply( $s );
    is slurp( $s->backup( 'cron' )), $BOTH, 'applied again, the saved file is not replaced';
};

subtest 'taken up again, but not as it should be' => sub {
    my $s = old();
    $s->{'active'}->{'postfix'} = 1;
    $STEP->apply( $s );
    $s->{'answers'}->{'nginx'} = sub { 1 };
    $s->{'active'}->{'imscp_daemon'} = 1;
    like error( sub { $STEP->resume( $s ) } ), qr/^The panel couldn't be closed: nginx finds faults/, 'going forward, an open panel ends it';
    ok $s->{'active'}->{'imscp_daemon'}, 'before anything else is done';
    is error( sub { $STEP->resume( $s, back => 1 ) } ), 'no error', 'but not on the way back';
    like $s->{'said'}->[-1], qr/^WARNING: The panel may be open to others/, 'where it is told';
    ok !$s->{'active'}->{'imscp_daemon'}, 'and the rest is done';

    delete $s->{'answers'}->{'nginx'};
    $s->{'answers'}->{'systemctl'} = sub { my ( undef, $arguments ) = @_; "@{ $arguments }" eq 'reload postfix.service' ? 1 : 0 };
    like error( sub { $STEP->resume( $s ) } ), qr/^Mail couldn't be protected: systemctl reload postfix/, 'the same for mail';
    is error( sub { $STEP->resume( $s, back => 1 ) } ), 'no error', 'which does not stop the way back';
    like $s->{'said'}->[-1], qr/^WARNING: Postfix may refuse mail for good/, 'either';
};

subtest 'undone after a restart of the server' => sub {
    my $s = old( '/etc/tmpfiles.d/imscp_panel.conf' => "d /run/imscp\n" );
    $STEP->apply( $s );
    $STEP->undo( $s );
    my @order = $s->ran( qr/^(?:systemd-tmpfiles|systemctl start imscp_panel)/ );
    is_deeply \@order, [ 'systemd-tmpfiles --create ' . $s->path( '/etc/tmpfiles.d/imscp_panel.conf' ), 'systemctl start imscp_panel.service' ],
        'the panel has its directory in /run, which was not made at boot';
};

subtest 'the way back without all services' => sub {
    my $s = old();
    $s->{'active'}->{'postfix'} = 1;
    $STEP->apply( $s );
    spew( $s->backup( 'restart.json' ), '["php5.5-fpm","dovecot","apache2"]' );
    $s->{'gone'} = { 'php5.5-fpm' => 1 };
    $s->{'answers'}->{'systemctl'} = sub {
        my ( undef, $arguments ) = @_;
        return ( 0, 'LoadState=' . ( $arguments->[-1] =~ /^php5/ ? 'not-found' : 'loaded' )) if $arguments->[0] eq 'show';
        $arguments->[0] eq 'restart' && $arguments->[-1] =~ /^dovecot/ ? 1 : 0;
    };
    $STEP->undo( $s );
    my $said = join "\n", @{ $s->{'said'} };
    like $said, qr/not installed any more.*: php5\.5-fpm\./, 'one that was removed is told';
    like $said, qr/^WARNING: These services can't be started: dovecot\./m, 'one that fails is a warning';
    ok $s->ran( qr/^systemctl restart apache2/ ), 'the others start';
    ok !-e $s->path( $GUARD ), 'the panel is open';
    is slurp( $s->path( '/etc/postfix/main.cf' )), "myhostname = x\n", 'mail is as before';
};

subtest 'a panel that did not work before' => sub {
    no warnings 'once';
    local $ServerPlane::Migration::Panel::PATIENCE = 0;
    my $s = old();
    $s->{'answers'}->{'wget'} = sub {
        ${ $_[2]->{'stderr'} } = grep( /X-Forwarded/, @{ $_[1] } ) ? "x ERROR 403: Forbidden.\n" : "x ERROR 502: Bad Gateway.\n";
        8;
    };
    like error( sub { $STEP->apply( $s ) } ), qr/ERROR 502.*Only the panel has been closed so far\. Go back with --rollback/, 'ends it at once';
    ok $s->{'active'}->{'imscp_panel'}, 'nothing was stopped';
    $STEP->undo( $s );
    ok !-e $s->path( $GUARD ), 'and the way back does not ask for more';
};

subtest 'services that read the old configuration again' => sub {
    my $s = old();
    $STEP->apply( $s );
    spew( $s->backup( 'restart.json' ), '["apache2","postfix"]' );
    $STEP->undo( $s );
    is_deeply [ $s->ran( qr/^systemctl restart/ ) ], [ map { "systemctl restart $_.service" } qw/ apache2 postfix postfix / ],
        'restarted, and Postfix once more when mail is as before';
    ok !-e $s->backup( 'restart.json' ), 'once';
};

done_testing;
