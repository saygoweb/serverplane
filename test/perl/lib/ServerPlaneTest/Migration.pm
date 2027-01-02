package ServerPlaneTest::Migration;

# A server for the tests of the steps of serverplane-migrate: a directory with
# its files, and commands that change only that directory.

use strict;
use warnings;
use Cwd 'abs_path';
use File::Basename 'dirname';
use File::Find 'find';
use File::Path 'make_path';
use File::Temp;
use POSIX qw/ SIGKILL SIGUSR1 /;
use ServerPlane::Migration::Context;
use ServerPlane::Migration::Files;
use Test::More;
use parent -norequire, 'ServerPlane::Migration::Context';
use Exporter 'import';

our @EXPORT_OK = qw/ contents error server slurp spew survives /;

# Path => content, { link => target } or undef for a directory
sub server
{
    my ( %files ) = @_;
    my $root = File::Temp->newdir();
    my $self = __PACKAGE__->SUPER::new( root => abs_path( "$root" ));
    @{ $self }{qw/ keep commands answers active /} = ( $root, [], {}, {} );
    for ( sort keys %files ) {
        my $path = $self->path( $_ );
        if ( !defined $files{$_} ) {
            make_path( $path );
        } elsif ( ref $files{$_} ) {
            make_path( dirname( $path ));
            symlink $files{$_}->{'link'}, $path or die "$path: $!";
        } else {
            spew( $path, $files{$_} );
        }
    }
    make_path( $self->path( $_ )) for qw{ /etc /proc /var/lock };
    $self->openBackup();
    $self;
}

sub spew
{
    my ( $file, $text, $mode ) = @_;
    make_path( dirname( $file ));
    open my $h, '>:raw', $file or die "$file: $!";
    print {$h} $text;
    close $h or die "$file: $!";
    chmod $mode, $file if defined $mode;
}

sub slurp
{
    open my $h, '<:raw', $_[0] or die "$_[0]: $!";
    local $/;
    <$h> // '';
}

sub error
{
    my ( $code ) = @_;
    eval { $code->(); 1 } ? 'no error' : $@;
}

# What is in the directory, without the backup and the locks: path => type, mode
# and content
sub contents
{
    my ( $self ) = @_;
    my $root = $self->path( "/" );
    my %found;
    find( { no_chdir => 1, wanted => sub {
        my $name = substr $_, length( $root ) - 1;
        return $File::Find::prune = 1 if $name =~ m{^/var/(?:backups|lock)$};
        return unless length $name;
        my $mode = sprintf '%o', ( lstat )[2] & 07777;
        $found{$name} = -l $_ ? 'link ' . readlink $_ : -d _ ? "directory $mode" : "file $mode " . slurp( $_ );
    } }, $self->path( '/' ));
    \%found;
}

# cp is the real one. systemctl knows what is active, and what is $server->{'gone'};
# anything else does nothing,
# or what $server->{'answers'}->{ its name } does with the arguments and returns:
# the exit status, and its stdout. wget gets the login page of a panel
# that works, and others don't while it is closed
sub run
{
    my ( $self, $command, %options ) = @_;
    my ( $name, @arguments ) = @{ $command };
    push @{ $self->{'commands'} }, "$name @arguments";
    $self->interrupt( "$name @arguments" );
    if ( $name eq 'cp' ) {
        return $self->SUPER::run( $command, %options ) if %options;
        # Not with fork and exec: see killedAt()
        system( { $name } @{ $command } ) == 0 or die "$name @arguments failed\n";
        return '';
    }

    my ( $status, $output ) = ( 0, '' );
    if ( my $answer = $self->{'answers'}->{$name} ) {
        ( $status, $output ) = $answer->( $self, \@arguments, \%options );
        $output //= '';
    } elsif ( $name eq 'wget' ) {
        my $isOther = grep { /^--header=X-Forwarded-For/ || /^--bind-address=(?!127\.|::1)/ } @arguments;
        if ( $isOther && -e $self->path( '/etc/nginx/conf.d/00_serverplane_migration.conf' )) {
            ( $status, ${ $options{'stderr'} } ) = ( 8, "http://x/:\n2027-01-02 10:00:00 ERROR 403: Forbidden.\n" );
        } else {
            $output = '<form><input type="text" name="uname"></form>';
        }
    } elsif ( $name eq 'systemctl' ) {
        my ( $action, @rest ) = @arguments;
        my ( $service ) = map { /^(.+)\.service$/ } @rest;
        if ( $action eq 'is-active' ) {
            $status = $self->{'active'}->{$service} ? 0 : 3;
        } elsif ( $action eq 'list-units' ) {
            $output = join '', map { "$_.service loaded active running X\n" } sort grep { $self->{'active'}->{$_} } keys %{ $self->{'active'} };
        } elsif ( $action eq 'show' ) {
            # Tests name what isn't installed
            $output = "ActiveState=inactive\nLoadState=" . ( $self->{'gone'}->{$service} ? 'not-found' : 'loaded' ) . "\n";
        } elsif ( $action =~ /^(?:re)?start$/ ) {
            $self->{'active'}->{$service} = 1;
        } elsif ( $action eq 'stop' ) {
            $self->{'active'}->{$service} = 0;
        }
    }
    die "$name @arguments failed with status $status\n" if $status && !$options{'status'};
    ${ $options{'status'} } = $status if $options{'status'};
    if ( defined( my $file = $options{'outputTo'} )) {
        spew( $file, $output );
        return '';
    }
    $output;
}

sub say { push @{ $_[0]->{'said'} }, $_[1]; }

# Commands that were run and fit the pattern
sub ran
{
    my ( $self, $pattern ) = @_;
    grep { $_ =~ $pattern } @{ $self->{'commands'} };
}

# A step makes its changes with commands and with the functions of Files.
# $changes counts them, and the process ends before the one with the number $fatal
my ( $changes, $fatal ) = ( 0, 0 );

sub interrupt
{
    kill 'KILL', $$ if ++$changes == $fatal;
}

{
    no warnings 'redefine';
    for my $function ( qw/ _rename _removing _exchange / ) {
        no strict 'refs';
        my $name = "ServerPlane::Migration::Files::$function";
        my $original = \&{ $name };
        *{ $name } = sub { __PACKAGE__->interrupt( "$function @_" ); $original->( @_ ); };
    }
}

# The step gives the same result when it is applied twice, and undoing it gives
# what was there before, also twice. And the same when it ends before any of its
# changes and is then either applied again or undone; and when undoing it ends
# before any of its changes and is repeated.
# $make returns a new server, and $ignore is what may differ after undoing it.
sub survives
{
    my ( $step, $make, $ignore ) = @_;
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my $view = sub {
        my ( $server ) = @_;
        my $contents = $server->contents();
        $ignore ? { map { $_ => $contents->{$_} } grep { $_ !~ $ignore } keys %{ $contents } } : $contents;
    };
    my $server = $make->();
    my $before = $view->( $server );
    $step->apply( $server );
    my $after = $server->contents();
    $step->apply( $server );
    is_deeply $server->contents(), $after, 'applied twice';
    $step->undo( $server );
    is_deeply $view->( $server ), $before, 'undone';
    $step->undo( $server );
    is_deeply $view->( $server ), $before, 'undone twice';

    my $count = 0;
    my ( @again, @undone );
    while ( 1 ) {
        $server = $make->();
        last unless killedAt( sub { $step->apply( $server ) }, $count + 1 );
        $count++;
        $step->apply( $server );
        push @again, $count unless same( $server->contents(), $after );
        $server = $make->();
        killedAt( sub { $step->apply( $server ) }, $count );
        $step->undo( $server );
        push @undone, $count unless same( $view->( $server ), $before );
    }
    cmp_ok $count, '>', 0, "$count changes to apply it";
    is "@again", '', 'ended before any of them and applied again';
    is "@undone", '', 'ended before any of them and undone';

    $count = 0;
    @undone = ();
    while ( 1 ) {
        $server = $make->();
        $step->apply( $server );
        last unless killedAt( sub { $step->undo( $server ) }, $count + 1 );
        $count++;
        $step->undo( $server );
        push @undone, $count unless same( $view->( $server ), $before );
    }
    is "@undone", '', "undoing it ended before any of its $count changes and repeated";
}

# Run it in a process that ends before the change with this number.
# Return bool Whether there were that many
# The process always ends by a signal. When a process ends by itself or calls
# exec, Devel::Cover writes a report, which takes a second or more. With hundreds
# of them the tests ran into the time limit of CI
sub killedAt
{
    my ( $code, $number ) = @_;
    defined( my $pid = fork ) or die "fork: $!";
    unless ( $pid ) {
        ( $changes, $fatal ) = ( 0, $number );
        my $error = error( $code );
        print STDERR $error unless $error eq 'no error';
        my $signal = $error eq 'no error' ? 'USR1' : 'USR2';
        $SIG{$signal} = 'DEFAULT';
        kill $signal, $$;
    }
    waitpid $pid, 0;
    die "the step failed\n" unless $? == SIGKILL || $? == SIGUSR1;
    $? == SIGKILL;
}

sub same
{
    my ( $is, $want ) = @_;
    my @wrong = grep { ( $is->{$_} // '-' ) ne ( $want->{$_} // '-' ) } sort keys %{ { %{ $is }, %{ $want } } };
    diag( map { "$_: " . ( $is->{$_} // 'missing' ) . ', not ' . ( $want->{$_} // 'missing' ) . "\n" } @wrong ) if @wrong;
    !@wrong;
}

1;
