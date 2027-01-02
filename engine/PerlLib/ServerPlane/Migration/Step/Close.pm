=head1 NAME

 ServerPlane::Migration::Step::Close - Close the panel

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

package ServerPlane::Migration::Step::Close;

use strict;
use warnings;
use ServerPlane::Compat;
use JSON::PP ();
use ServerPlane::Migration::Files qw/ copy expand isThere load putLink readLink remove rewrite save slurp /;
use ServerPlane::Migration::Mail;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Panel;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 From here until the end only this server itself can use the panel, whatever is
 installed or restarted in the meantime: see Panel.

 The jobs and the services of version 1.6 stop, except imscp_mountall (old name). Its
 end would take away customers' mounts, which their sites may need: SystemFiles
 replaces it. The others don't start at boot any more.

=cut

my @STOPPED = qw/ imscp_panel imscp_daemon imscp_traffic /; # old name

# Seconds to wait for a job to end
our $PATIENCE = 1800;

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context ), resume( $context [, back => FALSE ] ), finish( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Close';
}

sub description
{
    'Close the panel, and stop its services and jobs';
}

sub apply
{
    my ( $class, $context ) = @_;

    _closePanel( $context );
    $class->_remember( $context );
    ServerPlane::Migration::Mail->guard( $context );

    # Before the locks, so that no other job begins
    _takeCron( $context );
    $class->stopWork( $context );
}

sub undo
{
    my ( $class, $context ) = @_;

    # Each of these has to be reached, whatever becomes of the others
    my @problems;
    my $try = sub {
        my ( $code ) = @_;
        eval { $code->(); 1 } or push @problems, $@ =~ s/\s+\z//r;
    };

    my $state = load( $context->backup( 'services.json' ));
    $try->( sub {
        my $saved = $context->backup( 'cron' );
        if ( -f $saved ) {
            _mergeCron( $context );
            copy( $context, $saved, $context->path( ServerPlane::Migration::Names::OLD_CRON ));
            # The engine works again: what it changes from now on stays
            remove( $saved );
        }

        for my $link ( sort keys %{ $state->{'links'} } ) {
            my $path = $context->path( $link );
            putLink( $state->{'links'}->{$link}, $path ) unless isThere( $path );
        }
        ServerPlane::Migration::Services::reloadUnits( $context );
    } ) if $state;

    # What runs with the configuration of ServerPlane. Installer has put the old
    # one back, and by now there is the old user as well
    my $changed = $context->backup( 'restart.json' );
    $try->( sub {
        ServerPlane::Migration::Services::revive( $context, 'restart', @{ load( $changed ) // return } );
        remove( $changed );
    } );

    $context->unlock( $_ ) for ServerPlane::Migration::Names::jobs();
    if ( $state ) {
        # This makes the panel's directory in /run at boot, and wasn't there if the
        # server was restarted meanwhile
        my $directories = $context->path( '/etc/tmpfiles.d/imscp_panel.conf' ); # old name
        $try->( sub { $context->run( [ 'systemd-tmpfiles', '--create', $directories ] ) } ) if -f $directories;
        ServerPlane::Migration::Services::revive( $context, 'start', @{ $state->{'active'} } );
    }

    $try->( sub { ServerPlane::Migration::Mail->release( $context, back => 1 ) } );
    $try->( sub {
        my $problem = $state && ( grep { $_ eq $STOPPED[0] } @{ $state->{'active'} } )
            ? ServerPlane::Migration::Panel->problem( $context ) : undef;
        die( "$problem It stays closed to others until it works. If packages are missing that it needs, install them.\n" )
            if defined $problem;
        ServerPlane::Migration::Panel->open( $context );
    } );
    die( join( "\n", @problems ) . "\n" ) if @problems;
}

sub finish
{
    my ( undef, $context ) = @_;

    my $ok = eval { ServerPlane::Migration::Mail->release( $context ); 1 };
    my $problem = $@;
    ServerPlane::Migration::Panel->open( $context );
    $ok or die( $problem );
}

sub resume
{
    my ( $class, $context, %options ) = @_;

    if ( $options{'back'} ) {
        # A fault in the configuration must not stop the way back from it
        $class->ensureClosed( $context );
        eval { ServerPlane::Migration::Mail->guard( $context ); 1 }
            or $context->warning( 'Postfix may refuse mail for good at the moment: ' . $@ =~ s/\s+\z//r );
    } else {
        _closePanel( $context );
        eval { ServerPlane::Migration::Mail->guard( $context ); 1 } or die( "Mail couldn't be protected: $@" );
    }
    $class->lockJobs( $context, ServerPlane::Migration::Names::jobs());
    $class->_stop( $context );
}

=item stopWork( $context )

 Stop the jobs and the services, and wait for what is at work. Also after the
 engine of version 1.6 has worked once more: it, a plugin or a listener may have
 added a job, or started the panel

=cut

sub stopWork
{
    my ( $class, $context ) = @_;

    # First the locks: stopping the daemon would end the engine in the middle of
    # its work
    $class->lockJobs( $context, ServerPlane::Migration::Names::jobs());
    $class->_stop( $context );
    _takeCron( $context );
    $class->_waitForUser( $context );
}

=item ensureClosed( $context )

 Close the panel if it isn't, after the installer and on the way back. That it
 isn't possible is only told: customers' services, or the way back, are more
 important

=cut

sub ensureClosed
{
    my ( undef, $context ) = @_;

    eval { ServerPlane::Migration::Panel->close( $context ); 1 } or $context->warning(
        "The panel may be open to others, and what they change there is lost with --rollback: " . $@ =~ s/\s+\z//r
    );
}

=item lockJobs( $context, @files )

 Take these locks, and keep them as long as this process lives. Wait for the jobs
 that have them

=cut

sub lockJobs
{
    my ( undef, $context, @files ) = @_;

    my $end = time + $PATIENCE;
    for my $file ( @files ) {
        next if $context->lock( $file );
        $context->say( "Waiting for the job that holds $file." );
        my $interrupted = $context->interrupted();
        until ( $context->lock( $file )) {
            $context->interrupted() == $interrupted or die( "Interrupted while a job held $file.\n" );
            time < $end or die( "A job still holds $file. Wait until it has finished.\n" );
            sleep 1;
        }
    }
}

=back

=head1 PRIVATE METHODS

=over 4

=item _closePanel( $context )

 Die if it isn't possible: on the way forward nothing more is done then

=cut

sub _closePanel
{
    my ( $context ) = @_;

    eval { ServerPlane::Migration::Panel->close( $context ); 1 } or die( "The panel couldn't be closed: $@" );
}

=item _remember( $context )

 Write down what runs and what starts at boot, before any of it changes. The panel
 must work now: otherwise neither the result nor the way back could be verified

=cut

sub _remember
{
    my ( undef, $context ) = @_;

    my $file = $context->backup( 'services.json' );
    return if -f $file;

    my $problem = ServerPlane::Migration::Panel->problem( $context );
    die( "$problem Only the panel has been closed so far. Go back with --rollback, repair that, and begin anew.\n" )
        if defined $problem && ServerPlane::Migration::Services::isActive( $context, $STOPPED[0] );

    my @services = ( @STOPPED, 'imscp_mountall' ); # old name
    my %links = map { $_ => readLink( $context->path( $_ )) }
        expand( $context, map { "/etc/systemd/system/*.wants/$_.service" } @STOPPED );
    save( $file, JSON::PP->new()->canonical()->pretty()->encode( {
        active => [ grep { ServerPlane::Migration::Services::isActive( $context, $_ ) } reverse @services ],
        links  => \%links
    } ));
}

=item _stop( $context )

=cut

sub _stop
{
    my ( undef, $context ) = @_;

    my @services = grep { ServerPlane::Migration::Services::hasOldUnit( $context, $_ ) } @STOPPED;
    ServerPlane::Migration::Services::stop( $context, @services );

    # Not with systemctl disable, which would change the links of the init
    # scripts too
    my @links = expand( $context, map { "/etc/systemd/system/*.wants/$_.service" } @services ) or return;
    remove( $context->path( $_ )) for @links;
    ServerPlane::Migration::Services::reloadUnits( $context );
}

=item _waitForUser( $context )

 usermod refuses to rename a user as whom something runs

=cut

sub _waitForUser
{
    my ( undef, $context ) = @_;

    my $user = ServerPlane::Migration::Names::account( $context, 'passwd', ServerPlane::Migration::Names::OLD_USER )
        or return;
    my $uid = $user->[2];
    my $end = time + 60;
    while ( my @commands = _commandsOf( $context, $uid )) {
        time < $end or die( sprintf(
            "These commands run as the user %s. End them first: %s\n",
            ServerPlane::Migration::Names::OLD_USER, join( ', ', @commands )
        ));
        sleep 1;
    }
}

=item _takeCron( $context ), _mergeCron( $context )

 Move the jobs to the backup directory. The second one only adds those to the ones
 there that the engine has put into a new file since

=cut

sub _takeCron
{
    my ( $context ) = @_;

    my $cron = $context->path( ServerPlane::Migration::Names::OLD_CRON );
    return unless -f $cron;
    my $saved = $context->backup( 'cron' );
    -f $saved ? _mergeCron( $context ) : copy( $context, $cron, $saved );
    remove( $cron );
}

sub _mergeCron
{
    my ( $context ) = @_;

    my $cron = $context->path( ServerPlane::Migration::Names::OLD_CRON );
    return unless -f $cron;
    my $new = slurp( $cron );
    rewrite( $context, $context->backup( 'cron' ), sub { ServerPlane::Migration::Names::mergeCron( $_[0], $new ) } )
        and $context->log( 'Jobs that were added meanwhile are with the others now' );
}

=item _commandsOf( $context, $uid )

 Return list Names of the commands that run as that user, each with its ID

=cut

sub _commandsOf
{
    my ( $context, $uid ) = @_;

    my $proc = $context->path( '/proc' );
    opendir my $dh, $proc or die( "Couldn't read $proc: $!\n" );
    map {
        my $pid = $_;
        # It may have ended meanwhile
        my $status = eval { slurp( "$proc/$pid/status" ) } // '';
        $status =~ /^Uid:.*\b$uid\b/m ? sprintf( '%s (%d)', $status =~ /^Name:\s*(.*)$/m, $pid ) : ();
    } grep { /^\d+\z/ } readdir $dh;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
