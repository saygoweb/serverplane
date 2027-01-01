#!/usr/bin/perl

# Every file of the Web folder skeletons must be in the list of shipped files:
# an upgrade takes a file that is not for the admin's own, and keeps it.

use strict;
use warnings;
use Digest::SHA;
use FindBin;
use Test::More;

my $root = "$FindBin::Bin/../..";
my $skel = 'configs/debian/default/skel';

open my $fh, '<', "$root/autoinstaller/skel-checksums.txt" or die "skel-checksums.txt: $!";
my @lines = grep !/^#/, <$fh>;
close $fh;
is_deeply( [ grep !/^[0-9a-f]{64}  \S.*\n\z/, @lines ], [], 'the list is well formed' );
my %listed = map { $_ => 1 } @lines;

my @files = grep $_ ne "$skel/install.xml", split /\0/, qx{git -C "$root" ls-files -z $skel};
ok( !$? && @files, 'git lists the skeleton files' );

is_deeply(
    [ grep {
        my $line = Digest::SHA->new( 256 )->addfile( "$root/$_", 'b' )->hexdigest() . '  ' . s{^$skel/}{}r . "\n";
        !$listed{$line}
    } @files ],
    [],
    'every skeleton file is listed: see autoinstaller/skel-checksums.sh'
);

done_testing();
