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

=cut

# How to test a configuration: [ service, command ]
my @TESTS = (
    [ qr/^apache2\z/, [ 'apache2ctl', 'configtest' ] ],
    [ qr/^nginx\z/, [ 'nginx', '-t', '-q' ] ],
    [ qr/^(?:bind9|named)\z/, [ 'named-checkconf' ] ],
    [ qr/^postfix\z/, [ 'postfix', 'check' ] ],
    [ qr/^dovecot\z/, [ 'doveconf', '-n' ] ]
);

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

=item revive( $context, $action, @services )

 For the end of something, when as much as possible has to run: start or restart
 each of them, whatever becomes of the others. What fails is told. One that isn't
 installed any more, such as a version of PHP that the installer has removed, is
 left out.

 Param string|arrayref $action start or restart, with options

=cut

sub revive
{
    my ( $context, $action, @services ) = @_;

    my ( @gone, @failed );
    for ( @services ) {
        if ( !isInstalled( $context, $_ )) {
            push @gone, $_;
        } elsif ( !eval { _each( $context, $action, $_ ); 1 } ) {
            push @failed, $_;
        }
    }
    $context->say( "These services are not installed any more, so they aren't started: @gone." ) if @gone;
    $context->warning(
        "These services can't be started: @failed. See systemctl status and journalctl -u for each of them."
    ) if @failed;
}

=item isInstalled( $context, $service )

 Return bool Whether systemd has a unit for it

=cut

sub isInstalled
{
    my ( $context, $service ) = @_;

    $context->run( [ 'systemctl', 'show', '--property=LoadState', "$service.service" ], status => \my $ignored ) =~ /^LoadState=loaded$/m;
}

=item faults( $context, @services )

 Test the configuration of those that have a test. Courier has none

 Return list What is wrong, in sentences

=cut

sub faults
{
    my ( $context, @services ) = @_;

    my @faults;
    for ( @TESTS ) {
        my ( $service, $command ) = @{ $_ };
        next unless grep { $_ =~ $service } @services;
        my $output = $context->run( $command, status => \my $status, stderr => \my $errors );
        next unless $status;
        # named-checkconf writes to stdout
        my ( $first ) = grep { length && !/^AH00558/ } split /\n/, ( $errors // '' ) . "\n$output";
        push @faults, sprintf( '%s finds a fault in its configuration: %s', "@{ $command }", $first // "status $status" );
    }
    @faults;
}

=item forget( $context, $service )

 A unit that is removed stays in systemd's list if it has failed

=cut

sub forget
{
    my ( $context, $service ) = @_;

    $context->run( [ 'systemctl', 'reset-failed', "$service.service" ], status => \my $ignored );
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

    my @action = ref $action ? @{ $action } : $action;
    for my $unit ( map { "$_.service" } @services ) {
        $context->run( [ 'systemctl', 'reset-failed', $unit ], status => \my $ignored ) unless $action[0] eq 'stop';
        $context->run( [ 'systemctl', @action, $unit ] );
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
