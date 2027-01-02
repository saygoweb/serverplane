=head1 NAME

 ServerPlane::Migration::Step::Directories - Give the directories their new names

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

package ServerPlane::Migration::Step::Directories;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Basename 'basename';
use JSON::PP ();
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ exchange isThere linkTo load move putLink remove save tidy /;

=head1 DESCRIPTION

 A directory is renamed, never copied, and a link by the old name leads to it.
 Apache doesn't start without some of them, so the old name must never be
 missing: the link is made in the place of the new name, where it leads nowhere,
 and then the two are exchanged. On a filesystem that can't do that, there is a
 moment between the two.

=cut

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Directories';
}

sub description
{
    'Rename the directories';
}

sub apply
{
    my ( $class, $context ) = @_;

    my $file = $context->backup( 'directories.json' );
    my $found = load( $file );
    unless ( $found ) {
        $found = [ map { $_->[0] } grep { isThere( $context->path( $_->[0] )) } ServerPlane::Migration->directories() ];
        save( $file, JSON::PP->new()->encode( $found ));
    }

    for ( $class->_renamed( $found )) {
        my ( $old, $new ) = map { $context->path( $_ ) } @{ $_ };
        next if linkTo( $old, $new );
        if ( isThere( $old )) {
            # Our link, when an earlier try has ended before the exchange
            remove( $new ) if linkTo( $new, $new );
            !isThere( $new ) or die( "$new exists already, so $old can't have that name.\n" );
            putLink( basename( $new ), $new );
            next if exchange( $old, $new );
            remove( $new );
            move( $old, $new );
        }
        putLink( basename( $new ), $old );
    }
}

sub undo
{
    my ( $class, $context ) = @_;

    my $found = load( $context->backup( 'directories.json' )) or return;
    my %renamed = map { $_->[0] => 1 } $class->_renamed( $found );
    for ( ServerPlane::Migration->directories()) {
        my ( $old, $new ) = map { $context->path( $_ ) } @{ $_ };
        if ( !$renamed{ $_->[0] } ) {
            # There was none before, so this is the installer's
            remove( $new );
            remove( $old ) if linkTo( $old, $new );
            next;
        }

        tidy( $new );
        if ( linkTo( $old, $new ) && isThere( $new )) {
            if ( exchange( $old, $new )) {
                remove( $new );
                next;
            }
            remove( $old );
        }
        # Our link, when an earlier try has ended after the exchange
        remove( $new ) if linkTo( $new, $new );
        next unless isThere( $new );
        !isThere( $old ) or die( "$old is not the link to $new any more, so that can't have its old name.\n" );
        move( $new, $old );
    }
}

=back

=head1 PRIVATE METHODS

=over 4

=item _renamed( \@found )

 Return list Those of ServerPlane::Migration->directories() whose old name is in
             the list

=cut

sub _renamed
{
    my ( undef, $found ) = @_;

    my %found = map { $_ => 1 } @{ $found };
    grep { $found{ $_->[0] } } ServerPlane::Migration->directories();
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
