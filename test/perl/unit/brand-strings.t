#!/usr/bin/perl

# The installer, the engine and the daemon call the product ServerPlane. This
# reads their sources and fails on any old name a person could still be shown.
# POD, comments and the strings that code matches or searches for are skipped.

use strict;
use warnings;
use File::Find;
use File::Spec;
use FindBin;
use Test::More;

my $root = File::Spec->rel2abs( "$FindBin::Bin/../../.." );

my $oldName = qr/i-mscp|internet\s+multi\s+server/i;

# Old names that stay. Each is matched by code or credits the project
# ServerPlane is derived from.
my @kept = (
    qr/#.*\bold name\b/,                        # says so itself: read until 2.0.0
    qr/Based on i-MSCP/,
    qr/This server runs i-MSCP\./,               # what the installer refuses
    qr/'FTPD_BANNER' && \$value eq '/,           # the former default, to replace
    qr/Re-written by Laurent Declercq.* for i-MSCP project/ # authorship
);

sub slurp
{
    my ( $file ) = @_;

    open my $fh, '<', $file or die( "Couldn't open $file: $!" );
    local $/;
    <$fh>;
}

# The lines of a file that are neither POD nor comments, as [ number, text ]
sub visibleLines
{
    my ( $file ) = @_;

    my $content = slurp( $file );

    # Blank out XML comments, keeping the line numbers
    $content =~ s{(<!--.*?-->)}{ "\n" x ( $1 =~ tr/\n// ) }ges
        if $file =~ /\.xml$/;

    my $isPerl = $file =~ /\.(?:pm|pl)$/ || $content =~ /\A#![^\n]*perl/
        || $file =~ /vlogger$/;
    my $comment = $file =~ /\.(?:c|h|php)$/ ? qr{^\s*(?:\*|/\*|//)}
        : $file =~ /\.md$/ ? qr/(?!)/
        : $file =~ /(?:\.ini|named\.conf[^\/]*)$/ ? qr{^\s*(?:;|#|//)}
        : qr/^\s*#/;

    my ( @lines, $inPod );
    my $number = 0;
    for my $line ( split /\n/, $content ) {
        $number++;
        if ( $isPerl ) {
            $inPod = 1 if $line =~ /^=[a-z]/;
            if ( $inPod ) {
                $inPod = 0 if $line =~ /^=cut/;
                next;
            }
        }

        push @lines, [ $number, $line ] unless $line =~ $comment;
    }

    @lines;
}

my @files = "$root/serverplane-autoinstall";
find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless -f $_;
            return if m{/PerlVendor/|\.(?:patch|png|ico|gif|jpg)$|\.o$};
            # The customer default and error pages are covered by test/ci
            return if m{/skel/.*\.(?:html|css)$};
            push @files, $_;
        }
    },
    map { "$root/$_" } qw/ autoinstaller engine daemon configs /
);

my @found;
for my $file ( sort @files ) {
    for ( visibleLines( $file ) ) {
        my ( $number, $line ) = @{ $_ };
        next unless $line =~ $oldName;
        next if grep { $line =~ $_ } @kept;
        push @found, File::Spec->abs2rel( $file, $root ) . ":$number: $line";
    }
}

is( scalar @found, 0, 'no old product name is left for a person to see' )
    or diag( join "\n", @found );

# LSB headers are comments, but systemd shows them as the service description
for my $script ( glob "$root/configs/debian/default/sysvinit/serverplane_*" ) {
    unlike(
        join( "\n", grep { /^(?:# (?:Short-)?Description:|DESC=)/ } split /\n/, slurp( $script )),
        $oldName,
        File::Spec->abs2rel( $script, $root ) . ' describes itself without the old name'
    );
}

# The marks of what the engine writes, which it finds again by them
for my $server ( qw/ apache_fcgid apache_itk apache_php_fpm / ) {
    my $content = slurp( "$root/engine/PerlLib/Servers/httpd/$server.pm" );
    for ( qw/ START END / ) {
        like( $content, qr/### $_ ServerPlane PROTECTION ###/, "$server has the $_ protection tag" );
    }
}
my $ifupdown = slurp( "$root/engine/PerlLib/ServerPlane/Provider/Networking/Persistence/Ifupdown.pm" );
like( $ifupdown, qr/# serverplane \[.*\] entry BEGIN/, 'Ifupdown.pm has the BEGIN marker' );
like( $ifupdown, qr/# serverplane \[.*\] entry ENDING/, 'Ifupdown.pm has the ENDING marker' );
like(
    slurp( "$root/configs/debian/default/database/database.sql" ),
    qr/'PORT_SERVERPLANE_DAEMON', '9876;tcp;ServerPlane-Daemon;/,
    'the daemon port row has the new name'
);

# What replaces the old text
my $functions = slurp( "$root/autoinstaller/Functions.pm" );
like(
    $functions,
    qr/Based on i-MSCP, \x{c2}\x{a9} 2010-2020 Laurent Declercq/,
    'the installer welcome keeps the i-MSCP copyright'
);
unlike( $functions, qr/trademark/, 'the installer claims no artwork or trademark' );
like(
    slurp( "$root/autoinstaller/Adapter/DebianAdapter.pm" ),
    qr/'ServerPlane Installer', 'noreply\@serverplane\.invalid'/,
    'package changelog entries send no mail to i-MSCP'
);

done_testing();
