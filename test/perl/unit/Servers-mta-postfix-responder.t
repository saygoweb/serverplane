#!/usr/bin/perl

# Servers::mta::postfix knows an auto-responder by its new name and by that from
# before the rename, for mail that was in the queue at that time.

use strict;
use warnings;
use Test::More;
use ServerPlane::Getopt;
use ServerPlaneTest::Stub qw/ :all /;

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; <$fh> }

my $events = stub_events();
my $guard = stub_config( SERVER_HOSTNAME => 'host.example.test' );
my $dir = sandbox() . '/maps';
mkdir $dir or die $!;
my $mta = new_server( 'Servers::mta::postfix', _maps => {}, _postmap => {}, config => {
    MTA_TRANSPORT_HASH       => "$dir/transport",
    MTA_VIRTUAL_ALIAS_HASH   => "$dir/aliases",
    MTA_VIRTUAL_MAILBOX_HASH => "$dir/mailboxes",
    MTA_VIRTUAL_MAIL_DIR     => sandbox() . '/mail'
} );
my %mail = (
    MAIL_ACC => 'box', DOMAIN_NAME => 'x.test', MAIL_ADDR => 'box@x.test', MAIL_TYPE => 'normal_forward',
    MAIL_FORWARD => 'a@y.test', MAIL_HAS_AUTO_RESPONDER => 1
);
my $entries = sub { [ grep { length && !/^#/ } split /\n/, slurp( "$dir/$_[0]" ) ] };

is $mta->addMail( { %mail } ), 0, 'an account with an auto-responder';
is_deeply $entries->( 'transport' ), [ map { "box\@$_-arpl.x.test\tserverplane-arpl:" } qw/ serverplane imscp / ], '  has it by both names'; # old name
is_deeply $entries->( 'aliases' ), [ "box\@x.test\ta\@y.test,box\@serverplane-arpl.x.test" ], '  and new mail goes to the new one';
is $mta->addMail( { %mail } ), 0, 'again';
is scalar @{ $entries->( 'transport' ) }, 2, '  without doubling them';
is $mta->addMail( { %mail, MAIL_HAS_AUTO_RESPONDER => 0 } ), 0, 'without it';
is_deeply $entries->( 'transport' ), [], '  both are gone';
for my $method ( qw/ disableMail deleteMail / ) {
    $mta->addMail( { %mail } );
    is $mta->$method( { %mail } ), 0, $method;
    is_deeply $entries->( 'transport' ), [], '  both are gone';
}

done_testing;
