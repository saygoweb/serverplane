#!/usr/bin/perl

# Unit tests for ServerPlane::Migration, the runner of serverplane-migrate, with
# steps that only tell what was asked of them; and for the command's options.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration.t

use strict;
use warnings;
use Config;
use Cwd 'realpath';
use File::Temp;
use FindBin;
use POSIX ();
use ServerPlane::Migration;
use ServerPlane::Migration::Context;
use ServerPlane::Migration::Journal;
use Test::More;

# What the steps did, and what they do other than that
my ( @calls, %behaviour );

{
    no warnings 'once';
    package FakeStep;
    sub name { ( my $name = $_[0] ) =~ s/^FakeStep:://; $name }
    sub description { 'Do ' . $_[0]->name() }

    sub call
    {
        my ( $method, $step, $context ) = @_;
        my $call = "$method " . $step->name();
        $context->isa( 'ServerPlane::Migration::Context' ) or die 'no context';
        push @calls, $call;
        $behaviour{$call}->( $context ) if $behaviour{$call};
    }

    sub apply { call( 'apply', @_ ) }
    sub undo { call( 'undo', @_ ) }
    @FakeStep::A::ISA = @FakeStep::B::ISA = @FakeStep::C::ISA = 'FakeStep';
    *FakeStep::A::resume = sub { call( 'resume', @_ ) };
    *FakeStep::A::finish = sub { call( 'finish', @_ ) };

    package FakeMigration;
    our @ISA = 'ServerPlane::Migration';
    sub steps { map { "FakeStep::$_" } qw/ A B C / }
    sub _failures { push @calls, 'verify'; $behaviour{'verify'} ? $behaviour{'verify'}->() : () }
}

sub slurp
{
    open my $h, '<', $_[0] or die "$_[0]: $!";
    local $/;
    <$h> // '';
}

# A server whose journal has the given entries
sub server
{
    my ( @entries ) = @_;
    my $root = File::Temp->newdir();
    my $context = ServerPlane::Migration::Context->new( root => "$root" );
    my $journal = ServerPlane::Migration::Journal->new( $context->backup( 'journal' ));
    if ( @entries ) {
        $context->openBackup();
        for ( @entries ) {
            my ( $method, $step ) = split;
            $journal->$method( $step // 1 );
        }
    }
    { root => $root, context => $context, journal => $journal };
}

# What a new process does on that server: its error, '' if none. Its output goes
# to $server->{'output'}
sub run
{
    my ( $server, $method, %does ) = @_;
    my $class = delete $does{'class'} // 'FakeMigration';
    @calls = ();
    %behaviour = %does;
    my $context = $server->{'context'} = ServerPlane::Migration::Context->new( root => "$server->{'root'}" );
    my $migration = $class->new( $context, $server->{'journal'} );

    local @SIG{qw/ HUP INT TERM QUIT /} = ( 'DEFAULT' ) x 4;
    open my $stdout, '>&', \*STDOUT or die $!;
    open STDOUT, '>', "$server->{'root'}/output" or die $!;
    my $ok = eval { $migration->$method(); 1 };
    my $error = $@;
    open STDOUT, '>&', $stdout or die $!;
    $server->{'output'} = slurp( "$server->{'root'}/output" );
    $ok ? '' : $error;
}

sub states
{
    my ( $server ) = @_;
    join ' ', map { $server->{'journal'}->state( $_ ) } qw/ A B C /;
}

my $fail = sub { die "it broke\n" };

subtest 'a migration' => sub {
    my $server = server();
    my @during;
    is run( $server, 'migrate', 'apply B' => sub { push @during, states( $server ) } ), '', 'succeeds';
    is_deeply \@calls, [ 'apply A', 'apply B', 'apply C', 'verify', 'finish A' ], 'each step once, in order, and the end';
    is_deeply \@during, [ 'done started none' ], 'a step is in the journal before it is applied';
    is states( $server ), 'done done done', 'all done';
    is $server->{'output'}, "Do A\nDo B\nDo C\nCheck the result\n", 'the administrator sees the steps';
    like slurp( $server->{'context'}->backup( 'migrate.log' )), qr/Do A\n.*Do B\n.*Do C\n/, 'and they are logged';
    ok $server->{'journal'}->finished(), 'it is finished';
};

subtest 'verifying' => sub {
    my $server = server();
    my $error = run( $server, 'migrate', verify => sub { ( "One is wrong.\n", 'Two is' ) } );
    like $error, qr/^The server is not as it should be:\n - One is wrong\.\n - Two is\n\n/, 'what is wrong is named';
    like $error, qr{stays closed.* /\S+/serverplane-migrate --resume.* /\S+/serverplane-migrate --rollback}s, 'with the ways on';
    is_deeply \@calls, [ 'apply A', 'apply B', 'apply C', 'verify' ], 'and nothing is opened';
    ok !$server->{'journal'}->verified(), 'it is not verified';
    like run( $server, 'migrate' ), qr/--resume.*--rollback/, 'a second migration is refused';

    is run( $server, 'resume' ), '', 'after the repair';
    is_deeply \@calls, [ 'resume A', 'verify', 'finish A' ], 'only that is done again';
    ok $server->{'journal'}->finished(), 'it is finished';
};

subtest 'opening fails' => sub {
    my $server = server();
    my $fail = sub { die "no nginx\n" };
    like run( $server, 'migrate', 'finish A' => $fail ), qr/verified, but opening it again failed: no nginx\n.*--resume/s, 'it says so';
    ok $server->{'journal'}->verified() && !$server->{'journal'}->finished(), 'and how far it got';
    like run( $server, 'migrate' ), qr/still closed\. Open it with --resume/, 'no second migration';
    like run( $server, 'rollback' ), qr/no way back/, 'and no way back';
    is_deeply \@calls, [], 'nothing is done';
    is run( $server, 'resume' ), '', '--resume';
    is_deeply \@calls, [ 'finish A' ], 'only opens it';
    like run( $server, 'resume' ), qr/already/, 'once';
};

subtest 'a failing step' => sub {
    my $server = server();
    my $error = run( $server, 'migrate', 'apply B' => $fail );
    like $error, qr/^The step B failed: it broke\n.*--resume.*--rollback/s, 'is named, with the ways on';
    is_deeply \@calls, [ 'apply A', 'apply B' ], 'nothing after it is applied';
    is states( $server ), 'done started none', 'it has only started';

    like run( $server, 'migrate' ), qr/is not finished\. Continue with --resume, or go back with --rollback/,
        'a new migration is refused';
    is_deeply \@calls, [], 'and does nothing';

    is run( $server, 'resume' ), '', 'it can be resumed';
    is_deeply \@calls, [ 'resume A', 'apply B', 'apply C', 'verify', 'finish A' ], 'from the step that failed';
    is states( $server ), 'done done done', 'to the end';
};

subtest 'killed' => sub {
    for my $case (
        [ 'apply B', 'started', 'inside a step', 'done started none', [ 'resume A', 'apply B', 'apply C' ] ],
        [ 'apply B', 'done', 'between a step and its entry', 'done started none', [ 'resume A', 'apply B', 'apply C' ] ],
        [ 'apply C', 'start', 'between two steps', 'done done none', [ 'resume A', 'apply C' ] ]
    ) {
        my ( $call, $at, $name, $states, $resumed ) = @{ $case };
        my $server = server();
        my $pid = fork // die;
        unless ( $pid ) {
            my $kill = sub { kill 'KILL', $$; sleep 10 };
            no warnings 'redefine';
            my $method = $at eq 'started' ? undef : ServerPlane::Migration::Journal->can( $at );
            my ( $step ) = $call =~ /(\w)$/;
            no strict 'refs';
            *{"ServerPlane::Migration::Journal::$at"} = sub { $_[1] eq $step ? $kill->() : $method->( @_ ) } if $method;
            run( $server, 'migrate', $method ? () : ( $call => $kill ));
            POSIX::_exit( 0 );
        }
        waitpid $pid, 0;
        is $?, 9, "killed $name";
        is states( $server ), $states, 'the journal says where';
        is run( $server, 'resume' ), '', 'resumed';
        is_deeply \@calls, [ @{ $resumed }, 'verify', 'finish A' ], 'with the steps that are not recorded as done';
        is states( $server ), 'done done done', 'to the end';
    }
};

subtest 'rollback' => sub {
    my $server = server( 'start A', 'done A', 'start B' );
    my @during;
    is run( $server, 'rollback', 'undo B' => sub { push @during, states( $server ) } ), '', 'succeeds';
    is_deeply \@calls, [ 'resume A', 'undo B', 'undo A' ], 'the last step first, one that only started too, none that did not';
    is_deeply \@during, [ 'done undoing none' ], 'undoing is in the journal before it begins';
    is states( $server ), 'none none none', 'all undone';
    like run( $server, 'rollback' ), qr/no migration to roll back/, 'nothing is left to roll back';
    like run( $server, 'resume' ), qr/no unfinished migration/, 'or to resume';

    $server = server( map { ( "start $_", "done $_" ) } qw/ A B C / );
    is run( $server, 'rollback' ), '', 'when all steps are done but not verified';
    is_deeply \@calls, [ 'resume A', 'undo C', 'undo B', 'undo A' ], 'in reverse order';
};

subtest 'a failing undo' => sub {
    my $server = server( map { ( "start $_", "done $_" ) } qw/ A B C / );
    my $error = run( $server, 'rollback', 'undo B' => $fail );
    like $error, qr/^Undoing the step B failed: it broke\n/, 'is named';
    like $error, qr/in this order:\n  B: Do B\n  A: Do A\n\n.*--rollback again/s, 'with what is left to do';
    is_deeply \@calls, [ 'resume A', 'undo C', 'undo B' ], 'nothing before it is undone';
    is states( $server ), 'done undoing none', 'the journal says where';

    for my $method ( qw/ resume migrate / ) {
        like run( $server, $method ), qr/Continue with --rollback/, "no $method on a half undone server";
        is_deeply \@calls, [], 'it does nothing';
    }
    is run( $server, 'rollback' ), '', 'it can be repeated';
    is_deeply \@calls, [ 'resume A', 'undo B', 'undo A' ], 'from where it failed';

    $server = server( 'start A', 'done A', 'start B', 'undoing B', 'undone B' );
    like run( $server, 'resume' ), qr/Continue with --rollback/, 'nor between two undone steps';
};

subtest 'after a rollback' => sub {
    my $server = server( 'start A', 'done A', 'undoing A', 'undone A' );
    my $old = $server->{'context'}->backup( 'database.sql' );
    open my $h, '>', $old or die $!;
    close $h;
    is run( $server, 'migrate' ), '', 'a new migration can start';
    is_deeply \@calls, [ 'apply A', 'apply B', 'apply C', 'verify', 'finish A' ], 'with every step';
    ok !-e $old, 'without the old backup';
    my ( $aside ) = $server->{'output'} =~ /rolled back is in (\S+) now/;
    ok defined $aside && -e "$server->{'root'}$aside/database.sql", 'which has been set aside';
    unlike slurp( $server->{'context'}->backup( 'journal' )), qr/undone/, 'the journal is new';
};

subtest 'verified' => sub {
    my $server = server( 'start A', 'done A', 'verified', 'finished' );
    like run( $server, 'migrate' ), qr/already/, 'no second migration';
    like run( $server, 'resume' ), qr/already/, 'nothing to resume';
    like run( $server, 'rollback' ), qr/no way back/, 'no way back';
    is_deeply \@calls, [], 'nothing is done';
};

subtest 'steps' => sub {
    my $server = server( 'start Z', 'done Z', 'start A' );
    for my $method ( qw/ resume rollback / ) {
        like run( $server, $method ), qr/Another version.*step Z\./, "$method with a step of another version";
        is_deeply \@calls, [], 'does nothing';
    }

    { package NoSteps; our @ISA = 'ServerPlane::Migration'; sub steps { return } }
    $server = server();
    like run( $server, 'migrate', class => 'NoSteps' ), qr/can only check/, 'without steps it refuses';
    ok !-e $server->{'context'}->backup( '' ), 'and leaves nothing behind';

    $server = server( 'start A', 'done A' );
    like run( $server, 'resume', 'resume A' => $fail ), qr/step A could not be taken up again: it broke/,
        'a done step that can not take its locks again';
    is_deeply \@calls, [ 'resume A' ], 'stops it';

    like run( $server, 'resume', 'resume A' => $fail ), qr/--resume.*--rollback/, 'with the ways on';
    my @options;
    no warnings 'redefine';
    local *FakeStep::A::resume = sub { shift; shift; push @options, { @_ } };
    run( $server, 'resume', 'apply B' => $fail );
    run( $server, 'rollback' );
    is_deeply [ map { !!$_->{'back'} } @options ], [ !!0, !!1 ], 'a step is told which way it goes';

    is join( ' ', map { $_->name() } ServerPlane::Migration->steps()),
        'Close Backup User Directories Configuration Markers SystemFiles Cache Installer', 'the steps, in their order';
    for my $step ( ServerPlane::Migration->steps()) {
        can_ok $step, qw/ name description apply undo /;
        is "ServerPlane::Migration::Step::" . $step->name(), $step, "the name of $step";
    }
};

subtest 'interrupted' => sub {
    for my $signal ( qw/ INT TERM / ) {
        my $server = server();
        my $seen;
        my $error = run( $server, 'migrate', 'apply B' => sub {
            my ( $context ) = @_;
            # The whole foreground group gets it, as from a terminal
            $seen = $context->run( [ $^X, '-e', "print getpgrp == getppid || getpgrp == \$\$ ? 'own' : 'same'; kill '$signal', getppid; sleep 1; print ' ended'" ] );
        } );
        is $seen, 'own ended', "SIG$signal: the command is not in our group, and runs to its end";
        is_deeply \@calls, [ 'apply A', 'apply B' ], 'so does the step, and no other begins';
        is states( $server ), 'done done none', 'the journal says so';
        like $error, qr/^Ended because of the interruption\. Customers' sites and mail work.*--resume.*--rollback/s, 'what to do is told';
        like $server->{'output'}, qr/Do B\nInterrupted\. The step that is at work is finished first/, 'and at once that it takes a while';
        is run( $server, 'resume' ), '', 'it can go on';
        ok $server->{'journal'}->finished(), 'to the end';
    }

    my $server = server( map { ( "start $_", "done $_" ) } qw/ A B C / );
    is run( $server, 'rollback', 'undo C' => sub { kill 'INT', $$; sleep 1 } ), '', 'the way back goes on to its end';
    is states( $server ), 'none none none', 'all undone';
    like $server->{'output'}, qr/Interrupted\. But/, 'and says so';

    $server = server();
    run( $server, 'migrate', 'apply A' => sub { $_[0]->run( [ $^X, '-e', "kill 'INT', getppid; sleep 1", 'the', 'job' ] ) } );
    like $server->{'output'}, qr/finished first.*\nRunning at the moment: \S*perl .* the job$/ms, 'what runs is said';

    $server = server();
    my $start = time;
    my $error = run( $server, 'migrate', 'apply A' => sub { $_[0]->run( [ $^X, '-e', "kill 'INT', getppid; sleep 30", 'engine' ], limit => 60 ) } );
    cmp_ok time - $start, '<', 20, 'what may be ended is';
    like $error, qr/^The step A failed: \S*perl .* engine was ended because of the interruption\.\n.*--resume.*--rollback/s, 'and named';
    like $server->{'output'}, qr/^Interrupted\. This is ended now: \S*perl .* engine$/m, 'also in the notice';
    unlike $server->{'output'}, qr/finished first/, 'which promises nothing else';
};

subtest 'the installer during a migration' => sub {
    my $refusal = sub { FakeMigration->installerRefusal( $_[0]->{'root'} ) };
    my $server = server();
    is $refusal->( $server ), undef, 'runs on a server without a migration';
    my $seen = 'not asked';
    run( $server, 'migrate', 'apply B' => $fail, 'apply A' => sub { $seen = $refusal->( $server ) } );
    my $command = ServerPlane::Migration->command();
    like $command, qr{^/.*/serverplane-migrate\z}, 'the command has its path';
    ok -x $command, 'which is that of the release';
    for ( $seen, $refusal->( $server )) {
        like $_, qr/^A migration has begun .*\Q$command\E --resume.*\Q$command\E --rollback/s, 'is refused, with the ways on';
    }
    {
        local $ENV{ ServerPlane::Migration::INSTALLER_MARK() } = 1;
        is $refusal->( $server ), undef, 'but not when the migration starts it';
    }
    unlink $server->{'context'}->backup( 'command' ) or die $!;
    like $refusal->( $server ), qr/serverplane-migrate --resume.*directory of the release/s, 'also when nobody knows where the release is';
    run( $server, 'rollback', 'undo A' => $fail );
    ok $refusal->( $server ), 'refused halfway back';
    is run( $server, 'rollback' ), '', 'rolled back';
    is $refusal->( $server ), undef, 'it runs';

    run( $server, 'migrate', 'verify' => sub { 'x' } );
    ok $refusal->( $server ), 'refused after a failed verification';
    run( $server, 'resume', 'finish A' => $fail );
    is $refusal->( $server ), undef, 'not after one that has passed';

    # Before they write anything, the log included
    for ( qw{ serverplane-autoinstall engine/setup/serverplane-reconfigure engine/setup/serverplane-uninstaller } ) {
        like slurp( "$FindBin::Bin/../../../$_" ), qr/^(?:(?!newDebug\(|system\(\s*'rm).)*installerRefusal\(.*?exit 1;.*newDebug\(/s, "$_ asks";
    }
};

subtest 'the start of the installer on a new server' => sub {
    # Perl has the packages that the installer needs only after it has installed them
    my $root = realpath( "$FindBin::Bin/../../.." );
    my $uses = join ' ', slurp( "$root/serverplane-autoinstall" ) =~ /^(use (?!lib ).*?;)$/mg;
    like $uses, qr/use autoinstaller::Functions .*use ServerPlane::Migration;/, 'what it loads';

    my $unfinished = server();
    run( $unfinished, 'migrate', 'apply A' => $fail );
    for ( [ 'without a migration', server() ], [ 'with an unfinished one', $unfinished ] ) {
        my ( $name, $server ) = @{ $_ };
        open my $h, '-|', $^X, "-I$root", ( map { "-I$root/engine/$_" } qw/ PerlLib PerlVendor / ), '-e',
            $uses . ' print ServerPlane::Migration->installerRefusal( shift ) ? 1 : 0, "\n", map { "$_\n" } values %INC;',
            $server->{'root'} or die $!;
        chomp( my ( $refused, @files ) = <$h> );
        ok close( $h ), "it starts $name";
        is $refused, $name =~ /^with an/ ? 1 : 0, 'and knows that';
        my $core = join '|', map { quotemeta } $root, @Config{qw/ privlibexp archlibexp /};
        is_deeply [ grep { !m{^(?:$core|/usr/lib/[^/]+/perl-base)/} } @files ], [], 'with modules of ours and of Perl only';
    }
};

subtest 'a lost terminal' => sub {
    my $server = server();
    is run( $server, 'migrate', 'apply A' => sub {
        my ( $context ) = @_;
        kill 'HUP', $$;
        $context->run( [ 'sh', '-c', 'kill -HUP $$' ] );
        close STDOUT;
        open STDOUT, '>', '/dev/full' or die $!;
    } ), '', 'neither SIGHUP nor failing output stops it';
    is states( $server ), 'done done done', 'it goes on to the end';
};

subtest 'lists' => sub {
    my %new = map { @{ $_ } } ServerPlane::Migration->directories();
    is $new{'/etc/imscp'}, '/etc/serverplane', 'the directories that are linked';
    is $new{'/etc/apache2/imscp'}, '/etc/apache2/serverplane', 'and the others';
    is scalar( grep { !m{^/} } ServerPlane::Migration->backupPaths()), 0, 'absolute paths to back up';
};

subtest 'the command' => sub {
    my $command = "$FindBin::Bin/../../../serverplane-migrate";
    my $usage = sub {
        my $output = `$^X $command @_ 2>&1 </dev/null`;
        ( $? >> 8, $output );
    };
    my ( $status, $output ) = $usage->( '--help' );
    is $status, 0, '--help';
    like $output, qr/$_/, "tells about $_"
        for qw/ --check --resume --rollback --allow-untested-plugins --yes --help /;
    for ( '--check --resume', '--check --rollback', '--resume --rollback', '--none', 'check' ) {
        ( $status, $output ) = $usage->( $_ );
        is $status, 2, "$_ is wrong use";
        like $output, qr/--help|Usage/, 'and says so';
    }
    SKIP: {
        skip 'this is root', 2 if $> == 0;
        for ( '', '--yes', '--resume', '--rollback' ) {
            ( $status, $output ) = $usage->( $_ );
            is $status, 1, "'$_' as another user than root fails";
            like $output, qr/as root/, 'and says why';
        }
    }
};

done_testing();
