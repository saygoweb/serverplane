#!/usr/bin/perl

# serverplane-migrate --check finds out whether the installer's packages can be
# downloaded: what the installer's code makes of the repositories and the
# server's choices, and a local repository whose index names files that it lost.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Packages.t

use strict;
use warnings;
use Cwd 'realpath';
use Digest::SHA;
use File::Temp;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Checks;
use ServerPlane::Migration::Packages;
use ServerPlaneTest::Migration qw/ server slurp spew /;
use Test::More;

my $CHECKOUT = realpath( "$FindBin::Bin/../../.." );
my ( $codename ) = map { /^VERSION_CODENAME=(\w+)/m } slurp( '/etc/os-release' );
plan skip_all => 'this needs the apt of a Debian with a list of packages'
    unless -x '/usr/bin/apt-get' && -x '/usr/bin/dpkg-deb' && -f "$CHECKOUT/autoinstaller/Packages/debian-$codename.xml";

# The commands are real here
{
    package RealContext;
    our @ISA = 'ServerPlane::Migration::Context';
    sub say {}
}

my $ALL = 'main contrib non-free';
my @CHOICES = (
    'FRONTEND_SERVER = nginx', 'FTPD_SERVER = vsftpd', 'HTTPD_SERVER = apache_php_fpm', 'MTA_SERVER = postfix',
    'NAMED_SERVER = bind', 'PHP_SERVER = php7.4', 'PO_SERVER = courier', 'SQL_SERVER = remote_server', 'KEEP_LOCAL_SQL_SERVER = no'
);

sub old
{
    my ( %files ) = @_;
    server( '/etc/imscp/imscp.conf' => join( "\n", @CHOICES, '' ), '/etc/imscp/listeners.d' => undef, %files );
}

subtest "what the installer's code says" => sub {
    my $s = old();
    my $dir = File::Temp->newdir();
    # All sections are there, so that nothing is looked up
    my $sury = "deb https://packages.sury.org/php/ $codename main";
    spew( "$dir/apt/sources.list", "$sury\n" );
    my $debian = "Types: deb\nURIs: http://deb.debian.org/debian\nSuites: $codename\nComponents: $ALL\n";
    spew( "$dir/apt/sources.list.d/debian.sources", $debian );
    mkdir "$dir/apt/preferences.d" or die $!;

    # The other process is this one. Its commands are only noted: the key of the
    # repository is not fetched
    my @commands;
    require autoinstaller::Adapter::DebianAdapter;
    no warnings qw/ once redefine /;
    # Without the owner, which takes root
    local *ServerPlane::Dir::make = sub { mkdir $_[0]->{'dirname'} or die $!; 0; };
    local *autoinstaller::Adapter::DebianAdapter::execute = sub {
        my ( $command, $stdout ) = @_;
        push @commands, ref $command ? "@{ $command }" : $command;
        ${ $stdout } = '' if ref $stdout;
        0;
    };
    local *ServerPlaneTest::Migration::run = sub {
        my ( undef, $command, %options ) = @_;
        is $options{'env'}->{'APT_CONFIG'}, "$dir/apt.conf", 'it gets the configuration for apt';
        ServerPlane::Migration::Packages::write( @{ $command }[-2, -1] );
    };

    my @packages = ServerPlane::Migration::Packages::needed( $s, $CHECKOUT, "$dir", APT_CONFIG => "$dir/apt.conf" );
    my %has = map { $_ => 1 } @packages;
    ok $has{$_}, "$_ is needed" for qw/ wget vsftpd courier-imap php7.4-cli /;
    ok !$has{$_}, "$_ is not" for qw/ dovecot-imapd proftpd-core mariadb-server /;
    is scalar( keys %has ), scalar @packages, 'each once';
    my $keyring = "$dir/apt/keyrings/serverplane-packages.sury.org.gpg";
    like slurp( "$dir/apt/sources.list" ), qr{^deb \[signed-by=\Q$keyring\E\] https://packages\.sury\.org/php/ $codename main$}m,
        'the repository is set up, with its key in this directory';
    is scalar( grep { /-o \Q$keyring\E / } @commands ), 1, 'where the key is written to';
    is scalar( grep { /apt-key/ } @commands ), 0, 'and not to the keys of the system';
    like slurp( "$dir/apt/preferences.d/serverplane" ), qr/^Pin: origin packages\.sury\.org$/m, 'and it is preferred';
    is slurp( "$dir/apt/sources.list.d/debian.sources" ), $debian, 'what is right stays';
};

subtest 'a repository that has lost a file' => sub {
    my $repository = File::Temp->newdir();
    chmod 0755, "$repository" or die $!;
    mkdir "$repository/pool" or die $!;
    my $index = '';
    for my $name ( qw/ sp-here sp-lost / ) {
        my $package = File::Temp->newdir();
        chmod 0755, "$package" or die $!;
        my $control = "Package: $name\nVersion: 1\nArchitecture: all\nMaintainer: x <x\@example.org>\nDescription: x\n";
        spew( "$package/DEBIAN/control", $control );
        my $file = "pool/${name}_1_all.deb";
        system( 'dpkg-deb', '--root-owner-group', '--build', "$package", "$repository/$file" ) == 0 or die 'dpkg-deb';
        my $sum = Digest::SHA->new( 256 )->addfile( "$repository/$file", 'b' )->hexdigest();
        $index .= "${control}Filename: $file\nSize: " . ( -s "$repository/$file" ) . "\nSHA256: $sum\n\n";
    }
    spew( "$repository/Packages", $index );
    unlink "$repository/pool/sp-lost_1_all.deb" or die $!;

    my $check = sub {
        my ( @needed ) = @_;
        my $s = old(
            '/etc/apt/sources.list' => "deb [trusted=yes] copy:$repository ./\n",
            '/etc/apt/sources.list.d' => undef, '/etc/apt/preferences.d/imscp' => "Package: *\nPin: origin x\nPin-Priority: 1\n"
        );
        bless $s, 'RealContext';
        my $checks = ServerPlane::Migration::Checks->new( $s, checkout => $CHECKOUT );
        @{ $checks }{qw/ problems warnings /} = ( [], [] );
        my $sources;
        no warnings 'redefine';
        local *ServerPlane::Migration::Packages::needed = sub {
            $sources = slurp( "$_[2]/apt/sources.list" );
            ok !-e "$_[2]/apt/preferences.d/imscp", 'the old preferences are left out';
            @needed;
        };
        # Without root, the system's own lists are for another test
        $checks->_apt()->{'updated'} = 1;
        $checks->_check( 'it', \&ServerPlane::Migration::Checks::_checkPackages );
        like $sources, qr/^deb \[trusted=yes\] copy:/, 'the repositories are those of the server';
        my $dir = "$checks->{'apt'}->{'dir'}";
        my $found = $checks->_result();
        ok !-e $dir, 'nothing is left';
        $found->{'problems'};
    };

    is_deeply $check->( 'sp-here' ), [], 'a package that is there';
    my $problems = $check->( 'sp-here', 'sp-lost' );
    is scalar @{ $problems }, 1, 'one that is not';
    like $problems->[0], qr{can't be downloaded from copy:\Q$repository\E: sp-lost \(1 package\)}, 'is named, with its repository';
    like $check->( 'sp-none' )->[0], qr/no repository has them: sp-none \(1 package\)/, 'one that is not even in the index';
    my ( $installed ) = grep { -f "/var/lib/dpkg/info/$_.list" } qw/ bash dpkg /;
    is_deeply $check->( $installed ), [], 'one that is installed needs no download';
};

done_testing;
