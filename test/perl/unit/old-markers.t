#!/usr/bin/perl

# The markers around an entry had another name before 1.7.0. Files, plugins and
# local listeners have either, and must find each other's entries.

use strict;
use warnings;
use FindBin;
use Test::More;
use ServerPlane::TemplateParser;

# [ style, begin, ending ], by name
my %MARKERS = (
    ( map {
        my $c = $_;
        ( "$c entry" => [ map { my $n = $_; [ "$c $n [x.tld] entry BEGIN\n", "$c $n [x.tld] entry ENDING\n" ] }
            qw/ serverplane imscp i-MSCP / ] )
    } '#', '//' ),
    protection => [ map { [ "### START $_ PROTECTION ###\n", "### END $_ PROTECTION ###\n" ] } qw/ ServerPlane i-MSCP / ]
);

for my $style ( sort keys %MARKERS ) {
    my @markers = @{ $MARKERS{$style} };
    for my $in ( @markers ) {
        for my $by ( @markers ) {
            my $label = $style . ': ' . join ' by ', map { /(serverplane|i-?mscp)/i } $in->[0], $by->[0];
            my $file = "before\n\t$in->[0]content\n\t$in->[1]after\n";

            is( getBloc( $by->[0], $by->[1], $file ), "content\n", "$label: getBloc()" );
            is( getBloc( $by->[0], $by->[1], $file, 1 ), "\t$in->[0]content\n\t$in->[1]", '  with its tags' );
            is( replaceBloc( $by->[0], $by->[1], '', $file ), "before\nafter\n", '  replaceBloc() removes it' );
            is(
                replaceBloc( $by->[0], $by->[1], "$by->[0]new\n$by->[1]", $file ),
                "before\n$by->[0]new\n$by->[1]after\n", '  and replaces it'
            );
            is(
                replaceBloc( $by->[0], $by->[1], "added\n", $file, 'preserveTags' ),
                "before\nadded\n$by->[0]$by->[1]after\n", "  and keeps the caller's tags"
            );

            my ( $begin, $ending ) = map { my $tag = $_; qr/(\Q$tag\E)/ } @{ $by };
            is( replaceBloc( $begin, $ending, '', $file ), "before\nafter\n", '  by regular expression' );
            is(
                replaceBloc( $begin, $ending, "added\n", $file, 1 ),
                "before\nadded\n$in->[0]$in->[1]after\n", "  which keeps the file's tags"
            );
        }
    }
}

# As the cron and network code write them
{
    my $file = "a\n\n# i-MSCP [192.0.2.1] entry BEGIN.\nx\n# i-MSCP [192.0.2.1] entry ENDING.\nb\n";
    is(
        replaceBloc(
            qr/(?:^\n)?# serverplane \[(?:.*\Q:1001\E|\Q192.0.2.1\E)\] entry BEGIN\.?\n/m,
            qr/# serverplane \[(?:.*\Q:1001\E|\Q192.0.2.1\E)\] entry ENDING\.?\n/,
            '', $file
        ), "a\nb\n", 'an address of Ifupdown.pm'
    );
    is(
        replaceBloc(
            qr/(:?^\n)?\Q# serverplane [Plugin:X] entry BEGIN\E\n/m, qr/\Q# serverplane [Plugin:X] entry ENDING\E\n/,
            '', $file =~ s/192\.0\.2\.1/Plugin:X/gr =~ s/ (BEGIN|ENDING)\./ $1/gr
        ), "a\nb\n", 'a task of cron.pm'
    );
}

# Only the name is free
{
    my $file = "# imscp [a] entry BEGIN\n1\n# imscp [a] entry ENDING\n# imscp [b] entry BEGIN\n2\n# imscp [b] entry ENDING\n";
    is( getBloc( "# serverplane [b] entry BEGIN\n", "# serverplane [b] entry ENDING\n", $file ), "2\n", 'the right entry' );
    is( getBloc( "# serverplane [c] entry BEGIN\n", "# serverplane [c] entry ENDING\n", $file ), '', 'no other entry' );
    is( getBloc( "// serverplane [b] entry BEGIN\n", "// serverplane [b] entry ENDING\n", $file ), '', 'no other comment' );
    is( getBloc( '# SECTION x BEGIN.', '# SECTION x END.', "# SECTION x BEGIN.1# SECTION x END." ), '1', 'another tag' );
    is( replaceBloc( "B\n", "E\n", 'a $1 \1 @x', "B\nE\n", 1 ), 'a $1 \1 @x' . "B\nE\n", 'a replacement is not interpolated' );
}

# With preserveTags, a replacement is followed by the first two groups that the
# tags have between them, a string being a group of its own. Before 1.7.0 the
# strings were in no way special; this is what it wrote then.
{
    my @begin = ( [ 'a string', "B1\n" ], [ 'no group', qr/B\d\n/ ], [ 'a group', qr/(B\d\n)/ ], [ 'two groups', qr/((B)\d\n)/ ] );
    my @ending = ( [ 'a string', "E1\n" ], [ 'no group', qr/E\d\n/ ], [ 'a group', qr/(E\d\n)/ ], [ 'two groups', qr/((E)\d\n)/ ] );
    my @expected = (
        [ "B1\nE1\n", "B1\n", "B1\nE1\n", "B1\nE1\n" ],
        [ "E1\n", '', "E1\n", "E1\nE" ],
        [ "B1\nE1\n", "B1\n", "B1\nE1\n", "B1\nE1\n" ],
        [ ( "B1\nB" ) x 4 ]
    );
    for my $b ( 0 .. $#begin ) {
        for my $e ( 0 .. $#ending ) {
            is(
                replaceBloc( $begin[$b]->[1], $ending[$e]->[1], "new\n", "x\nB1\nold\nE1\ny\n", 1 ),
                "x\nnew\n$expected[$b]->[$e]y\n", "tags kept: $begin[$b]->[0], $ending[$e]->[0]"
            );
        }
    }
}

# Two local listeners, unmodified. contrib/Listeners/Named/10_named_rrl.pl of
# 1.6, on the template that is shipped now:
for my $suite ( qw/ default bullseye bookworm trixie / ) {
    my $path = "$FindBin::Bin/../../../configs/debian/$suite/bind/named.conf.options";
    open my $h, '<', $path or die "$path: $!";
    my $template = do { local $/; <$h> };
    my $result = replaceBloc(
        "// imscp [{ENTRY_ID}] entry BEGIN\n",
        "// imscp [{ENTRY_ID}] entry ENDING\n",
        "        rate-limit {\n            responses-per-second 10;\n        };\n\n",
        $template, 'preserveTags'
    );
    like(
        $result, qr{^        rate-limit \{\n            responses-per-second 10;\n        \};\n\n// imscp \[\{ENTRY_ID\}\] entry BEGIN\n}m,
        "rate limiting in $suite"
    );
    is(
        replaceBloc( "// serverplane [{ENTRY_ID}] entry BEGIN\n", "// serverplane [{ENTRY_ID}] entry ENDING\n", "zone\n", $result, 1 )
            =~ s/^.*?(?=zone\n)//sr =~ s/ENDING\n.*/ENDING\n/sr,
        "zone\n// serverplane [{ENTRY_ID}] entry BEGIN\n// serverplane [{ENTRY_ID}] entry ENDING\n",
        '  and the engine still finds its place after it'
    );
}

# and one that adds an entry, and replaces it the next time
{
    my $listener = sub {
        my ( $file, $value ) = @_;
        my @tags = ( "# imscp [local] entry BEGIN\n", "# imscp [local] entry ENDING\n" );
        replaceBloc( $tags[0], $tags[1], '', $file ) . "$tags[0]$value\n$tags[1]";
    };
    my $once = $listener->( "main\n", 'one' );
    is( $once, "main\n# imscp [local] entry BEGIN\none\n# imscp [local] entry ENDING\n", 'a listener adds its entry' );
    is( $listener->( $once, 'two' ), $once =~ s/one/two/r, '  and replaces it' );
    is(
        $listener->( $once =~ s/imscp/serverplane/gr, 'two' ), $once =~ s/one/two/r,
        '  also after the migration has converted it'
    );
}

done_testing();
