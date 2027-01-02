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
use ServerPlane::Migration::Files qw/ copy expand isThere load putLink readLink remove save slurp /;
use ServerPlane::Migration::Mail;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Services;
use ServerPlane::Migration::Verify;

=head1 DESCRIPTION

 From here until the end only this server itself can use the panel, whatever is
 installed or restarted in the meantime: going back restores the panel's
 database, and what somebody had changed in the panel would be lost.

 The jobs and the services of version 1.6 stop, except imscp_mountall (old name). Its
 end would take away customers' mounts, which their sites may need: SystemFiles
 replaces it. The others don't start at boot any more.

=cut

# nginx includes it in http {}, so that it counts for all sites. The installer
# doesn't touch it.
my $GUARD = '/etc/nginx/conf.d/00_serverplane_migration.conf';

# Seconds to wait until nginx has opened the panel
our $OPENING = 10;

# Apache may make the panel's tools available on customers' sites: then the
# request comes from this server, for somebody else
my $PROXIED = <<'EOT_PROXIED';
set_real_ip_from 127.0.0.1;
set_real_ip_from ::1;
real_ip_header X-Forwarded-For;
EOT_PROXIED

my $CLOSED = <<'EOT_CLOSED';
allow 127.0.0.1;
allow ::1;
deny all;
EOT_CLOSED

my @STOPPED = qw/ imscp_panel imscp_daemon imscp_traffic /; # old name

# Seconds to wait for a job to end
our $PATIENCE = 1800;

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context ), resume( $context ), finish( $context )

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

    $class->_guard( $context );
    ServerPlane::Migration::Mail->guard( $context );
    $class->_remember( $context );

    my $cron = $context->path( ServerPlane::Migration::Names::OLD_CRON );
    if ( -f $cron ) {
        copy( $context, $cron, $context->backup( 'cron' ));
        remove( $cron );
    }

    # First the locks: stopping the daemon would end the engine in the middle of
    # its work
    $class->lockJobs( $context, ServerPlane::Migration::Names::jobs());
    $class->_stop( $context );
    $class->_waitForUser( $context );
}

sub undo
{
    my ( $class, $context ) = @_;

    my $state = load( $context->backup( 'services.json' ));
    if ( $state ) {
        my $cron = $context->path( ServerPlane::Migration::Names::OLD_CRON );
        my $saved = $context->backup( 'cron' );
        copy( $context, $saved, $cron ) if -f $saved && !-f $cron;

        for my $link ( sort keys %{ $state->{'links'} } ) {
            my $path = $context->path( $link );
            putLink( $state->{'links'}->{$link}, $path ) unless isThere( $path );
        }
        ServerPlane::Migration::Services::reloadUnits( $context );
    }

    # What runs with the configuration of ServerPlane. Installer has put the old
    # one back, and by now there is the old user as well
    my $changed = $context->backup( 'restart.json' );
    if ( my $services = load( $changed )) {
        ServerPlane::Migration::Services::restart( $context, @{ $services } );
        remove( $changed );
    }

    $context->unlock( $_ ) for ServerPlane::Migration::Names::jobs();
    # This makes the panel's directory in /run at boot, and wasn't there if the
    # server was restarted meanwhile
    my $directories = $context->path( '/etc/tmpfiles.d/imscp_panel.conf' ); # old name
    $context->run( [ 'systemd-tmpfiles', '--create', $directories ] ) if $state && -f $directories;
    ServerPlane::Migration::Services::start( $context, @{ $state->{'active'} } ) if $state;
    if ( $state && grep { $_ eq $STOPPED[0] } @{ $state->{'active'} } ) {
        my $problem = ServerPlane::Migration::Verify->panelProblem( $context );
        die( "$problem It stays closed to others. If packages are missing that it needs, install them.\n" ) if defined $problem;
    }
    ServerPlane::Migration::Mail->release( $context, back => 1 );
    $class->open( $context );
}

sub finish
{
    my ( $class, $context ) = @_;

    ServerPlane::Migration::Mail->release( $context );
    $class->open( $context );
}

sub resume
{
    my ( $class, $context ) = @_;

    $class->ensureClosed( $context );
    ServerPlane::Migration::Mail->guard( $context );
    $class->lockJobs( $context, ServerPlane::Migration::Names::jobs());
    $class->_stop( $context );
}

=item ensureClosed( $context )

 Close the panel if it isn't, such as after the installer

=cut

sub ensureClosed
{
    my ( $class, $context ) = @_;

    $class->_guard( $context ) unless -f $context->path( $GUARD );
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
        until ( $context->lock( $file )) {
            time < $end or die( "A job still holds $file. Wait until it has finished.\n" );
            sleep 1;
        }
    }
}

=item open( $context )

 Open the panel again. nginx is told in any case: an earlier try may have ended
 after removing the file.

 Return void, die on failure

=cut

sub open
{
    my ( undef, $context ) = @_;

    remove( $context->path( $GUARD ));
    ServerPlane::Migration::Services::reloadNginx( $context );

    # nginx goes on with its old processes for a moment
    return unless ServerPlane::Migration::Services::isActive( $context, 'nginx' );
    my $end = time + $OPENING;
    while ( ServerPlane::Migration::Verify->isClosedToOthers( $context )) {
        # Somebody may have rules of their own
        return $context->say( "The panel still answers others with \"403 Forbidden\". See nginx's configuration if that isn't intended." )
            if time >= $end;
        sleep 1;
    }
}

=back

=head1 PRIVATE METHODS

=over 4

=item _guard( $context )

=cut

sub _guard
{
    my ( undef, $context ) = @_;

    my $guard = $context->path( $GUARD );
    my $head = "# The server is being moved to ServerPlane. serverplane-migrate removes this file.\n";

    # An administrator's file may have told nginx already where the addresses
    # are, and it refuses to be told twice. Without these lines the panel is
    # closed as well, if not for the tools on customers' sites.
    for ( "$head$PROXIED$CLOSED", "$head$CLOSED" ) {
        save( $guard, $_, 0644 );
        return unless ServerPlane::Migration::Services::isActive( $context, 'nginx' );
        $context->run( [ 'nginx', '-t', '-q' ], status => \my $status );
        return ServerPlane::Migration::Services::reloadNginx( $context ) if $status == 0;
    }

    remove( $guard );
    die( "nginx finds faults in its configuration, so the panel couldn't be closed. See nginx -t.\n" );
}

=item _remember( $context )

 Write down what runs and what starts at boot, before any of it changes

=cut

sub _remember
{
    my ( undef, $context ) = @_;

    my $file = $context->backup( 'services.json' );
    return if -f $file;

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
