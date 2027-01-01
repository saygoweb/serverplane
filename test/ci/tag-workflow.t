#!/usr/bin/perl

# The script of .github/workflows/tag.yml, which tags main and publishes the
# releases. Run as GitHub runs it (bash -e), in a clone of a throwaway
# repository and with a stub gh, so nothing leaves the temporary directory:
#
#   test/run.sh ci

use strict;
use warnings;
use FindBin;
use File::Temp qw/ tempdir /;
use Test::More;

my $workflow = do {
    local ( @ARGV, $/ ) = "$FindBin::Bin/../../.github/workflows/tag.yml";
    <>;
};

# The block under the only "run: |", less its indentation
my ( $indent, $script ) = $workflow =~ /^( +)run: \|\n((?:\1  .*\n|\n)+)/m or die 'no script in tag.yml';
$script =~ s/^$indent  //mg;

my $tmp = tempdir( 'serverplane-tag-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
my $cases = 0;

# Nothing from the caller's Git setup, hooks or environment
delete @ENV{ grep /^(?:GIT|GITHUB)_/, keys %ENV };
@ENV{qw/ HOME GIT_CONFIG_NOSYSTEM /} = ( $tmp, 1 );
$ENV{"GIT_${_}_NAME"} = 'test', $ENV{"GIT_${_}_EMAIL"} = 'test@example.com' for qw/ AUTHOR COMMITTER /;

sub write_file
{
    my ( $file, $content, $mode ) = @_;
    open my $fh, '>', $file or die "$file: $!";
    print { $fh } $content;
    close $fh or die "$file: $!";
    chmod $mode, $file if $mode;
}

sub read_file
{
    my ( $file ) = @_;
    open my $fh, '<', $file or return '';
    local $/;
    <$fh>;
}

mkdir "$tmp/bin" or die $!;
write_file( "$tmp/script", $script );
# RELEASES lists the releases that exist
write_file( "$tmp/bin/gh", <<'EOF', 0755 );
#!/bin/sh
case "$1 $2" in
    'release view') case " $RELEASES " in *" $3 "*) exit 0 ;; esac; exit 1 ;;
    'release create') shift 2; echo "$*" >> "$GH_LOG" ;;
    *) echo "unexpected: gh $*" >&2; exit 2 ;;
esac
EOF

# Runs the script on a history of commits, each given as its list of tags.
#   at        index of the commit that is checked out, default the last
#   tag       the tag that was pushed; without it, main was
#   later     a tag the origin gets on its last commit after the checkout
#   side      [ index, tag ]: a branch off that commit, whose one commit has the tag
#   releases  the releases that already exist
# Returns what was released, and the tags the origin gained as "tag@commit".
sub run_tag
{
    my ( $commits, %opt ) = @_;
    my $dir = "$tmp/" . ++$cases;
    my $git = "git -C $dir/seed";
    my $sh = sub { system( @_ ) == 0 or die "@_ failed" };

    $sh->( "git init -q --bare -b main $dir/origin && git init -q -b main $dir/seed" );
    my @sha;
    for my $tags ( @{ $commits } ) {
        $sh->( "$git commit -q --allow-empty -m " . @sha );
        chomp( my $sha = `$git rev-parse HEAD` );
        push @sha, $sha;
        $sh->( "$git tag $_" ) for @{ $tags };
    }
    if ( $opt{'side'} ) {
        my ( $from, $tag ) = @{ $opt{'side'} };
        $sh->( "$git checkout -q -b side $sha[$from] && $git commit -q --allow-empty -m side && $git tag $tag" );
    }
    $sh->( "$git push -q --tags $dir/origin main" );

    my $at = $opt{'at'} // $#sha;
    $sh->( "git clone -q $dir/origin $dir/work && git -C $dir/work checkout -q --detach $sha[$at]" );
    $sh->( "git -C $dir/origin tag $opt{'later'} main" ) if $opt{'later'};
    my %before = map { $_ => 1 } split /\n/, `git -C $dir/origin tag`;

    local $ENV{'PATH'} = "$tmp/bin:$ENV{'PATH'}";
    local @ENV{qw/ GH_LOG RELEASES GITHUB_STEP_SUMMARY GITHUB_SHA /} = (
        "$dir/gh.log", "@{ $opt{'releases'} || [] }", "$dir/summary", $sha[$at]
    );
    local @ENV{qw/ GITHUB_REF GITHUB_REF_TYPE GITHUB_REF_NAME /} = $opt{'tag'}
        ? ( "refs/tags/$opt{'tag'}", 'tag', $opt{'tag'} ) : ( 'refs/heads/main', 'branch', 'main' );
    my $rc = system( "cd $dir/work && bash -e $tmp/script > $dir/out 2>&1" );
    diag( read_file( "$dir/out" )) if $rc;

    my @gained;
    for my $tag ( grep !$before{$_}, split /\n/, `git -C $dir/origin tag` ) {
        chomp( my $sha = `git -C $dir/origin rev-parse $tag` );
        push @gained, $tag . '@' . ( grep $sha[$_] eq $sha, 0 .. $#sha )[0];
    }
    {
        status => $rc >> 8, tagged => "@gained",
        # version and --latest only; the other options are checked once below
        release => join( ' ', read_file( "$dir/gh.log" ) =~ /^(\S+).* (--latest\S*)$/mg ),
        log => read_file( "$dir/gh.log" ), out => scalar read_file( "$dir/out" )
    };
}

sub check
{
    my ( $name, $run, $tagged, $release ) = @_;
    is_deeply [ @{ $run }{qw/ status tagged release /} ], [ 0, $tagged, $release ], $name;
}

my $run = run_tag( [ [ '1.6.9' ], [ '1.6.10' ], [] ] );
check( 'merge to main', $run, '1.6.11@2', '1.6.11 --latest=true' );
like $run->{'log'}, qr/--verify-tag .*--generate-notes/, 'the release is made from the tag, with notes';

check( 'merge to main, no version tags yet', run_tag( [ [] ] ), '0.0.1@0', '0.0.1 --latest=true' );
check( 'merge to main, HEAD already tagged by hand',
    run_tag( [ [ '1.6.10' ], [ '1.7.0' ] ] ), '', '1.7.0 --latest=true' );
check( 'merge to main, HEAD tagged and released',
    run_tag( [ [ '1.6.10' ], [ '1.7.0' ] ], releases => [ '1.7.0' ] ), '', '' );
check( 'merge to main, HEAD has only an old-style tag',
    run_tag( [ [ '1.6.10' ], [ '1.6.10-2018120800' ] ] ), '1.6.11@1', '1.6.11 --latest=true' );

check( 're-run of an older version',
    run_tag( [ [ '1.6.9' ], [ '1.6.10' ], [] ], at => 0 ), '', '1.6.9 --latest=false' );
check( 're-run of an older version that has its release',
    run_tag( [ [ '1.6.9' ], [ '1.6.10' ] ], at => 0, releases => [ '1.6.9' ] ), '', '' );

$run = run_tag( [ [ '1.6.9' ], [], [ '1.6.10' ], [] ], at => 1 );
check( 're-run for an untagged commit that the highest version contains', $run, '', '' );
like $run->{'out'}, qr/is part of 1\.6\.10.*no tag and no release/, 'the log says why';
check( 'untagged commit, a later one tagged since the checkout',
    run_tag( [ [ '1.6.9' ], [], [] ], at => 1, later => '1.6.10' ), '', '' );
check( 'untagged commit that a higher version on another branch contains',
    run_tag( [ [ '1.6.9' ], [], [] ], at => 1, side => [ 1, '1.7.0' ] ), '', '' );
check( 'merge to main, highest version on another branch that lacks it',
    run_tag( [ [ '1.6.9' ], [] ], side => [ 0, '1.7.0' ] ), '1.7.1@1', '1.7.1 --latest=true' );

check( 'older version, a higher one tagged since the checkout',
    run_tag( [ [ '1.6.9' ], [] ], at => 0, later => '1.6.10' ), '', '1.6.9 --latest=false' );

check( 'highest version pushed by hand onto an old commit',
    run_tag( [ [ '1.6.9' ], [ '1.7.0' ], [ '1.6.10' ], [] ], at => 1, tag => '1.7.0' ), '', '1.7.0 --latest=true' );
check( 'lower version pushed by hand onto an old commit',
    run_tag( [ [ '1.5.9' ], [ '1.6.10' ] ], at => 0, tag => '1.5.9' ), '', '1.5.9 --latest=false' );
check( 'the pushed tag is released, not a higher one on the same commit',
    run_tag( [ [ '1.6.9', '1.6.10' ] ], tag => '1.6.9' ), '', '1.6.9 --latest=false' );
check( 'tag pushed by hand that has its release',
    run_tag( [ [ '1.6.9' ] ], tag => '1.6.9', releases => [ '1.6.9' ] ), '', '' );

check( "pushed tag $_ is not X.Y.Z", run_tag( [ [ $_ ], [] ], at => 0, tag => $_ ), '', '' )
    for qw/ 1.6.9-2018120800 v1.6.9 1.6.9.1 1.6 /;

like $workflow, qr/^    tags:\n      - '\[0-9\]\+\.\[0-9\]\+\.\[0-9\]\+'\n/m, 'triggered by pushed version tags';

my ( $concurrency ) = $workflow =~ /^concurrency:\n((?:  .*\n)+)/m;
like $concurrency, qr/^  queue: max$/m, 'waiting runs are all kept';
unlike $concurrency, qr/^  cancel-in-progress: *['"]?true/m, 'a running one is not cancelled';

done_testing();
