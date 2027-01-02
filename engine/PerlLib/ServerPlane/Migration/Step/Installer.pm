=head1 NAME

 ServerPlane::Migration::Step::Installer - Install ServerPlane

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

package ServerPlane::Migration::Step::Installer;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use File::Basename 'dirname';
use JSON::PP ();
use ServerPlane::Migration::Context;
use ServerPlane::Migration::Database;
use ServerPlane::Migration::Files qw/ copy expand load makeDir remove save saved slurp /;
use ServerPlane::Migration::Interim;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Restore;
use ServerPlane::Migration::Services;
use ServerPlane::Migration::Step::Close;
use ServerPlane::Migration::Step::SystemFiles;
use ServerPlane::Migration::Step::User;

=head1 DESCRIPTION

 The server looks like one on which an older ServerPlane is installed, so this is
 an ordinary upgrade, with the installer of the checkout that serverplane-migrate
 is run from.

 The installer removes the program before it copies the new one, and keeps the
 panel's data and plugins in /tmp meanwhile. When it is killed then, they are
 only in our backup. So the next try begins with the program of the backup.

 In the backup directory:

  installer.json  { state: running | failed | done, undoing, restored }. When it
                  is running and we are here, the installer was killed.
                  restored: customers' services have their files again
  converted/      The configuration that the last try began with
  after.json      What the installer, and this step, made of the files
  interim/        See Interim: for customers' services when it doesn't end

=cut

my $STATE = 'installer.json';
my $OWN_CONF = '/etc/serverplane';
my @NEW_SERVICES = qw/ serverplane_panel serverplane_daemon serverplane_traffic /;

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Installer';
}

sub description
{
    'Run the installer of ServerPlane';
}

sub apply
{
    my ( $class, $context ) = @_;

    $context->say( 'This can take half an hour.' );
    my $state = load( $context->backup( $STATE )) // {};
    if ( $state->{'state'} ) {
        _finishPackages( $context );
        ServerPlane::Migration::Restore::putProgram( $context );
    }
    # It may have been killed while it was writing the configuration. After a
    # failure that is whole, and an administrator may have corrected it since
    ( $state->{'state'} // '' ) eq 'running' ? _putConverted( $context ) : _keepConverted( $context );

    # As above: what was put back is whole
    ServerPlane::Migration::Interim->keep( $context ) if !$state->{'state'} || $state->{'restored'};
    ServerPlane::Migration::Interim->addUnit( $context );

    _setState( $context, 'running' );
    # What an earlier try has made is not what this one makes
    remove( $context->backup( $_ )) for qw/ after.json sql-users-after.json /;
    my $checkout = $class->_checkout();
    # The installer takes the locks of the new jobs, and one has no other name
    my %new = map { $_ => 1 } ServerPlane::Migration::Names::newJobs();
    $context->unlock( $_ ) for grep { $new{$_} } ServerPlane::Migration::Names::jobs();
    # Not in a directory that it may remove
    chdir $checkout or die( "Couldn't change to $checkout: $!\n" );
    $context->run(
        [ "$checkout/serverplane-autoinstall", '--noprompt', '--verbose', '--debug' ],
        outputToLog => 1, holdLock => ServerPlane::Migration::Context::LOCK_FILE, status => \my $status,
        env => { ServerPlane::Migration::INSTALLER_MARK() => 1 }
    );
    my $log = $context->backup( 'migrate.log' );
    if ( $status ) {
        # By a signal. When it gives up itself, the status can be 255
        my $killed = $status > 128 && $status <= 128 + 64;
        # After a failure the state must not be running: see above. Nothing here
        # may keep the next from being done
        eval { _setState( $context, 'failed' ) } unless $killed;
        my $restored = eval { ServerPlane::Migration::Interim->putBackAndRestart( $context ) };
        my $problem = $@;
        ServerPlane::Migration::Step::Close->ensureClosed( $context );
        eval {
            _remember( $context ) unless $killed;
            _setState( $context, $killed ? 'running' : 'failed', restored => JSON::PP::true ) if $restored;
            1;
        } or $problem ||= $@;
        die( sprintf(
            "The installer %s. Its output is in %s.\n%s", $killed ? 'was killed' : "has failed with status $status", $log,
            $problem ? "Customers' services may not have their files back: $problem" : ''
        ));
    }

    ServerPlane::Migration::Step::Close->ensureClosed( $context );
    _addCronEntries( $context );
    ServerPlane::Migration::Step::SystemFiles->finish( $context );
    # It was started while the mounts of the old service were there, and so they
    # are there twice
    ServerPlane::Migration::Services::restart( $context, 'serverplane_mountall' );
    _remember( $context );
    _setState( $context, 'done' );
    ServerPlane::Migration::Interim->removeUnit( $context );
}

sub undo
{
    my ( undef, $context ) = @_;

    my $state = load( $context->backup( $STATE )) or return ServerPlane::Migration::Interim->removeUnit( $context );

    # The server may be restarted before this has ended, too
    ServerPlane::Migration::Interim->addUnit( $context );
    _setState( $context, $state->{'state'}, undoing => JSON::PP::true );

    # Nothing of ServerPlane works on the server from here on
    remove( $context->path( ServerPlane::Migration::Names::NEW_CRON ));
    ServerPlane::Migration::Step::Close->lockJobs( $context, ServerPlane::Migration::Names::newJobs());
    ServerPlane::Migration::Services::stop( $context, @NEW_SERVICES );
    # One package with a fault must not stop the way back
    eval { _finishPackages( $context ); 1 } or $context->warning(
        "dpkg can't finish what it had begun. Look at it when this has ended, with dpkg --configure -a: " . $@ =~ s/\s+\z//r
    );
    # Before the configuration that has their names goes
    ServerPlane::Migration::Database::rememberNames( $context );

    # Dovecot's old file has the old name
    ServerPlane::Migration::Step::User->keepOldGroup( $context );
    my $after = $state->{'state'} eq 'running' ? undef : load( $context->backup( 'after.json' ));
    my $found = ServerPlane::Migration::Restore::restore( $context, $after );
    _tell( $context, $found, $after );
    remove( $context->path( $_ )) for ServerPlane::Migration::Names::added();

    ServerPlane::Migration::Services::reloadUnits( $context );
    # Only the entry in systemd's list: its program is gone
    ServerPlane::Migration::Services::stop( $context, 'serverplane_mountall' );
    ServerPlane::Migration::Step::SystemFiles->unmount( $context );
    ServerPlane::Migration::Services::revive( $context, 'restart', 'imscp_mountall' ); # old name

    my @restart = ServerPlane::Migration::Interim->customerServices( $context );
    ServerPlane::Migration::Services::revive( $context, 'start', grep { /^(?:mariadb|mysql)\z/ } @restart );
    ServerPlane::Migration::Database::restore( $context );

    # The user and the directories get their old names first
    save( $context->backup( 'restart.json' ), JSON::PP->new()->encode( \@restart ));
    ServerPlane::Migration::Interim->removeUnit( $context );
    remove( $context->backup( $STATE ));
}

=back

=head1 PRIVATE METHODS

=over 4

=item _checkout( )

 Return string The directory with the installer of this version

=cut

sub _checkout
{
    my $directory = dirname( realpath( __FILE__ )) . '/../../../../..';
    realpath( $directory ) // die( "Couldn't find $directory: $!\n" );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _setState( $context, $state [, %more ] )

=cut

sub _setState
{
    my ( $context, $state, %more ) = @_;

    save( $context->backup( $STATE ), JSON::PP->new()->canonical()->encode( { state => $state, %more } ));
}

=item _remember( $context )

 Write down what the files and the SQL users are now, to tell later changes from
 the installer's

=cut

sub _remember
{
    my ( $context ) = @_;

    save( $context->backup( 'after.json' ), JSON::PP->new()->canonical()->encode( ServerPlane::Migration::Restore::look( $context )));
    ServerPlane::Migration::Database::rememberUsers( $context );
}

=item _finishPackages( $context )

 dpkg refuses to work after it was killed, until this has been done

=cut

sub _finishPackages
{
    my ( $context ) = @_;

    $context->run(
        [ 'dpkg', '--force-confdef', '--force-confold', '--configure', '-a' ],
        outputToLog => 1, env => { DEBIAN_FRONTEND => 'noninteractive' }, holdLock => ServerPlane::Migration::Context::LOCK_FILE
    );
}

=item _keepConverted( $context ), _putConverted( $context )

 The files with settings, before the installer has changed them

=cut

sub _keepConverted
{
    my ( $context ) = @_;

    remove( $context->backup( 'converted' ));
    for ( expand( $context, "$OWN_CONF/serverplane.conf", "$OWN_CONF/*/*.data" )) {
        my $to = $context->backup( 'converted' . substr( $_, length $OWN_CONF ));
        makeDir( dirname( $to ));
        copy( $context, $context->path( $_ ), $to );
    }
}

sub _putConverted
{
    my ( $context ) = @_;

    my $top = $context->backup( 'converted' );
    for ( glob( "$top/*.conf" ), glob( "$top/*/*.data" )) {
        copy( $context, $_, $context->path( $OWN_CONF . substr( $_, length $top )));
    }
    # The installer would take it for the configuration of the last installation
    remove( $context->path( "$OWN_CONF/serverplaneOld.conf" ));
}

=item _addCronEntries( $context )

 The installer writes its cron file from a template. What plugins and people have
 added to the old one is appended: entries between the engine's comments that the
 new file doesn't have, and lines outside of them that the old template doesn't
 have

=cut

sub _addCronEntries
{
    my ( $context ) = @_;

    my ( $saved, $new ) = ( $context->backup( 'cron' ), $context->path( ServerPlane::Migration::Names::NEW_CRON ));
    return unless -f $saved && -f $new;

    my $template = saved( $context, ServerPlane::Migration::Names::OLD_CONF . '/cron/imscp' ); # old name
    my @known = -f $template ? map { s/\\\{\w+\\\}/.*/gr } map { quotemeta } split /\n/, slurp( $template ) : ();
    my $old = ServerPlane::Migration::Names::convertCron( slurp( $saved ));
    my $content = slurp( $new );

    my $more = '';
    while ( $old =~ /\G(?:(# serverplane (\[[^\]\n]*\]) entry BEGIN\n.*?^# serverplane \2 entry ENDING\n?)|([^\n]*\n|[^\n]+\z))/gms ) {
        my ( $entry, $id, $line ) = ( $1, $2, $3 );
        if ( defined $entry ) {
            $more .= "\n$entry" if index( $content, "# serverplane $id entry BEGIN" ) == -1;
            next;
        }
        chomp $line;
        $more .= "$line\n" unless length $line && grep { $line =~ /^$_\z/ } @known;
    }
    $more =~ s/\n{3,}/\n\n/g;
    $more =~ s/\A\n+|\n+\z//g;
    return unless length $more;
    copy( $context, $new, $context->backup( 'cron.installed' ));
    ServerPlane::Migration::Files::rewrite( $context, $new, sub { $_[0] =~ s/\n*\z/\n\n$more\n/r } );
}

=item _tell( $context, \%found, $after )

=cut

sub _tell
{
    my ( $context, $found, $after ) = @_;

    my $replaced = $context->backup( 'replaced' );
    $context->say( join "\n  ",
        'These files have changed since the installer ended, and it had not touched them. They stay as they are:',
        @{ $found->{'kept'} }
    ) if @{ $found->{'kept'} };
    $context->say( join "\n  ",
        "These files were changed by the installer, and by somebody else since. They are what they were before the migration; $replaced has what was there:",
        @{ $found->{'replaced'} }
    ) if @{ $found->{'replaced'} };
    $context->say(
        "The installer had not ended, so everything is put back. What was in /etc and in the panel's data is in $replaced, in case that somebody else had changed it."
    ) if !$after && -d $replaced;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
