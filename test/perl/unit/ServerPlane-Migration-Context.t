#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Context, on a server's files in a
# temporary directory.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Context.t

use strict;
use warnings;
use DBI;
use File::Basename 'dirname';
use File::Path 'make_path';
use File::Temp;
use ServerPlane::Crypt 'encryptRijndaelCBC';
use ServerPlane::Migration::Context;
use Test::More;

my $KEY = 'k' x 32;
my $IV = 'i' x 16;
my $PASSWORD = q{s3cr't};
my $CONF = <<"EOT" . 'DATABASE_PASSWORD = ' . encryptRijndaelCBC( $KEY, $IV, $PASSWORD ) . "\n";
# The server
SERVER_HOSTNAME = imscp.example.com
IMSCP_USER = imscp
CONF_DIR = /etc/imscp
DATABASE_HOST = localhost
DATABASE_PORT = 3306
DATABASE_NAME = imscp
DATABASE_USER = imscp_user
EOT
my $KEYS = "\$db_pass_key = '$KEY';\n\$db_pass_iv = '$IV';\n";

sub spew
{
    my ( $file, $text ) = @_;
    make_path( dirname( $file ));
    open my $h, '>', $file or die "$file: $!";
    print {$h} $text;
    close $h or die "$file: $!";
}

sub slurp
{
    open my $h, '<', $_[0] or die "$_[0]: $!";
    local $/;
    <$h> // '';
}

# A context on a new directory with the given files
sub context
{
    my ( %files ) = @_;
    my $root = File::Temp->newdir();
    spew( "$root$_", $files{$_} ) for keys %files;
    my $context = ServerPlane::Migration::Context->new( root => "$root" );
    $context->{'keepDir'} = $root;
    $context;
}

sub error
{
    my ( $code ) = @_;
    eval { $code->(); 1 } ? 'no error' : $@;
}

my %OLD = ( '/etc/imscp/imscp.conf' => $CONF, '/etc/imscp/imscp-db-keys' => $KEYS );

subtest 'paths' => sub {
    my $context = ServerPlane::Migration::Context->new();
    is $context->path( '/etc/imscp' ), '/etc/imscp', 'on a server';
    is $context->backup( 'etc' ), '/var/backups/serverplane-migration/etc', 'in the backup';
    $context = ServerPlane::Migration::Context->new( root => '/tmp/x', backupDir => '/srv/b' );
    is $context->path( '/etc/imscp' ), '/tmp/x/etc/imscp', 'under a root';
    is $context->backup( 'etc' ), '/tmp/x/srv/b/etc', 'the backup too';
    like error( sub { $context->path( 'etc' ) } ), qr/not an absolute path/, 'a relative path';
};

subtest 'configuration' => sub {
    my $context = context( %OLD );
    my $config = $context->config();
    is $config->{'IMSCP_USER'}, 'imscp', 'a setting by its old name';
    is $config->{'SERVERPLANE_USER'}, 'imscp', 'and by its new one';
    is $config->{'NONE'}, undef, 'one that is not there';
    $config->{'CONF_DIR'} = 'x';
    is $context->config()->{'CONF_DIR'}, '/etc/imscp', 'a change is not kept';
    is slurp( $context->path( '/etc/imscp/imscp.conf' )), $CONF, 'the file is as it was';

    is context( '/etc/serverplane/imscp.conf' => "A = 1\n" )->config()->{'A'}, 1,
        'when only the directory has been moved';
    is context( '/etc/serverplane/imscp.conf' => "A = 1\n", '/etc/serverplane/serverplane.conf' => "A = 2\n" )
        ->config()->{'A'}, 2, 'when it has been converted';
    like error( sub { context()->config() } ), qr{^There is no /etc/imscp/imscp\.conf}, 'without one';
};

subtest 'database' => sub {
    my @connections;
    my $alive = 1;
    no warnings qw/ redefine once /;
    local *DBI::connect = sub { shift; push @connections, [ @_ ]; bless {}, 'FakeDbh' };
    local *FakeDbh::ping = sub { $alive };

    my $context = context( %OLD );
    my $dbh = $context->dbh();
    like $connections[0]->[0], qr/^dbi:\w+:database=imscp;host=localhost$/, 'the database of the configuration';
    is $connections[0]->[1], 'imscp_user', 'its user';
    is $connections[0]->[2], $PASSWORD, 'the decrypted password';
    is $context->dbh(), $dbh, 'the connection is used again';
    $alive = 0;
    isnt $context->dbh(), $dbh, 'a lost connection is made again';
    is scalar @connections, 2, 'once';
    unlike join( '', @{ $context->{'unlogged'} } ), qr/\Q$PASSWORD/, 'the password is not logged';

    ( my $remote = $CONF ) =~ s/localhost/::1/;
    context( %OLD, '/etc/imscp/imscp.conf' => $remote )->dbh();
    like $connections[-1]->[0], qr/;host=\[::1\];port=3306$/, 'another host, with its port';

    context( '/etc/serverplane/serverplane.conf' => $CONF, '/etc/serverplane/serverplane-db-keys' => $KEYS )->dbh();
    is $connections[-1]->[2], $PASSWORD, 'after the migration';
    context( '/etc/serverplane/serverplane.conf' => $CONF, '/etc/serverplane/imscp-db-keys' => $KEYS )->dbh();
    is $connections[-1]->[2], $PASSWORD, 'half-way through the conversion';

    my $none = '/etc/imscp/imscp-db-keys';
    like error( sub { context( '/etc/imscp/imscp.conf' => $CONF )->dbh() } ), qr/^There is no \Q$none/, 'no keys';
    like error( sub { context( %OLD, $none => "\$db_pass_key = 'short';\n" )->dbh() } ),
        qr/doesn't have the keys/, 'damaged keys';
    ( my $short = $CONF ) =~ s/^(DATABASE_PASSWORD = ).*/$1YWJjZA==/m;
    ( my $other = $KEYS ) =~ s/k{32}/'z' x 32/e;
    like error( sub { context( %OLD, $none => $other )->dbh() } ), qr/don't decrypt the database password/, 'other keys';
    my $error = error( sub { context( %OLD, '/etc/imscp/imscp.conf' => $short )->dbh() } );
    like $error, qr/don't decrypt the database password/, 'a password that can not be decrypted';
    unlike $error, qr/\Q$KEY/, 'the message does not have the key';
    ( my $empty = $CONF ) =~ s/^(DATABASE_PASSWORD =).*/$1/m;
    like error( sub { context( %OLD, '/etc/imscp/imscp.conf' => $empty )->dbh() } ),
        qr/no database password/, 'no password';

    *DBI::connect = sub { die "DBI connect('database=imscp','y',...) failed: Access denied at x line 1\n" };
    like error( sub { context( %OLD )->dbh() } ), qr/^Couldn't connect to the database: Access denied$/, 'refused';
};

subtest 'commands' => sub {
    my $context = context();
    my $dir = $context->{'root'};
    my @sh = ( 'sh', '-c' );
    is $context->run( [ 'printf', '%s|', 'a b', '$HOME;*', q{'"} ] ), q{a b|$HOME;*|'"|}, 'no shell';
    is $context->run( [ 'cat' ] ), '', 'its stdin is empty';
    is $context->run( [ 'cat' ], input => "x\ny" ), "x\ny", 'text for its stdin';
    spew( "$dir/in", 'from a file' );
    is $context->run( [ 'cat' ], inputFrom => "$dir/in" ), 'from a file', 'a file for its stdin';
    is $context->run( [ 'printf', 'x' ], outputTo => "$dir/out" ), '', 'its stdout is not returned';
    is slurp( "$dir/out" ), 'x', 'but in the file';
    is( ( stat "$dir/out" )[2] & 07777, 0600, 'which is for its owner only' );
    is $context->run( [ @sh, 'echo $A$LC_ALL$B' ], env => { A => 1, LC_ALL => undef, B => 2 } ), "12\n", 'environment';
    is $context->run( [ @sh, 'echo $LC_ALL' ] ), "C.UTF-8\n", 'messages are not translated';
    is length $context->run( [ @sh, 'head -c 300000 /dev/zero; head -c 300000 /dev/zero >&2' ] ), 300000,
        'much output on both';

    is error( sub { $context->run( [ @sh, 'echo no good >&2; exit 3' ] ) } ),
        "sh -c echo no good >&2; exit 3 failed with status 3: no good\n", 'a failure has the stderr';
    is $context->run( [ @sh, 'echo x; exit 3' ], status => \my $status ), "x\n", 'a failure that is asked for';
    is $status, 3, 'gives its status';
    $context->run( [ @sh, 'echo careful >&2' ], stderr => \my $stderr );
    is $stderr, "careful\n", 'warnings of a command that succeeds';
    $context->run( [ @sh, 'kill -TERM $$' ], status => \$status );
    is $status, 143, 'killed by a signal';
    like error( sub { $context->run( [ "$dir/none" ] ) } ), qr/^Couldn't run .*: No such file/, 'no such program';
    like error( sub { $context->run( [ "$dir/none" ], status => \$status ) } ), qr/^Couldn't run/,
        'is a failure in any case';
    like error( sub { $context->run( [ 'true' ], ouputTo => 1 ) } ), qr/no option 'ouputTo'/, 'a misspelt option';

    local $SIG{'HUP'} = 'IGNORE';
    is $context->run( [ @sh, 'kill -HUP $$; echo alive' ] ), "alive\n", 'an ignored SIGHUP is ignored by it too';
    local $SIG{'PIPE'} = 'IGNORE';
    $context->run( [ @sh, 'kill -PIPE $$' ], status => \$status );
    is $status, 141, 'but not SIGPIPE';
};

subtest 'a limit' => sub {
    my $context = context();
    my $dir = $context->{'root'};
    is $context->run( [ 'sh', '-c', 'echo x; exit 3' ], limit => 20, status => \my $status ), "x\n", 'a command that keeps it';
    is $status, 3, 'gives its status';
    my $start = time;
    # What it has started ends with it, and nothing can refuse
    my $error = error( sub { $context->run( [ 'sh', '-c', "trap '' TERM; echo \$\$ > $dir/pid; sh -c 'sleep 40; echo > $dir/late' & wait; sleep 40" ], limit => 1, status => \$status ) } );
    like $error, qr/^sh -c .* hadn't finished after 1 seconds, and was ended\.\n\z/s, 'one that does not is named';
    cmp_ok time - $start, '<', 20, 'and ended';
    chomp( my $pid = slurp( "$dir/pid" ));
    my @left = grep { my $stat = eval { slurp( $_ ) } // ''; $stat =~ /^\d+ \(.*\) ([^Z]) \d+ $pid /s } glob '/proc/[0-9]*/stat';
    is "@left", '', 'with what it had started';
};

subtest 'backup directory and log' => sub {
    my $context = context();
    my $dir = $context->path( '/var/backups/serverplane-migration' );
    $context->log( "before\nit is open" );
    $context->run( [ 'sh', '-c', 'echo to stdout; echo to stderr >&2; exit 4' ], status => \my $status );
    ok !-e $context->path( '/var' ), 'nothing is made before it is opened';
    is $context->setBackupAside(), undef, 'nor is there anything to set aside';
    like error( sub { $context->run( [ 'true' ], outputToLog => 1 ) } ), qr/log is not open/, 'no output to the log';

    make_path( $dir );
    chmod 0755, $dir;
    $context->openBackup();
    is( ( stat $dir )[2] & 07777, 0700, 'the directory is for root only' );
    is( ( stat "$dir/migrate.log" )[2] & 07777, 0600, 'the log too' );
    my $stamp = qr/\[[\d :-]{19}\]/;
    like slurp( "$dir/migrate.log" ), qr/
        \A$stamp\ before\n$stamp\ it\ is\ open\n
        $stamp\ \+\ sh\ -c\ [^\n]+\n$stamp\ to\ stderr\n$stamp\ \ \ exit\ status\ 4\n$stamp\ \+\ true\n\z
    /x, 'what was logged before is in it, and no stdout';

    is $context->run( [ 'sh', '-c', 'echo installer; echo problem >&2' ], outputToLog => 1 ), '', 'output to the log';
    $context->log( 'after' );
    like slurp( "$dir/migrate.log" ), qr/\ninstaller\nproblem\n$stamp after\n\z/, 'is there in order';

    my $aside = $context->setBackupAside();
    like $aside, qr{^/var/backups/serverplane-migration-\d{8}-\d{6}$}, 'set aside';
    ok !-e $dir && -f $context->path( "$aside/migrate.log" ), 'with what was in it';
};

subtest 'locks' => sub {
    my $context = context( '/var/lock/imscp.lock' => '' );
    my $other = ServerPlane::Migration::Context->new( root => $context->{'root'} );
    my ( $lock, $new ) = ( '/var/lock/imscp.lock', '/var/lock/new.lock' );
    ok $context->lock( $lock ), 'taken';
    ok $context->lock( $lock ), 'again by the same process';
    ok !$other->lock( $lock ), 'not by another';
    $context->unlock( $lock );
    ok $other->lock( $lock ), 'after it was released';

    ok $other->lock( $new, create => 0 ), 'one that is not there is free';
    ok !-e $other->path( $new ), 'and is not made';
    ok $other->lock( $new ), 'unless asked for';
    ok -e $other->path( $new ), 'then it is';
    like error( sub { $other->lock( '/none/x.lock' ) } ), qr/^Couldn't open/, 'one that can not be made';

    # A program that outlives this process must keep a second migration away
    my $pid = fork // die;
    unless ( $pid ) {
        my $killed = ServerPlane::Migration::Context->new( root => $context->{'root'} );
        $killed->lock( '/var/lock/mine.lock' );
        $killed->lock( '/var/lock/not.lock' );
        $killed->run( [ 'sh', '-c', 'echo > "$1/ready"; while [ ! -e "$1/end" ]; do sleep 0.05; done', 'sh',
            $context->{'root'} ], holdLock => '/var/lock/mine.lock' );
        POSIX::_exit( 0 );
    }
    my $root = $context->{'root'};
    for ( 1 .. 200 ) { last if -e "$root/ready"; select undef, undef, undef, 0.05 }
    kill 'KILL', $pid;
    waitpid $pid, 0;
    ok !$context->lock( '/var/lock/mine.lock' ), 'held by the command when this process was killed';
    ok $context->lock( '/var/lock/not.lock' ), 'another lock is not';
    spew( "$root/end", '' );
    my $free;
    for ( 1 .. 200 ) { last if $free = $context->lock( '/var/lock/mine.lock' ); select undef, undef, undef, 0.05 }
    ok $free, 'free when the command has ended';
};

subtest 'telling the administrator' => sub {
    my $context = context();
    $context->openBackup();
    my $out = File::Temp->new();
    # Two: its output can be read, and nobody reads it any more
    for my $closed ( 0, 1 ) {
        pipe my $read, my $write or die;
        close $read if $closed;
        my $pid = fork // die;
        unless ( $pid ) {
            open STDOUT, '>&', $write or POSIX::_exit( 9 );
            close $write;
            $context->say( "line $_" ) for 1 .. 3;
            exit 0;
        }
        close $write;
        is join( '', <$read> ), "line 1\nline 2\nline 3\n", 'the output' unless $closed;
        waitpid $pid, 0;
        is $?, 0, $closed ? 'nobody listens: no failure, nor at the end' : 'no failure';
    }
    is( () = slurp( $context->backup( 'migrate.log' )) =~ /\] line 3$/mg, 2, 'it is logged in both cases' );
};

done_testing();
