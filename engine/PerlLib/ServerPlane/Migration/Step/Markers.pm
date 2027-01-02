=head1 NAME

 ServerPlane::Migration::Step::Markers - Convert the comments that mark what the engine has written

=cut

# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

package ServerPlane::Migration::Step::Markers;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use Fcntl qw/ :mode O_NOFOLLOW O_NONBLOCK O_RDWR /;
use ServerPlane::Migration::Files qw/ copy expand isThere load makeDir remove rewrite save saved slurp /;
use ServerPlane::Migration::Names;

=head1 DESCRIPTION

 The engine finds its entries in files of the system and of customers by these
 comments. It knows the old ones too, so a file that can't be changed is no
 reason to stop. Files of cron also name the user who runs a job.

 Customers' .htaccess files are written in place, because the directory may be
 immutable, and with care: a customer can put anything there, such as a link.

=cut

my @FILES = (
    '/etc/bind/named.conf*',
    '/etc/cron.d/*',
    '/etc/crontab',
    '/etc/imscp/bind/working/*', # old name
    '/etc/network/interfaces',
    '/etc/network/interfaces.d/*'
);

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'Markers';
}

sub description
{
    "Convert the engine's marks in files of the system and of customers";
}

sub apply
{
    my ( undef, $context ) = @_;

    for ( _files( $context )) {
        rewrite( $context, $context->path( $_ ), ServerPlane::Migration::Names::isCrontab( $_ )
            ? \&ServerPlane::Migration::Names::convertCron : \&ServerPlane::Migration::Names::convertMarkers
        );
    }
    _eachArea( $context, sub {
        my ( $file, $copy ) = @_;
        _edit( $context, $file, $copy, \&ServerPlane::Migration::Names::convertMarkers );
    } );
}

sub undo
{
    my ( undef, $context ) = @_;

    for my $path ( _files( $context )) {
        my ( $file, $saved ) = ( $context->path( $path ), saved( $context, $path ));
        my $name = $path =~ m{/network/} ? 'i-MSCP' : undef; # old name
        rewrite( $context, $file, sub {
            ServerPlane::Migration::Names::isCrontab( $path )
                ? ServerPlane::Migration::Names::revertCron( $_[0] )
                : ServerPlane::Migration::Names::revertMarkers( $_[0], $name );
        } );

        # That's not enough for zone files, and the time was another
        copy( $context, $saved, $file )
            if -f $saved && ServerPlane::Migration::Names::convertMarkers( slurp( $saved ))
                eq ServerPlane::Migration::Names::convertMarkers( slurp( $file ));
    }
    _eachArea( $context, sub {
        my ( $file, $copy ) = @_;
        _edit( $context, $file, $copy, \&ServerPlane::Migration::Names::revertMarkers );
    } );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _files( $context )

=cut

sub _files
{
    my ( $context ) = @_;

    grep { -f $context->path( $_ ) } expand( $context, @FILES );
}

=item _eachArea( $context, \&code )

 Call it with the .htaccess file of each protected area, and the path for its
 copy in the backup. What it dies with is told, without the customer's name

=cut

sub _eachArea
{
    my ( $context, $code ) = @_;

    my $web = $context->config()->{'USER_WEB_DIR'} // die( "The configuration has no USER_WEB_DIR\n" );
    makeDir( $context->backup( 'htaccess' ));
    my @failed;
    for ( @{ $context->dbh()->selectall_arrayref(
        'SELECT htaccess.id, htaccess.path, domain.domain_name FROM htaccess'
            . ' JOIN domain ON domain.domain_id = htaccess.dmn_id ORDER BY htaccess.id'
    ) } ) {
        my ( $id, $path, $domain ) = @{ $_ };
        eval {
            my $home = realpath( $context->path( "$web/$domain" ));
            my $directory = defined $home ? realpath( "$home/$path" ) : undef;
            if ( defined $directory && -d $directory ) {
                index( "$directory/", "$home/" ) == 0 or die( "it isn't in the customer's directory\n" );
                $code->( "$directory/.htaccess", $context->backup( "htaccess/$id" ));
            }
            1;
        } or do {
            my $error = $@;
            die( "The .htaccess file of the protected area $id couldn't be written: $error->{'reason'}\n" ) if ref $error;
            ( my $reason = $error ) =~ s/\s+\z//;
            push @failed, " - $id: $reason";
        };
    }
    $context->say( join "\n",
        'The comments in the .htaccess files of these protected areas (id in the table htaccess) stay as they are. That does no harm:',
        @failed
    ) if @failed;
}

=item _edit( $context, $file, $copy, \&change )

 Change a customer's file in place. Die with a hash when it may be damaged now

 Param string $copy Where its content before the first change is kept

=cut

sub _edit
{
    my ( $context, $file, $copy, $change ) = @_;

    sysopen my $fh, $file, O_RDWR | O_NOFOLLOW | O_NONBLOCK or do {
        return if $!{'ENOENT'};
        die( "it can't be opened: $!\n" );
    };
    my @stat = stat $fh;
    S_ISREG( $stat[2] ) && $stat[3] == 1 or die( "it is a link, or no file\n" );
    # No directory above it was replaced by a link meanwhile
    ( readlink( '/proc/self/fd/' . fileno $fh ) // '' ) eq $file or die( "it is somewhere else\n" );

    # If an earlier try was killed while it was writing
    my $torn = "$copy.writing";
    my $old = -f $torn ? slurp( $torn ) : do { local $/; binmode $fh; <$fh> } // '';
    my $new = $change->( $old );
    my @times = @stat[8, 9];
    if ( my $first = load( "$copy.json" )) {
        # It has the content again that it had before the migration, or has never
        # had another
        @times = @{ $first->{'times'} } if grep { $first->{'content'} eq unpack 'H*', $_ } $old, $new;
    } else {
        save( "$copy.json", sprintf '{"times":[%d,%d],"content":"%s"}', @times, unpack 'H*', $old ) if $new ne $old;
    }
    return if $new eq $old && !-f $torn;

    save( $torn, $old );
    eval {
        ServerPlane::Migration::Files::overwrite( $fh, $file, $new );
        utime @times, $fh or die( "$!\n" );
        close $fh or die( "$!\n" );
    } or do {
        # Half of it may have been written. The next try begins with the copy
        # The path would tell who the customer is
        die( { reason => $@ =~ s/\Q$file\E/the file/gr =~ s/\s+\z//r } );
    };
    remove( $torn );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
