#!/usr/bin/perl

# Tests for autoinstaller::Functions::getGitVersion(), which gives the version
# and build the installer records from the Git checkout it runs from, or from
# the VERSION file of a release's source archive.
#
# Run with: test/run.sh unit test/perl/unit/autoinstaller-Functions-getGitVersion.t

use strict;
use warnings;
use File::Copy qw/ copy /;
use File::Temp qw/ tempdir /;
use FindBin;
use Test::More;
use autoinstaller::Functions;

my $tmp = tempdir( 'serverplane-gitversion-XXXXXX', TMPDIR => 1, CLEANUP => 1 );

sub git
{
    system( 'git', '-C', $tmp, @_ ) == 0 or die "git @_ failed";
}

sub commit
{
    git( qw/ -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m /, @_ );
    my $sha = `git -C $tmp rev-parse --short HEAD`;
    chomp $sha;
    $sha;
}

is_deeply [ autoinstaller::Functions::getGitVersion( $tmp ) ], [], 'not a Git checkout';

git( qw/ init -q / );
commit( 'first' );
is_deeply [ autoinstaller::Functions::getGitVersion( $tmp ) ], [], 'no version tag';

my $sha = commit( 'tagged' );
git( qw/ tag 1.5.4 / );
is_deeply [ autoinstaller::Functions::getGitVersion( $tmp ) ], [ '1.5.4', $sha ], 'on a version tag';

git( qw{ tag archived/1.1.x } );
$sha = commit( 'after the tag' );
is_deeply [ autoinstaller::Functions::getGitVersion( $tmp ) ], [ '1.5.4', $sha ],
    'past a version tag: the nearest version tag, other tags ignored';

# What git archive makes of the checkout's own VERSION and .gitattributes, as
# for the source archives GitHub offers with a release

my $root = "$FindBin::Bin/../../..";

sub write_version
{
    my ( $dir, $content ) = @_;
    open my $fh, '>', "$dir/VERSION" or die "$dir/VERSION: $!";
    print { $fh } $content;
    close $fh or die "$dir/VERSION: $!";
}

sub archive
{
    my ( $ref ) = @_;
    my $dir = tempdir( 'serverplane-gitversion-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    system( "git -C $tmp archive $ref | tar -x -C $dir" ) == 0 or die "git archive $ref failed";
    $dir;
}

sub version_of
{
    [ autoinstaller::Functions::getGitVersion( $_[0] ) ];
}

for my $file ( qw/ VERSION .gitattributes / ) {
    copy( "$root/$file", "$tmp/$file" ) or die "$file: $!";
}
git( qw/ add VERSION .gitattributes / );

$sha = commit( 'untagged' );
is_deeply version_of( archive( 'HEAD' )), [], 'archive of an untagged commit';

git( qw/ tag 1.5.5-2018120800 / );
git( qw/ tag v1.5.5 / );
git( qw/ branch 1.5.6 / );
is_deeply version_of( archive( 'HEAD' )), [], 'archive of a commit without an X.Y.Z tag';

git( qw/ tag 1.5.9 / );
is_deeply version_of( archive( '1.5.9' )), [ '1.5.9', $sha ], 'archive of a version tag';

git( qw/ tag 1.5.10 / );
is_deeply version_of( archive( '1.5.9' )), [ '1.5.10', $sha ], 'archive of a commit with two version tags: the highest';

commit( 'after the tags' );
is_deeply version_of( archive( '1.5.10' )), [ '1.5.10', $sha ], 'archive of a version tag that is not the latest commit';
is_deeply version_of( archive( 'HEAD' )), [], 'archive of a commit past a version tag';

write_version( $tmp, "refs: tag: 9.9.9\ncommit: abcdef0\n" );
is version_of( $tmp )->[0], '1.5.10', 'a Git checkout uses Git, not the file';

my $dir = tempdir( 'serverplane-gitversion-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
copy( "$root/VERSION", "$dir/VERSION" ) or die "VERSION: $!";
is_deeply version_of( $dir ), [], 'the file as committed, not expanded';

write_version( $dir, "refs: HEAD -> main, tag: 1.6.9, origin/main\ncommit: abcdef0\n" );
is_deeply version_of( $dir ), [ '1.6.9', 'abcdef0' ], 'tag among other refs';

for (
    [ 'empty'               => '' ],
    [ 'no commit'           => "refs: tag: 1.6.9\n" ],
    [ 'empty commit'        => "refs: tag: 1.6.9\ncommit: \n" ],
    [ 'commit not a SHA'    => "refs: tag: 1.6.9\ncommit: HEAD\n" ],
    [ 'no refs'             => "commit: abcdef0\n" ],
    [ 'refs not expanded'   => "refs: \$Format:%D\$\ncommit: abcdef0\n" ],
    [ 'longer version'      => "refs: tag: 1.6.9.1\ncommit: abcdef0\n" ],
) {
    my ( $name, $content ) = @{ $_ };
    write_version( $dir, $content );
    is_deeply version_of( $dir ), [], "malformed file: $name";
}

done_testing();
