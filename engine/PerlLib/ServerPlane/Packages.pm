=head1 NAME

 ServerPlane::Packages - Library for loading and retrieval of ServerPlane packages

=cut

# i-MSCP - internet Multi Server Control Panel
# Copyright (C) 2010-2019 by Laurent Declercq <l.declercq@nuxwin.com>
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

package ServerPlane::Packages;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Basename 'dirname';
use ServerPlane::Cwd '$CWD';
use parent 'Common::SingletonClass';

=head1 DESCRIPTION

 Library for loading and retrieval of ServerPlane packages.

=head1 PUBLIC METHODS

=over 4

=item getList( [ $reverseOrder = FALSE ] )

 Get list of packages
 
 By default, packages are sorted in descending order of priority. This order
 can be reversed by setting the $reverseOrder flag to TRUE.

 Param bool $reverseOrder Flag indicating whether or not list of packages must
                          be returned in reverse order
 Return List of packages

=cut

sub getList
{
    my ( $self, $reverseOrder ) = @_;

    $reverseOrder
        ? reverse @{ $self->{'__packages__'} }
        : @{ $self->{'__packages__'} };
}

=back

=head1 PRIVATE METHODS

=over 4

=item _init( )

 Initialize instance
 
 Return ServerPlane::Packages

=cut

sub _init
{
    my ( $self ) = @_;

    local $CWD = dirname( __FILE__ ) . '/../Package/';

    s/(.*)\.pm$/Package::$1/ for @{ $self->{'__packages__'} } = grep (
        !/^AbstractPackageCollection\.pm$/, <*.pm>
    );

    eval "require $_; 1" or die( sprintf(
        "Couldn't load %s package class: %s", $_, $@
    )) for @{ $self->{'__packages__'} };

    @{ $self->{'__packages__'} } = sort {
        $b->getPriority() <=> $a->getPriority()
    } @{ $self->{'__packages__'} };

    $self;
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
