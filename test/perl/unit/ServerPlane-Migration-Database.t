#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Database: the way back. The dumps are in
# ServerPlane-Migration-Step-Backup.t.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Database.t

use strict;
use warnings;
use FindBin;
use JSON::PP;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Database;
use ServerPlane::Migration::Files 'saved';
use ServerPlaneTest::Migration qw/ error server slurp spew /;
use Test::More;

{
    package FakeDbh;
    sub quote { "'$_[1]'" }
    sub quote_identifier { "`$_[1]`" }
    sub do { push @{ $_[0]->{'done'} }, $_[1]; 1 }
    sub selectcol_arrayref
    {
        my ( $self, $query, undef, @values ) = @_;
        return [ qw/ imscp imscp_pma imscp_roundcube / ] if $query =~ /schemata/;
        return [ map { $_->[0] } @{ $self->{'tables'}->{ $values[0] } } ] if $query =~ /information_schema\.tables/;
        return [ 'customer', 'dovecot_ofCustomer' ] if $query =~ /FROM sql_user/;
        my ( $name ) = $query =~ /^SHOW GRANTS FOR (.*)/ or die "unexpected query: $query";
        $self->{'users'}->{$name}->[1];
    }
    sub selectall_arrayref
    {
        my ( $self, $query, undef, @values ) = @_;
        return $self->{'tables'}->{ $values[0] } if $query =~ /information_schema\.tables/;
        [ map { [ /'(.*)'\@'(.*)'/ ] } sort keys %{ $self->{'users'} } ];
    }
    sub selectrow_array { $_[0]->{'users'}->{ ( $_[1] =~ /^SHOW CREATE USER (.*)/ )[0] }->[0] }
}
no warnings qw/ redefine once /;
*ServerPlaneTest::Migration::dbh = sub { $_[0]->{'dbh'} };
*ServerPlaneTest::Migration::databasePassword = sub { 'secret' };

sub user { my ( $name, $hash, @grants ) = @_; ( $name => [ "CREATE USER $name IDENTIFIED BY PASSWORD '$hash'", [ @grants ] ] ) }

sub migrated
{
    my $s = server(
        '/etc/imscp/imscp.conf' => "DATABASE_NAME = imscp\nDATABASE_USER = imscp_user\nDATABASE_HOST = localhost\n",
        '/usr/bin/mysql'        => ''
    );
    chmod 0755, $s->path( '/usr/bin/mysql' );
    spew( $s->backup( 'databases.json' ), encode_json( [ { name => 'imscp', tables => [ 'admin' ] }, { name => 'imscp_pma', tables => [] } ] ));
    spew( $s->backup( "sql/$_.sql" ), "dump $_" ) for 0, 1;
    my %before = ( user( "'imscp_user'\@'localhost'", 'a', 'G1' ), user( "'dovecot_x'\@'localhost'", 'b', 'G2' ), user( "'vlogger_x'\@'localhost'", 'c', 'G3' ) );
    spew( $s->backup( 'sql-users.json' ), encode_json( [
        map { my ( $user, $host ) = /'(.*)'\@'(.*)'/; { user => $user, host => $host, create => $before{$_}->[0], grants => $before{$_}->[1] } } sort keys %before
    ] ));
    # As the configuration of both versions has them
    spew( $s->path( '/etc/imscp/dovecot/dovecot-sql.conf' ), "connect = host=localhost user=dovecot_x password=y\n" );
    spew( $s->path( '/etc/proftpd/sql.conf' ), "SQLConnectInfo imscp\@localhost proftpd_new y\n" );
    spew( saved( $s, '/etc/imscp/apache/vlogger.conf' ), "user = vlogger_x\n" );
    ServerPlane::Migration::Database::rememberNames( $s );
    $s->{'dbh'} = bless {
        done   => [],
        tables => { imscp => [ [ 'admin', 'BASE TABLE' ], [ 'php_new', 'BASE TABLE' ], [ 'v', 'VIEW' ] ], imscp_pma => [] },
        users  => { %before }
    }, 'FakeDbh';
    $s->{'answers'}->{ $s->path( '/usr/bin/mysql' ) } = sub {
        my ( $self, $arguments, $options ) = @_;
        push @{ $self->{'loaded'} }, [ $arguments->[-1], slurp( $options->{'inputFrom'} ) ];
        0;
    };
    $s;
}

subtest 'databases' => sub {
    my $s = migrated();
    ServerPlane::Migration::Database::restore( $s );
    is_deeply $s->{'loaded'}, [ [ 'imscp', 'dump 0' ], [ 'imscp_pma', 'dump 1' ] ], 'the dumps are loaded';
    my $done = join "\n", @{ $s->{'dbh'}->{'done'} };
    like $done, qr/^DROP TABLE `imscp`\.`php_new`$/m, 'a new table goes';
    like $done, qr/^DROP VIEW `imscp`\.`v`$/m, 'a new view too';
    unlike $done, qr/`admin`/, 'not one that was there';
    like $done, qr/^DROP DATABASE `imscp_roundcube`$/m, "a tool's database that is new";
    unlike $done, qr/USER|GRANT|REVOKE|^G/m, 'users that are the same are left alone';
    ok !grep( /secret/, @{ $s->{'commands'} } ), 'the password is in no argument';
};

subtest 'users' => sub {
    my $s = migrated();
    my $users = $s->{'dbh'}->{'users'};
    delete $users->{q{'vlogger_x'@'localhost'}};
    %{ $users } = ( %{ $users }, user( q{'dovecot_x'@'localhost'}, 'other', 'G9' ), user( q{'imscp_user'@'localhost'}, 'other', 'G9' ),
        user( q{'proftpd_new'@'localhost'}, 'n' ), user( q{'customer'@'%'}, 'n' ), user( q{'dovecot_ofCustomer'@'%'}, 'n' ), user( q{'admin'@'%'}, 'n' ),
        user( q{'roundcube_mine'@'%'}, 'n' ) );
    ServerPlane::Migration::Database::restore( $s );
    my @done = grep { /USER|REVOKE|^G\d/ } @{ $s->{'dbh'}->{'done'} };
    my %done = map { $_ => 1 } @done;
    ok $done{q{CREATE USER 'vlogger_x'@'localhost' IDENTIFIED BY PASSWORD 'c'}} && $done{'G3'}, 'one that is missing';
    ok $done{q{ALTER USER 'dovecot_x'@'localhost' IDENTIFIED BY PASSWORD 'b'}} && $done{'G2'}, 'one that is different';
    ok $done{q{REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'dovecot_x'@'localhost'}}, 'has no more than it had';
    ok !$done{q{REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'imscp_user'@'localhost'}}, 'but never the one that this connection uses';
    is_deeply [ grep { /^DROP/ } @done ], [ q{DROP USER 'proftpd_new'@'localhost'} ], "a new one of the installer goes, nobody else's";
};

subtest "somebody else's users" => sub {
    my ( $mine, $both, $gone ) = map { "'$_'\@'%'" } qw/ customer installer deleted /;
    for my $known ( 1, 0 ) {
        my $s = migrated();
        my $users = $s->{'dbh'}->{'users'};
        my $was = decode_json( slurp( $s->backup( 'sql-users.json' )));
        push @{ $was }, map { { user => /'(.*)'\@/, host => '%', create => "CREATE USER $_ IDENTIFIED BY PASSWORD 'old'", grants => [ 'G' ] } } $mine, $both, $gone;
        spew( $s->backup( 'sql-users.json' ), encode_json( $was ));
        %{ $users } = ( %{ $users }, user( $mine, 'old', 'G' ), user( $both, 'changed', 'G' ), user( $gone, 'old', 'G' ) );
        ServerPlane::Migration::Database::rememberUsers( $s ) if $known;
        %{ $users } = ( %{ $users }, user( $mine, 'new', 'G' ));
        delete $users->{$gone};
        ServerPlane::Migration::Database::restore( $s );
        is_deeply [ grep { /^(?:CREATE|ALTER) USER/ } @{ $s->{'dbh'}->{'done'} } ],
            $known ? [ "ALTER USER $both IDENTIFIED BY PASSWORD 'old'" ] : [], 'only what the installer has changed goes back';
        ok grep( { $_ =~ ( $known ? qr{^2 SQL users} : qr{^3 SQL users} ) } @{ $s->{'said'} } ), 'the others are counted';
        ok !grep( /customer/, @{ $s->{'said'} } ), 'without their names';
    }
};

subtest 'an option file of root' => sub {
    my $s = migrated();
    my $home;
    $s->{'answers'}->{ $s->path( '/usr/bin/mysql' ) } = sub { $home = $_[2]->{'env'}->{'HOME'}; 0 };
    ServerPlane::Migration::Database::restore( $s );
    is $home, '/nonexistent', 'is not read';
};

subtest 'a failure' => sub {
    my $s = migrated();
    $s->{'answers'}->{ $s->path( '/usr/bin/mysql' ) } = sub { 1 };
    like error( sub { ServerPlane::Migration::Database::restore( $s ) } ), qr/failed/, 'ends it';
    ok !-e $s->backup( 'client.cnf' ), 'the password does not stay in a file';
};

done_testing;
