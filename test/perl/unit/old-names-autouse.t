#!/usr/bin/perl

# An engine module is recorded in %INC under both names once it is loaded, so
# that Class::Autouse, which looks there, neither replaces the AUTOLOAD of a
# loaded module nor keeps its own in one. Each case is a perl of its own,
# because %INC and the symbol table are what is tested.

use strict;
use warnings;
use FindBin;
use File::Find 'find';
use File::Path 'make_path';
use File::Temp 'tempdir';
use Test::More;

my $engine = "$FindBin::Bin/../../../engine";
my $extra = tempdir( CLEANUP => 1 );

# Run the code, and compare what it prints, warnings included
sub prints
{
    my ( $expected, $name, $code ) = @_;

    my $pid = open my $out, '-|';
    defined $pid or die "fork: $!";
    unless ( $pid ) {
        open STDERR, '>&', \*STDOUT or die $!;
        exec $^X, '-w', "-I$extra", "-I$engine/PerlLib", "-I$engine/PerlVendor", '-e', "use strict; $code"
            or die "exec: $!";
    }
    my $got = do { local $/; <$out> } // '';
    close $out;
    is( $got, $expected, $name );
}

my $autouse = 'use Class::Autouse qw/ :nostat iMSCP::Getopt iMSCP::Dialog::NonInteractive iMSCP::File /;';
my $engineLoads = 'use ServerPlane::Getopt; use ServerPlane::Dialog::NonInteractive; use ServerPlane::File;';
# Getopt and the dialog have an AUTOLOAD of their own; File has none, and
# Class::Autouse's must not stay there either.
my $works = <<'EOT';
    ServerPlane::Getopt->noprompt( 1 );
    print iMSCP::Getopt->noprompt(), "\n";
    iMSCP::Getopt->debug( 2 );
    print ServerPlane::Getopt->debug(), "\n";
    print iMSCP::Dialog::NonInteractive->hasGauge(), ServerPlane::Dialog::NonInteractive->note(), "\n";
    print ref( iMSCP::File->new( filename => 'x' )), "\n";
    print ServerPlane::File->can( 'AUTOLOAD' ) ? "hooked\n" : "clean\n";
    for my $name ( qw{ Getopt Dialog/NonInteractive File } ) {
        print "$name differs\n" if $INC{"iMSCP/$name.pm"} !~ m{/(?:iMSCP|ServerPlane)/$name\.pm$};
    }
EOT
my $fine = "1\n2\n00\nServerPlane::File\nclean\n";

prints( $fine, 'the engine loads a module, then a plugin autouses it', "$engineLoads $autouse $works" );
prints( $fine, 'the same in a real engine process, which has loaded much more',
    "use ServerPlane::Bootstrapper; $engineLoads $autouse $works" );
prints( $fine, 'a plugin autouses a module, then the engine loads it',
    "use ServerPlane::EventManager; $autouse $engineLoads $works" );
prints( $fine, 'the same before anything of the engine is loaded', "$autouse $engineLoads $works" );
prints( $fine, 'a plugin autouses a module that the engine never loads',
    "use ServerPlane::EventManager; $autouse $works" );
prints( $fine, 'the same before anything of the engine is loaded', "$autouse iMSCP::Getopt->verbose(); $works" );

( my $both = $autouse ) =~ s/(iMSCP)(::[\w:]+)/$1$2 ServerPlane$2/g;
prints( $fine, 'autoused under both names', "$both $works" );
for my $load ( 'require iMSCP::Getopt', 'iMSCP::Getopt->can( q{parse} )', 'Class::Autouse->load( q{iMSCP::Getopt} )' ) {
    prints( $fine, "  and loaded with $load", "use ServerPlane::EventManager; $both $load; $works" );
}

# What %INC says, and when
my $both_inc = 'sub inc { print join( " ", map { defined $INC{"$_/$_[0].pm"} ? 1 : 0 } qw/ ServerPlane iMSCP / ), "\n" }';
prints( "0 0\n1 1\n", 'a module loaded by its new name is recorded under both',
    "$both_inc inc( 'Mount' ); require ServerPlane::Mount; inc( 'Mount' );" );
prints( "0 0\n1 1\n", 'and one loaded by its old name',
    "$both_inc require ServerPlane::File; inc( 'Mount' ); require iMSCP::Mount; inc( 'Mount' );" );

# A module of our own, with the lines that each engine module has
make_path( map { "$extra/$_" } qw/ ServerPlane iMSCP / );
sub module
{
    my ( $name, $body ) = @_;

    open my $h, '>', "$extra/ServerPlane/$name.pm" or die $!;
    print {$h} "package ServerPlane::$name;\nuse ServerPlane::Compat;\n$body\nServerPlane::Compat::loaded( __PACKAGE__ );\n1;\n";
    close $h or die $!;
    open $h, '>', "$extra/iMSCP/$name.pm" or die $!;
    print {$h} "use ServerPlane::Compat 'ServerPlane::$name';\nrequire ServerPlane::$name;\n1;\n";
    close $h or die $!;
}
module( 'Counted', 'print "loading\n";' );
prints( "loading\n", 'loaded once, new name first', 'require ServerPlane::Counted; require iMSCP::Counted;' );
prints( "loading\n", 'loaded once, old name first', 'require iMSCP::Counted; require ServerPlane::Counted;' );
module( 'Dies', 'die "no\n";' );
module( 'Broken', '}' );
for my $name ( qw/ Dies Broken / ) {
    for my $by ( qw/ ServerPlane iMSCP / ) {
        prints( "0 0\nfailed\nfailed\n", "$name, loaded as $by, is not recorded",
            "$both_inc eval { require ${by}::$name }; inc( '$name' );"
                . join '', map { " print eval { require ${_}::$name } ? qq{loaded\\n} : qq{failed\\n};" } qw/ iMSCP ServerPlane / );
    }
}

# Every module does its part
my @modules;
find( { no_chdir => 1, wanted => sub {
    push @modules, $1 if m{/PerlLib/ServerPlane/(.+)\.pm$} && $1 ne 'Compat';
} }, "$engine/PerlLib/ServerPlane" );
cmp_ok( scalar @modules, '>', 50, 'found the modules' );
prints( '', 'each is recorded under its old name when loaded by its new one',
    'for ( qw{ ' . join( ' ', sort @modules ) . ' } ) {
        require "ServerPlane/$_.pm";
        print "$_\n" unless ( $INC{"iMSCP/$_.pm"} // "" ) eq $INC{"ServerPlane/$_.pm"};
    }' );

done_testing();
