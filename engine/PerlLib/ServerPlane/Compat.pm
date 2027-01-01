=head1 NAME

 ServerPlane::Compat - Keeps the i-MSCP names of the engine working

=cut

package ServerPlane::Compat;

use strict;
use warnings;
use File::Basename 'dirname';
use File::Find 'find';

=head1 DESCRIPTION

 Makes iMSCP:: the same symbol table as ServerPlane::, and %::imscpConfig and
 %::imscpOldConfig the same hashes as the new ones, for plugins and listeners
 written for i-MSCP. iMSCP/X.pm, which each module has, loads this first.

 Kept until ServerPlane 2.0.0.

=head1 PRIVATE FUNCTIONS

=over 4

=item _join( $old, $new )

 Share every symbol of the package $old with the package $new

 Code compiled before this module was loaded may already refer to old names.
 It holds on to the old symbols, which replacing the symbol table would leave
 orphaned. Once shared, both see what is defined later.

 Param string $old Package, with its trailing ::
 Param string $new Package, with its trailing ::
 Return void

=cut

sub _join
{
    my ( $old, $new ) = @_;

    no strict 'refs';
    for my $name ( keys %{$old} ) {
        if ( $name =~ /::$/ ) {
            _join( $old . $name, $new . $name );
        } elsif ( exists ${$new}{$name} ) {
            *{$old . $name} = *{$new . $name};
        } else {
            *{$new . $name} = *{$old . $name};
        }
    }
}

=item _joinHash( $old, $new )

 Make $old another name of the global variable $new

 The globs are aliased, not only the hashes in them: `local` and the assignment
 of a reference put another hash in the glob, and both names must see it.
 Values that were set under the old name stay, unless the new name has them too.

 Param string $old Variable of main::, without its sigil
 Param string $new Variable of main::, without its sigil
 Return void

=cut

sub _joinHash
{
    my ( $old, $new ) = map { "main::$_" } @_;

    no strict 'refs';
    no warnings 'once';
    for my $key ( keys %{$old} ) {
        ${$new}{$key} = ${$old}{$key} unless exists ${$new}{$key};
    }
    *{$old} = *{$new};
}

=back

=cut

BEGIN {
    no strict 'refs';
    no warnings 'once';

    # Perl names a package for good when it is first mentioned. Mention each one
    # by its new name now, so that ref() gives the new name from then on.
    my $dir = dirname( __FILE__ );
    find( {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.pm$/;
            ( my $package = substr( $_, length( $dir ) + 1, -3 ) ) =~ s{/}{::}g;
            \%{"ServerPlane::${package}::"};
        }
    }, $dir );

    _join( 'main::iMSCP::', 'main::ServerPlane::' ) if exists $main::{'iMSCP::'};
    *{'main::iMSCP::'} = *{'main::ServerPlane::'};
    _joinHash( 'imscpConfig', 'serverplaneConfig' );
    _joinHash( 'imscpOldConfig', 'serverplaneOldConfig' );
}

1;
__END__
