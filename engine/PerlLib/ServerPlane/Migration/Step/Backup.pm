=head1 NAME

 ServerPlane::Migration::Step::Backup - Keep what the next steps change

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

package ServerPlane::Migration::Step::Backup;

use strict;
use warnings;
use ServerPlane::Compat;
use JSON::PP ();
use ServerPlane::Migration;
use ServerPlane::Migration::Checks;
use ServerPlane::Migration::Database;
use ServerPlane::Migration::Files qw/ copy expand load makeDir remove save saved slurp survey /;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Services;
use ServerPlane::Migration::Step::Close;
use ServerPlane::Migration::Verify;

=head1 DESCRIPTION

 Everything of the server that a later step or the installer changes, and that
 can't be found again afterwards. In the backup directory:

  files/          The files, by their paths: see saved() in Files
  before.json     Path => what survey() says about it, for finding what changed
  sql/, databases.json, sql-users.json
                  See Database
  accounts/       passwd and group
  active.json     The services that were active
  counts.json     How many accounts of each kind there are, and the plugins: see
                  Verify
  unit-files.txt, packages.txt
                  Which units are enabled, and the versions of the packages

=cut

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Backup';
}

sub description
{
    'Back up configuration, program and database';
}

sub apply
{
    my ( $class, $context ) = @_;

    # As long as it isn't complete, no later step has changed anything. After
    # that it must never be made again
    my $complete = $context->backup( 'backup-complete' );
    return if -f $complete;

    _finishWork( $context );

    remove( $context->backup( 'files' ));
    my %before;
    for my $path ( expand( $context, ServerPlane::Migration->backupPaths())) {
        $before{$path} = _copy( $context, $path );
    }
    save( $context->backup( 'before.json' ), JSON::PP->new()->canonical()->encode( \%before ));

    ServerPlane::Migration::Database::backup( $context );

    ServerPlane::Migration::Verify->new( $context )->snapshot();

    makeDir( $context->backup( 'accounts' ));
    copy( $context, $context->path( "/etc/$_" ), $context->backup( "accounts/$_" )) for qw/ passwd group /;
    save( $context->backup( 'active.json' ), JSON::PP->new()->encode( [ ServerPlane::Migration::Services::active( $context ) ] ));
    save( $context->backup( 'unit-files.txt' ), $context->run(
        [ 'systemctl', 'list-unit-files', '--no-legend', '--plain' ]
    ));
    save( $context->backup( 'packages.txt' ), _packages( $context ));

    # The next steps depend on it, even if the power fails
    $context->run( [ 'sync' ] );
    save( $complete, '' );
}

sub undo
{
    my ( undef, $context ) = @_;

    # It stays, until the administrator removes it. What can't be undone is told
    my $file = $context->backup( 'packages.txt' );
    _comparePackages( $context, slurp( $file )) if -f $context->backup( 'backup-complete' ) && -f $file;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _finishWork( $context )

 Since the check somebody may have changed something in the panel, which is closed
 now. The engine of version 1.6 does that before anything is copied or counted

=cut

sub _finishWork
{
    my ( $context ) = @_;

    my $lock = ( ServerPlane::Migration::Names::jobs())[0];
    $context->unlock( $lock );
    my @problems = ServerPlane::Migration::Checks->new( $context )->settle(
        ServerPlane::Migration::Names::OLD_ROOT . '/engine/imscp-rqst-mngr' # old name
    );
    ServerPlane::Migration::Step::Close->lockJobs( $context, $lock );
    die( join( "\n - ", 'Since the server was checked there is this:', @problems )
        . "\nSo far only the panel was closed. Go back with --rollback, solve that in the panel, and begin anew.\n"
    ) if @problems;
}

=item _packages( $context )

 Return string A line with name, version and state for each package

=cut

sub _packages
{
    my ( $context ) = @_;

    $context->run( [ 'dpkg-query', '--show', '--showformat', '${binary:Package}\t${Version}\t${db:Status-Abbrev}\n' ] );
}

=item _comparePackages( $context, $before )

 Tell what the installer has done to packages

=cut

sub _comparePackages
{
    my ( $context, $before ) = @_;

    # Without those of which only the configuration is left
    my ( $was, $is ) = map { +{ /^(\S+)\t(\S+)\t.i/mg } } $before, _packages( $context );
    my ( @added, @removed, @changed );
    for ( sort keys %{ { %{ $was }, %{ $is } } } ) {
        if ( !exists $was->{$_} ) {
            push @added, "$_ $is->{$_}";
        } elsif ( !exists $is->{$_} ) {
            push @removed, "$_ $was->{$_}";
        } elsif ( $was->{$_} ne $is->{$_} ) {
            push @changed, "$_ $is->{$_} (was $was->{$_})";
        }
    }
    return $context->say( 'The packages are the same as before the migration.' ) unless @added || @removed || @changed;

    $context->say( join "\n", 'Packages are not changed back. These differ from before the migration:', map {
        my ( $title, $packages ) = @{ $_ };
        map { "  $title: $_" } @{ $packages };
    } [ 'removed', \@removed ], [ 'another version', \@changed ], [ 'new', \@added ] );
    $context->say( 'If the panel needs one of those that were removed, install it again.' ) if @removed;
}

=item _copy( $context, $path )

 Return hashref What survey() says about it. Die if the copy isn't the same

=cut

sub _copy
{
    my ( $context, $path ) = @_;

    my ( $from, $to ) = ( $context->path( $path ), saved( $context, $path ));
    makeDir( $to =~ s{/[^/]*\z}{}r );
    for ( 1 .. 3 ) {
        remove( $to );
        # The directory itself, if an administrator has put a link in its place
        copy( $context, -l $from && -d $from ? "$from/." : $from, $to );
        my ( $is, $copy ) = map { survey( $_ ) } $from, $to;
        return $is unless grep {
            # cp doesn't copy what chattr has set
            ( $is->{$_} // '' ) =~ s/^((?:file|directory) \S+ \d+ \d+)(?: immutable| append-only)+/$1/r ne ( $copy->{$_} // '' )
        } keys %{ { %{ $is }, %{ $copy } } };
        $context->log( "$path has changed while it was copied" );
    }
    die( "$path changes all the time, so there can't be a backup of it. Find out which program writes there.\n" );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
