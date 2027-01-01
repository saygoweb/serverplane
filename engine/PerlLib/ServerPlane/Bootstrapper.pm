=head1 NAME

 ServerPlane::Bootstrapper - ServerPlane Bootstrapper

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

package ServerPlane::Bootstrapper;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Spec;
use ServerPlane::Boolean;
use ServerPlane::Debug;
use ServerPlane::EventManager;
use ServerPlane::Getopt;
use ServerPlane::LockFile;
use ServerPlane::Umask;
use POSIX 'tzset';
use parent 'Common::SingletonClass';

$SIG{'INT'} = 'IGNORE';

umask 022;

$ENV{'HOME'} = ( getpwuid $> )[7] or die(
    "Couldn't find running user homedir"
);

=head1 DESCRIPTION

 Bootstrap class for ServerPlane

=head1 PUBLIC METHODS

=over 4

=item boot( \%$options )

 Boot ServerPlane

 Param hashref \%options Bootstrap options
 Return ServerPlane::Bootstrapper

=cut

sub boot
{
    my ( $self, $options ) = @_;

    setDebug( 1 ); # Set debug mode for booting time

    my $mode = $options->{'mode'} || 'backend';
    debug( sprintf( 'Booting %s....', $mode ));

    $self->lock() unless $options->{'nolock'};
    $self->loadMainConfig( $options );

    # Set timezone unless we are in setup or uninstaller mode
    unless ( grep ( $mode eq $_, qw/ setup uninstaller / ) ) {
        $ENV{'TZ'} = $::serverplaneConfig{'TIMEZONE'} || 'UTC';
        tzset;
    }

    setDebug( ServerPlane::Getopt->debug || $::serverplaneConfig{'DEBUG'} || FALSE );

    unless ( $options->{'norequirements'} ) {
        require ServerPlane::Requirements;
        my $test = $mode eq 'setup' ? 'all' : 'user';
        ServerPlane::Requirements->new()->$test();
    }

    $self->_genKeys() unless $options->{'nokeys'};
    $self->_setDbSettings() unless $options->{'nodatabase'};

    ServerPlane::EventManager->getInstance()->trigger( 'onBoot', $mode ) == 0 or die(
        getMessageByType( 'error', { amount => 1, remove => TRUE } ) || 'Unknown error'
    );
    $self;
}

=item loadMainConfig( \%options )

 Load main configuration file using given options

 Param hashref \%options Options for ServerPlane::Config object
 Return int 0 on success, die on failure

=cut

sub loadMainConfig
{
    my ( undef, $options ) = @_;

    require ServerPlane::Config;
    untie %::serverplaneConfig;
    tie
        %::serverplaneConfig,
        'ServerPlane::Config',
        fileName    => ( $^O =~ /bsd$/ ? '/usr/local/etc/' : '/etc/' ) . 'serverplane/serverplane.conf',
        nocreate    => $options->{'nocreate'} // TRUE,
        nodeferring => $options->{'nodeferring'} // FALSE,
        nodie       => $options->{'nodie'} // FALSE,
        readonly    => $options->{'config_readonly'} // FALSE,
        temporary   => $options->{'config_temporary'} // FALSE;
}

=item lock( [ $lockFile = '/var/lock/serverplane.lock [, $nowait = FALSE ] ] )

 Lock a file

 Param bool $nowait OPTIONAL Whether or not to wait for lock (Default: FALSE)
 Return int 1 if lock file has been acquired, 0 if lock file has not been acquired (nowait case)
 die on failure

=cut

sub lock
{
    my ( $self, $lockFile, $nowait ) = @_;
    $lockFile = File::Spec->canonpath( $lockFile ||= '/var/lock/serverplane.lock' );

    return 1 if exists $self->{'locks'}->{$lockFile};

    my $lock = ServerPlane::LockFile->new(
        path => $lockFile, non_blocking => $nowait
    );
    my $ret = $lock->acquire();
    $self->{'locks'}->{$lockFile} = $lock if $ret;
    $ret;
}

=item unlock( [ $lockFile = '/var/lock/serverplane.lock' ] )

 Unlock file

 Param string $lockFile OPTIONAL Lock file path
 Return ServerPlane::Bootstrapper

=cut

sub unlock
{
    my ( $self, $lockFile ) = @_;
    $lockFile = File::Spec->canonpath( $lockFile ||= '/var/lock/serverplane.lock' );

    return $self unless exists $self->{'locks'}->{$lockFile};

    $self->{'locks'}->{$lockFile}->release();
    delete $self->{'locks'}->{$lockFile};
    $self;
}

=back

=head1 PRIVATE METHODS

=over 4

=item _genKeys( )

 Generates encryption key and vector

 Return undef

=cut

sub _genKeys
{
    my $keyFile = "$::serverplaneConfig{'CONF_DIR'}/serverplane-db-keys";
    our $db_pass_key = '{KEY}';
    our $db_pass_iv = '{IV}';

    require "$keyFile" if -f $keyFile;

    if ( $db_pass_key eq '{KEY}'
        || length( $db_pass_key ) != 32
        || $db_pass_iv eq '{IV}'
        || length( $db_pass_iv ) != 16
    ) {
        require ServerPlane::Crypt;
        require Data::Dumper;

        debug( 'Generating database keys...' );

        -d $::serverplaneConfig{'CONF_DIR'} or die( sprintf(
            "%s doesn't exist or is not a directory",
            $::serverplaneConfig{'CONF_DIR'}
        ));

        local $UMASK = 027; # serverplane-db-keys file must not be created world-readable

        open my $fh, '>', "$::serverplaneConfig{'CONF_DIR'}/serverplane-db-keys" or die(
            sprintf(
                "Couldn't open %s file for writing: %s",
                "$::serverplaneConfig{'CONF_DIR'}/serverplane-db-keys", $!
            )
        );

        print { $fh } Data::Dumper->Dump(
            [ ServerPlane::Crypt::randomStr( 32 ), ServerPlane::Crypt::randomStr( 16 ) ],
            [ qw/ db_pass_key db_pass_iv / ]
        );

        close $fh;
        delete $INC{$keyFile}; # Force reload of keyfile
        require "$keyFile";
    }

    $::serverplaneDBKey = $db_pass_key;
    undef $db_pass_key;
    $::serverplaneDBiv = $db_pass_iv;
    undef $db_pass_iv;
    undef;
}

=item _setDbSettings( )

 Set database connection settings

 Return int 0 on success, die on failure

=cut

sub _setDbSettings
{
    require ServerPlane::Database;
    require ServerPlane::Crypt;

    my $db = ServerPlane::Database->factory();
    $db->set( 'DATABASE_HOST', $::serverplaneConfig{'DATABASE_HOST'} );
    $db->set( 'DATABASE_PORT', $::serverplaneConfig{'DATABASE_PORT'} );
    $db->set( 'DATABASE_NAME', $::serverplaneConfig{'DATABASE_NAME'} );
    $db->set( 'DATABASE_USER', $::serverplaneConfig{'DATABASE_USER'} );
    $db->set(
        'DATABASE_PASSWORD',
        ServerPlane::Crypt::decryptRijndaelCBC(
            $::serverplaneDBKey,
            $::serverplaneDBiv,
            $::serverplaneConfig{'DATABASE_PASSWORD'}
        )
    );
    0;
}

=item END

 Process ending tasks (Release lock on files)

=cut

END {
    my $self = __PACKAGE__->getInstance();
    $self->{'locks'}->{$_}->release() for keys %{ $self->{'locks'} };
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
