=head1 NAME

 ServerPlane::Migration::Step::Configuration - Convert the configuration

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

package ServerPlane::Migration::Step::Configuration;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Basename 'basename';
use ServerPlane::InstalledNames;
use ServerPlane::Migration::Files qw/ copy expand isThere linkTo putLink remove rewrite saved /;
use ServerPlane::Migration::Names;

=head1 DESCRIPTION

 The installer takes the settings of the last installation from these files. At
 no time is one of them missing by its old name, which the old version's programs
 use when the server is restarted now.

=cut

my $SETTINGS = '/etc/serverplane/*/*.data';

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Configuration';
}

sub description
{
    'Convert the configuration';
}

sub apply
{
    my ( undef, $context ) = @_;

    for ( ServerPlane::InstalledNames::files()) {
        my ( $old, $new ) = map { $context->path( $_ ) } @{ $_ };
        next if !isThere( $old ) || linkTo( $old, $new );
        copy( $context, $old, $new );
        rewrite( $context, $new, \&ServerPlane::Migration::Names::convertSettings ) if $new =~ /\.conf\z/ && $new !~ /nginx/;
        putLink( basename( $new ), $old );
    }

    rewrite( $context, $context->path( $_ ), \&ServerPlane::Migration::Names::convertSettings ) for expand( $context, $SETTINGS );
}

sub undo
{
    my ( undef, $context ) = @_;

    for ( ServerPlane::InstalledNames::files()) {
        my ( $old, $new ) = map { $context->path( $_ ) } @{ $_ };
        my $saved = _saved( $context, $_->[0] );
        isThere( $saved ) ? copy( $context, $saved, $old ) : remove( $old );
        remove( $new );
    }

    for ( expand( $context, $SETTINGS )) {
        my $saved = _saved( $context, $_ );
        copy( $context, $saved, $context->path( $_ )) if isThere( $saved );
    }
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _saved( $context, $path )

 Return string The copy of a file that is in the configuration directory by its
               new name, or elsewhere

=cut

sub _saved
{
    my ( $context, $path ) = @_;

    saved( $context, $path =~ s{^/etc/serverplane(?=/)}{ServerPlane::Migration::Names::OLD_CONF}er );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
