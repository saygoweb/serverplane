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
        return [ 'SGW_Mcp' ] if $query =~ /FROM plugin/;
        return [ 'admin', 'domain' ] if $query =~ /information_schema\.tables/;
        return [ 'GRANT x TO ' . ( $query =~ /FOR (.*)/ )[0], 'GRANT y' ] if $query =~ /^SHOW GRANTS/;
        die "unexpected query: $query";
    }
    sub selectall_arrayref
    {
        return $_[0]->{'items'} if $_[1] =~ /COUNT/;
        return [] if $_[1] =~ /FROM plugin/;
        [ [ 'imscp_user', 'localhost' ], [ 'vlogger_x', '%' ], [ 'broken', '%' ] ];
    }
    sub selectrow_array { return 0 if $_[1] =~ /plugin_error/; return 7 if $_[1] =~ /^SELECT COUNT/; die "no such grant\n" if $_[1] =~ /broken/; 'CREATE USER ' . ( $_[1] =~ /^SHOW CREATE USER (.*)/ )[0] }
}

no warnings qw/ redefine once /;
our $items = [];
*ServerPlaneTest::Migration::dbh = sub { bless { items => $items }, 'FakeDbh' };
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
    my $counts = load( $s->backup( 'counts.json' ));
    is $counts->{'counts'}->{'domains'}, 7, 'numbers of accounts';
    is $counts->{'counts'}->{'subdomains'}, 14, 'of both kinds of subdomains';
    is_deeply $counts->{'plugins'}, [ 'SGW_Mcp' ], 'plugins';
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

subtest 'work that came after the check' => sub {
    my $s = old();
    $s->lock( '/var/lock/imscp.lock' );
    my $other = ServerPlane::Migration::Context->new( root => $s->{'root'} );
    my $free;
    local $items = [ [ 'toadd', 1 ] ];
    $s->{'answers'}->{'/usr/bin/perl'} = sub {
        $free = $other->lock( '/var/lock/imscp.lock' );
        $other->unlock( '/var/lock/imscp.lock' );
        $items = [];
        0;
    };
    $STEP->apply( $s );
    is_deeply [ $s->ran( qr/^\/usr\/bin\/perl/ ) ], [ '/usr/bin/perl /var/www/imscp/engine/imscp-rqst-mngr' ], 'the old engine does it';
    ok $free && !$other->lock( '/var/lock/imscp.lock' ), 'with its lock, which is ours again';

    $s = old();
    $items = [ [ 'toadd', 1 ], [ 'it broke', 2 ] ];
    $s->{'answers'}->{'/usr/bin/perl'} = sub { 1 };
    like error( sub { $STEP->apply( $s ) } ), qr/^Since the server was checked there is this:\n.* - Domains: 1 pending, 2 in error.*--rollback.*begin anew/s, 'or this ends';
    ok !-e $s->backup( 'files' ), 'before anything is copied';
};

subtest 'what the old engine brings back' => sub {
    my $unit = '/etc/systemd/system/imscp_panel.service';
    my $link = '/etc/systemd/system/multi-user.target.wants/imscp_panel.service';
    my $s = old( $unit => "[Unit]\n" );
    spew( $s->backup( 'cron' ), "* * * * * root x\n" );
    local $items = [ [ 'toadd', 1 ] ];
    my $limit;
    my $run = \&ServerPlaneTest::Migration::run;
    local *ServerPlaneTest::Migration::run = sub {
        my ( $self, $command, %options ) = @_;
        $limit = $options{'limit'} if $command->[0] eq '/usr/bin/perl';
        goto &{ $run };
    };
    my $work = $s->{'answers'}->{'/usr/bin/perl'} = sub {
        spew( $s->path( '/etc/cron.d/imscp' ), "PATH=/bin\n\n# imscp [P] entry BEGIN\n\@daily root p\n# imscp [P] entry ENDING\n" );
        mkdir $s->path( '/etc/systemd/system/multi-user.target.wants' );
        symlink $unit, $s->path( $link );
        $s->{'active'}->{'imscp_panel'} = 1;
        $items = [];
        0;
    };
    $STEP->apply( $s );
    is $limit, 1800, 'it has half an hour';
    ok !-e $s->path( '/etc/cron.d/imscp' ), 'cron has no jobs again';
    like slurp( $s->backup( 'cron' )), qr/\A\* \* \* \* \* root x\n.*\[P\] entry BEGIN\n\@daily root p\n/s, 'the new one is with the others';
    ok !-e saved( $s, '/etc/cron.d/imscp' ), 'and not in the backup of files';
    ok !$s->{'active'}->{'imscp_panel'}, 'the panel is stopped again';
    ok !-l $s->path( $link ), 'and does not start at boot';

    # Ended after that, before anything was put away
    $s = old();
    spew( $s->backup( 'cron' ), "* * * * * root x\n" );
    spew( $s->path( '/etc/cron.d/imscp' ), "# imscp [P] entry BEGIN\n\@daily root p\n# imscp [P] entry ENDING\n" );
    $STEP->apply( $s );
    ok !-e $s->path( '/etc/cron.d/imscp' ), 'the next try does it';
    like slurp( $s->backup( 'cron' )), qr/root x\n.*root p\n/s, 'with nothing lost';
};

subtest 'packages on the way back' => sub {
    my $s = old();
    my $list = sub { my $text = join '', map { "$_\n" } @_; $s->{'answers'}->{'dpkg-query'} = sub { ( 0, $text ) } };
    $list->( "bash\t5\tii ", "php7.3\t7.3.1\tii ", "left\t1\trc ", "nginx\t1.1\tii " );
    $STEP->apply( $s );
    $STEP->undo( $s );
    is_deeply $s->{'said'}, [ ( grep { /broken/ } @{ $s->{'said'} } ), 'The packages are the same as before the migration.' ], 'the same';

    $s->{'said'} = [];
    $list->( "bash\t5\tii ", "php7.3\t7.3.1\trc ", "nginx\t1.2\tii ", "php7.4\t7.4\tii " );
    $STEP->undo( $s );
    is $s->{'said'}->[0], join( "\n", 'Packages are not changed back. These differ from before the migration:',
        '  removed: php7.3 7.3.1', '  another version: nginx 1.2 (was 1.1)', '  new: php7.4 7.4' ), 'what differs';
    like $s->{'said'}->[1], qr/install it again/, 'and what to do';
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
