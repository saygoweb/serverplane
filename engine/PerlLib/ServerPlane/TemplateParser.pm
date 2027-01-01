=head1 NAME

 ServerPlane::TemplateParser - ServerPlane Template parser

=cut

# i-MSCP - internet Multi Server Control Panel
# Copyright (C) 2010-2017 by internet Multi Server Control Panel
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

package ServerPlane::TemplateParser;

use strict;
use warnings;
use ServerPlane::Compat;
use ServerPlane::Debug;
use parent 'Exporter';

our @EXPORT = qw/ process getBloc replaceBloc /;

=head1 DESCRIPTION

 The template parser allow to parse pseudo-variables within ServerPlane template files. It can parse simple variables
 or variable tag pairs

 The name in the markers around an entry, such as `# serverplane [x] entry BEGIN`
 and `### START ServerPlane PROTECTION ###`, was another one before 1.7.0. Files,
 plugins and local listeners may have either. getBloc() and replaceBloc() take
 one for the other. What they write is what the caller passed.

=head1 PUBLIC METHODS

=over 4

=item process( \%data, $template )

 Replace placeholders in the given template

 Param hash \%data A hash of data where the keys are the pseudo-variable names and the values, the replacement values
 Param string ref $template The template content to be parsed
 Return string Parsed template content

=cut

sub process( $$ )
{
    my ($data, $template) = @_;

    return $template unless ref $data eq 'HASH';

    while ( my ($placeholder, $value) = each( %{$data} ) ) {
        next unless defined $value;
        $template =~ s/(?<!%)\Q{$placeholder}\E/$value/gim
    }

    $template;
}

=item getBloc( $beginTag, $endingTag, $template [, $includeTags = false ] )

 Get the first block matching the given begin and ending tags within the given template

 Param string $beginTag Bloc begin tag
 Param string $endingTag Bloc ending tag
 param string $template Template content
 Param bool $includeTags OPTIONAL Whether or not begin and ending tag should be included in result
 Return string Bloc content, including or not the begin and ending tags

=cut

sub getBloc( $$$;$ )
{
    my ($beginTag, $endingTag, $template, $includeTags) = @_;

    ( $beginTag, $endingTag ) = map { _tagToRegexp( $_ ) } $beginTag, $endingTag;
    ( $includeTags
        ? $template =~ /([\t ]*$beginTag.*?[\t ]*$endingTag)/s
        : $template =~ /[\t ]*$beginTag(.*?)[\t ]*$endingTag/s
    ) ? $1 : '';
}

=item replaceBloc( $beginTag, $endingTag, $repl, $template [, $preserveTags = false ] )

 Replace all blocs matching the given begin and ending tags within the given template
 
 Note that when passing Regexp for begin or ending tags and that you want preserve tags,
 you're responsible for adding capturing parentheses. A tag given as a string is written
 as it was given.

 Param string|Regexp $beginTag Bloc begin tag
 Param string|Regexp $endingTag Bloc ending tag
 Param string $repl Bloc replacement string
 param string $template Template content
 Param bool $preserveTags OPTIONAL Whether or not begin and ending tags must be preverved
 Return string Template content

=cut

sub replaceBloc( $$$$;$ )
{
    my ($beginTag, $endingTag, $repl, $template, $preserveTags) = @_;

    if ( $preserveTags ) {
        my ( $begin, $ending ) = map {
            ref $_ eq 'Regexp' ? _tagToRegexp( $_ ) : '(' . _tagToRegexp( $_ ) . ')'
        } $beginTag, $endingTag;
        return $template =~ s{[\t ]*$begin.*?[\t ]*$ending}{
            # The first two groups. The one around a string, which is the first
            # or the last of all, stands for the string as it was given.
            my @tags = ( $1, $2 );
            $tags[0] = $beginTag unless ref $beginTag eq 'Regexp';
            $tags[$#+ - 1] = $endingTag unless ref $endingTag eq 'Regexp';
            join '', $repl, map { $_ // '' } @tags[0, 1];
        }egrs;
    }

    ( $beginTag, $endingTag ) = map { _tagToRegexp( $_ ) } $beginTag, $endingTag;
    $template =~ s/[\t ]*$beginTag.*?[\t ]*$endingTag/$repl/grs;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _tagToRegexp( $tag )

 Get the regular expression for a tag, with any name that a marker can have

 Param string|Regexp $tag
 Return string|Regexp

=cut

sub _tagToRegexp
{
    my ($tag) = @_;

    my $regexp = ref $tag eq 'Regexp' ? "$tag" : quotemeta $tag;
    my $name = qr/(?:serverplane|imscp|i\\?-MSCP|ServerPlane)/; # old name
    my $any = '(?:serverplane|imscp|i-MSCP|ServerPlane)'; # old name

    # The backslashes that are optional are those of quotemeta
    my $found = $regexp =~ s/$name(?=\\? \\\[)/$any/g;
    $found += $regexp =~ s/((?:START|END)\\? )$name(?=\\? PROTECTION)/$1$any/g;

    # As it was, if it has no marker: it may have code in it
    $found || !ref $tag ? $regexp : $tag;
}

=back

=head1 AUTHOR

 Laurent Declercq <l.declercq@nuxwin.com>

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
