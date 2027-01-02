=head1 NAME

 ServerPlane::Migration::Journal - What serverplane-migrate has done so far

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

package ServerPlane::Migration::Journal;

use strict;
use warnings;
use ServerPlane::Compat;
use Fcntl qw/ O_CREAT O_RDWR SEEK_END /;
use File::Basename 'dirname';
use IO::Handle;
use ServerPlane::Boolean;

=head1 DESCRIPTION

 A text file with a line for each start and end of a step, and of its undoing:

   2027-01-02T10:00:00Z started Close

 A line is on the disk before the method that adds it returns, so that the file
 is right after a crash at any moment. A last line without its end is one whose
 writing was interrupted: it doesn't count, and the next entry replaces it.

 The file is read each time it is asked something. It is not created before
 there is something to write.

=cut

my %STATE_AFTER = ( started => 'started', done => 'done', undoing => 'undoing', undone => 'none' );

=head1 PUBLIC METHODS

=over 4

=item new( $file )

 Param string $file Path of the journal, in a directory that exists when the
                    first entry is made
 Return ServerPlane::Migration::Journal

=cut

sub new
{
    my ( $class, $file ) = @_;

    bless { file => $file }, $class;
}

=item start( $step ), done( $step ), undoing( $step ), undone( $step )

 Record that a step is about to be applied, is applied, is about to be undone,
 or is undone. Nothing is written if that is its state already.

 Param string $step Name of the step
 Return void, die on failure

=cut

sub start
{
    $_[0]->_enter( 'started', $_[1] );
}

sub done
{
    $_[0]->_enter( 'done', $_[1] );
}

sub undoing
{
    $_[0]->_enter( 'undoing', $_[1] );
}

sub undone
{
    $_[0]->_enter( 'undone', $_[1] );
}

=item state( $step )

 Param string $step Name of the step
 Return string none, started, done or undoing. A step that has been undone is
               as one that never started. Die on failure

=cut

sub state
{
    my ( $self, $step ) = @_;

    $self->_read()->{'states'}->{$step} // 'none';
}

=item steps( )

 Return list Names of the steps whose state is not none, in the order in which
             they first started. Die on failure

=cut

sub steps
{
    my ( $self ) = @_;

    my $journal = $self->_read();
    grep { $journal->{'states'}->{$_} ne 'none' } @{ $journal->{'order'} };
}

=item isEmpty( )

 Return bool Whether nothing was ever recorded. Die on failure

=cut

sub isEmpty
{
    my ( $self ) = @_;

    !defined $self->_read()->{'last'};
}

=item rollingBack( )

 Return bool Whether undoing has begun and is not finished. Die on failure

=cut

sub rollingBack
{
    my ( $self ) = @_;

    ( $self->_read()->{'last'} // '' ) =~ /^undo/ && $self->steps() > 0;
}

=item verified( [ $set ] )

 Param bool $set OPTIONAL True to record that the migration has been verified,
                 after which there is no way back
 Return bool Whether it has been. Die on failure

=cut

sub verified
{
    my ( $self, $set ) = @_;

    my $verified = $self->_read()->{'verified'};
    return $verified if $verified || !$set;

    $self->_append( 'verified' );
    TRUE;
}

=item finished( [ $set ] )

 Param bool $set OPTIONAL True to record that what was closed for the migration
                 is open again. Only after verified()
 Return bool Whether it is. Die on failure

=cut

sub finished
{
    my ( $self, $set ) = @_;

    my $finished = $self->_read()->{'finished'};
    return $finished if $finished || !$set;

    $self->_append( 'finished' );
    TRUE;
}

=back

=head1 PRIVATE METHODS

=over 4

=item _enter( $event, $step )

=cut

sub _enter
{
    my ( $self, $event, $step ) = @_;

    $step =~ /^\w+$/ or die( "'$step' can't be the name of a step\n" );
    return if $self->state( $step ) eq $STATE_AFTER{$event};
    $self->_append( $event, $step );
}

=item _read( )

 Return hashref states: step => state; order: names of the steps; last: the last
                event, undef if none; verified, finished: bool; size: bytes that count

=cut

sub _read
{
    my ( $self ) = @_;

    my %journal = ( states => {}, order => [], last => undef, verified => FALSE, finished => FALSE, size => 0 );

    open my $fh, '<:raw', $self->{'file'} or do {
        return \%journal if $!{'ENOENT'};
        die( "Couldn't read $self->{'file'}: $!\n" );
    };
    while ( my $line = <$fh> ) {
        last unless $line =~ /\n\z/;

        if ( $line =~ /^\S+ (started|done|undoing|undone) (\w+)\n\z/ ) {
            push @{ $journal{'order'} }, $2 unless exists $journal{'states'}->{$2};
            $journal{'states'}->{$2} = $STATE_AFTER{$1};
            $journal{'last'} = $1;
        } elsif ( $line =~ /^\S+ (verified|finished)\n\z/ ) {
            $journal{$1} = TRUE;
            $journal{'last'} = $1;
        } else {
            die( "Line $. of $self->{'file'} is damaged\n" );
        }
        $journal{'size'} += length $line;
    }
    $fh->error() and die( "Couldn't read $self->{'file'}\n" );

    \%journal;
}

=item _append( @words )

=cut

sub _append
{
    my ( $self, @words ) = @_;

    my $file = $self->{'file'};
    my $size = $self->_read()->{'size'};
    my $isNew = !-e $file;
    my @now = gmtime;
    my $line = sprintf(
        "%04d-%02d-%02dT%02d:%02d:%02dZ %s\n",
        $now[5]+1900, $now[4]+1, @now[3, 2, 1, 0], join( ' ', @words )
    );

    sysopen my $fh, $file, O_RDWR | O_CREAT, 0600 or die( "Couldn't open $file: $!\n" );
    # What an interrupted write left
    truncate $fh, $size or die( "Couldn't truncate $file: $!\n" );
    defined sysseek $fh, 0, SEEK_END or die( "Couldn't seek in $file: $!\n" );
    my $written = syswrite $fh, $line;
    defined $written && $written == length $line or die( "Couldn't write to $file: $!\n" );
    $fh->sync() or die( "Couldn't sync $file: $!\n" );
    close $fh or die( "Couldn't close $file: $!\n" );
    return unless $isNew;

    # A new file is only there after a crash if its directory is on the disk too
    my $dir = dirname( $file );
    open my $dh, '<', $dir or die( "Couldn't open $dir: $!\n" );
    $dh->sync() or die( "Couldn't sync $dir: $!\n" );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
