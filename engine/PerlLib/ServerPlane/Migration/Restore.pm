=head1 NAME

 ServerPlane::Migration::Restore - Put back the files of the backup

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

package ServerPlane::Migration::Restore;

use strict;
use warnings;
use ServerPlane::Compat;
use File::Basename 'dirname';
use File::Find 'find';
use ServerPlane::Migration;
use ServerPlane::Migration::Files qw/ copy expand isThere load makeDir remove saved survey swap tidy /;
use ServerPlane::Migration::Names;

=head1 DESCRIPTION

 For each file there are up to three states: in the backup, after the installer,
 and now. What differs from the backup goes back, with two exceptions:

 - A file that the installer left as it was, and that somebody has changed since,
   stays: an administrator, or a certificate's renewal.
 - Of a file that both have changed there is a copy in replaced/, by its path.

 When the installer was killed, nobody knows what it did and what somebody else
 did. Then everything goes back, and replaced/ has all that was in /etc and in
 the panel's data.

 The names are those of version 1.6, whether or not the directories have been
 renamed by now.

=cut

# Replaced as a whole. Nobody but the installer changes anything there, except for
# the panel's data
my @PROGRAM = map { ServerPlane::Migration::Names::OLD_ROOT . "/$_" } qw/ daemon engine gui /;
my $DATA = qr{^\Q${\ServerPlane::Migration::Names::OLD_ROOT}\E/gui/data/(?!(?:cache|logs|sessions|tmp)(?:/|\z))};

=head1 PUBLIC FUNCTIONS

=over 4

=item look( $context )

 Return hashref Path of the backup => what survey() says about it now

=cut

sub look
{
    my ( $context ) = @_;

    my %now;
    for my $top ( _tops( $context )) {
        my $path = ServerPlane::Migration::Names::found( $context, $top ) // next;
        $now{$top} = survey( $path, sub { ServerPlane::Migration::Names::found( $context, "$top$_[0]" ) } );
    }
    \%now;
}

=item restore( $context, \%after )

 Param hashref|undef \%after What look() returned when the installer had ended,
                             undef if that isn't known
 Return hashref kept, replaced => arrayref of paths that somebody else has
                changed. Die on failure

=cut

sub restore
{
    my ( $context, $after ) = @_;

    my $before = load( $context->backup( 'before.json' )) or die( "The backup is not complete\n" );
    my $now = look( $context );
    my %program = map { $_ => 1 } @PROGRAM;
    my ( @back, @away, @kept, @replaced );
    for my $top ( sort keys %{ { %{ $before }, %{ $now } } } ) {
        my ( $was, $is, $then ) = map { $_->{$top} // {} } $before, $now, $after // {};
        my @differ = grep { ( $was->{$_} // '' ) ne ( $is->{$_} // '' ) } sort keys %{ { %{ $was }, %{ $is } } };
        if ( $program{$top} ) {
            # Before the directory goes, and back into it from there: this may be
            # killed in between
            for ( grep { "$top$_" =~ $DATA && ( $is->{$_} // 'directory' ) !~ /^directory/ } @differ ) {
                next if $after && $is->{$_} eq ( $then->{$_} // '' );
                my $isKept = $after && ( $then->{$_} // '' ) eq ( $was->{$_} // '' );
                push @replaced, "$top$_" if $after && !$isKept;
                keep( $context, "$top$_", $isKept ? 'data' : 'replaced' );
            }
            @differ ? putProgram( $context, $top ) : tidy( $context->path( $top ));
            push @kept, _putData( $context, $top );
            next;
        }

        for ( @differ ) {
            my ( $path, $installed ) = ( "$top$_", $then->{$_} // '' );
            if ( $after && $installed ne ( $is->{$_} // '' )) {
                if ( $installed eq ( $was->{$_} // '' )) {
                    push @kept, $path;
                    next;
                }
                push @replaced, $path;
                keep( $context, $path, 'replaced' );
            } elsif ( !$after && $path =~ m{^/(?:etc|var/spool)/} ) {
                keep( $context, $path, 'replaced' );
            }
            defined $was->{$_} ? push @back, [ $path, $was->{$_}, !length ] : push @away, [ $path, $is->{$_} ];
        }
    }

    replace( $context, 'files', \@back, \@away );
    { kept => \@kept, replaced => \@replaced };
}

=item replace( $context, $copies, \@back, \@away )

 Param string $copies Directory with copies of files by their paths, in the
                      backup directory
 Param arrayref \@back [ $path, $was, $isTop ] of what to put back: what survey()
                       said about it, and whether it is a path of the backup
                       itself. A directory comes before what is in it
 Param arrayref \@away [ $path, $is ] of what to remove

=cut

sub replace
{
    my ( $context, $copies, $back, $away ) = @_;

    # Both at once is no harm for a service, neither is
    _putBack( $context, $copies, @{ $_ } ) for @{ $back };
    for ( reverse @{ $away } ) {
        my ( $path, $is ) = @{ $_ };
        my $file = $context->path( $path );
        if ( $is =~ /^directory/ ) {
            # It may have what somebody else has put there
            rmdir $file or $!{'ENOTEMPTY'} || $!{'ENOENT'} || $!{'EEXIST'} or die( "Couldn't remove $file: $!\n" );
        } else {
            remove( $file );
        }
    }
}

=item keep( $context, $path, $where )

 Copy a file to this directory in the backup directory. What an earlier try has
 put there isn't replaced

=cut

sub keep
{
    my ( $context, $path, $where ) = @_;

    my ( $from, $to ) = ( $context->path( $path ), $context->backup( "$where$path" ));
    return if isThere( $to ) || !isThere( $from ) || !-l $from && !-f $from;
    makeDir( dirname( $to ));
    copy( $context, $from, $to );
}

=item putProgram( $context [, @directories ] )

 Put the old program back, with the panel's persistent data and its plugins

=cut

sub putProgram
{
    my ( $context, @directories ) = @_;

    for ( @directories ? @directories : @PROGRAM ) {
        my ( $from, $to ) = ( saved( $context, $_ ), $context->path( $_ ));
        isThere( $from ) ? swap( $context, $from, $to ) : remove( $to );
    }
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _tops( $context )

 Return list The paths of the backup, and those that are new

=cut

sub _tops
{
    my ( $context ) = @_;

    my $before = load( $context->backup( 'before.json' )) or die( "The backup is not complete\n" );
    my %tops = map { $_ => 1 } keys %{ $before }, expand( $context, ServerPlane::Migration->backupPaths());
    sort keys %tops;
}

=item _putData( $context, $top )

 Put back what keep() has kept of the panel's data. A directory that is new gets
 the owner and the permissions of the one that it is in

 Return list Paths of the files

=cut

sub _putData
{
    my ( $context, $top ) = @_;

    my $from = $context->backup( 'data' );
    return unless -d "$from$top";
    my @files;
    find( { no_chdir => 1, wanted => sub { push @files, substr $_, length $from if -l $_ || !-d _ } }, "$from$top" );
    for my $file ( sort @files ) {
        my $dir = dirname( $file );
        my @missing;
        for ( ; !-d $context->path( $dir ); $dir = dirname( $dir )) {
            unshift @missing, $context->path( $dir );
        }
        my @stat = stat $context->path( $dir );
        for ( @missing ) {
            mkdir $_, 0700 or die( "Couldn't create $_: $!\n" );
            chown @stat[4, 5], $_ or die( "Couldn't set the owner of $_: $!\n" );
            chmod $stat[2] & 07777, $_ or die( "Couldn't set the permissions of $_: $!\n" );
        }
        copy( $context, "$from$file", $context->path( $file ));
    }
    sort @files;
}

=item _putBack( $context, $copies, $path, $was, $isTop )

 Param bool $isTop In place of such a directory, a link is the administrator's

=cut

sub _putBack
{
    my ( $context, $copies, $path, $was, $isTop ) = @_;

    my ( $from, $to ) = ( $context->backup( "$copies$path" ), $context->path( $path ));
    if ( my ( $mode, $uid, $gid ) = $was =~ /^directory (\d+) (\d+) (\d+)/ ) {
        # Its content follows
        unless ( -d $to && ( $isTop || !-l $to )) {
            remove( $to );
            mkdir $to, 0700 or die( "Couldn't create $to: $!\n" );
        }
        my @stat = stat $to or die( "Couldn't read $to: $!\n" );
        chown $uid, $gid, $to or die( "Couldn't set the owner of $to: $!\n" ) if $stat[4] != $uid || $stat[5] != $gid;
        chmod oct $mode, $to or die( "Couldn't set the permissions of $to: $!\n" );
        return;
    }
    return if $was =~ /^other/;

    remove( $to ) if !-l $to && -d $to;
    # In a container, /etc/hosts and /etc/hostname are mounted
    if ( -f $to && !-l $to && ( stat _ )[0] != ( stat dirname( $to ))[0] ) {
        $context->run( [ 'cp', '--archive', '--no-target-directory', '--', $from, $to ] );
    } else {
        copy( $context, $from, $to );
    }
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
