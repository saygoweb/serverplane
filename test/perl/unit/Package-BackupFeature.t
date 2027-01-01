#!/usr/bin/perl

# Tests for the setup dialogs of Package::BackupFeature. The dialog for customer
# backups, shown by --reconfigure, used to save 0 whatever the answer was: that
# turned the backups off, and the next unattended installation stopped on it.
#
# Run with: test/run.sh unit test/perl/unit/Package-BackupFeature.t

use strict;
use warnings;
use ServerPlane::Getopt;
use Package::BackupFeature;
use Test::More;

our %questions;
sub main::setupGetQuestion { length( $questions{$_[0]} // '' ) ? $questions{$_[0]} : $_[1] }
sub main::setupSetQuestion { $questions{$_[0]} = $_[1] }

{
    package FakeDialog;
    sub new { my ( $class, $answer ) = @_; bless { answer => $answer, asked => 0 }, $class }
    sub executeRetval { 0 }
    sub boolean
    {
        my ( $self ) = @_;
        $self->{'asked'}++;
        $self->{'answer'} // die( "Invalid configuration or unexpected error.\n" );
    }
}

my @warnings;
{
    no warnings 'redefine', 'once';
    *Package::BackupFeature::warning = sub { push @warnings, @_ };
}

# The saved value, the dialog's return value and how often it asked
sub dialog
{
    my ( $name, $saved, $answer, %run ) = @_;
    my ( $method, $key ) = @{ {
        customers => [ '_dialogForClientBackup', 'BACKUP_DOMAINS' ],
        panel     => [ '_dialogForCpBackup', 'BACKUP_SERVERPLANE' ]
    }->{$name} };
    @warnings = ();
    %questions = ( $key => $saved );
    ServerPlane::Getopt->noprompt( $run{'noprompt'} ? 1 : 0 );
    ServerPlane::Getopt->reconfigure( $run{'reconfigure'} ? 'backup' : 'none' );
    my $dialog = FakeDialog->new( $answer );
    my $rs = Package::BackupFeature->$method( $dialog );
    [ $questions{$key}, $rs, $dialog->{'asked'} ];
}

# boolean() returns 0 for yes, 1 for no and 30 for back
for my $name ( qw/ customers panel / ) {
    is_deeply dialog( $name, 'no', 0, reconfigure => 1 ), [ 'yes', 0, 1 ], "$name: the answer yes is saved";
    is_deeply dialog( $name, 'yes', 1, reconfigure => 1 ), [ 'no', 0, 1 ], "$name: the answer no is saved";
    is_deeply dialog( $name, 'no', 30, reconfigure => 1 ), [ 'no', 30, 1 ], "$name: back saves nothing";
    is_deeply dialog( $name, '', undef ), [ 'yes', 20, 0 ], "$name: a first installation takes yes, without asking";
    is_deeply dialog( $name, $_, undef, noprompt => 1 ), [ $_, 20, 0 ], "$name: a saved $_ is kept, without asking"
        for qw/ yes no /;
}

is_deeply dialog( 'customers', '0', 0 ), [ 'yes', 0, 1 ], 'a saved 0: an administrator is asked again';
is_deeply dialog( 'customers', '0', undef, noprompt => 1 ), [ 'no', 20, 0 ], 'and an unattended installation leaves backups off';
like "@warnings", qr/BACKUP_DOMAINS/, 'with a warning';
ok !eval { dialog( 'customers', 'maybe', undef, noprompt => 1 ); 1 }, 'any other value still stops it';

done_testing();
