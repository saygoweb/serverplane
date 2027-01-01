#!/usr/bin/perl

# Composer package names. imscp/roundcube and imscp/rainloop keep theirs: they
# come from their own repositories, and Composer names every branch of a
# repository after its default branch, which existing releases depend on.

use strict;
use warnings;
use FindBin;
use JSON::PP 'decode_json';
use Test::More;

my $gui = "$FindBin::Bin/../../gui";

sub json { open my $h, '<', "$gui/$_[0]" or die "$_[0]: $!"; local $/; decode_json( <$h> ) }

my $root = json( 'composer.json' );
is( $root->{'name'}, 'serverplane/serverplane-frontend', 'the panel' );

for my $name ( qw/ composer-installers phpmyadmin monsta-ftp / ) {
    is( json( "composer-packages/$name/composer.json" )->{'name'}, "serverplane/$name", $name );
}

# What a server being upgraded still has in vendor/ has to be allowed to load,
# or Composer refuses to run at all.
ok( $root->{'config'}->{'allow-plugins'}->{"$_/composer-installers"}, "$_/composer-installers may run" )
    for qw/ serverplane imscp /;

# Roundcube and RainLoop require it by its old name
ok( json( 'composer-packages/composer-installers/composer.json' )->{'replace'}->{'imscp/composer-installers'},
    'composer-installers stands in for the old one' );

# Every installer class it names exists
my $src = "$gui/composer-packages/composer-installers/src";
open my $h, '<', "$src/Installer.php" or die "Installer.php: $!";
my @classes = do { local $/; <$h> =~ /=> '(\w+Installer)'/g };
cmp_ok( scalar @classes, '>=', 3, 'found the installer classes' );
ok( -s "$src/$_.php", "$_.php exists" ) for @classes;

my @locked = map { $_->{'name'} } @{ json( 'composer.lock' )->{'packages'} };
is_deeply( [ grep { m{^(?:imscp|serverplane)/} } @locked ], [ 'serverplane/composer-installers' ], 'composer.lock' );

done_testing();
