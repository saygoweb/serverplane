#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Mail: what Postfix is told while the
# server is moved, and the auto-responders' addresses on the way back.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Mail.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Mail;
use ServerPlaneTest::Migration qw/ error server slurp spew /;
use Test::More;

my $MAIL = 'ServerPlane::Migration::Mail';
my $FILE = '/etc/postfix/main.cf';
my $OLD = "myhostname = x\nsoft_bounce = no\n# end\n";

sub old
{
    my $s = server( $FILE => $OLD );
    $s->{'active'}->{'postfix'} = 1;
    $s;
}

subtest 'guarded' => sub {
    my $s = old();
    $MAIL->guard( $s );
    my $guarded = slurp( $s->path( $FILE ));
    like $guarded, qr/\A\Q$OLD\E# serverplane-migrate BEGIN.*\nsoft_bounce = yes\n/, 'the last line of a name counts';
    is_deeply [ $s->ran( qr/^systemctl reload/ ) ], [ 'systemctl reload postfix.service' ], 'Postfix knows';
    $MAIL->guard( $s );
    is slurp( $s->path( $FILE )), $guarded, 'only once';
    my $followed = $guarded . "# of a plugin\nmore = 1\n";
    spew( $s->path( $FILE ), $followed );
    $MAIL->guard( $s );
    is slurp( $s->path( $FILE )), $followed, 'and where it is, if something follows';
    spew( $s->path( $FILE ), $guarded . "soft_bounce = no\n" );
    $MAIL->guard( $s );
    like slurp( $s->path( $FILE )), qr/^soft_bounce = no\n# serverplane-migrate BEGIN/m, 'unless that would undo it';
    spew( $s->path( $FILE ), $guarded );

    $MAIL->release( $s );
    is slurp( $s->path( $FILE )), $OLD, 'all that was there is there again';
    ok $s->ran( qr/^systemctl restart postfix/ ), 'Postfix begins anew: it may have given up port 25 for a minute';
    is $s->{'commands'}->[-1], 'postqueue -f', 'what has waited is tried';
    $MAIL->release( $s );
    is slurp( $s->path( $FILE )), $OLD, 'also twice';

    $s = server();
    $MAIL->guard( $s );
    $MAIL->release( $s, back => 1 );
    ok !-e $s->path( $FILE ), 'a server without Postfix';
};

subtest 'the installer writes the file anew' => sub {
    my $s = old();
    is $MAIL->carryOver( $OLD, "new = 1\n" ), "new = 1\n", 'in an ordinary upgrade nothing is added';
    $MAIL->guard( $s );
    my $new = $MAIL->carryOver( slurp( $s->path( $FILE )), "new = 1" );
    like $new, qr/\Anew = 1\n# serverplane-migrate BEGIN.*^soft_bounce = yes$/ms, 'the lines stay';
    spew( $s->path( $FILE ), "$new# more of a plugin\n" );
    $MAIL->release( $s );
    is slurp( $s->path( $FILE )), "new = 1\n# more of a plugin\n", 'until the end';
};

subtest 'auto-responders on the way back' => sub {
    my $s = old();
    $MAIL->guard( $s );
    my @queue = (
        '{"queue_name":"deferred","queue_id":"A1","recipients":[{"address":"box@x.test"},{"address":"box@serverplane-arpl.x.test"}]}',
        '{"queue_name":"deferred","queue_id":"B2","recipients":[{"address":"box@imscp-arpl.x.test"}]}',
        '{"queue_name":"hold","queue_id":"C3","recipients":[{"address":"box@serverplane-arpl.x.test"}]}'
    );
    my $during;
    $s->{'answers'} = {
        postqueue => sub { ( 0, $_[1]->[0] eq '-j' ? join( '', map { "$_\n" } @queue ) : '' ) },
        postconf  => sub { ( 0, "hash:/etc/postfix/imscp/aliases\n" ) },
        postsuper => sub { $during = slurp( $s->path( $FILE )); shift @queue; 0 }
    };
    $MAIL->release( $s, back => 1 );
    is_deeply [ $s->ran( qr/^postsuper/ ) ], [ 'postsuper -r A1' ], 'only that mail is put into the queue again';
    like $during, qr{^virtual_alias_maps = regexp:/etc/postfix/serverplane_migration_responders hash:/etc/postfix/imscp/aliases$}m,
        'with another look at its addresses';
    like $during, qr/^soft_bounce = yes$/m, 'and nothing bounces yet';
    is slurp( $s->path( $FILE )), $OLD, 'then all is as before';
    ok !-e $s->path( '/etc/postfix/serverplane_migration_responders' ), 'without the file for it';

    $s = old();
    $MAIL->guard( $s );
    no warnings 'once';
    local $ServerPlane::Migration::Mail::PATIENCE = -1;
    $s->{'answers'}->{'postqueue'} = sub { ( 0, qq/{"queue_name":"active","queue_id":"A1","recipients":[{"address":"b\@serverplane-arpl.x"}]}\n/ ) };
    $MAIL->release( $s, back => 1 );
    ok $s->ran( qr/^postsuper -h A1$/ ), 'mail that stays there is held, so that it does not bounce';
    ok grep( /^WARNING: .*on hold: A1/, @{ $s->{'said'} } ), 'and that is told';
    is slurp( $s->path( $FILE )), $OLD, 'other mail is not held up by it';
};

done_testing;
