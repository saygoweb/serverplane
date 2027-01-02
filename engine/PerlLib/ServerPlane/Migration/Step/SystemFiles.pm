=head1 NAME

 ServerPlane::Migration::Step::SystemFiles - Give the files of the system their new names, or remove them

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

package ServerPlane::Migration::Step::SystemFiles;

use strict;
use warnings;
use ServerPlane::Compat;
use ServerPlane::Migration::Files qw/ copy expand expandSaved isThere makeDir move putBack putLink readLink remove rewrite save /;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 The installer writes its own files and takes no notice of those of version 1.6.
 What the services of customers read is renamed, so that they start again when the
 server is restarted before the installer has run. What is the panel's goes.

 Without imscp_mountall (old name), customers' mounts would be missing then. Until the
 installer has brought the new service, a unit of our own runs the old program
 from the backup.

=cut

my $UNIT_DIR = '/etc/systemd/system';
my $INTERIM = 'serverplane_migration_mounts';
my $UNIT = "$INTERIM.service";
my @INTERIM = ( "$UNIT_DIR/multi-user.target.wants/$UNIT", "$UNIT_DIR/$UNIT" );

my $KEYRINGS = '/etc/apt/keyrings/imscp-*'; # old name
my @SOURCES = ( '/etc/apt/sources.list', '/etc/apt/sources.list.bkp', '/etc/apt/sources.list.d/*' );

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'SystemFiles';
}

sub description
{
    'Rename or remove the files of the system that have an old name';
}

sub apply
{
    my ( undef, $context ) = @_;

    _addInterim( $context );

    for ( ServerPlane::Migration::Names::renamed( $context )) {
        my ( $old, $new ) = map { $context->path( $_ ) } @{ $_ };
        move( $old, $new ) if isThere( $old );
    }

    # At any time one of the two links leads to a file
    for ( ServerPlane::Migration::Names::enabled()) {
        my ( $oldFile, $newFile, $oldLink, $newLink ) = map { $context->path( $_ ) } @{ $_ };
        copy( $context, $oldFile, $newFile ) if isThere( $oldFile );
        if ( defined( my $target = readLink( $oldLink ))) {
            putLink( $target =~ s{imscp(?=[^/]*\z)}{serverplane}r, $newLink ); # old name
        }
        remove( $_ ) for $oldLink, $oldFile;
    }

    my @keyrings = expand( $context, $KEYRINGS );
    copy( $context, map { $context->path( $_ ) } $_, _newKeyring( $_ )) for @keyrings;
    for ( expand( $context, @SOURCES )) {
        my $file = $context->path( $_ );
        rewrite( $context, $file, \&_newKeyring ) if -f $file;
    }
    remove( $context->path( $_ )) for @keyrings;

    remove( $context->path( $_ )) for expand( $context, ServerPlane::Migration::Names::removed());
    ServerPlane::Migration::Services::reloadUnits( $context );
}

sub undo
{
    my ( $class, $context ) = @_;

    # First everything by its old name, then nothing by the new one
    my @renamed = map { $_->[1] } ServerPlane::Migration::Names::renamed( $context );
    for ( ServerPlane::Migration::Names::enabled()) {
        my ( $oldFile, $newFile, $oldLink, $newLink ) = @{ $_ };
        putBack( $context, $_ ) for $oldFile, $oldLink;
        push @renamed, $newLink, $newFile;
    }
    my @keyrings = expandSaved( $context, $KEYRINGS );
    putBack( $context, $_ ) for expandSaved( $context, ServerPlane::Migration::Names::renamable()), @keyrings,
        expandSaved( $context, @SOURCES, ServerPlane::Migration::Names::removed(), ServerPlane::Migration::Names::replaced());
    putBack( $context, $_ ) for @renamed, map { _newKeyring( $_ ) } @keyrings;

    ServerPlane::Migration::Services::reloadUnits( $context );
    # It is when the server was restarted
    if ( ServerPlane::Migration::Services::isActive( $context, $INTERIM )) {
        $class->unmount( $context );
        ServerPlane::Migration::Services::revive( $context, 'restart', 'imscp_mountall' ); # old name
    }
    _removeInterim( $context );
}

=item finish( $context )

 Remove what was only needed until the installer has written its own files

=cut

sub finish
{
    my ( undef, $context ) = @_;

    remove( $context->path( $_ )) for expand( $context, ServerPlane::Migration::Names::replaced());
    _removeInterim( $context );
}

=item unmount( $context )

 Before one of the services for mounts is started: they don't look at what is
 mounted already, and then it is there twice

=cut

sub unmount
{
    my ( undef, $context ) = @_;

    $context->run( [ '/usr/bin/perl', _oldProgram( $context ), 'stop' ], status => \my $ignored );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _addInterim( $context )

=cut

sub _addInterim
{
    my ( $context ) = @_;

    my $program = _oldProgram( $context );
    my ( $link, $file ) = map { $context->path( $_ ) } @INTERIM;
    makeDir( $link =~ s{/[^/]*\z}{}r );
    save( $file, <<"EOT_UNIT", 0644 );
# serverplane-migrate removes this file at the end.
[Unit]
Description=Customers' mounts while the server is being moved to ServerPlane
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/perl $program start

[Install]
WantedBy=multi-user.target
EOT_UNIT
    putLink( $INTERIM[1], $link );
}

=item _removeInterim( $context )

 The mounts stay when it is stopped

=cut

sub _removeInterim
{
    my ( $context ) = @_;

    ServerPlane::Migration::Services::stop( $context, $INTERIM );
    ServerPlane::Migration::Services::forget( $context, $INTERIM );
    remove( $context->path( $_ )) for @INTERIM;
    ServerPlane::Migration::Services::reloadUnits( $context );
}

=item _oldProgram( $context )

 Return string Path on the server of the old program for mounts, in the backup

=cut

sub _oldProgram
{
    my ( $context ) = @_;

    my $program = ServerPlane::Migration::Files::saved(
        $context, ServerPlane::Migration::Names::OLD_ROOT . '/engine/tools/imscp-mountall' # old name
    );
    substr $program, length( $context->path( '/' )) - 1;
}

=item _newKeyring( $text )

 Return string A path, or the lines of a source, with the new name of a keyring

=cut

sub _newKeyring
{
    $_[0] =~ s{/etc/apt/keyrings/imscp-}{/etc/apt/keyrings/serverplane-}gr; # old name
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
