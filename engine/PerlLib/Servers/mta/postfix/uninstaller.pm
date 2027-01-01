=head1 NAME

 Servers::mta::postfix::uninstaller - ServerPlane Postfix MTA server uninstaller implementation

=cut

# i-MSCP - internet Multi Server Control Panel
# Copyright (C) 2010-2019 by internet Multi Server Control Panel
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

package Servers::mta::postfix::uninstaller;

use strict;
use warnings;
use ServerPlane::Boolean;
use ServerPlane::Debug qw/ debug error /;
use ServerPlane::Dir;
use ServerPlane::Execute 'execute';
use ServerPlane::File;
use ServerPlane::SystemUser;
use Servers::mta::postfix;
use parent 'Common::SingletonClass';

# Where the package has the configuration files that it starts from
our $DIST_CONF_DIR = '/usr/share/postfix';

=head1 DESCRIPTION

 ServerPlane Postfix MTA server uninstaller implementation.

=head1 PUBLIC METHODS

=over 4

=item uninstall( )

 Process uninstall tasks

 Return int 0 on success, other on failure

=cut

sub uninstall
{
    my ( $self ) = @_;

    my $rs = $self->_restoreConffiles();
    $rs ||= $self->_buildAliasesFile();
    $rs ||= $self->_removeUser();
    $rs ||= $self->_removeFiles();
}

=back

=head1 PRIVATE METHODS

=over 4

=item _init( )

 Initialize instance

 Return Servers::mta::postfix::uninstaller

=cut

sub _init
{
    my ( $self ) = @_;

    $self->{'mta'} = Servers::mta::postfix->getInstance();
    $self->{'config'} = $self->{'mta'}->{'config'};
    $self;
}

=item _restoreConffiles( )

 Restore configuration files

 Return int 0 on success, other on failure

=cut

sub _restoreConffiles
{
    my ( $self ) = @_;

    my $confDir = $self->{'config'}->{'POSTFIX_CONF_DIR'} || '/etc/postfix';
    return 0 unless -d $confDir;

    my $restored;
    for (
        [ 'main.cf.debian', 'main.cf' ],
        [ 'master.cf.dist', 'master.cf' ]
    ) {
        my ( $file, $target ) = ( "$DIST_CONF_DIR/$_->[0]", "$confDir/$_->[1]" );
        next unless -f $file;
        my $rs = ServerPlane::File->new(
            filename => $file
        )->copyFile(
            $target, { preserve => 'no' }
        );
        return $rs if $rs;
        $restored = TRUE if $_->[1] eq 'main.cf';
    }

    return 0 unless $restored;

    # What the postinst script of the package adds to its main.cf. Without it,
    # aliases are looked up in NIS too, which Postfix may not have been built
    # with.
    my $rs = execute(
        [
            'postconf', '-c', $confDir, '-e',
            "myhostname=$::serverplaneConfig{'SERVER_HOSTNAME'}",
            'alias_maps=hash:/etc/aliases',
            'alias_database=hash:/etc/aliases'
        ],
        \my $stdout,
        \my $stderr
    );
    debug( $stdout ) if length $stdout;
    error( $stderr || 'Unknown error' ) if $rs;
    $rs;
}

=item _buildAliasesFile( )

 Build /etc/aliases file
 
 Return int 0 on success, other on failure

=cut

sub _buildAliasesFile
{
    my $rs = execute( 'newaliases', \my $stdout, \my $stderr );
    debug( $stdout ) if $stdout;
    error( $stderr || 'Unknown error' ) if $rs;
    $rs;
}

=item _removeUser( )

 Remove user

 Return int 0 on success, other on failure

=cut

sub _removeUser
{
    ServerPlane::SystemUser->new(
        force => TRUE
    )->delSystemUser(
        $_[0]->{'config'}->{'MTA_MAILBOX_UID_NAME'}
    );
}

=item _removeFiles( )

 Remove files

 Return int 0 on success, other or die on failure

=cut

sub _removeFiles
{
    my ( $self ) = @_;

    local $@;
    eval {
        for my $dir (
            $self->{'config'}->{'MTA_VIRTUAL_CONF_DIR'},
            $self->{'config'}->{'MTA_VIRTUAL_MAIL_DIR'}
        ) {
            ServerPlane::Dir->new( dirname => $dir )->remove();
        }
    };
    if ( $@ ) {
        error( $@ );
        return 1;
    }

    # Maps that were changed earlier in this run, when the mail accounts were
    # deleted, would be rebuilt when the program ends: they are gone now.
    $self->{'mta'}->{'_postmap'} = {};

    return 0 unless -f $self->{'config'}->{'MAIL_LOG_CONVERT_PATH'};

    ServerPlane::File->new(
        filename => $self->{'config'}->{'MAIL_LOG_CONVERT_PATH'}
    )->delFile();
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

1;
__END__
