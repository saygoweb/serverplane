#!/usr/bin/perl

# docker/ci/migrate-compare.sh compares two records of a server. Tried on small
# made-up records, so no server is needed: that everything may have its new name,
# and that nothing else may differ. migrate-test.sh tries the same on servers,
# with differences that docker/ci/migrate/plant.sh makes.
#
#   test/run.sh ci

use strict;
use warnings;
use File::Path 'make_path';
use File::Temp 'tempdir';
use FindBin;
use Test::More;

my $script = "$FindBin::Bin/../../docker/ci/migrate-compare.sh";
my $sum = 'a' x 64;

# One line or more of each kind, from before the migration
my %old = (
    sites     => "== http://one.test/\nHTTP/1.1 200 OK\nX-Listener: works\n",
    panel     => "== admin\n200 http://127.0.0.1:8880/admin/users.php action=logout one.test\nhello, kept by the plugin\n",
    mail      => "arrived in one.test/box: to box\@one.test\n",
    mailboxes => "== box\@one.test\n* STATUS INBOX (MESSAGES 1 UIDVALIDITY 1)\n* QUOTAROOT INBOX user_quota\n* QUOTA user_quota (STORAGE 1 1048576)\n"
        . "== box\@two.test\n* STATUS INBOX (MESSAGES 0 UIDVALIDITY 1)\n* QUOTAROOT INBOX user_quota\n* QUOTA user_quota (STORAGE 1 1048576)\n",
    ftp       => "== ftp\@one.test\nhtdocs\n",
    dns       => "== the zone one.test\none.test. 10800 IN A 192.0.2.1\n",
    data      => "admin 4 admin_name: one.test\nadmin 4 admin_status: ok\n"
        . "config DATABASE_REVISION value: 287\nconfig PORT_IMSCP_DAEMON value: 9876;tcp;i-MSCP-Daemon;1;127.0.0.1\n", # old name
    databases => "(1,'tea')\n",
    cron      => "/etc/cron.d/imscp:\@daily root /var/www/imscp/engine/x\n/etc/cron.d/local:1 1 * * * root true\n", # old name
    customers => "/var/www/virtual/one.test/htdocs/index.php 100644 1002:1002 1700000000 $sum\n"
        . "/var/www/imscp/gui/plugins/X/X.php 100640 1001:1001 1700000000 $sum\n", # old name
    mounts    => "/var/log/apache2/one.test /var/www/virtual/one.test/logs/one.test rw\n",
    services  => "imscp_panel.service active running\nnginx.service active running\n", # old name
    system    => "/etc/nginx/nginx.conf 100644 0:0 1700000000 $sum\n",
    packages  => "nginx 1.26 ii \n",
    units     => "nginx.service enabled enabled\n",
    users     => "imscp:x:1000:1000:i-MSCP master user:/var/local/imscp:/bin/false\n", # old name
    sql       => "CREATE USER `one_shop`\@`localhost`\n"
);
my %new = ( %old, map { $_ => $old{$_} =~ s/IMSCP/SERVERPLANE/gr =~ s/i-?mscp/serverplane/gir } qw/ data cron services users / ); # old name
my ( $revision ) = do { local ( @ARGV, $/ ) = "$FindBin::Bin/../../gui/src/Update/DatabaseUpdate.php"; <> } =~ /\$lastUpdate = (\d+);/;
$new{'data'} =~ s/287/$revision/;
# The old version gives each mailbox 1 GB on Debian 13
$new{'mailboxes'} =~ s/1048576/51200/;
$new{'mailboxes'} =~ s/(box\@two.*\n.*\n)\* QUOTAROOT.*\n.*\n/$1/;
$new{'data'} .= "mail_users 1 mail_disk_usage: 0\n";
$new{'customers'} =~ s{/var/www/imscp(.*) 1700000000}{/var/www/serverplane$1 1800000000}; # old name
# Another order of files
$new{'services'} = join '', sort { $b cmp $a } $new{'services'} =~ /(.*\n)/g;
$new{'packages'} = "nginx 1.28 ii \n";

# record( %kinds ): a directory as migrate-compare.sh record makes it
sub record
{
    my ( %kinds ) = @_;
    my $dir = tempdir( CLEANUP => 1 );
    $kinds{'customers.renamed'} = $kinds{'customers'} =~ s{/var/www/imscp/}{/var/www/serverplane/}r if defined $kinds{'customers'}; # old name
    for my $kind ( grep { defined $kinds{$_} } keys %kinds ) {
        open my $h, '>', "$dir/$kind" or die "$dir/$kind: $!";
        print {$h} $kinds{$kind};
        close $h or die $!;
    }
    $dir;
}

# compare( $what, \%before, \%after ): exit status and output
sub compare
{
    my ( $what, $before, $after ) = @_;
    my ( $from, $to ) = ( record( %{ $before } ), record( %{ $after } ));
    my $output = `'$script' compare $what '$from' '$to' 2>&1`;
    ( $? >> 8, $output );
}

is_deeply [ compare( 'migrated', \%old, \%new ) ], [ 0, '' ], 'a migrated server';
is_deeply [ compare( 'back', \%old, \%old ) ], [ 0, '' ], 'a server that went back';

# The names change, but not in what a customer has written
{
    my %before = ( %old, databases => "(2,'a book about i-MSCP')\n" ); # old name
    is_deeply [ compare( 'migrated', \%before, { %new, databases => $before{'databases'} } ) ], [ 0, '' ], "a customer's text with the old name";
    my ( $status, $output ) = compare( 'migrated', \%before, { %new, databases => "(2,'a book about ServerPlane')\n" } );
    is $status, 1, "a customer's text that was changed";
    like $output, qr/^databases \+\(2,'a book about ServerPlane'\)$/m, 'and it is shown';
}

# The quotas and the revision have to be those of the new version
for (
    [ 'the old revision', 'data', "DATABASE_REVISION value: $revision", 'DATABASE_REVISION value: 287' ],
    [ 'another revision', 'data', "DATABASE_REVISION value: $revision", 'DATABASE_REVISION value: 288' ],
    [ 'a mailbox with the limit of all', 'mailboxes', 'STORAGE 1 51200', 'STORAGE 1 1048576' ],
    [ 'a mailbox with a limit that it did not have', 'mailboxes', '(?<=MESSAGES 0 UIDVALIDITY 1\)\n)', "* QUOTA user_quota (STORAGE 1 1048576)\n" ]
) {
    my ( $name, $kind, $from, $to ) = @{ $_ };
    my $changed = $new{$kind} =~ s/$from/$to/r;
    isnt $changed, $new{$kind}, $name;
    is(( compare( 'migrated', \%old, { %new, $kind => $changed } ))[0], 1, 'is a difference' );
}
{
    my %before = ( %old, mailboxes => $old{'mailboxes'} =~ s/user_quota/"User quota"/gr =~ s/1048576/51200/r =~ s/(box\@two.*\n.*\n)\* QUOTAROOT.*\n.*\n/$1/r );
    is_deeply [ compare( 'migrated', \%before, { %new, mailboxes => $before{'mailboxes'} } ) ], [ 0, '' ], 'on Debian 12 the quotas stay';
}

# Each line of each kind is lost, and one is added
for ( [ 'migrated', \%new ], [ 'back', \%old ] ) {
    my ( $what, $after ) = @{ $_ };
    for my $kind ( sort keys %old ) {
        next if $what eq 'migrated' && $kind =~ /^(?:system|packages|units|users|sql)$/;
        my @lines = $after->{$kind} =~ /(.*\n)/g;
        for my $line ( 0 .. $#lines ) {
            next if $what eq 'migrated' && $lines[$line] =~ /disk_usage/;
            my ( $status, $output ) = compare(
                $what, \%old, { %{ $after }, $kind => join( '', @lines[ grep { $_ != $line } 0 .. $#lines ], "other\n" ) }
            );
            is $status, 1, "$what: a line of $kind is lost" or diag( $lines[$line] );
            like $output, qr/^\Q$kind\E -/m, 'it is named';
            like $output, qr/^\Q$kind\E \+other$/m, 'and so is what is new';
        }
        for my $nothing ( undef, '' ) {
            my ( $status, $output ) = compare( $what, \%old, { %{ $after }, $kind => $nothing } );
            is $status, 1, "$what: $kind isn't recorded";
            like $output, qr/^\Q$kind\E: not recorded$/m, 'it is named';
        }
    }
}

# What the migration may change of a file is not free for others
for (
    [ 'the time of a customer\'s file', qr{(htdocs.*) 1700000000}, 1800000000 ],
    [ 'the owner of a plugin\'s file', qr{(X\.php 100640) 1001:1001}, '0:0' ],
    [ 'the mode of a plugin\'s file', qr{(X\.php) 100640}, '100600' ],
    [ 'the content of a plugin\'s file', qr{(X\.php .*) a+$}m, 'b' x 64 ]
) {
    my ( $name, $from, $to ) = @{ $_ };
    my $customers = $new{'customers'} =~ s/$from/$1 $to/r;
    isnt $customers, $new{'customers'}, "$name is another";
    is(( compare( 'migrated', \%old, { %new, customers => $customers } ))[0], 1, 'which is a difference' );
}
( my $time = $old{'customers'} ) =~ s/(X\.php.*) 1700000000/$1 1800000000/;
is(( compare( 'back', \%old, { %old, customers => $time } ))[0], 1, 'after going back, the time of a plugin\'s file counts too' );
is(( compare( 'back', \%old, \%new ))[0], 1, 'a migrated server is not one that went back' );

# A record from before the migration must have what the customers were made for
my $output = `'$script' check '${\ record( %old )}' 2>&1`;
is $? >> 8, 1, 'a record without most of the customers';
like $output, qr/^mail: 1 instead of 13 of "\^arrived in "$/m, 'what is missing is named';
unlike $output, qr/^databases: 1/m, 'and what is there is not';

# What is left out of the files is not what an administrator writes
{
    my $files = do { local ( @ARGV, $/ ) = "$FindBin::Bin/../../docker/ci/migrate/files.pl"; <> };
    my ( $skip ) = $files =~ /^my \$skip = (qr\{.*\});$/m or die 'no $skip in files.pl';
    $skip = eval $skip or die $@;
    unlike $_, $skip, "$_ is compared" for qw{ /etc/dovecot/dovecot.conf /etc/dovecot/dovecot-sql.conf /etc/dovecot/private/dovecot.key
        /etc/serverplane/dovecot/dovecot.data /etc/dovecot/maildirsize };
    like $_, $skip, "$_ is not" for map { "/var/mail/virtual/one.test/$_" } qw{ box/dovecot.index.cache box/.Trash/dovecot-uidlist box/maildirsize };
}

# Wrong use
for ( '', 'compare', 'compare other /tmp /tmp', 'record', 'record a b', 'check' ) {
    `'$script' $_ 2>&1`;
    is $? >> 8, 2, "'$_' is refused";
}

done_testing();
