#!/usr/bin/perl

# The limit of a mailbox in the panel is the one that Dovecot keeps to. Each of
# its versions wants the limit in another way, and ignores what it doesn't know.
# On the CI image only:
#
#   docker/ci/engine-test.sh -- integration test/perl/integration/mail-quota.t

use strict;
use warnings;
use Test::More;
use ServerPlaneTest::Engine qw/ boot_engine dbh run_engine is_ok /;
use ServerPlaneTest::Fixture qw/ customer schedule /;

boot_engine();

my $customer = customer( label => 'quota' );
my $name = $customer->{'name'};
my %quota = ( small => 50 * 1048576, free => 0 );
for my $box ( sort keys %quota ) {
    dbh()->do(
        "INSERT INTO mail_users (mail_acc, mail_pass, mail_forward, domain_id, mail_type, sub_id, status, po_active, quota, mail_addr)
            VALUES (?, '!', '_no_', ?, 'normal_mail', 0, 'toadd', 'yes', ?, ?)",
        undef, $box, $customer->{'domain_id'}, $quota{$box}, "$box\@$name"
    );
}
run_engine() or BAIL_OUT( 'the engine could not add the customer' );
is_ok( $customer );

# Dovecot's limit in KiB, "-" for none
sub limit
{
    my ( $box ) = @_;
    my $out = `doveadm -f flow quota get -u $box\@$name 2>&1`;
    $out =~ /Type=STORAGE .*Limit=(\S+)/ ? $1 : $out;
}

# How many messages with this subject are there?
sub messages
{
    my ( $box, $subject ) = @_;
    my @files = `grep -rlx 'Subject: $subject' /var/mail/virtual/$name/$box/new`;
    scalar @files;
}

is limit( 'small' ), 51200, 'a mailbox with a limit';
is limit( 'free' ), '-', 'a mailbox without one';

# As the panel changes it
dbh()->do( "UPDATE mail_users SET quota = 1048576, status = 'tochange' WHERE mail_addr = ?", undef, "small\@$name" );
run_engine() or BAIL_OUT( 'the engine could not change the mailbox' );
is limit( 'small' ), 1024, 'a limit that was changed';

# Three of these are between the first warning, at 80%, and the limit. Dovecot 2.4
# lets the fourth go over it, and no other
my $text = ( 'x' x 75 . "\n" ) x 4000;
for my $box ( 'small', 'free' ) {
    for ( 1 .. 6 ) {
        open my $lda, '|-', "/usr/lib/dovecot/dovecot-lda -d $box\@$name 2>/dev/null" or die $!;
        print {$lda} "From: a\@$name\nSubject: big\n\n$text";
        close $lda;
    }
}
my $arrived = messages( 'small', 'big' );
cmp_ok $arrived, '>=', 3, 'a mailbox takes what fits';
cmp_ok $arrived, '<=', 4, 'and no more when it is full';
is messages( 'free', 'big' ), 6, 'one without a limit does';
for ( 1 .. 20 ) {
    last if messages( 'small', 'ServerPlane Quota Warning' );
    sleep 1;
}
cmp_ok messages( 'small', 'ServerPlane Quota Warning' ), '>=', 1, 'and its owner was warned';

schedule( $customer, 'todelete' );
run_engine();
done_testing();
