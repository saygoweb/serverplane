#!/usr/bin/perl

# The kernel cuts the name of a process to 15 characters, and start-stop-daemon
# compares it with --name as a whole: a longer --name never matches, so the
# service would not be stopped or reloaded.

use strict;
use warnings;
use File::Basename 'basename';
use FindBin;
use Test::More;

for my $script ( glob "$FindBin::Bin/../../../configs/debian/default/sysvinit/serverplane_*" ) {
    open my $h, '<', $script or die "$script: $!";
    my @lines = <$h>;
    my $vars = join '', grep /^(?:NAME|COMM)=/, @lines;
    for my $line ( grep /start-stop-daemon.*--name/, @lines ) {
        my ( $arg ) = $line =~ /--name (\S+)/;
        my $name = `$vars printf %s $arg`;
        is( $name, substr( basename( $script ), 0, 15 ), basename( $script ) . ": --name $arg" );
    }
}

done_testing();
