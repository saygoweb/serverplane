=head1 NAME

 ServerPlane::Migration - Turns an i-MSCP server into a ServerPlane server (old name)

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

package ServerPlane::Migration;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use File::Basename 'dirname';
use ServerPlane::InstalledNames;

# In the environment of the installer that the migration itself starts
use constant INSTALLER_MARK => 'SERVERPLANE_MIGRATION_RUNS_INSTALLER';

=head1 DESCRIPTION

 Works through the steps of the migration, forwards or backwards, and keeps the
 journal. serverplane-migrate is the command for it, and does the checks.

 A step is a class ServerPlane::Migration::Step::<Name>. Its methods are called
 on the class, and die on failure:

  name( )             Its name in the journal: the last part of the class
  description( )      What it does, for the administrator: "Move the directories"
  apply( $context )   Do it. This may have been done already, or half
  undo( $context )    Undo it. The same: it may find the step half done, or
                      half undone
  resume( $context [, back => FALSE ] )
                      OPTIONAL. Called in a later run, before anything else, for
                      a step that is done: to take again what doesn't outlive a
                      process, such as locks. back: the steps are undone then
  finish( $context )  OPTIONAL. Called when the migration has been verified, and
                      again if that failed: to end what was only for the time of
                      the migration

 $context is a ServerPlane::Migration::Context.

=cut

# In the order in which they are applied
my @STEPS = qw/ Close Backup User Directories Configuration Markers SystemFiles Cache Installer /;

my @DIRECTORIES = (
    ServerPlane::InstalledNames::directories(),
    # These have no links on a new server, where nothing uses the old paths
    [ '/etc/apache2/imscp', '/etc/apache2/serverplane' ], # old name
    [ '/etc/vsftpd/imscp', '/etc/vsftpd/serverplane' ] # old name
);

my @BACKUP_PATHS = (
    # The program and its data
    '/etc/imscp', # old name
    '/usr/local/etc/imscp*', # old name
    '/usr/local/lib/imscp*', # old name
    '/usr/local/sbin/imscp*', # old name
    '/var/cache/bind/imscp', # old name
    '/var/local/imscp', # old name
    '/var/www/imscp/daemon', # old name
    '/var/www/imscp/engine', # old name
    '/var/www/imscp/gui', # old name
    '/var/www/virtual/domain_disabled_pages',
    # The services that it manages
    '/etc/apache2',
    '/etc/bind',
    '/etc/courier',
    '/etc/dovecot',
    '/etc/mysql',
    '/etc/nginx',
    '/etc/php',
    '/etc/postfix',
    '/etc/proftpd',
    '/etc/vsftpd*',
    '/var/lib/apache2',
    # The system
    '/etc/aliases*',
    '/etc/apt',
    '/etc/awstats',
    '/etc/cron.d',
    '/etc/cron.daily',
    '/etc/cron.weekly',
    '/etc/crontab',
    '/etc/default',
    '/etc/gai.conf',
    '/etc/hostname',
    '/etc/hosts',
    '/etc/hosts.bkp',
    '/etc/init',
    '/etc/init.d',
    '/etc/logrotate.d',
    '/etc/mailname',
    '/etc/netplan',
    '/etc/network',
    '/etc/pam.d',
    '/etc/rc?.d',
    '/etc/resolvconf',
    '/etc/sysctl.d',
    '/etc/systemd',
    '/etc/tmpfiles.d',
    '/usr/local/sbin/maillogconvert.pl',
    '/usr/local/sbin/vlogger',
    '/var/spool/cron/crontabs'
);

# That of the release that this is a part of. It isn't in PATH
my $COMMAND = ( realpath( dirname( __FILE__ ) . '/../../..' ) // '' ) . '/serverplane-migrate';

my $FORWARDS = "Interrupted. The step that is at work is finished first, so that customers' sites and mail work, and then this ends.\n"
    . 'The installer needs up to half an hour for that. Wait for it.';

=head1 CLASS METHODS

=over 4

=item steps( )

 Return list The classes of the steps, loaded, in the order in which they are
             applied

=cut

sub steps
{
    map {
        my $class = "ServerPlane::Migration::Step::$_";
        eval "require $class; 1" or die( $@ );
        $class;
    } @STEPS;
}

=item directories( )

 Return list of [ $old, $new ], absolute paths of the directories that the
             migration renames. Not every server has each of them

=cut

sub directories
{
    map { [ @{ $_ } ] } @DIRECTORIES;
}

=item backupPaths( )

 Return list of absolute paths, some with wildcards, that the migration keeps a
             copy of for the way back. The check for free space measures them.
             Not every server has each of them

=cut

sub backupPaths
{
    @BACKUP_PATHS;
}

=item command( )

 Return string The path of serverplane-migrate

=cut

sub command
{
    $COMMAND;
}

=item installerRefusal( [ $root = '' ] )

 For the installer, the script that reconfigures the server and the uninstaller.
 Before they change or log anything: while a migration is neither verified nor
 rolled back completely, they would destroy the way back

 Param string $root OPTIONAL Directory that stands for the root directory, for
                    the tests
 Return string|undef Why they must not run. Die if the journal can't be read

=cut

sub installerRefusal
{
    my ( undef, $root ) = @_;

    return undef if $ENV{ +INSTALLER_MARK };

    # Only what comes with Perl, as nothing else may be installed yet: not
    # ServerPlane::Migration::Files, which needs Bit::Vector
    require ServerPlane::Migration::Context;
    require ServerPlane::Migration::Journal;
    my $context = ServerPlane::Migration::Context->new( root => $root // '' );
    my $journal = ServerPlane::Migration::Journal->new( $context->backup( 'journal' ));
    return undef if $journal->verified() || !$journal->steps();

    # Where the release was that the migration was last run from
    my $command = '';
    if ( open my $fh, '<', $context->backup( 'command' )) {
        local $/;
        $command = <$fh> // '';
    }
    my $where = -f $command ? '' : ' It is in the directory of the release that the migration was begun with.';
    $command = 'serverplane-migrate' if length $where;
    "A migration has begun and is not finished, and this would destroy the way back. Nothing was changed.\n"
        . "Continue with $command --resume, or go back with $command --rollback.$where";
}

=back

=head1 PUBLIC METHODS

=over 4

=item new( $context, $journal )

 Param ServerPlane::Migration::Context $context
 Param ServerPlane::Migration::Journal $journal
 Return ServerPlane::Migration

=cut

sub new
{
    my ( $class, $context, $journal ) = @_;

    bless { context => $context, journal => $journal }, $class;
}

=item unfinished( )

 Return string|undef Why a new migration can't start, and what to do, when an
                     earlier one is unfinished or the server has been migrated.
                     Die on failure

=cut

sub unfinished
{
    my ( $self ) = @_;

    my $journal = $self->{'journal'};
    return 'This server has been moved to ServerPlane already.' if $journal->finished();
    return 'This server has been moved to ServerPlane, but the panel is still closed. Open it with --resume.'
        if $journal->verified();
    return 'Going back to i-MSCP is not finished. Continue with --rollback.' # old name
        if $journal->rollingBack();
    return 'A migration has begun and is not finished. Continue with --resume, or go back with --rollback.'
        if $journal->steps();
    undef;
}

=item refusal( )

 Return string|undef Why migrate() would refuse, undef if it wouldn't. Die on failure

=cut

sub refusal
{
    my ( $self ) = @_;

    $self->unfinished() // ( $self->steps()
        ? undef : 'This version of ServerPlane can only check a server. It has no steps to migrate one.'
    );
}

=item migrate( )

 Apply all steps, verify the result and open the panel. The server must have
 been checked.

 Return void, die on failure

=cut

sub migrate
{
    my ( $self ) = @_;

    if ( defined( my $refusal = $self->refusal())) {
        die( "$refusal\n" );
    }

    # What an earlier run backed up before it was rolled back is out of date
    my $aside = $self->{'journal'}->isEmpty() ? undef : $self->{'context'}->setBackupAside();
    $self->_begin( $FORWARDS );
    $self->{'context'}->say( "The backup of the migration that was rolled back is in $aside now." ) if defined $aside;
    $self->_apply();
    $self->_verify();
    $self->_finish();
}

=item resume( )

 Apply the steps that are not done yet, after an interruption or a failure, and
 verify the result. When that was done, only open the panel

 Return void, die on failure

=cut

sub resume
{
    my ( $self ) = @_;

    my $journal = $self->{'journal'};
    die( $self->unfinished() . "\n" ) if $journal->finished() || $journal->rollingBack();
    $journal->steps() or die( "There is no unfinished migration to resume.\n" );
    $self->_assertKnownSteps();

    $self->_begin( $FORWARDS );
    unless ( $journal->verified()) {
        $self->_resumeSteps();
        $self->_apply();
        $self->_verify();
    }
    $self->_finish();
}

=item rollback( )

 Undo all steps that are done or have started, the last one first. The first one
 that fails ends it, because those before it depend on it. It can be repeated.

 Return void, die on failure

=cut

sub rollback
{
    my ( $self ) = @_;

    my ( $context, $journal ) = @{ $self }{qw/ context journal /};
    die(
        "The migration has been verified, and customers may have changed things since. There is no way back.\n"
    ) if $journal->verified();
    $journal->steps() or die( "There is no migration to roll back.\n" );
    $self->_assertKnownSteps();

    $self->_begin( 'Interrupted. But nobody is helped by a server that is halfway back, so this goes on to its end. It takes a few minutes.' );
    $self->_resumeSteps( back => 1 );
    my @left = grep { $journal->state( $_->name()) ne 'none' } reverse $self->steps();
    while ( my $step = $left[0] ) {
        $context->say( 'Undoing: ' . $step->description());
        $journal->undoing( $step->name());
        eval { $step->undo( $context ); 1 } or die( sprintf(
            "Undoing the step %s failed: %s\n\nStill to be undone, in this order:\n%s\n\n"
                . "Solve the problem, then run $COMMAND --rollback again.\n",
            $step->name(), _reason( $@ ), join( "\n", map { '  ' . $_->name() . ': ' . $_->description() } @left )
        ));
        $journal->undone( $step->name());
        shift @left;
    }
}

=back

=head1 PRIVATE METHODS

=over 4

=item _begin( $notice )

 From here on the server changes: don't end because the terminal is closed, which
 the commands that are run inherit, nor in the middle of a step because somebody
 wants an end.

 Param string $notice What to tell them

=cut

sub _begin
{
    my ( $self, $notice ) = @_;

    $SIG{'HUP'} = 'IGNORE';
    $self->{'context'}->openBackup();
    # For installerRefusal()
    require ServerPlane::Migration::Files;
    ServerPlane::Migration::Files::save( $self->{'context'}->backup( 'command' ), $COMMAND );
    $self->{'context'}->holdInterrupts( $notice );
}

=item _endIfInterrupted( )

 Between two steps the server works for customers, and both ways on are open

=cut

sub _endIfInterrupted
{
    my ( $self ) = @_;

    return unless $self->{'context'}->interrupted();
    die( "Ended because of the interruption. Nothing was changed.\n" ) unless $self->{'journal'}->steps();
    die(
        "Ended because of the interruption. Customers' sites and mail work, and the panel is closed to others.\n"
            . "Continue with $COMMAND --resume, or go back with $COMMAND --rollback.\n"
    );
}

=item _apply( )

 Apply every step that is not done

=cut

sub _apply
{
    my ( $self ) = @_;

    my ( $context, $journal ) = @{ $self }{qw/ context journal /};
    for my $step ( $self->steps()) {
        next if $journal->state( $step->name()) eq 'done';

        $self->_endIfInterrupted();
        $context->say( $step->description());
        $journal->start( $step->name());
        eval { $step->apply( $context ); 1 } or die( sprintf(
            "The step %s failed: %s\n\n"
                . "Solve the problem and run $COMMAND --resume, or go back with $COMMAND --rollback.\n",
            $step->name(), _reason( $@ )
        ));
        $journal->done( $step->name());
    }
}

=item _verify( )

 Look whether the server works and has all that it had. After that there is no
 way back: what customers change from then on would be lost

=cut

sub _verify
{
    my ( $self ) = @_;

    my ( $context, $journal ) = @{ $self }{qw/ context journal /};
    $self->_endIfInterrupted();
    $context->say( 'Check the result' );
    my @failures = $self->_failures();
    die( sprintf(
        "The server is not as it should be:\n%s\n\n"
            . "So the panel stays closed to others. Solve the problem and run $COMMAND --resume, which checks again,\n"
            . "or go back with $COMMAND --rollback.\n",
        join "\n", map { ' - ' . _reason( $_ ) =~ s/\n/\n   /gr } @failures
    )) if @failures;
    $journal->verified( 1 );
}

=item _failures( )

 Return list What is wrong: see ServerPlane::Migration::Verify

=cut

sub _failures
{
    my ( $self ) = @_;

    require ServerPlane::Migration::Verify;
    ServerPlane::Migration::Verify->new( $self->{'context'} )->run();
}

=item _finish( )

=cut

sub _finish
{
    my ( $self ) = @_;

    my ( $context, $journal ) = @{ $self }{qw/ context journal /};
    for my $step ( reverse $self->steps()) {
        next unless $step->can( 'finish' );
        eval { $step->finish( $context ); 1 } or die( sprintf(
            "The server has been moved to ServerPlane and verified, but opening it again failed: %s\n\n"
                . "Solve the problem and run $COMMAND --resume.\n",
            _reason( $@ )
        ));
    }
    $journal->finished( 1 );
}

=item _resumeSteps( [ back => FALSE ] )

 Let the steps that are done take again what ended with the earlier process

=cut

sub _resumeSteps
{
    my ( $self, %options ) = @_;

    for my $step ( $self->steps()) {
        next unless $self->{'journal'}->state( $step->name()) eq 'done' && $step->can( 'resume' );
        eval { $step->resume( $self->{'context'}, %options ); 1 } or die( sprintf(
            "The step %s could not be taken up again: %s\n%s", $step->name(), _reason( $@ ), $options{'back'} ? ''
                : "\nSolve the problem and run $COMMAND --resume, or go back with $COMMAND --rollback.\n"
        ));
    }
}

=item _assertKnownSteps( )

 Die if the journal has a step that this version doesn't know: another version
 began the migration, and skipping its step would leave the server half changed

=cut

sub _assertKnownSteps
{
    my ( $self ) = @_;

    my %known = map { $_->name() => 1 } $self->steps();
    my @unknown = grep { !$known{$_} } $self->{'journal'}->steps();
    die( sprintf(
        "Another version of serverplane-migrate began this migration. Use that one: this one doesn't know the step %s.\n",
        join( ', ', @unknown )
    )) if @unknown;
}

=item _reason( $error )

 Return string An error without the line end that it was given to die() with

=cut

sub _reason
{
    my ( $error ) = @_;

    $error =~ s/\s+\z//;
    $error;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
