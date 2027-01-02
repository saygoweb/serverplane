=head1 NAME

 ServerPlane::Migration::Interim - What customers' services read, while the installer hasn't ended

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

package ServerPlane::Migration::Interim;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use File::Basename 'dirname';
use JSON::PP ();
use POSIX ();
use ServerPlane::Migration;
use ServerPlane::Migration::Context;
use ServerPlane::Migration::Files qw/ copy expand load makeDir putLink remove save survey swap /;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Restore;
use ServerPlane::Migration::Services;
use ServerPlane::Migration::Step::SystemFiles;

=head1 DESCRIPTION

 The installer stops Apache, and removes the PHP pools, the zones, the mounts and
 the mail tables of all customers. It makes them anew at its end. If it fails, or
 is killed, or the server is restarted before that, customers' sites are down.

 So these files are copied before the installer is run, and put back when it
 didn't end: at once, or by a unit of systemd when the server starts. The panel
 stays down. The next try of the installer, or undoing it, begins from there.

 In the backup directory:

  interim/        The files, by their paths
  interim.json    Path => what survey() says about it. It is there when the copy
                  is complete
  interrupted/    By the time: what was in the place of the files put back
  installer.json  restored is true when this has been done. See the step Installer

=cut

# The unit isn't in a directory of the backup, where it would be taken for a file
# of the installer
my $UNIT = 'serverplane_migration_interim.service';
my $UNIT_DIR = '/usr/local/lib/systemd/system';
my @UNIT_FILES = ( "$UNIT_DIR/multi-user.target.wants/$UNIT", "$UNIT_DIR/$UNIT" );

# Of the directories in /etc that are in the backup, those that no such service
# reads, or that say what the server is called and where it is
my $NOT = qr{^/etc/(?:imscp|apt|gai\.conf|hostname|hosts.*|mailname|netplan|network|resolvconf)\z}; # old name

my @FURTHER = (
    '/etc/serverplane/dovecot',
    '/etc/serverplane/mounts',
    '/var/cache/bind/serverplane',
    '/var/lib/apache2'
);

# Those that read what is put back, in the order to restart them
my @CUSTOMER_SERVICES = (
    qr/^(?:mariadb|mysql)\z/, qr/^php[\d.]+-fpm\z/, qr/^(?:bind9|named)\z/, qr/^(?:courier-.+|dovecot)\z/, qr/^postfix\z/,
    qr/^(?:proftpd|vsftpd)\z/, qr/^apache2\z/, qr/^nginx\z/, qr/^cron\z/
);
my @PANEL_SERVICES = map { $_->[1] } ServerPlane::InstalledNames::services();
# While the installer is being undone, these may be there again
my @OLD_SERVICES = map { $_->[0] } ServerPlane::InstalledNames::services();

=head1 CLASS METHODS

=over 4

=item customerServices( $context )

 Return list Names of those that were active before the migration, in the order
             to restart them

=cut

sub customerServices
{
    my ( undef, $context ) = @_;

    my $active = load( $context->backup( 'active.json' )) // [];
    map { my $pattern = $_; grep { $_ =~ $pattern } @{ $active } } @CUSTOMER_SERVICES;
}

=item keep( $context )

 Copy the files. Only when the installer hasn't changed them, or they have been
 put back

=cut

sub keep
{
    my ( undef, $context ) = @_;

    my $complete = $context->backup( 'interim.json' );
    remove( $_ ) for $complete, $context->backup( 'interim' );
    my %found;
    for my $path ( _paths( $context )) {
        my ( $from, $to ) = ( $context->path( $path ), $context->backup( "interim$path" ));
        makeDir( dirname( $to ));
        copy( $context, -l $from && -d $from ? "$from/." : $from, $to );
        $found{$path} = survey( $from );
    }
    $context->run( [ 'sync' ] );
    save( $complete, JSON::PP->new()->canonical()->encode( \%found ));
}

=item putBack( $context )

 Make the files what they were, and the program that of the backup, with
 customers' certificates

 Return bool False if there is no complete copy. Die on failure

=cut

sub putBack
{
    my ( undef, $context ) = @_;

    my $before = load( $context->backup( 'interim.json' )) or return !!0;
    ServerPlane::Migration::Restore::putProgram( $context );

    my %now = map { $_ => survey( $context->path( $_ )) } _paths( $context );
    my $kept = 'interrupted/' . POSIX::strftime( '%Y%m%dT%H%M%SZ', gmtime );
    my ( @back, @away );
    for my $top ( sort keys %{ { %{ $before }, %now } } ) {
        my ( $was, $is ) = map { $_->{$top} // {} } $before, \%now;
        for ( sort keys %{ { %{ $was }, %{ $is } } } ) {
            next if ( $was->{$_} // '' ) eq ( $is->{$_} // '' );
            ServerPlane::Migration::Restore::keep( $context, "$top$_", $kept );
            defined $was->{$_} ? push @back, [ "$top$_", $was->{$_}, !length ] : push @away, [ "$top$_", $is->{$_} ];
        }
    }
    ServerPlane::Migration::Restore::replace( $context, 'interim', \@back, \@away );
    !!1;
}

=item putBackAndRestart( $context )

 After the installer has failed, with the server running. What can't be stopped or
 started is no failure: it may be why the installer has failed.

 Return bool As putBack()

=cut

sub putBackAndRestart
{
    my ( $class, $context ) = @_;

    return !!0 unless -f $context->backup( 'interim.json' );
    # With the installer's list of mounts, and the program for it
    eval { ServerPlane::Migration::Services::stop( $context, @PANEL_SERVICES ) };
    $class->putBack( $context );
    ServerPlane::Migration::Services::reloadUnits( $context );
    ServerPlane::Migration::Step::SystemFiles->unmount( $context );
    $class->_restart( $context );
    !!1;
}

=item boot( $context )

 What the unit does, before any of these services is started

=cut

sub boot
{
    my ( $class, $context ) = @_;
    $context //= ServerPlane::Migration::Context->new();

    my $file = $context->backup( 'installer.json' );
    my $state = load( $file ) or return;
    return if $state->{'restored'} || $state->{'state'} eq 'done' && !$state->{'undoing'};
    $context->openBackup();
    return unless $context->lock( ServerPlane::Migration::Context::LOCK_FILE );

    $context->log( 'The server was started before the installer had ended' );
    my $after = $state->{'undoing'} ? load( $context->backup( 'after.json' )) : undef;
    my $was = $after && ServerPlane::Migration::Restore::look( $context );
    return unless $class->putBack( $context );
    if ( $after ) {
        # Undoing the installer must not take this for somebody else's changes
        my $is = ServerPlane::Migration::Restore::look( $context );
        for my $top ( keys %{ $is } ) {
            for ( keys %{ { %{ $is->{$top} }, %{ $was->{$top} // {} } } } ) {
                next if ( $was->{$top}->{$_} // '' ) eq ( $is->{$top}->{$_} // '' );
                defined $is->{$top}->{$_} ? $after->{$top}->{$_} = $is->{$top}->{$_} : delete $after->{$top}->{$_};
            }
        }
        save( $context->backup( 'after.json' ), JSON::PP->new()->canonical()->encode( $after ));
    }
    save( $file, JSON::PP->new()->canonical()->encode( { %{ $state }, restored => JSON::PP::true } ));

    ServerPlane::Migration::Services::reloadUnits( $context );
    # They wait until this unit has ended
    $class->_restart( $context, '--no-block' );
}

=item addUnit( $context ), removeUnit( $context )

 The unit doesn't need the checkout, which may be gone when the server starts: the
 backup directory has a copy of the engine's modules

=cut

sub addUnit
{
    my ( $class, $context ) = @_;

    _keepProgram( $context );
    my $program = substr $context->backup( 'program' ), length( $context->path( '/' )) - 1;
    my $before = join ' ', map { "$_.service" } $class->customerServices( $context ), @PANEL_SERVICES, @OLD_SERVICES,
        'serverplane_migration_mounts';
    my ( $link, $file ) = map { $context->path( $_ ) } @UNIT_FILES;
    makeDir( dirname( $link ));
    # Made for root only, above
    for ( $UNIT_DIR, "$UNIT_DIR/multi-user.target.wants", dirname( $UNIT_DIR )) {
        chmod 0755, $context->path( $_ ) or die( "Couldn't set the permissions of $_: $!\n" );
    }
    save( $file, <<"EOT_UNIT", 0644 );
# serverplane-migrate removes this file at the end.
[Unit]
Description=Customers' services after an interrupted move to ServerPlane
After=local-fs.target
Before=$before

[Service]
Type=oneshot
ExecStart=/usr/bin/perl -I$program/PerlLib -I$program/PerlVendor -MServerPlane::Migration::Interim -e ServerPlane::Migration::Interim->boot()

[Install]
WantedBy=multi-user.target
EOT_UNIT
    putLink( "../$UNIT", $link );
    ServerPlane::Migration::Services::reloadUnits( $context );
}

sub removeUnit
{
    my ( undef, $context ) = @_;

    return unless -d $context->path( dirname( $UNIT_FILES[0] ));
    ServerPlane::Migration::Services::forget( $context, $UNIT =~ s/\.service\z//r );
    remove( $context->path( $_ )) for @UNIT_FILES;
    # Unless there is something else in them
    rmdir $context->path( $_ ) for dirname( $UNIT_FILES[0] ), $UNIT_DIR, dirname( $UNIT_DIR );
    ServerPlane::Migration::Services::reloadUnits( $context );
}

=back

=head1 PRIVATE METHODS

=over 4

=item _restart( $context [, @options ] )

=cut

sub _restart
{
    my ( $class, $context, @options ) = @_;

    ServerPlane::Migration::Services::revive( $context, [ 'restart', @options ],
        ( grep { ServerPlane::Migration::Services::isInstalled( $context, $_ ) } 'serverplane_migration_mounts' ),
        $class->customerServices( $context )
    );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _keepProgram( $context )

=cut

sub _keepProgram
{
    my ( $context ) = @_;

    my $checkout = realpath( dirname( __FILE__ ) . '/../../../..' ) // die( "Couldn't find the checkout: $!\n" );
    makeDir( $context->backup( 'program' ));
    swap( $context, "$checkout/engine/$_", $context->backup( "program/$_" )) for qw/ PerlLib PerlVendor /;
}

=item _paths( $context )

 Return list What there is of the files, by absolute paths on the server

=cut

sub _paths
{
    my ( $context ) = @_;

    expand( $context, ( grep { m{^/etc/} && $_ !~ $NOT } ServerPlane::Migration->backupPaths()), @FURTHER );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
