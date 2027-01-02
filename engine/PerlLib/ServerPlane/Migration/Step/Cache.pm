=head1 NAME

 ServerPlane::Migration::Step::Cache - Empty the panel's cache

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

package ServerPlane::Migration::Step::Cache;

use strict;
use warnings;
use ServerPlane::Compat;
use ServerPlane::Migration::Files 'remove';

=head1 DESCRIPTION

 What the panel has cached holds the old paths, and the new ones on the way back.

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Cache';
}

sub description
{
    "Empty the panel's cache";
}

sub apply
{
    my ( undef, $context ) = @_;

    my $gui = $context->config()->{'GUI_ROOT_DIR'} // die( "The configuration has no GUI_ROOT_DIR\n" );
    my $cache = $context->path( "$gui/data/cache" );
    opendir my $dh, $cache or do {
        return if $!{'ENOENT'};
        die( "Couldn't read $cache: $!\n" );
    };
    remove( "$cache/$_" ) for grep { !/^\.\.?\z/ } readdir $dh;
}

sub undo
{
    my ( $class, $context ) = @_;

    $class->apply( $context );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
