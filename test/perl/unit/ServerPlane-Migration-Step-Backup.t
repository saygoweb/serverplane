#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Backup.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Backup.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Files qw/ load saved survey /;
use ServerPlane::Migration::Step::Backup;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Backup';

{
    package FakeDbh;
    sub quote { "'$_[1]'" }
    sub selectcol_arrayref
    {
        my ( $self, $query, undef, @values ) = @_;
        return [ grep { my $name = $_; grep { $_ eq $name } @values } qw/ imscp imscp_pma other / ] if $query =~ /schemata/;
        return [ 'admin', 'domain' ] if $query =~ /information_schema\.tables/;
        return [ 'GRANT x TO ' . ( $query =~ /FOR (.*)/ )[0], 'GRANT y' ] if $query =~ /^SHOW GRANTS/;
        die "unexpected query: $query";
    }
    sub selectall_arrayref { [ [ 'imscp_user', 'localhost' ], [ 'vlogger_x', '%' ], [ 'broken', '%' ] ] }
    sub selectrow_array { die "no such grant\n" if $_[1] =~ /broken/; 'CREATE USER ' . ( $_[1] =~ /^SHOW CREATE USER (.*)/ )[0] }
}

no warnings qw/ redefine once /;
*ServerPlaneTest::Migration::dbh = sub { bless {}, 'FakeDbh' };
*ServerPlaneTest::Migration::databasePassword = sub { 'pa"ss\\w' };

sub old
{
    my $s = server(
        '/etc/imscp/imscp.conf'      => "DATABASE_NAME = imscp\nDATABASE_USER = imscp_user\nDATABASE_HOST = localhost\nDATABASE_PORT = 3306\n",
        '/etc/passwd'                => "imscp:x:1000:1000::/:/bin/false\n",
        '/etc/group'                 => "imscp:x:1000:\n",
        '/etc/apache2/a.conf'        => "A\n",
        '/etc/apache2/l'             => { link => 'a.conf' },
        '/srv/nginx/nginx.conf'      => "N\n",
        '/etc/nginx'                 => { link => '../srv/nginx' },
        '/var/www/imscp/gui/index.php' => "<?php\n",
        '/var/www/virtual/x/index.php' => "customer\n",
        '/usr/bin/mysqldump'         => '',
        @_
    );
    chmod 0755, $s->path( '/usr/bin/mysqldump' );
    chmod 0640, $s->path( '/etc/apache2/a.conf' );
    $s->{'active'} = { apache2 => 1, mariadb => 1 };
    $s->{'answers'} = {
        $s->path( '/usr/bin/mysqldump' ) => sub {
            my ( $self, $arguments ) = @_;
            my ( $file ) = $arguments->[0] =~ /^--defaults-extra-file=(.*)/;
            $self->{'client'} = sprintf '%o %s', ( stat $file )[2] & 07777, slurp( $file );
            ( 0, "CREATE TABLE $arguments->[-1];\n-- Dump completed on 2027-01-02\n" );
        },
        'dpkg-query' => sub { ( 0, "bash\t5\n" ) }
    };
    $s;
}

subtest 'interruptions' => sub { survives( $STEP, \&old ); };

subtest 'files' => sub {
    my $s = old();
    $STEP->apply( $s );
    is_deeply survey( saved( $s, '/etc/apache2' )), survey( $s->path( '/etc/apache2' )), 'a directory with owners, modes and links';
    is slurp( saved( $s, '/etc/nginx' ) . '/nginx.conf' ), "N\n", 'a directory that is behind a link';
    ok -f saved( $s, '/var/www/imscp/gui/index.php' ), 'the program';
    ok !-e saved( $s, '/var/www/virtual' ), "not customers' sites";
    my $before = load( $s->backup( 'before.json' ));
    is_deeply $before->{'/etc/apache2'}, survey( $s->path( '/etc/apache2' )), 'what was there';
    is sprintf( '%o', ( stat $s->backup( 'before.json' ))[2] & 07777 ), '600', 'for root only';
    is slurp( $s->backup( 'accounts/passwd' )), "imscp:x:1000:1000::/:/bin/false\n", 'accounts';
    is slurp( $s->backup( 'packages.txt' )), "bash\t5\n", 'packages';
    is_deeply load( $s->backup( 'active.json' )), [ qw/ apache2 mariadb / ], 'services';
};

subtest 'databases' => sub {
    my $s = old();
    $STEP->apply( $s );
    is_deeply [ map { $_->{'name'} } @{ load( $s->backup( 'databases.json' )) } ], [ qw/ imscp imscp_pma / ], "the panel's and its tools'";
    like slurp( $s->backup( 'sql/0.sql' )), qr/^CREATE TABLE imscp;/, 'a dump';
    is $s->{'client'} =~ s/\n.*//sr, '600 [client]', 'the password is in a file for root only';
    like $s->{'client'}, qr/^password = "pa\\"ss\\\\w"$/m, 'and quoted';
    ok !grep( /pa"ss/, @{ $s->{'commands'} } ), 'never in an argument';
    is $s->ran( qr/--single-transaction.*-- imscp$/ ), 1, 'without locking anybody out';
    my $users = load( $s->backup( 'sql-users.json' ));
    is_deeply [ map { "$_->{'user'}\@$_->{'host'}" } @{ $users } ], [ 'imscp_user@localhost', 'vlogger_x@%' ], 'users that can be read';
    is $users->[0]->{'create'}, q{CREATE USER 'imscp_user'@'localhost'}, 'how to create one';
    is scalar @{ $users->[0]->{'grants'} }, 2, 'and its grants';
    ok grep( /broken/, @{ $s->{'said'} } ), 'the others are named';

    $s = old();
    $s->{'answers'}->{ $s->path( '/usr/bin/mysqldump' ) } = sub { ( 0, "CREATE TABLE x;\n" ) };
    like error( sub { $STEP->apply( $s ) } ), qr/dump of .* is not complete/, 'a dump that breaks off';
};

subtest 'again' => sub {
    my $s = old();
    $STEP->apply( $s );
    spew( $s->path( '/etc/apache2/a.conf' ), "changed\n" );
    $STEP->apply( $s );
    is slurp( saved( $s, '/etc/apache2/a.conf' )), "A\n", 'a complete backup is never made again';
};

subtest 'a file that changes meanwhile' => sub {
    my $s = old();
    my $count = 0;
    my $run = \&ServerPlaneTest::Migration::run;
    local *ServerPlaneTest::Migration::run = sub {
        my $result = $run->( @_ );
        spew( $s->path( '/etc/apache2/a.conf' ), 'B' . $count++ ) if $_[1]->[0] eq 'cp' && "@{ $_[1] }" =~ m{/etc/apache2 } && $count < 1;
        $result;
    };
    $STEP->apply( $s );
    is slurp( saved( $s, '/etc/apache2/a.conf' )), 'B0', 'is copied again';
};

done_testing;
