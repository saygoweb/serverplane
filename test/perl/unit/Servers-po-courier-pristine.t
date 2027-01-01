#!/usr/bin/perl

# The copy of Courier's packaged authmysqlrc, which has the markers that our own
# one has not, is found by the name it had before 1.7.0.

use strict;
use warnings;
use File::Temp;
use Test::More;
use Servers::po::courier::installer;

sub spew { open my $h, '>', $_[0] or die "$_[0]: $!"; print {$h} $_[1]; close $h; }
sub slurp { open my $h, '<', $_[0] or die "$_[0]: $!"; local $/; <$h> }

my $packaged = "##NAME: MYSQL_SERVER:0\nMYSQL_SERVER\t\tlocalhost\n";

for my $name ( 'imscp-pristine', 'serverplane-pristine' ) { # old name
    my $dir = File::Temp->newdir();
    spew( "$dir/authmysqlrc", "MYSQL_SERVER ours\n" );
    spew( "$dir/authmysqlrc.$name", $packaged );
    my $config = "MYSQL_SERVER db.example\n";
    is( Servers::po::courier::installer->_preserveAuthlibMarkers( \$config, "$dir/authmysqlrc" ), 0, $name );
    is( $config, "##NAME: MYSQL_SERVER:0\nMYSQL_SERVER\t\tdb.example\n", '  is merged into' );
    is( slurp( "$dir/authmysqlrc.serverplane-pristine" ), $packaged, '  and is there by the new name' );
}

done_testing();
