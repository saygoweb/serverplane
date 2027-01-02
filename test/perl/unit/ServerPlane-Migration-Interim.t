# What customers' services read comes back when the installer didn't end

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../../../engine/PerlLib", "$FindBin::Bin/../../../engine/PerlVendor", "$FindBin::Bin/../lib";
use JSON::PP qw/ decode_json encode_json /;
use ServerPlane::Migration::Files 'saved';
use ServerPlane::Migration::Interim;
use ServerPlaneTest::Migration qw/ contents error server slurp spew /;
use Test::More;

my $INTERIM = 'ServerPlane::Migration::Interim';
my $UNIT = '/usr/local/lib/systemd/system/serverplane_migration_interim.service';
my $POOL = '/etc/php/8.4/fpm/pool.d/cust.conf';

# Without the lock
sub files
{
    my $contents = $_[0]->contents();
    delete $contents->{'/run/serverplane-migrate.lock'};
    $contents;
}

# Before the installer is run
sub old
{
    my $s = server(
        '/etc/serverplane/serverplane.conf'    => 'converted',
        '/etc/serverplane/mounts/mounts.conf'  => 'two',
        '/etc/imscp'                           => { link => 'serverplane' },
        $POOL                                  => 'pool',
        '/etc/bind/named.conf.local'           => 'zones',
        '/etc/systemd/system/a.service.d/b'    => '',
        '/etc/cron.d/other'                    => '',
        '/etc/hosts'                           => 'hosts',
        '/run'                                 => undef,
        '/var/cache/bind/serverplane/cust.db'  => 'zone',
        '/var/cache/bind/imscp'                => { link => 'serverplane' },
        '/var/www/serverplane/gui/data/certs/c' => 'certificate',
        '/var/www/imscp'                       => { link => 'serverplane' }
    );
    spew( saved( $s, '/var/www/imscp/gui/data/certs/c' ), 'certificate', 0644 );
    spew( $s->backup( 'active.json' ), encode_json( [ qw/ apache2 mariadb ssh php8.4-fpm bind9 imscp_panel / ] ));
    $s;
}

# What it does to them before it makes them anew
sub half
{
    my ( $s ) = @_;
    unlink $s->path( $POOL ) or die;
    spew( $s->path( '/etc/bind/named.conf.local' ), '' );
    spew( $s->path( '/etc/serverplane/mounts/mounts.conf' ), 'none' );
    spew( $s->path( '/etc/serverplane/serverplane.conf' ), 'new' );
    spew( $s->path( '/etc/hosts' ), 'new' );
    spew( $s->path( '/etc/cron.d/serverplane' ), 'jobs' );
    spew( $s->path( '/etc/systemd/system/serverplane_panel.service' ), 'panel' );
    unlink $s->path( '/var/cache/bind/serverplane/cust.db' ) or die;
    system( 'rm', '-r', $s->path( '/var/www/serverplane/gui' ));
}

sub state { spew( $_[0]->backup( 'installer.json' ), encode_json( $_[1] )) }

sub killed
{
    my ( $state ) = @_;
    my $s = old();
    $INTERIM->keep( $s );
    half( $s );
    state( $s, $state // { state => 'running' } );
    $s;
}

my $want = do {
    my $s = old();
    $INTERIM->keep( $s );
    spew( $s->path( $_ ), 'new' ) for '/etc/serverplane/serverplane.conf', '/etc/hosts';
    files( $s );
};

subtest 'the server is started after the installer was killed' => sub {
    my $s = killed();
    $INTERIM->boot( $s );
    is_deeply files( $s ), $want, "customers' services have their files, and the panel's settings and the system's are left alone";
    my @started = map { /^systemctl restart --no-block (\S+)\.service$/ } @{ $s->{'commands'} };
    is_deeply \@started, [ qw/ serverplane_migration_mounts mariadb php8.4-fpm bind9 apache2 / ], 'they are started, and nothing else';
    my ( $reload, $first ) = map { my $p = $_; grep { $s->{'commands'}->[$_] =~ $p } 0 .. $#{ $s->{'commands'} } } qr/daemon-reload/, qr/restart --no-block \S+mounts/;
    cmp_ok $reload, '<', $first, 'systemd knows the units by then';
    my ( $kept ) = glob $s->backup( 'interrupted/*/etc/cron.d/serverplane' );
    is slurp( $kept ), 'jobs', 'what was there is kept';
    ok decode_json( slurp( $s->backup( 'installer.json' )))->{'restored'}, 'and that is written down';

    spew( $s->path( $POOL ), 'by hand' );
    $INTERIM->boot( $s );
    is slurp( $s->path( $POOL )), 'by hand', 'the next start leaves everything alone';
};

subtest 'nothing to do' => sub {
    for ( undef, { state => 'done' }, { state => 'failed', restored => 1 } ) {
        my $s = killed( $_ // {} );
        unlink $s->backup( 'installer.json' ) unless $_;
        my $before = files( $s );
        $INTERIM->boot( $s );
        is_deeply files( $s ), $before, $_ ? encode_json( $_ ) : 'never run';
    }

    my $s = killed();
    my $before = files( $s );
    my $other = ServerPlane::Migration::Context->new( root => $s->{'root'} );
    $other->lock( ServerPlane::Migration::Context::LOCK_FILE );
    $INTERIM->boot( $s );
    is_deeply files( $s ), $before, 'serverplane-migrate is running';

    $s = killed();
    unlink $s->backup( 'interim.json' ) or die;
    $before = files( $s );
    $INTERIM->boot( $s );
    is_deeply files( $s ), $before, 'there is no whole copy';
};

subtest 'while it is undone' => sub {
    my $s = killed( { state => 'done', undoing => 1 } );
    spew( $s->backup( 'before.json' ), encode_json( { '/etc/php' => {}, '/etc/hosts' => {} } ));
    spew( $s->backup( 'after.json' ), encode_json( { '/etc/php' => { '/8.4/fpm/pool.d/cust.conf' => 'installer' }, '/etc/hosts' => { '' => 'installer' } } ));
    $INTERIM->boot( $s );
    is slurp( $s->path( $POOL )), 'pool', 'the files are back';
    my $after = decode_json( slurp( $s->backup( 'after.json' )));
    like $after->{'/etc/php'}->{'/8.4/fpm/pool.d/cust.conf'}, qr/^file /, "nobody takes that for somebody's change";
    is $after->{'/etc/hosts'}->{''}, 'installer', 'what somebody has changed is still known';
};

subtest 'interruptions' => sub {
    my ( $count, @wrong ) = ( 0 );
    while ( 1 ) {
        my $s = killed();
        last unless ServerPlaneTest::Migration::killedAt( sub { $INTERIM->boot( $s ) }, $count + 1 );
        $count++;
        $INTERIM->boot( $s );
        push @wrong, $count unless ServerPlaneTest::Migration::same( files( $s ), $want );
    }
    cmp_ok $count, '>', 10, "$count changes";
    is "@wrong", '', 'ended before any of them and started again';
};

subtest 'the unit' => sub {
    my $s = old();
    my $before = files( $s );
    $INTERIM->addUnit( $s );
    my $unit = slurp( $s->path( $UNIT ));
    like $unit, qr/^Before=(?=.*\bmariadb\.service\b)(?=.*\bapache2\.service\b)(?=.*\bserverplane_mountall\.service\b)(?=.*\bimscp_mountall\.service\b)(?=.*\bserverplane_migration_mounts\.service\b)/m, 'it comes first';
    unlike $unit, qr/ssh/, 'but not before what has nothing to do with it';
    like $unit, qr{^ExecStart=/usr/bin/perl -I/var/backups/serverplane-migration/program/PerlLib -I/var/backups/serverplane-migration/program/PerlVendor -MServerPlane::Migration::Interim }m, 'it does not need the checkout';
    my $program = $s->backup( 'program' );
    is `cd / && env -u PERL5LIB $^X -I$program/PerlLib -I$program/PerlVendor -MServerPlane::Migration::Interim -e 'print \$INC{"ServerPlane/Migration/Interim.pm"}' 2>&1`,
        "$program/PerlLib/ServerPlane/Migration/Interim.pm", 'because its program is in the backup';
    is readlink( $s->path( '/usr/local/lib/systemd/system/multi-user.target.wants/serverplane_migration_interim.service' )),
        '../serverplane_migration_interim.service', 'it is enabled';
    $INTERIM->removeUnit( $s ) for 1, 2;
    my %left = %{ files( $s ) };
    delete $left{$_} for qw{ /usr /usr/local /usr/local/lib };
    is_deeply \%left, $before, 'and goes, with its directories';
};

done_testing;
