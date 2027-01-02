=head1 NAME

 ServerPlane::Migration::Context - What the steps of serverplane-migrate work with

=cut

# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

package ServerPlane::Migration::Context;

use strict;
use warnings;
use ServerPlane::Compat;
use Fcntl qw/ :flock F_SETFD O_APPEND O_CREAT O_RDWR O_TRUNC O_WRONLY /;
use File::Path 'make_path';
use IO::Handle;
use POSIX ();
use ServerPlane::Boolean;
use ServerPlane::InstalledNames;

use constant LOCK_FILE => '/run/serverplane-migrate.lock';

=head1 DESCRIPTION

 The server that is being migrated: its files, settings, database and commands,
 and the directory with the backup, the journal and the log. It works before,
 during and after the migration, and needs nothing that a server with version 1.6
 doesn't have.

=head1 PUBLIC METHODS

=over 4

=item new( [ root => '' ] [, backupDir => '/var/backups/serverplane-migration' ] )

 Nothing is read or written yet.

 Param string root OPTIONAL Directory that stands for the root directory, for
                   the tests. Commands don't know about it
 Param string backupDir OPTIONAL Absolute path, under root
 Return ServerPlane::Migration::Context

=cut

sub new
{
    my ( $class, %options ) = @_;

    bless {
        root      => $options{'root'} // '',
        backupDir => $options{'backupDir'} // '/var/backups/serverplane-migration',
        locks     => {},
        unlogged  => []
    }, $class;
}

=item path( $absolute )

 Param string $absolute Absolute path on the server
 Return string The path to use for it

=cut

sub path
{
    my ( $self, $absolute ) = @_;

    $absolute =~ m{^/} or die( "'$absolute' is not an absolute path\n" );
    $self->{'root'} . $absolute;
}

=item backup( $name )

 Param string $name Name of something in the backup directory
 Return string The path to use for it. openBackup() makes the directory; what is
               deeper is for the caller to make

=cut

sub backup
{
    my ( $self, $name ) = @_;

    $self->path( "$self->{'backupDir'}/$name" );
}

=item openBackup( )

 Create the backup directory, for root only, and start to write the log. What was
 logged before is written now. --check doesn't get here, and so leaves no trace.

 Return void, die on failure

=cut

sub openBackup
{
    my ( $self ) = @_;

    return if $self->{'log'};

    my $dir = $self->path( $self->{'backupDir'} );
    make_path( $dir, { mode => 0700, error => \my $errors } );
    die( "Couldn't create $dir: " . join( ', ', map { values %{ $_ } } @{ $errors } ) . "\n" ) if @{ $errors };
    chmod 0700, $dir or die( "Couldn't set the permissions of $dir: $!\n" );

    my $file = $self->backup( 'migrate.log' );
    sysopen my $fh, $file, O_WRONLY | O_CREAT | O_APPEND, 0600 or die( "Couldn't open $file: $!\n" );
    $self->{'log'} = $fh;
    syswrite $fh, $_ for splice @{ $self->{'unlogged'} };
}

=item setBackupAside( )

 Rename the backup directory of an earlier migration, so that nothing in it is
 taken for a part of the next one

 Return string|undef Its new path on the server, undef if there was none. Die on failure

=cut

sub setBackupAside
{
    my ( $self ) = @_;

    my $dir = $self->path( $self->{'backupDir'} );
    return undef unless -d $dir;

    my $name = POSIX::strftime( "$self->{'backupDir'}-%Y%m%d-%H%M%S", gmtime );
    my $new = $self->path( $name );
    !-e $new or die( "$new exists already\n" );
    rename $dir, $new or die( "Couldn't rename $dir to $new: $!\n" );
    $name;
}

=item config( )

 Return hashref The settings of the main configuration file, as it is now. A
                setting that was renamed has both names. Changes to the hash are
                not written. Die if there is no configuration

=cut

sub config
{
    my ( $self ) = @_;

    my $file = $self->_configFile( '.conf' );
    require ServerPlane::Config;
    tie my %file, 'ServerPlane::Config', fileName => $file, nocreate => TRUE, readonly => TRUE;
    my %config = %file;
    ServerPlane::InstalledNames::tieSettings( \%config );
    \%config;
}

=item dbh( )

 The connection to the panel's database, with the user and the password of the
 configuration. It is made when needed, and again when it was lost, as by a
 restart of the SQL server: don't keep it.

 Return DBI::db Dies on errors (RaiseError). Die if there is no connection

=cut

sub dbh
{
    my ( $self ) = @_;

    return $self->{'dbh'} if $self->{'dbh'} && eval { $self->{'dbh'}->ping() };
    delete $self->{'dbh'};

    my $config = $self->config();
    my $password = $self->databasePassword();
    my ( $host, $port ) = ( $config->{'DATABASE_HOST'} // '', $config->{'DATABASE_PORT'} // '' );

    require DBI;
    my $driver = eval { require DBD::MariaDB; 1 } ? 'MariaDB' : 'mysql';
    my $prefix = lc $driver;
    my $dsn = "dbi:$driver:database=" . ( $config->{'DATABASE_NAME'} // '' )
        . ';host=' . ( $host =~ /:/ ? "[$host]" : $host )
        . ( $host ne 'localhost' && length $port ? ";port=$port" : '' );

    $self->{'dbh'} = eval {
        DBI->connect( $dsn, $config->{'DATABASE_USER'}, $password, {
            AutoCommit                => TRUE,
            AutoInactiveDestroy       => TRUE,
            PrintError                => FALSE,
            RaiseError                => TRUE,
            "${prefix}_connect_timeout" => 5
        } );
    } or do {
        ( my $reason = $@ ) =~ s/^DBI connect\(.*?\) failed: //s;
        $reason =~ s/ at \S+ line \d+\.?\s*\z//;
        die( "Couldn't connect to the database: $reason\n" );
    };
}

=item databasePassword( )

 For a file that only root can read, such as the one that mysqldump takes with
 --defaults-extra-file. Never for an argument, the log or the journal.

 Return string The password of the panel's SQL user, die on failure

=cut

sub databasePassword
{
    my ( $self ) = @_;

    my $encrypted = $self->config()->{'DATABASE_PASSWORD'} // '';
    length $encrypted or die( "The configuration has no database password\n" );

    my $file = $self->_configFile( '-db-keys' );
    open my $fh, '<', $file or die( "Couldn't read $file: $!\n" );
    my $text = do { local $/; <$fh> } // '';
    # It is Perl code, but it's only ever two strings without quotes in them
    my %keys = $text =~ /^\s*\$db_pass_(key|iv)\s*=\s*['"]([^'"]*)['"]/mg;
    length( $keys{'key'} // '' ) == 32 && length( $keys{'iv'} // '' ) == 16
        or die( "$file doesn't have the keys of the database password\n" );

    require ServerPlane::Crypt;
    my $password = eval {
        local $SIG{'__WARN__'} = sub {};
        ServerPlane::Crypt::decryptRijndaelCBC( $keys{'key'}, $keys{'iv'}, $encrypted );
    };
    # Not $@, which could tell about the keys
    # Older versions of Crypt::CBC return rubbish for wrong keys
    ( $password // '' ) =~ /\A[^\x00-\x1f\x7f]+\z/ or die( "The keys in $file don't decrypt the database password\n" );
    $password;
}

=item holdInterrupts( $notice )

 From now on Ctrl-C and SIGTERM don't end this process, and Ctrl-C doesn't reach
 the commands that it runs. Somebody who asks for an end gets this notice at once,
 with the command that runs at the moment, and interrupted() tells the caller, who
 ends at the next safe point. A command with a limit is ended: see run().

 Param string $notice What happens now

=cut

sub holdInterrupts
{
    my ( $self, $notice ) = @_;

    $self->{'interrupts'} //= 0;
    $SIG{$_} = sub {
        $self->{'interrupts'}++;
        my ( $name, $mayEnd ) = @{ $self->{'running'} // [] };
        $self->say( $mayEnd ? "Interrupted. This is ended now: $name"
            : defined $name ? "$notice\nRunning at the moment: $name" : $notice
        );
    } for qw/ INT TERM QUIT /;
}

=item interrupted( )

 Return int How often somebody has asked for an end since holdInterrupts()

=cut

sub interrupted
{
    $_[0]->{'interrupts'} // 0;
}

=item run( \@command [, %options ] )

 Run a command and wait for it. There is no shell, so no argument is ever taken
 for anything else. The command line and what it writes to stderr are logged,
 what it writes to stdout is not. So there must be no secret in the arguments.

 Param arrayref \@command Program and its arguments
 Param string input OPTIONAL Text for its stdin, which is empty otherwise
 Param string inputFrom OPTIONAL File for its stdin
 Param string outputTo OPTIONAL File for its stdout, created for root only or
                       overwritten. It may be half-written if the command fails
 Param bool outputToLog OPTIONAL Send its stdout and stderr to the log as they come
 Param hashref env OPTIONAL Environment variables to set; undef removes one
 Param string holdLock OPTIONAL File given to lock(): the lock lasts until the
                       command and what it started have ended too, even if this
                       process is killed
 Param int limit OPTIONAL Seconds after which it is ended, with what it has started.
                 It is also ended when somebody interrupts us. We die in both
                 cases. Only for what can be repeated after it was cut short
 Param scalarref status OPTIONAL Gets the exit status, and the command doesn't
                        die when that is not 0. 128 is added to a signal's number
 Param scalarref stderr OPTIONAL Gets its stderr, which may have warnings
 Return string Its stdout, unless that went elsewhere. Die with its stderr on failure

=cut

sub run
{
    my ( $self, $command, %options ) = @_;

    my %known = map { $_ => 1 } qw/ input inputFrom outputTo outputToLog env holdLock limit status stderr /;
    for ( keys %options ) {
        $known{$_} or die( "run() has no option '$_'\n" );
    }

    my $name = join ' ', @{ $command };
    $self->log( "+ $name" );

    my $in = _open( $options{'inputFrom'} // '/dev/null', '<' );
    if ( defined $options{'input'} ) {
        $in = _open( undef, '+>' );
        print {$in} $options{'input'} and $in->flush() and seek $in, 0, 0
            or die( "Couldn't write the input of $name: $!\n" );
    }

    my ( $out, $err );
    if ( $options{'outputToLog'} ) {
        $out = $err = $self->{'log'} or die( "The log is not open\n" );
    } else {
        $err = _open( undef, '+>' );
        if ( defined( my $file = $options{'outputTo'} )) {
            sysopen $out, $file, O_WRONLY | O_CREAT | O_TRUNC, 0600 or die( "Couldn't open $file: $!\n" );
        } else {
            $out = _open( undef, '+>' );
        }
    }

    local $self->{'running'} = [ $name, defined $options{'limit'} ];
    # Tells why the program couldn't be started. It closes when it was
    pipe my $failure, my $child or die( "Couldn't create a pipe: $!\n" );
    defined( my $pid = fork ) or die( "Couldn't start $name: $!\n" );
    unless ( $pid ) {
        # An ignored SIGHUP stays ignored in the program
        $SIG{$_} = 'DEFAULT' for qw/ PIPE INT TERM QUIT /;
        # The terminal sends Ctrl-C to all of its session
        POSIX::setsid() if defined $self->{'interrupts'} || defined $options{'limit'};
        delete $ENV{'LANGUAGE'};
        $ENV{'LC_ALL'} = 'C.UTF-8';
        for ( keys %{ $options{'env'} // {} } ) {
            defined $options{'env'}->{$_} ? $ENV{$_} = $options{'env'}->{$_} : delete $ENV{$_};
        }
        my $lock = defined $options{'holdLock'} ? $self->{'locks'}->{ $options{'holdLock'} } : undef;
        fcntl $lock, F_SETFD, 0 if $lock;
        my $ok = POSIX::dup2( fileno $in, 0 ) && POSIX::dup2( fileno $out, 1 ) && POSIX::dup2( fileno $err, 2 );
        { no warnings 'exec'; $ok &&= exec { $command->[0] } @{ $command }; }
        syswrite $child, "$!";
        POSIX::_exit( 127 );
    }

    close $child;
    my $reason = do { local $/; <$failure> };
    if ( defined $options{'limit'} ) {
        $self->_awaitOrEnd( $pid, $name, $options{'limit'} );
    } else {
        while ( waitpid( $pid, 0 ) == -1 ) {
            $!{'EINTR'} or die( "Couldn't wait for $name: $!\n" );
        }
    }
    my $status = $? & 127 ? 128 + ( $? & 127 ) : $? >> 8;
    length( $reason // '' ) and die( "Couldn't run $name: $reason\n" );

    my $stderr = $options{'outputToLog'} ? '' : _content( $err );
    $self->log( $stderr ) if length $stderr;
    $self->log( "  exit status $status" ) if $status;
    ${ $options{'status'} } = $status if $options{'status'};
    ${ $options{'stderr'} } = $stderr if $options{'stderr'};
    if ( $status && !$options{'status'} ) {
        $stderr =~ s/\s+\z//;
        die( sprintf( "%s failed with status %d%s\n", $name, $status, length $stderr ? ": $stderr" : '' ));
    }

    $options{'outputToLog'} || defined $options{'outputTo'} ? '' : _content( $out );
}

=item lock( $file [, create => TRUE ] )

 Take a lock that the engine's scripts also take, or that of serverplane-migrate,
 without waiting. It is held until unlock(), or until this process ends. The file
 stays.

 Param string $file Absolute path on the server
 Param bool create OPTIONAL Whether to create the file. A lock whose file is not
                   there is free, and isn't taken when this is false
 Return bool False if another process has it, die on failure

=cut

sub lock
{
    my ( $self, $file, %options ) = @_;

    return TRUE if $self->{'locks'}->{$file};

    my $path = $self->path( $file );
    my $create = $options{'create'} // TRUE;
    while ( TRUE ) {
        unless ( sysopen my $fh, $path, O_RDWR | ( $create ? O_CREAT : 0 ), 0644 ) {
            return TRUE if $!{'ENOENT'} && !$create;
            die( "Couldn't open $path: $!\n" );
        } else {
            unless ( flock $fh, LOCK_EX | LOCK_NB ) {
                return FALSE if $!{'EWOULDBLOCK'};
                die( "Couldn't lock $path: $!\n" );
            }

            # The engine removes the file when it releases the lock. That may
            # have been in between, and then this is a lock on nothing
            my @there = stat $path;
            my @mine = stat $fh;
            next unless @there && $there[0] == $mine[0] && $there[1] == $mine[1];

            $self->{'locks'}->{$file} = $fh;
            return TRUE;
        }
    }
}

=item unlock( $file )

 Param string $file A file given to lock(). Nothing happens if it isn't locked
 Return void

=cut

sub unlock
{
    my ( $self, $file ) = @_;

    my $fh = delete $self->{'locks'}->{$file} or return;
    close $fh;
}

=item log( $text )

 Write to the log in the backup directory. Never a password, nor customers' data.
 A failure is ignored: the journal is what the migration depends on.

 Param string $text One or more lines
 Return void

=cut

sub log
{
    my ( $self, $text ) = @_;

    utf8::encode( $text ) if utf8::is_utf8( $text );
    my $time = POSIX::strftime( '%Y-%m-%d %H:%M:%S', localtime );
    $text = join '', map { "[$time] $_\n" } split /\n/, $text;

    $self->{'log'} ? syswrite( $self->{'log'}, $text ) : push @{ $self->{'unlogged'} }, $text;
    return;
}

=item say( $text )

 Tell the administrator, and write it to the log. That nobody listens any more,
 because the terminal was closed, is no failure.

 Param string $text One or more lines
 Return void

=cut

sub say
{
    my ( $self, $text ) = @_;

    $self->log( $text );
    utf8::encode( $text ) if utf8::is_utf8( $text );

    local $SIG{'PIPE'} = 'IGNORE';
    STDOUT->autoflush( 1 );
    # What can't be written would be tried again at the end, and make the exit
    # status that of a failure
    print STDOUT "$text\n" or open STDOUT, '>', '/dev/null';
    return;
}

=item warning( $text )

 Tell the administrator what doesn't stop us, but needs a look

=cut

sub warning
{
    my ( $self, $text ) = @_;

    $self->{'warnings'}++;
    $self->say( "WARNING: $text" );
}

=item warnings( )

 Return int How many there were

=cut

sub warnings
{
    $_[0]->{'warnings'} // 0;
}

=back

=head1 PRIVATE METHODS

=over 4

=item _awaitOrEnd( $pid, $name, $limit )

 Wait for a command that leads a session of its own. $? has its status then. Die
 when it had to be ended: see run()

=cut

sub _awaitOrEnd
{
    my ( $self, $pid, $name, $limit ) = @_;

    my $end = time + $limit;
    my $reason;
    until ( $reason ) {
        return if waitpid $pid, POSIX::WNOHANG;
        if ( $self->interrupted()) {
            $reason = 'was ended because of the interruption';
        } elsif ( time >= $end ) {
            $reason = sprintf( "hadn't finished after %s, and was ended", $limit < 60 ? "$limit seconds" : int( $limit / 60 ) . ' minutes' );
        } else {
            select undef, undef, undef, 0.1;
        }
    }

    # All of its session, which may need a moment
    kill 'TERM', -$pid;
    for ( 1 .. 100 ) {
        waitpid $pid, POSIX::WNOHANG;
        kill 0, -$pid or last;
        select undef, undef, undef, 0.1;
    }
    kill 'KILL', -$pid;
    waitpid $pid, 0;
    die( "$name $reason.\n" );
}

=item _configFile( $suffix )

 Param string $suffix .conf or -db-keys
 Return string Path of that file, by the name that it has at this point of the
               migration. Die if there is none

=cut

sub _configFile
{
    my ( $self, $suffix ) = @_;

    my @files = map { "/etc/$_$suffix" } (
        'serverplane/serverplane',
        'serverplane/imscp', # old name, when the directory has been moved
        'imscp/imscp' # old name
    );
    for ( @files ) {
        my $path = $self->path( $_ );
        return $path if -f $path;
    }

    die( "There is no $files[-1]\n" );
}

=item _open( $file, $mode )

 Param string|undef $file undef for a temporary file without a name

=cut

sub _open
{
    my ( $file, $mode ) = @_;

    # Perl only makes a temporary file when it sees undef itself
    my $fh;
    ( defined $file ? open $fh, "$mode:raw", $file : open $fh, "$mode:raw", undef )
        or die( sprintf( "Couldn't open %s: %s\n", $file // 'a temporary file', $! ));
    $fh;
}

=item _content( $fh )

 Return string What is in a file that a command has written through its copy of $fh

=cut

sub _content
{
    my ( $fh ) = @_;

    seek $fh, 0, 0 or die( "Couldn't read a temporary file: $!\n" );
    local $/;
    <$fh> // '';
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
