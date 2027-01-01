#!/usr/bin/perl

# The old names of settings, in ServerPlane::Config, in preseed files and in the
# questions of the installer. The old names of variables are in old-names.t.

use strict;
use warnings;
use File::Temp;
use FindBin;
use Test::More;
use ServerPlane::Config;
use ServerPlane::Getopt;
use ServerPlane::InstalledNames;

my %SETTINGS = %{ ServerPlane::InstalledNames::settings() };

sub file
{
    my $file = File::Temp->new();
    print {$file} @_;
    close $file;
    $file;
}

sub slurp { open my $h, '<', $_[0] or die "$_[0]: $!"; local $/; <$h> }

for my $old ( sort keys %SETTINGS ) {
    my $new = $SETTINGS{$old};
    subtest "$old is $new" => sub {
        my $file = file( "# Comment\nFIRST = 1\n$new = one\nLAST = 2\n" );
        tie my %config, 'ServerPlane::Config', fileName => "$file";
        is( $config{$old}, 'one', 'read' );
        ok( exists $config{$old}, 'exists' );
        is_deeply( [ keys %config ], [ sort 'FIRST', 'LAST', $new ], 'not listed' );

        $config{$old} = 'two';
        is( $config{$new}, 'two', 'written, and read by its new name' );
        $config{$new} = 'three';
        is( $config{$old}, 'three', 'and the other way round' );
        untie %config;
        is( slurp( "$file" ), "# Comment\nFIRST = 1\n$new = three\nLAST = 2\n", 'the file has the new name' );

        $file = file( "FIRST = 1\n" );
        tie %config, 'ServerPlane::Config', fileName => "$file";
        ok( !exists $config{$old}, 'absent' );
        ok( !eval { my $value = $config{$old}; 1 }, 'reading it dies' );
        like( $@, qr/non-existing parameter/, '  as for any other' );
        $config{$old} = 'new';
        is( $config{$new}, 'new', 'added' );
        untie %config;
        is( slurp( "$file" ), "FIRST = 1\n$new = new\n", '  by its new name' );

        $file = file( "$old = one\nLAST = 2\n" );
        tie %config, 'ServerPlane::Config', fileName => "$file";
        is( $config{$new}, 'one', 'an old file is read as a new one' );
        is( $config{$old}, 'one', '  by the old name too' );
        is_deeply( [ keys %config ], [ sort 'LAST', $new ], '  and listed as one' );
        $config{$new} = 'two';
        untie %config;
        is( slurp( "$file" ), "$new = two\nLAST = 2\n", '  and is converted when it is written' );

        for ( "$old = old\n$new = new\n", "$new = new\n$old = old\n" ) {
            $file = file( $_ );
            tie %config, 'ServerPlane::Config', fileName => "$file";
            is( $config{$old}, 'new', 'in a file with both, the new one counts' );
            $config{$old} = 'changed';
            untie %config;
            like( slurp( "$file" ), qr/^$new = changed$/m, '  and is the one that is written' );
        }
    };
}

{
    my $file = file( "A = 1\n" );
    tie my %config, 'ServerPlane::Config', fileName => "$file", nodie => 1, readonly => 1, temporary => 1;
    is( $config{'IMSCP_USER'}, '', 'nodie' );
    $config{'IMSCP_USER'} = 'x';
    is( $config{'SERVERPLANE_USER'}, 'x', 'a temporary value' );
    untie %config;
    is( slurp( "$file" ), "A = 1\n", '  is not written' );
}

# The installer's questions
{
    no warnings 'once';
    my $preseed = file( <<'EOF' );
%::questions = ( BACKUP_IMSCP => 'no', IMSCP_USER => 'vmail', SERVERPLANE_USER => 'mine', BACKUP_DOMAINS => 'yes' );
1;
EOF
    ServerPlane::Getopt->preseed( "$preseed" );
    is_deeply(
        \%::questions, { BACKUP_SERVERPLANE => 'no', SERVERPLANE_USER => 'mine', BACKUP_DOMAINS => 'yes' },
        'a preseed file with the old names'
    );

    SKIP: {
        eval { require "$FindBin::Bin/../../../engine/setup/serverplane-setup-functions.pl"; 1 }
            or skip( "the setup functions don't load here: $@", 11 );

        is( ::setupGetQuestion( 'BACKUP_IMSCP' ), 'no', 'setupGetQuestion() by the old name' );
        is( ::setupGetQuestion( 'BACKUP_SERVERPLANE' ), 'no', '  and the new one' );
        is( ::setupGetQuestion( 'IMSCP_GROUP', 'default' ), 'default', '  and the default' );
        ::setupSetQuestion( 'BACKUP_IMSCP', 'yes' );
        is( ::setupGetQuestion( 'BACKUP_SERVERPLANE' ), 'yes', 'setupSetQuestion() by the old name' );
        $::questions{'IMSCP_GROUP'} = 'listener';
        is( ::setupGetQuestion( 'SERVERPLANE_GROUP' ), 'listener', 'a listener that fills in %::questions itself' );

        # What the dialogs have filled in
        ::setupSetQuestion( 'SERVERPLANE_HOMEDIR', '/var/local/x' );
        is( $::questions{'IMSCP_HOMEDIR'}, '/var/local/x', 'a listener that reads an answer in it' );
        is( ::setupGetQuestion( 'SERVERPLANE_USER' ), 'mine', 'an answer that is there by its new name' );
        $::questions{'IMSCP_USER'} = 'listener';
        is( ::setupGetQuestion( 'SERVERPLANE_USER' ), 'listener', '  and that a listener changes by its old one' );
        $::questions{'IMSCP_USER'} = '';
        is( ::setupGetQuestion( 'SERVERPLANE_USER', 'default' ), 'default', '  or empties' );
        my $conf = file( "SERVERPLANE_HOMEDIR = /var/local/x\nSERVERPLANE_GROUP = x\n" );
        tie %::serverplaneConfig, 'ServerPlane::Config', fileName => "$conf", nodeferring => 1;
        no warnings 'redefine';
        local *ServerPlane::Bootstrapper::loadMainConfig = sub { 0 };
        local *ServerPlane::EventManager::getInstance = sub { bless {}, 'Listener' };
        sub Listener::trigger
        {
            $::questions{'IMSCP_HOMEDIR'} = '/srv/home' if $_[1] eq 'beforeSetupSaveQuestions';
            0;
        }
        is( ::setupSaveQuestions(), 0, 'setupSaveQuestions()' );
        untie %::serverplaneConfig;
        is(
            slurp( "$conf" ), "SERVERPLANE_HOMEDIR = /srv/home\nSERVERPLANE_GROUP = listener\n",
            '  saves them by their new names'
        );
    }
}

done_testing();
