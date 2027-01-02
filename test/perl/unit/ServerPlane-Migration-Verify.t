#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Verify: a server that is as it should be,
# and for each check what makes it fail.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Verify.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Verify;
use ServerPlaneTest::Migration qw/ server slurp spew /;
use Test::More;

my $VERIFY = 'ServerPlane::Migration::Verify';
my @NEW = map { "serverplane_$_" } qw/ daemon mountall panel traffic /;

{
    package FakeDbh;
    sub selectall_arrayref
    {
        my ( $self, $query ) = @_;
        return $self->{'mail'} if $query =~ /^SELECT mail_addr/;
        return [] if $query =~ /FROM plugin/;
        my ( $table ) = $query =~ /FROM (\w+)/ or die $query;
        $self->{'statuses'}->{$table} // [ [ 'ok', 1 ] ];
    }
    sub selectcol_arrayref
    {
        my ( $self, $query ) = @_;
        return $self->{'plugins'} if $query =~ /FROM plugin/;
        $query =~ /^SELECT domain_name FROM domain WHERE domain_status = 'disabled'/ ? $self->{'disabled'} // [] : die $query;
    }
    sub selectrow_array
    {
        my ( $self, $query ) = @_;
        return 0 if $query =~ /plugin_error/;
        return $self->{'count'}->{$1} // 1 if $query =~ /^SELECT COUNT\(\*\) FROM (\w+)$/;
        return 289 if $query =~ /DATABASE_REVISION/;
        die $query;
    }
}

no warnings qw/ redefine once /;
*ServerPlaneTest::Migration::dbh = sub { $_[0]->{'dbh'} // die "Couldn't connect to the database: no\n" };

my $CRON = "# serverplane [{ENTRY_ID}] entry BEGIN\n# serverplane [{ENTRY_ID}] entry ENDING\n";

# After the migration, with the numbers from before it
sub migrated
{
    my $s = server(
        '/etc/serverplane/serverplane.conf' => "BASE_SERVER_IP = 192.0.2.5\nBASE_SERVER_VHOST = panel.test\n"
            . "BASE_SERVER_VHOST_PREFIX = https://\nBASE_SERVER_VHOST_HTTPS_PORT = 8443\nSERVER_HOSTNAME = host.test\n",
        '/etc/cron.d/serverplane' => $CRON,
        '/etc/bind/named.conf.local' => "// serverplane [x.test] entry BEGIN\n// serverplane [x.test] entry ENDING\n"
    );
    $s->{'gone'} = { 'php5.6-fpm' => 1 };
    $s->{'active'} = { map { $_ => 1 } @NEW, qw/ apache2 nginx named postfix dovecot php8.4-fpm / };
    spew( $s->backup( 'active.json' ), '["apache2","nginx","named","postfix","dovecot","php8.4-fpm","php5.6-fpm"]' );
    $s->{'dbh'} = bless {
        plugins => [ 'SGW_Mcp' ],
        mail    => [
            [ 'Box@x.test', 'normal_mail' ], [ '@catch.test', 'alias_catchall' ], [ 'a@relayed.test', 'alias_forward' ],
            [ 'admin@host.test', 'normal_mail' ]
        ]
    }, 'FakeDbh';
    my %tables = ( aliases => [ 'box@x.test', '@catch.test', 'a@relayed.test' ], domains => [ 'x.test', 'catch.test' ], relay_domains => [ 'relayed.test' ] );
    $s->{'tables'} = \%tables;
    $s->{'answers'}->{'postmap'} = sub {
        my ( undef, $arguments, $options ) = @_;
        my ( $table ) = $arguments->[-1] =~ m{^hash:/etc/postfix/serverplane/(\w+)$} or die "@{ $arguments }";
        my %has = map { $_ => 1 } @{ $tables{$table} };
        my $found = join '', map { "$_\tx\n" } grep { $has{$_} } split /\n/, $options->{'input'};
        ${ $options->{'stderr'} } = '';
        ( length $found ? 0 : 1, $found );
    };
    $VERIFY->new( $s )->snapshot();
    $s->{'commands'} = [];
    $s;
}

sub fails
{
    my ( $name, $change, @expected ) = @_;
    my $s = migrated();
    $change->( $s );
    my @found = $VERIFY->new( $s )->run();
    subtest $name => sub {
        is scalar @found, scalar @expected, @expected ? 'is found' : 'is no failure';
        like $found[$_] // '', $expected[$_], 'and named' for 0 .. $#expected;
    } or diag explain \@found;
    $s;
}

my $s = migrated();
is_deeply [ $VERIFY->new( $s )->run() ], [], 'a server that is as it should be';
my ( $wget ) = $s->ran( qr/^wget/ );
like $wget, qr{--bind-address=127\.0\.0\.1 --header=Host: panel\.test https://192\.0\.2\.5:8443/index\.php\?admin=1$},
    'the panel is asked where it listens, from an address that is let in';
ok !grep( /x\.test|catch/, @{ $s->{'commands'} } ), "no customer's name gets into the log";
ok $s->ran( qr/^\Q$_\E/ ), "$_ is run" for 'apache2ctl configtest', 'nginx -t', 'named-checkconf', 'postfix check', 'doveconf';

fails( 'a new service that does not run', sub { $_[0]->{'active'}->{'serverplane_traffic'} = 0 }, qr/^The service serverplane_traffic doesn't run/ );
fails( 'an old service', sub { spew( $_[0]->path( '/etc/systemd/system/imscp_panel.service' ), 'x' ) }, qr/imscp_panel of version 1\.6 is still/ );
fails( "a customers' service", sub {
    my $s = shift;
    $s->{'active'}->{'dovecot'} = 0;
    $s->{'answers'}->{'systemctl'} = sub {
        my ( undef, $arguments ) = @_;
        my ( $action, $service ) = ( $arguments->[0], $arguments->[-1] =~ s/\.service$//r );
        return ( 0, 'LoadState=' . ( $service eq 'php5.6-fpm' ? 'not-found' : 'loaded' ) . "\n" ) if $action eq 'show';
        $s->{'active'}->{$service} ? 0 : 3;
    };
}, qr/^The service dovecot doesn't run, and it did/ );
fails( 'a configuration with a fault', sub {
    $_[0]->{'answers'}->{'named-checkconf'} = sub { ${ $_[2]->{'stderr'} } = ''; ( 1, "/etc/bind/x:1: unknown option 'y'\n" ) };
    $_[0]->{'answers'}->{'apache2ctl'} = sub { ${ $_[2]->{'stderr'} } = "AH00558: name\nAH00526: Syntax error on line 1\n"; 1 };
}, qr/^apache2ctl configtest finds a fault in its configuration: AH00526/, qr/^named-checkconf .*unknown option/ );
fails( 'a panel with an error', sub { $_[0]->{'answers'}->{'wget'} = sub { ${ $_[2]->{'stderr'} } = "x:\n2027 ERROR 500: Internal Server Error.\n"; 8 } },
    qr/^The panel's login page can't be fetched: ERROR 500: Internal Server Error\. See / );
fails( 'an error of PHP in the page', sub { $_[0]->{'answers'}->{'wget'} = sub { ( 0, 'name="uname" <b>Fatal error</b>' ) } }, qr/shows an error of PHP/ );
fails( 'another page', sub { $_[0]->{'answers'}->{'wget'} = sub { ( 0, 'It works' ) } }, qr/not with its login page/ );
fails( 'a mailbox too few', sub { $_[0]->{'dbh'}->{'count'} = { mail_users => 0 } }, qr/^The number of mail accounts is 0, and was 1 before the migration\.$/ );
ok grep( /^The number of mail accounts is 3, and was 1/, @{ fails( 'mailboxes that are new', sub { $_[0]->{'dbh'}->{'count'} = { mail_users => 3 } } )->{'said'} } ), 'are only told';
fails( 'a subdomain too few', sub { $_[0]->{'dbh'}->{'count'} = { subdomain_alias => 0 } }, qr/^The number of subdomains is 1, and was 2/ );
fails( 'no numbers', sub { unlink $_[0]->backup( 'counts.json' ) }, qr/^Couldn't check the numbers of accounts/, qr/^Couldn't check the plugins/ );
fails( 'a plugin that is off', sub { $_[0]->{'dbh'}->{'plugins'} = [] }, qr/^The plugin SGW_Mcp isn't enabled/ );
fails( 'an error of the engine', sub { $_[0]->{'dbh'}->{'statuses'} = { domain => [ [ 'it broke', 2 ] ] } }, qr/^Domains: 2 in error/ );
fails( 'an address that Postfix does not know', sub { shift @{ $_[0]->{'tables'}->{'aliases'} } }, qr/^Postfix doesn't know 1 of the mail addresses/ );
fails( 'a domain that it does not know', sub { @{ $_[0]->{'tables'}->{'relay_domains'} } = () }, qr/^Postfix doesn't know 1 of the domains/ );
fails( 'the domain of a disabled customer', sub {
    shift @{ $_[0]->{'tables'}->{'domains'} };
    $_[0]->{'dbh'}->{'disabled'} = [ 'X.test' ];
} );
fails( "Postfix' table is missing", sub { $_[0]->{'answers'}->{'postmap'} = sub { ${ $_[2]->{'stderr'} } = "postmap: fatal: open x\n"; 1 } },
    qr/^Couldn't check the addresses for mail: postmap failed/ );
fails( 'the old jobs', sub { spew( $_[0]->path( '/etc/cron.d/imscp' ), '' ) }, qr/still in \/etc\/cron\.d\/imscp/ );
fails( 'an old mark', sub { spew( $_[0]->path( '/etc/cron.d/x' ), "# imscp [a] entry BEGIN\n" ) }, qr/^\/etc\/cron\.d\/x has entries with marks of version 1\.6/ );
fails( 'an entry that is there twice', sub { spew( $_[0]->path( '/etc/cron.d/serverplane' ), $CRON . $CRON ) },
    qr/^\/etc\/cron\.d\/serverplane has the entry \[\{ENTRY_ID\}\] 2 times/ );
fails( 'one that was there twice before', sub {
    spew( $_[0]->path( '/etc/cron.d/x' ), "# serverplane [a] entry BEGIN\n" x 2 );
    spew( $_[0]->backup( 'files/etc/cron.d/x' ), "# imscp [a] entry BEGIN\n" x 2 );
} );
my $nobody = sub { my ( @names ) = @_; sub { my $s = shift; $s->{'answers'}->{'getent'} = sub { my $user = $_[1]->[-1]; grep( { $_ eq $user } @names ) ? 2 : 0 } } };
fails( 'a job of a user who does not exist', sub {
    my $s = shift;
    spew( $s->path( '/etc/cron.d/x' ), "MAILTO=gone\n# * * * * * gone x\n*/5 1-3 * * mon\timscp  x\n\@daily imscp y\n" );
    $nobody->( qw/ imscp gone / )->( $s );
}, qr{^cron ignores /etc/cron\.d/x, because there is no user imscp\.} );
fails( 'one who did not exist before', sub {
    my $s = shift;
    for ( $s->path( '/etc/crontab' ), $s->backup( 'files/etc/crontab' )) { spew( $_, "0 1 * * * gone x\n" ) }
    $nobody->( 'gone' )->( $s );
} );
{
    my $s = migrated();
    delete $s->{'dbh'};
    my @found = $VERIFY->new( $s )->run();
    is_deeply \@found, [ "Couldn't check the database: Couldn't connect to the database: no" ], 'without a database that is said once';
}

subtest 'pending work' => sub {
    my $s = migrated();
    $s->{'dbh'}->{'statuses'} = { domain => [ [ 'tochange', 1 ] ] };
    $s->{'answers'}->{'/usr/bin/perl'} = sub { $s->{'dbh'}->{'statuses'} = {}; 0 };
    is_deeply [ $VERIFY->new( $s )->run() ], [], 'is done';
    is_deeply [ $s->ran( qr/^\/usr\/bin\/perl/ ) ], [ '/usr/bin/perl /var/www/serverplane/engine/serverplane-rqst-mngr' ], 'by the engine';
    $s->{'dbh'}->{'statuses'} = { domain => [ [ 'tochange', 1 ] ] };
    $s->{'answers'}->{'/usr/bin/perl'} = sub { 1 };
    like +( $VERIFY->new( $s )->run())[0], qr/^Domains: 1 pending/, 'or is a failure';
};

done_testing;
