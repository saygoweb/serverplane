=head1 NAME

 ServerPlane::Compat - Keeps the i-MSCP names of the engine working

=cut

package ServerPlane::Compat;

use strict;
use warnings;
use File::Basename 'dirname';
use File::Find 'find';

=head1 DESCRIPTION

 Makes iMSCP:: the same symbol table as ServerPlane::, and %::imscpConfig,
 %::imscpOldConfig, $::imscpDBKey and $::imscpDBiv the same variables as the new
 ones, for plugins and listeners written for i-MSCP. iMSCP/X.pm, which each
 module has, loads this first. Environment variables are shared too, but those
 are copies: see shareEnvironment().

 The installed names, such as paths and settings, are in InstalledNames.pm.

 Perl records a module in %INC under the name of the file it was asked for.
 Here that is one of two names, and code that looks in %INC for the other one
 has to find it too. Class::Autouse is such code: where the entry is missing it
 puts an AUTOLOAD in the package, which would replace that of a loaded module.
 So each module of the engine has two lines, which tools/rename-code-names.pl
 writes:

   use ServerPlane::Compat;                       before its first sub
   ServerPlane::Compat::loaded( __PACKAGE__ );    as its last statement

 The second is not reached when the module fails to load. A hook in @INC could
 not do this: it is not called for a directory that is put before it later, nor
 told whether a module did load.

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

=item _joinScalar( $old, $new )

 Make $old another name of the global variable $new

 A value that was set under the old name stays, unless the new name has one.

 Param string $old Variable of main::, without its sigil
 Param string $new Variable of main::, without its sigil
 Return void

=cut

sub _joinScalar
{
    my ( $old, $new ) = map { "main::$_" } @_;

    no strict 'refs';
    no warnings 'once';
    ${$new} //= ${$old};
    *{$old} = *{$new};
}

=item _files( $package )

 Param string $package New name of a module of the engine
 Return list Its keys in %INC: the old one and the new one. Empty for another
             package, such as main

=cut

sub _files
{
    my ( $name ) = $_[0] =~ /^ServerPlane::(.+)/ or return;
    $name =~ s{::}{/}g;
    ( "iMSCP/$name.pm", "ServerPlane/$name.pm" );
}

=back

=head1 PUBLIC FUNCTIONS

=over 4

=item import( [ $package ] )

 Called before a module of the engine is loaded, or when it starts to load

 If Class::Autouse is waiting to load it, under either name, end that: its
 entry in %INC stops the module from being loaded, and its AUTOLOAD would stay
 in the package. Class::Autouse does the same when it loads a module itself,
 but only for the name that it was given.

 Param string $package OPTIONAL New name of the module (default: the caller)
 Return void

=cut

sub import
{
    my $package = $_[1] // caller;

    for my $file ( _files( $package ) ) {
        delete $INC{$file} if ( $INC{$file} // '' ) eq 'Class::Autouse';
    }

    no strict 'refs';
    delete ${"${package}::"}{'AUTOLOAD'} if defined &{"${package}::AUTOLOAD"}
        && defined &Class::Autouse::_AUTOLOAD
        && \&{"${package}::AUTOLOAD"} == \&Class::Autouse::_AUTOLOAD;
}

=item loaded( $package )

 Record under its old name that a module of the engine is loaded

 Param string $package New name of the module
 Return void

=cut

sub loaded
{
    my ( $old, $new ) = _files( @_ );
    $INC{$old} //= $INC{$new};
}

=item shareEnvironment( )

 Give the environment variables that have an old and a new name both of them

 The engine reads the new ones, plugins and the scripts of external packages
 may read the old ones. Called when the engine is loaded, for what the caller
 of a script has set, and again by what sets one of them.

 Return void

=cut

sub shareEnvironment
{
    for ( qw/ CONF SETUP PKG_DEVELOPMENT DIALOG_FORCE_WHIPTAIL / ) {
        my ( $old, $new ) = ( "IMSCP_$_", "SERVERPLANE_$_" );
        $ENV{$new} = $ENV{$old} if !defined $ENV{$new} && defined $ENV{$old};
        $ENV{$old} = $ENV{$new} if defined $ENV{$new};
    }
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
    _joinScalar( 'imscpDBKey', 'serverplaneDBKey' );
    _joinScalar( 'imscpDBiv', 'serverplaneDBiv' );
    shareEnvironment();
}

1;
__END__
