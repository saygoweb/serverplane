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
use ServerPlane::Migration::Database;
use ServerPlane::Migration::Files qw/ copy expand load makeDir remove save saved survey /;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 Everything of the server that a later step or the installer changes, and that
 can't be found again afterwards. In the backup directory:

  files/          The files, by their paths: see saved() in Files
  before.json     Path => what survey() says about it, for finding what changed
  sql/, databases.json, sql-users.json
                  See Database
  accounts/       passwd and group
  active.json     The services that were active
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

    remove( $context->backup( 'files' ));
    my %before;
    for my $path ( expand( $context, ServerPlane::Migration->backupPaths())) {
        $before{$path} = _copy( $context, $path );
    }
    save( $context->backup( 'before.json' ), JSON::PP->new()->canonical()->encode( \%before ));

    ServerPlane::Migration::Database::backup( $context );

    makeDir( $context->backup( 'accounts' ));
    copy( $context, $context->path( "/etc/$_" ), $context->backup( "accounts/$_" )) for qw/ passwd group /;
    save( $context->backup( 'active.json' ), JSON::PP->new()->encode( [ ServerPlane::Migration::Services::active( $context ) ] ));
    save( $context->backup( 'unit-files.txt' ), $context->run(
        [ 'systemctl', 'list-unit-files', '--no-legend', '--plain' ]
    ));
    save( $context->backup( 'packages.txt' ), $context->run(
        [ 'dpkg-query', '--show', '--showformat', '${binary:Package}\t${Version}\t${db:Status-Abbrev}\n' ]
    ));

    # The next steps depend on it, even if the power fails
    $context->run( [ 'sync' ] );
    save( $complete, '' );
}

sub undo
{
    # It stays, until the administrator removes it
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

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
