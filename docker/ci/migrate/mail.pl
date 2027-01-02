#!/usr/bin/perl

# Hands in a message for each kind of address, and says what Postfix answered and
# in which mailboxes something new arrived. For migrate-compare.sh. Afterwards
# the mailboxes are what they were.
#
#   mail.pl <address of the server>

use strict;
use warnings;
use File::Find;
use MIME::Base64 'encode_base64';
use Net::SMTP;

my $server = shift or die "usage: mail.pl <address of the server>\n";

sub messages
{
    my %found;
    find( { no_chdir => 1, wanted => sub { $found{$_} = 1 if m{/(?:new|cur)/[^/]+$} && -f } }, '/var/mail/virtual' );
    \%found;
}

sub queueIsEmpty
{
    `postqueue -p` =~ /^Mail queue is empty/;
}

# Wait for what is under way, to tell it from what is sent here
sub settle
{
    for ( 1 .. 60 ) {
        return 1 if queueIsEmpty();
        sleep 1;
    }
    0;
}

settle() or print "the queue was not empty:\n", `postqueue -p`;
my $before = messages();

# hand( $who, $sender, $recipient [, $login ] ): who is "stranger" or "trusted"
sub hand
{
    my ( $who, $sender, $recipient, $login ) = @_;

    my $what = "$who, from <$sender>" . ( $login ? " as $login" : '' ) . " to $recipient";
    # Postfix trusts the server's own addresses, but not every 127.x.y.z
    my $smtp = Net::SMTP->new( '127.0.0.1', LocalAddr => $who eq 'trusted' ? '127.0.0.1' : '127.0.0.5',
        Hello => 'mail.two.test', Timeout => 30 ) or return print "$what: no answer\n";
    $smtp->command( 'AUTH', 'PLAIN', encode_base64( "\0$login\0$login-pw", '' ))->response() if $login;
    print "$what: ", $login ? $smtp->code() . ', ' : '';
    my $taken = $smtp->mail( $sender ) && $smtp->to( $recipient );
    print $smtp->code(), ' ', join( ' ', map { s/\s+\z//r } $smtp->message()), "\n";
    # Nothing must leave the server
    $smtp->data( "From: <$sender>\n", "To: <$recipient>\n", "Subject: to $recipient\n", "\n", "x\n" )
        if $taken && $recipient !~ /\@(?:relay|off)\.test$/;
    $smtp->quit();
}

# Another server has the mail of the alias relay.test. This one's BIND knows the
# disabled off.test, but for Postfix it is like any other domain on the Internet
hand( 'stranger', '', $_ ) for qw/
    box@one.test box+tag@one.test alias@one.test both@one.test nobody@one.test
    box@sub.one.test box@one-alias.test anybody@one-alias.test box@off.test box@two.test
    someone@relay.test root@imscp.docker.local
/;
hand( 'trusted', 'box@two.test', 'away@one.test' );
hand( 'stranger', 'box@one.test', 'box@two.test', 'box@one.test' );
hand( 'stranger', 'box@one.test', 'someone@off.test', 'box@one.test' );

settle() or print "the queue doesn't get empty:\n", `postqueue -p`;
# An auto-reply is handed in while the queue is empty for a moment
sleep 3;
settle();

my $after = messages();
my @arrived;
for my $file ( grep { !$before->{$_} } sort keys %{ $after } ) {
    my ( $mailbox ) = $file =~ m{^/var/mail/virtual/(.+)/(?:new|cur)/};
    open my $h, '<', $file or die "$file: $!\n";
    my ( $subject, %seen ) = ( '' );
    while ( <$h> ) {
        last if /^$/;
        $subject = $1 if /^Subject: (.*)/;
        $seen{'signed'} = 1 if /^DKIM-Signature:/;
        $seen{'auto-reply'} = 1 if /^(?:X-Autoresponse|Auto-Submitted: auto-replied)/;
    }
    push @arrived, join( ', ', "arrived in $mailbox: $subject", sort keys %seen ) . "\n";
    unlink $file;
}
print sort @arrived;
