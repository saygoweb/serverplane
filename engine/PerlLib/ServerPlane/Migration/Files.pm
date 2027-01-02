=head1 NAME

 ServerPlane::Migration::Files - What the steps of serverplane-migrate do with files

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

package ServerPlane::Migration::Files;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use Digest::SHA;
use Fcntl ':mode';
use File::Basename qw/ basename dirname /;
use File::Path qw/ make_path remove_tree /;
use JSON::PP ();
use POSIX ();
use ServerPlane::Ext2Attributes;
use ServerPlane::Syscall;
use parent 'Exporter';

our @EXPORT_OK = qw/
    copy exchange expand expandSaved isThere linkTo load makeDir move putBack putLink readLink remove rewrite save saved slurp survey swap tidy
/;

=head1 DESCRIPTION

 Each of these can be killed at any moment: a file is either as it was or as it
 should be, and what is left over is out of the way and goes when the same is
 done again. They take paths as Context::path() returns them.

=cut

# What a file is called until it is complete. cron, Apache, nginx, apt and
# systemd take no notice of files with such a name.
my $SUFFIX = '.serverplane-migrate';

=head1 PUBLIC FUNCTIONS

=over 4

=item isThere( $path )

 Return bool Whether there is anything at the path, such as a link to nowhere

=cut

sub isThere
{
    !!( -l $_[0] || -e _ );
}

=item slurp( $path )

 Return string The content of a file, in bytes. Die on failure

=cut

sub slurp
{
    my ( $path ) = @_;

    open my $fh, '<:raw', $path or die( "Couldn't read $path: $!\n" );
    local $/;
    my $content = <$fh> // '';
    $fh->error() and die( "Couldn't read $path: $!\n" );
    $content;
}

=item save( $path, $content [, $mode = 0600 ] )

 Create a file of root, or replace it. For what belongs to the migration itself;
 see rewrite() for the files of the server.

=cut

sub save
{
    my ( $path, $content, $mode ) = @_;

    my $new = $path . $SUFFIX;
    remove( $new );
    sysopen my $fh, $new, Fcntl::O_WRONLY | Fcntl::O_CREAT | Fcntl::O_EXCL, 0600
        or die( "Couldn't create $new: $!\n" );
    _write( $fh, $new, $content );
    chmod $mode // 0600, $new or die( "Couldn't set the permissions of $new: $!\n" );
    _rename( $new, $path );
}

=item load( $path )

 Return mixed What save() wrote with JSON, undef if there is no such file

=cut

sub load
{
    my ( $path ) = @_;

    -f $path ? JSON::PP->new()->decode( slurp( $path )) : undef;
}

=item rewrite( $context, $path, \&change [, keepTime => FALSE ] )

 Change the content of a file, and nothing else of it

 Param coderef \&change Gets the content, returns what it should be
 Return bool Whether it had to be changed. Die on failure

=cut

sub rewrite
{
    my ( $context, $path, $change, %options ) = @_;

    # Not the link, if an administrator has put one there
    $path = realpath( $path ) // die( "Couldn't read $path: $!\n" );
    my $old = slurp( $path );
    my $content = $change->( $old );
    my $new = $path . $SUFFIX;
    remove( $new );
    return !!0 if $content eq $old;

    my @stat = stat $path or die( "Couldn't read $path: $!\n" );
    # With its owner, permissions and ACL
    $context->run( [ 'cp', '--archive', '--no-target-directory', '--', $path, $new ] );
    sysopen my $fh, $new, Fcntl::O_WRONLY | Fcntl::O_TRUNC or die( "Couldn't open $new: $!\n" );
    _write( $fh, $new, $content );
    utime @stat[8, 9], $new or die( "Couldn't set the time of $new: $!\n" ) if $options{'keepTime'};
    _rename( $new, $path );
    !!1;
}

=item overwrite( $fh, $path, $content )

 Give an open file another content, in place. When this is killed, the file has
 some of both.

=cut

sub overwrite
{
    my ( $fh, $path, $content ) = @_;

    _removing( $path );
    sysseek $fh, 0, 0 or die( "Couldn't write to $path: $!\n" );
    _put( $fh, $path, $content );
    truncate $fh, length $content or die( "Couldn't write to $path: $!\n" );
    $fh->sync() or die( "Couldn't sync $path: $!\n" );
}

=item copy( $context, $from, $to )

 Copy a file, a link or a directory with all that belongs to it. A file or a link
 that is there is replaced. A directory must not be there.

=cut

sub copy
{
    my ( $context, $from, $to ) = @_;

    my $new = $to . $SUFFIX;
    remove( $new );
    $context->run( [ 'cp', '--archive', '--no-target-directory', '--', $from, $new ] );
    _rename( $new, $to );
}

=item move( $from, $to )

 Rename it, in place of a file or a link that is there

=cut

sub move
{
    my ( $from, $to ) = @_;

    remove( $to . $SUFFIX );
    _rename( $from, $to );
}

=item exchange( $one, $other )

 Exchange two names in one step, so that neither is missing at any time

 Return bool False if this filesystem can't do that. Die on failure

=cut

sub exchange
{
    my ( $one, $other ) = @_;

    return !!1 if _exchange( $one, $other );
    return !!0 if grep { $!{$_} } qw/ EINVAL ENOSYS ENOTSUP /;
    die( "Couldn't exchange $one and $other: $!\n" );
}

=item swap( $context, $from, $to )

 Put a copy of a directory in place of the one that is there, if any

=cut

sub swap
{
    my ( $context, $from, $to ) = @_;

    my ( $new, $old ) = ( $to . $SUFFIX, "$to$SUFFIX-old" );
    tidy( $to );
    $context->run( [ 'cp', '--archive', '--no-target-directory', '--', $from, $new ] );
    # On the disk, before the one that is there goes
    $context->run( [ 'sync' ] );
    return remove( $new ) if isThere( $to ) && exchange( $new, $to );
    _rename( $to, $old ) if isThere( $to );
    _rename( $new, $to );
    remove( $old );
}

=item tidy( $path )

 Remove what is left of a file or a directory that was being replaced

=cut

sub tidy
{
    my ( $path ) = @_;

    remove( $path . $_ ) for $SUFFIX, "$SUFFIX-old";
}

=item saved( $context, $path )

 Param string $path Absolute path on the server, by the names of version 1.6
 Return string Where the step Backup puts its copy

=cut

sub saved
{
    my ( $context, $path ) = @_;

    $context->backup( "files$path" );
}

=item putBack( $context, $path )

 Make it what it is in the backup, and remove it if it isn't there

 Param string $path As for saved()

=cut

sub putBack
{
    my ( $context, $path ) = @_;

    my ( $from, $to ) = ( saved( $context, $path ), $context->path( $path ));
    return remove( $to ) unless isThere( $from );
    if ( !-l $from && -d $from ) {
        my ( $was, $is ) = map { survey( $_ ) } $from, $to;
        return tidy( $to ) unless grep { ( $was->{$_} // '' ) ne ( $is->{$_} // '' ) } keys %{ { %{ $was }, %{ $is } } };
        remove( $to );
    }
    copy( $context, $from, $to );
}

=item putLink( $target, $path )

 Make a link, in place of the file or link that is there. At no time is there
 nothing.

=cut

sub putLink
{
    my ( $target, $path ) = @_;

    return if ( readLink( $path ) // '' ) eq $target;

    my $new = $path . $SUFFIX;
    remove( $new );
    symlink $target, $new or die( "Couldn't create the link $new: $!\n" );
    _rename( $new, $path );
}

=item readLink( $path )

 Return string|undef What the link names, undef if it isn't one

=cut

sub readLink
{
    -l $_[0] ? readlink $_[0] : undef;
}

=item linkTo( $path, $other )

 Return bool Whether $path is a link to $other, which is in the same directory

=cut

sub linkTo
{
    my ( $path, $other ) = @_;

    dirname( $path ) eq dirname( $other ) && ( readLink( $path ) // '' ) eq basename( $other );
}

=item remove( $path )

 Remove a file, a link or a whole directory, if it is there, and what was left
 when one was being written. Links in it aren't followed.

=cut

sub remove
{
    my ( $path ) = @_;

    remove( $path . $SUFFIX ) unless $path =~ /\Q$SUFFIX\E(?:-old)?\z/;
    return unless isThere( $path );
    _removing( $path );
    if ( !-l $path && -d $path ) {
        remove_tree( $path, { error => \my $errors } );
        return unless @{ $errors };
        my ( $file, $reason ) = %{ $errors->[0] };
        die( sprintf( "Couldn't remove %s: %s\n", length $file ? $file : $path, $reason ));
    }
    unlink $path or die( "Couldn't remove $path: $!\n" );
}

=item makeDir( $path )

 Make a directory and those above it, for root only

=cut

sub makeDir
{
    my ( $path ) = @_;

    make_path( $path, { mode => 0700, error => \my $errors } );
    die( "Couldn't create $path: " . join( ', ', map { values %{ $_ } } @{ $errors } ) . "\n" ) if @{ $errors };
}

=item expand( $context, @patterns ), expandSaved( $context, @patterns )

 Param list @patterns Absolute paths on the server, some with wildcards
 Return list Absolute paths on the server of what there is, or what there is in
             the backup, sorted

=cut

sub expand
{
    my ( $context, @patterns ) = @_;

    _expand( $context->path( '/' ), @patterns );
}

sub expandSaved
{
    my ( $context, @patterns ) = @_;

    _expand( saved( $context, '/' ), @patterns );
}

sub _expand
{
    my ( $top, @patterns ) = @_;

    my $root = length( $top ) - 1;
    my %found;
    for ( @patterns ) {
        ( my $pattern = substr( $top, 0, -1 ) . $_ ) =~ s/([\s\\{}\[\]~'"])/\\$1/g;
        $found{ substr $_, $root } = 1 for grep { isThere( $_ ) && !/\Q$SUFFIX\E(?:-old)?\z/ } glob $pattern;
    }
    sort keys %found;
}

=item survey( $top [, \&where ] )

 What is at a path and below it

 Param string $top Path
 Param coderef \&where OPTIONAL Gets a path below $top, without $top itself, and
                       returns the path to look at instead, or undef to leave
                       it out
 Return hashref Path below $top ('' for itself, or '/a/b') => what is there: its
                type, permissions, owner, group, attributes and content

=cut

sub survey
{
    my ( $top, $where ) = @_;

    my ( %found, @left );
    @left = ( [ '', $top ] );
    while ( my $item = shift @left ) {
        my ( $name, $path ) = @{ $item };
        my @stat = lstat $path or do {
            next if $!{'ENOENT'};
            die( "Couldn't read $path: $!\n" );
        };
        my $mode = $stat[2];
        my $owner = sprintf '%o %d %d', S_IMODE( $mode ), @stat[4, 5];

        # An administrator may have put a link in place of a directory
        if ( S_ISDIR( $mode ) || $name eq '' && -d $path ) {
            if ( S_ISLNK( $mode )) {
                @stat = stat $path or die( "Couldn't read $path: $!\n" );
                $owner = sprintf '%o %d %d', S_IMODE( $stat[2] ), @stat[4, 5];
            }
            $found{$name} = "directory $owner" . _attributes( $path );
            opendir my $dh, $path or die( "Couldn't read $path: $!\n" );
            for ( sort grep { !/^\.\.?\z/ && !/\Q$SUFFIX\E(?:-old)?\z/ } readdir $dh ) {
                my $child = $where ? $where->( "$name/$_" ) : "$path/$_";
                push @left, [ "$name/$_", $child ] if defined $child;
            }
        } elsif ( S_ISLNK( $mode )) {
            $found{$name} = sprintf 'link %d %d %s', @stat[4, 5], readlink $path;
        } elsif ( S_ISREG( $mode )) {
            my $sum = eval { Digest::SHA->new( 256 )->addfile( $path, 'b' )->hexdigest() }
                // die( "Couldn't read $path: $!\n" );
            $found{$name} = "file $owner" . _attributes( $path ) . " $sum";
        } else {
            # Sockets, pipes and devices
            $found{$name} = sprintf 'other %s %d', $owner, S_IFMT( $mode );
        }
    }
    \%found;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _write( $fh, $path, $content )

 Write all of it, and see that it is on the disk before the file gets its name

=cut

sub _write
{
    my ( $fh, $path, $content ) = @_;

    _put( $fh, $path, $content );
    $fh->sync() or die( "Couldn't sync $path: $!\n" );
    close $fh or die( "Couldn't close $path: $!\n" );
}

=item _put( $fh, $path, $content )

=cut

sub _put
{
    my ( $fh, $path, $content ) = @_;

    my $done = 0;
    while ( $done < length $content ) {
        my $written = syswrite( $fh, $content, length( $content ) - $done, $done )
            // die( "Couldn't write to $path: $!\n" );
        $done += $written;
    }
}

=item _rename( $from, $to )

=cut

sub _rename
{
    my ( $from, $to ) = @_;

    rename $from, $to or die( "Couldn't rename $from to $to: $!\n" );
}

=item _exchange( $one, $other )

 Return bool False on failure, with the reason in $!

=cut

sub _exchange
{
    my ( $one, $other ) = @_;

    my $number = eval { &ServerPlane::Syscall::SYS_renameat2 };
    unless ( $number ) {
        $! = POSIX::ENOSYS();
        return !!0;
    }
    # AT_FDCWD, and RENAME_EXCHANGE of linux/fs.h
    syscall( $number, -100, $one, -100, $other, 2 ) == 0;
}

=item _removing( $path )

 For the tests, which end a step before any of its changes

=cut

sub _removing
{
}

=item _attributes( $path )

 Return string What chattr(1) has set that forbids to change the file, '' if none

=cut

sub _attributes
{
    my ( $path ) = @_;

    my $flags;
    return '' if ServerPlane::Ext2Attributes::_getAttributes( $path, \$flags ) == -1;
    # FS_IMMUTABLE_FL and FS_APPEND_FL of linux/fs.h
    ( $flags & 0x10 ? ' immutable' : '' ) . ( $flags & 0x20 ? ' append-only' : '' );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
