=head1 NAME

 ServerPlane::Migration::Mail - No mail is refused for good, or returned, while the server is moved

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

package ServerPlane::Migration::Mail;

use strict;
use warnings;
use ServerPlane::Compat;
use JSON::PP ();
use ServerPlane::Migration::Files qw/ remove rewrite save slurp /;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 The installer removes the tables with customers' domains and addresses, and makes
 them anew at its end. Going back puts them back one after the other. An address
 that is missing for a moment would be refused for good, and what is in the queue
 for it returned to its sender.

 So Postfix is told to treat every such failure as a passing one, from the
 beginning of the migration until it is verified or undone: senders try again.
 This also holds after a restart of the server, and while the migration waits for
 the administrator. The installer writes main.cf anew, and keeps these lines.

=cut

my $MAIN = '/etc/postfix/main.cf';
# Mail that gets too old in the queue meanwhile is no failure of its receiver
my $LINES = <<'EOT';
soft_bounce = yes
maximal_queue_lifetime = 30d
bounce_queue_lifetime = 30d
EOT
my $NAMES = join '|', $LINES =~ /^(\w+)/gm;
my $BEGIN = '# serverplane-migrate BEGIN. It removes these lines at the end';
my $END = '# serverplane-migrate END';
my $BLOCK = qr/^# serverplane-migrate BEGIN\b.*?^\Q$END\E\n/ms;

# For the way back: what version 1.6 calls an auto-responder that has the new name
my $RESPONDERS = '/etc/postfix/serverplane_migration_responders';

# Seconds to wait until Postfix has taken up mail again
our $PATIENCE = 120;

=head1 CLASS METHODS

=over 4

=item guard( $context )

 From here on all failures are passing ones

=cut

sub guard
{
    my ( undef, $context ) = @_;

    # Left where they are: a file that changes again would be taken for one that
    # somebody has changed since the installer
    my $file = $context->path( $MAIN );
    _set( $context, $LINES ) unless -f $file && slurp( $file ) =~ /^\Q$BEGIN\E\n\Q$LINES$END\E\n(?!.*^(?:$NAMES)\s*=)/ms;
    _reload( $context );
}

=item release( $context [, back => FALSE ] )

 The tables are complete again. What has waited is tried at once

 Param bool back OPTIONAL The server has version 1.6 again, which doesn't know the
                 auto-responders by their new name

=cut

sub release
{
    my ( undef, $context, %options ) = @_;

    _renameResponders( $context ) if $options{'back'} && _isActive( $context );
    _set( $context, '' );
    remove( $context->path( $RESPONDERS ));
    return unless _isActive( $context );
    # Not only a reload. Postfix is started before Dovecot, finds nobody to check
    # passwords, and then doesn't answer on port 25 for a minute
    ServerPlane::Migration::Services::revive( $context, 'restart', 'postfix' );
    $context->run( [ 'postqueue', '-f' ], status => \my $ignored );
}

=item carryOver( $old, $new )

 For the installer

 Param string $old The content of main.cf that is going to be replaced
 Param string $new The new one
 Return string The new one, with these lines if the old one has them

=cut

sub carryOver
{
    my ( undef, $old, $new ) = @_;

    my ( $block ) = $old =~ /($BLOCK)/ or return $new;
    _append( $new, $block );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _set( $context, $lines )

 Param string $lines What is set, '' for nothing

=cut

sub _set
{
    my ( $context, $lines ) = @_;

    my $file = $context->path( $MAIN );
    return unless -f $file;
    rewrite( $context, $file, sub {
        my $content = $_[0] =~ s/$BLOCK//gr;
        # The last one of two lines counts
        length $lines ? _append( $content, "$BEGIN\n$lines$END\n" ) : $content;
    } );
}

=item _reload( $context )

 In any case: an earlier try may have ended before it

=cut

sub _reload
{
    my ( $context ) = @_;

    $context->run( [ 'systemctl', 'reload', 'postfix.service' ] ) if _isActive( $context );
}

=item _append( $content, $block )

=cut

sub _append
{
    my ( $content, $block ) = @_;

    $content .= "\n" if length $content && $content !~ /\n\z/;
    $content . $block;
}

=item _isActive( $context )

=cut

sub _isActive
{
    my ( $context ) = @_;

    ServerPlane::Migration::Services::isActive( $context, 'postfix' );
}

=item _renameResponders( $context )

 Mail that came while ServerPlane's tables were there is addressed to the
 auto-responder by its new name. Nobody would know that address any more. Postfix
 looks at the addresses again when mail is put into the queue once more

=cut

sub _renameResponders
{
    my ( $context ) = @_;

    my ( $end, $maps, %tried ) = ( time + $PATIENCE );
    while ( my @ids = _withNewResponder( $context )) {
        if ( time >= $end ) {
            # There it is not returned to its sender
            $context->run( [ 'postsuper', map { ( '-h', $_ ) } @ids ], status => \my $ignored );
            return $context->warning( sprintf(
                "Mail for auto-responders has an address that i-MSCP doesn't know, and is on hold: %s. See mailq.", # old name
                join( ', ', @ids )
            ));
        }
        unless ( defined $maps ) {
            chomp( $maps = $context->run( [ 'postconf', '-h', 'virtual_alias_maps' ] ));
            save( $context->path( $RESPONDERS ), "/^(.+)\@serverplane-arpl\\.(.+)\$/ \$1\@imscp-arpl.\$2\n" ); # old name
            _set( $context, "${LINES}virtual_alias_maps = regexp:$RESPONDERS $maps\n" );
            _reload( $context );
        }
        # It takes a moment, and may fail for one that is being delivered
        my @again = grep { ( $tried{$_} // 0 ) <= time - 15 } @ids;
        @tried{@again} = ( time ) x @again;
        if ( @again ) {
            $context->run( [ 'postsuper', map { ( '-r', $_ ) } @again ], status => \my $ignored );
            # Otherwise Postfix takes them up within a minute
            $context->run( [ 'systemctl', 'reload', 'postfix.service' ] );
        }
        sleep 1;
    }
}

=item _withNewResponder( $context )

 Return list IDs in the queue. Not of mail that the administrator holds back

=cut

sub _withNewResponder
{
    my ( $context ) = @_;

    my $json = JSON::PP->new();
    my ( @ids, $held );
    for ( split /\n/, $context->run( [ 'postqueue', '-j' ] )) {
        my $mail = $json->decode( $_ );
        next unless grep { $_->{'address'} =~ /\@serverplane-arpl\./ } @{ $mail->{'recipients'} };
        $mail->{'queue_name'} eq 'hold' ? $held++ : push @ids, $mail->{'queue_id'};
    }
    $context->log( "$held messages for auto-responders are on hold, and stay as they are" ) if $held;
    @ids;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
