#!/usr/bin/perl

# Rename i-MSCP's code names to ServerPlane's. Run it after merging a branch
# that was written under the old names. A second run changes nothing.
#
#   tools/rename-code-names.pl            rename, write the iMSCP/*.pm stubs and
#                                         the modules' ServerPlane::Compat lines
#   tools/rename-code-names.pl --check    change nothing; list what would change
#                                         and exit 1 if there is anything
#
# A line that must keep an old name carries the words "old name" in a comment.

use strict;
use warnings;
use File::Basename qw/ dirname /;
use File::Path qw/ make_path /;
use FindBin;

chdir "$FindBin::Bin/.." or die "chdir: $!";
my $check = ( $ARGV[0] // '' ) eq '--check';
my $changes = 0;

# Files that are about the old names, or that are history
my $SKIP = qr{
    ^(?:docs|i18n|design|gui/patches|gui/vendor|\.serena)/
    | ^(?:CHANGELOG|AUTHORS|LICENSE)
    | ^tools/rename-(?:code|installed)-names\.pl$
    | ^test/perl/unit/(?:installed-names|leftovers|old-settings|old-markers)\.t$
    | ^engine/PerlLib/ServerPlane/Compat\.pm$
    | ^gui/src/Autoloader/BcAutoloader\.php$
    | ^gui/include/imscp-lib\.php$
    | ^docker/ci/migrate(?:-(?:compare|fixture)\.sh$|/)
    | old-names
    | \.(?:png|ico|gif|jpg|svg|woff2|ttf|sfd|phar|mo|po|pot)$
}x;

my @MOVES = (
    [ qr{^engine/PerlLib/iMSCP/}, 'engine/PerlLib/ServerPlane/' ],
    [ qr{^test/perl/lib/iMSCPTest(?=/|\.pm$)}, 'test/perl/lib/ServerPlaneTest' ],
    [ qr{^test/perl/unit/iMSCP(?=Test-|-)}, 'test/perl/unit/ServerPlane' ],
    [ qr{^test/perl/integration/iMSCP(?=Test-|-)}, 'test/perl/integration/ServerPlane' ],
    [ qr{^gui/include/imscp-lib\.php$}, 'gui/include/serverplane-lib.php' ],
    [ qr{^test/php/stubs/imscp-lib\.php$}, 'test/php/stubs/serverplane-lib.php' ],
    [ qr{^gui/themes/default/assets/js/imscp(?=(?:\.min)?\.js$)}, 'gui/themes/default/assets/js/serverplane' ]
);

sub slurp { open my $h, '<:raw', $_[0] or die "$_[0]: $!"; local $/; <$h> // '' }

sub spew
{
    my ( $file, $content ) = @_;
    make_path( dirname( $file ));
    open my $h, '>:raw', $file or die "$file: $!";
    print {$h} $content;
    close $h or die "$file: $!";
}

sub note { $changes++; print "$_[0]\n" }

sub files { split /\0/, `git ls-files -z --cached --others --exclude-standard` }

# The small files that stand in for a renamed one
sub is_stub { slurp( $_[0] ) =~ /^(?:<\?php\n)?(?:#|\/\/) Old name of / }

# 1. File names
for my $old ( files() ) {
    next unless -f $old;
    my $new = $old;
    $new =~ s/$_->[0]/$_->[1]/ for @MOVES;
    next if $new eq $old || -l $old || is_stub( $old ); # a link stands in for a renamed file too
    note( "move $old -> $new" );
    next if $check;
    die "$new exists already; merge $old into it by hand\n" if -e $new;
    make_path( dirname( $new ));
    system( 'git', 'mv', $old, $new ) == 0 or die "git mv $old failed";
}

# 2. Contents
for my $file ( files() ) {
    next if $file =~ $SKIP || -l $file || !-f $file;
    my $text = slurp( $file );
    next if $text =~ /\0/ || is_stub( $file );
    my $panel = $file =~ m{^(?:gui|test/php|docker|engine/setup)/|^test/panel-sweep\.sh$};

    my $new = join '', map {
        unless ( /old name/i || /"iMSCP\\\\Plugin\\\\"/ ) {
            # Perl packages and files, PHP namespaces
            s/\biMSCPTest\b/ServerPlaneTest/g;
            s/\biMSCP(?=::|\\)/ServerPlane/g;
            s{\biMSCP/(?=[A-Z]\w*(?:/\w+)*\.pm\b)}{ServerPlane/}g;
            s{\biMSCP(?=(?:Test)?-[\w-]+\.t\b)}{ServerPlane}g;
            s{PerlLib/iMSCP\b}{PerlLib/ServerPlane}g;
            s/\bnamespace iMSCP(?=[;\s])/namespace ServerPlane/g;
            # Configuration hashes
            s/::imscp((?:Old)?)Config\b/::serverplane${1}Config/g;
            if ( $panel ) {
                # not in gui/library/, where FrontEnd.pm creates the old name only
                s{(?<!library/)\bimscp-lib\.php\b}{serverplane-lib.php}g;
                s/'iMSCP_Application'/'ServerPlane_Application'/g;
                s/\bimscp_i18n\b/serverplane_i18n/g;
                # not in `$.imscp = $.serverplane`, which defines the old name
                s/(\$|\bjQuery|\bo)\.imscp\b(?!\s*=\s*(?:\$|o)\.serverplane)/$1.serverplane/g;
                s{/imscp(?=(?:\.min)?\.js\b)}{/serverplane}g;
            }
        }
        $_;
    } split /(?<=\n)/, $text;

    next if $new eq $text;
    note( "rename in $file" );
    spew( $file, $new ) unless $check;
}

# 3. The lines that record each module under its old name too, explained in
#    ServerPlane/Compat.pm. And a file for each old name: a plugin's own script
#    may load iMSCP/File.pm before anything of ours has run.
for my $file ( files() ) {
    my ( $module ) = $file =~ m{^engine/PerlLib/ServerPlane/(.+)\.pm$} or next;
    next if $module eq 'Compat' || !-f $file;
    ( my $package = "ServerPlane::$module" ) =~ s{/}{::}g;

    my $text = my $new = slurp( $file );
    $new =~ /^use ServerPlane::Compat;$/m
        or $new =~ s/^(package [^\n]*\n.*?^use warnings;\n)/$1use ServerPlane::Compat;\n/ms
        or die "$file: no `use warnings;` after the package to put `use ServerPlane::Compat;` after\n";
    $new =~ /^ServerPlane::Compat::loaded\( __PACKAGE__ \);\n1;$/m
        or $new =~ s/^1;\n(?=__END__\n|\s*\z)/ServerPlane::Compat::loaded( __PACKAGE__ );\n1;\n/m
        or die "$file: no `1;` at the end\n";
    if ( $new ne $text ) {
        note( "load lines in $file" );
        spew( $file, $new ) unless $check;
    }

    my $stub = <<"EOT";
# Old name of $package, kept until ServerPlane 2.0.0.
# Written by tools/rename-code-names.pl.
use ServerPlane::Compat '$package';
require $package;
1;
EOT
    my $old = "engine/PerlLib/iMSCP/$module.pm";
    next if -f $old && slurp( $old ) eq $stub;
    note( "stub $old" );
    spew( $old, $stub ) unless $check;
}

exit( $check && $changes ? 1 : 0 );
