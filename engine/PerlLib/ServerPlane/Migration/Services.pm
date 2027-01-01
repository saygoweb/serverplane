=head1 NAME

 ServerPlane::Migration::Services - systemd, for the steps of serverplane-migrate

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

package ServerPlane::Migration::Services;

use strict;
use warnings;
use ServerPlane::Compat;

=head1 DESCRIPTION

 Services by their names without .service. $context is a
 ServerPlane::Migration::Context.

=head1 PUBLIC FUNCTIONS

=over 4

=item isActive( $context, $service )

 Return bool Whether it runs, or has run and stays active

=cut

sub isActive
{
    my ( $context, $service ) = @_;

    $context->run( [ 'systemctl', 'is-active', '--quiet', "$service.service" ], status => \my $status );
    $status == 0;
}

=item active( $context )

 Return list Names of all services that are active

=cut

sub active
{
    my ( $context ) = @_;

    my $output = $context->run(
        [ 'systemctl', 'list-units', '--type=service', '--state=active', '--no-legend', '--plain' ]
    );
    $output =~ /^(\S+)\.service\s/mg;
}

=item start( $context, @services ), stop( ... ), restart( ... )

 Die if it fails. Stopping one that doesn't exist is no failure.

=cut

sub start
{
    my ( $context, @services ) = @_;

    _each( $context, 'start', @services );
}

sub stop
{
    my ( $context, @services ) = @_;

    _each( $context, 'stop', grep { isActive( $context, $_ ) || _isStarting( $context, $_ ) } @services );
}

sub restart
{
    my ( $context, @services ) = @_;

    _each( $context, 'restart', @services );
}

=item reloadUnits( $context )

 Let systemd read its unit files again

=cut

sub reloadUnits
{
    my ( $context ) = @_;

    $context->run( [ 'systemctl', 'daemon-reload' ] );
}

=item hasOldUnit( $context, $service )

 Param string $service Name of a service of version 1.6
 Return bool Whether it is that one. When ServerPlane is installed, the name is
             another one of its service, by a link that systemd made

=cut

sub hasOldUnit
{
    my ( $context, $service ) = @_;

    my $file = $context->path( "/etc/systemd/system/$service.service" );
    !-l $file && -f $file;
}

=item reloadNginx( $context )

 Nothing happens if it doesn't run

=cut

sub reloadNginx
{
    my ( $context ) = @_;

    $context->run( [ 'systemctl', 'reload', 'nginx.service' ] ) if isActive( $context, 'nginx' );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _each( $context, $action, @services )

 One that was started too often is started all the same: systemd counts what we
 and the installer did

=cut

sub _each
{
    my ( $context, $action, @services ) = @_;

    for my $unit ( map { "$_.service" } @services ) {
        $context->run( [ 'systemctl', 'reset-failed', $unit ], status => \my $ignored ) unless $action eq 'stop';
        $context->run( [ 'systemctl', $action, $unit ] );
    }
}

=item _isStarting( $context, $service )

=cut

sub _isStarting
{
    my ( $context, $service ) = @_;

    my $state = $context->run( [ 'systemctl', 'show', '--property=ActiveState', "$service.service" ], status => \my $status );
    $state =~ /=(?:activating|reloading|deactivating)$/m;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
