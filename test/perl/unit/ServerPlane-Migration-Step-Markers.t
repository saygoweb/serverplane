#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Markers.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Markers.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Files 'saved';
use ServerPlane::Migration::Step::Markers;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Markers';
my $HOME = '/var/www/virtual/example.com';

{
    package FakeDbh;
    sub selectall_arrayref { $_[0]->{'rows'} }
}
no warnings qw/ redefine once /;
*ServerPlaneTest::Migration::dbh = sub { bless { rows => $_[0]->{'rows'} }, 'FakeDbh' };

my $PROTECTED = "### START i-MSCP PROTECTION ###\nAuthType Basic\n### END i-MSCP PROTECTION ###\n# mine\n";
( my $CONVERTED = $PROTECTED ) =~ s/i-MSCP/ServerPlane/g;
my $ZONE = "; subdomain [a.example.com] records BEGIN\n; subdomain [a.example.com] records ENDING\n";
( my $OLD_ZONE = $ZONE ) =~ s/subdomain (\S+) records/sub $1 entry/g;

sub old
{
    my %files = (
        '/etc/imscp/imscp.conf'             => "USER_WEB_DIR = /var/www/virtual\n",
        '/etc/imscp/bind/working/a.db'      => $OLD_ZONE,
        '/etc/bind/named.conf.local'        => "// imscp [a] entry BEGIN\n// imscp [a] entry ENDING\n",
        '/etc/cron.d/own'                   => "# imscp [X] entry BEGIN\n# imscp [X] entry ENDING\n",
        '/etc/crontab'                      => "17 * * * * root a\n* * * * * imscp b imscp c\n\@daily imscp d\n",
        '/etc/network/interfaces'           => "# i-MSCP [192.0.2.1] entry BEGIN\n# i-MSCP [192.0.2.1] entry ENDING\n",
        "$HOME/htdocs/private/.htaccess"    => $PROTECTED,
        "$HOME/htdocs/open/.htaccess"       => "# no marker\n",
        "$HOME/htdocs/none"                 => undef,
        @_
    );
    my $s = server( %files );
    for ( grep { m{^/etc} } keys %files ) {
        spew( saved( $s, $_ ), $files{$_}, 0644 );
    }
    utime 1000, 2000, $s->path( "$HOME/htdocs/private/.htaccess" );
    $s->{'rows'} = [ map { [ $_->[0], "/htdocs/$_->[1]", 'example.com' ] } [ 1, 'private' ], [ 2, 'open' ], [ 3, 'none' ], [ 4, 'gone' ], [ 5, 'private' ] ];
    $s;
}

subtest 'interruptions' => sub { survives( $STEP, \&old ); };

subtest 'applied' => sub {
    my $s = old();
    my $file = $s->path( "$HOME/htdocs/private/.htaccess" );
    my $inode = ( stat $file )[1];
    $STEP->apply( $s );
    is slurp( $file ), $CONVERTED, "a customer's file";
    is_deeply [ ( stat $file )[1, 9] ], [ $inode, 2000 ], 'it is the same file, and has its time';
    is slurp( $s->path( '/etc/bind/named.conf.local' )), "// serverplane [a] entry BEGIN\n// serverplane [a] entry ENDING\n", 'BIND';
    is slurp( $s->path( '/etc/cron.d/own' )), "# serverplane [X] entry BEGIN\n# serverplane [X] entry ENDING\n", 'cron';
    is slurp( $s->path( '/etc/crontab' )), "17 * * * * root a\n* * * * * serverplane b imscp c\n\@daily serverplane d\n", 'the user of a job, and nothing else of it';
    is slurp( $s->path( '/etc/network/interfaces' )),
        "# serverplane [192.0.2.1] entry BEGIN\n# serverplane [192.0.2.1] entry ENDING\n", 'network';
    is slurp( $s->path( '/etc/imscp/bind/working/a.db' )), $ZONE, 'zone file';
    is_deeply $s->{'said'} // [], [], 'without a complaint';
};

subtest 'undone after the installer' => sub {
    my $s = old();
    $STEP->apply( $s );
    my $open = $s->path( "$HOME/htdocs/open/.htaccess" );
    spew( $open, $CONVERTED );
    spew( $s->path( '/etc/network/interfaces' ), "# serverplane [192.0.2.1] entry BEGIN\n# more\n" );
    $STEP->undo( $s );
    is slurp( $open ), $PROTECTED, 'a file that only the installer gave markers';
    is slurp( $s->path( '/etc/network/interfaces' )), "# i-MSCP [192.0.2.1] entry BEGIN\n# more\n", 'a file that changed meanwhile keeps the change';
};

subtest 'killed while a file was written' => sub {
    for my $action ( qw/ apply undo / ) {
        my $s = old();
        my $file = $s->path( "$HOME/htdocs/private/.htaccess" );
        my $inPlace = \&ServerPlane::Migration::Files::overwrite;
        my $torn = substr $CONVERTED, 0, 40;
        local *ServerPlane::Migration::Files::overwrite = sub {
            sysseek $_[0], 0, 0;
            syswrite $_[0], $torn;
            truncate $_[0], length $torn;
            die "Couldn't write to $_[1]: killed\n";
        };
        like error( sub { $STEP->apply( $s ) } ), qr/^The \.htaccess file of the protected area 1 couldn't be written: Couldn't write to the file: killed/,
            "ends the step, and doesn't name the customer";
        is slurp( $file ), $torn, "half of it, then $action";
        *ServerPlane::Migration::Files::overwrite = $inPlace;
        $STEP->$action( $s );
        is slurp( $file ), $action eq 'apply' ? $CONVERTED : $PROTECTED, 'all of it';
        is(( stat $file )[9], 2000, 'with its time' );
        ok !-e $s->backup( 'htaccess/1.writing' ), 'done';
    }
};

subtest 'what a customer can do' => sub {
    my $s = old( '/srv/victim/.htaccess' => $PROTECTED, '/srv/target' => $PROTECTED );
    my $htdocs = $s->path( "$HOME/htdocs" );
    unlink "$htdocs/private/.htaccess";
    symlink $s->path( '/srv/target' ), "$htdocs/private/.htaccess";
    symlink $s->path( '/srv/victim' ), "$htdocs/gone";
    unlink "$htdocs/open/.htaccess";
    spew( $s->path( '/srv/hard' ), $PROTECTED );
    link $s->path( '/srv/hard' ), "$htdocs/open/.htaccess" or die;
    $STEP->apply( $s );
    is slurp( $s->path( $_ )), $PROTECTED, "$_ outside is not written to" for qw{ /srv/target /srv/victim/.htaccess /srv/hard };
    my $said = join "\n", @{ $s->{'said'} };
    like $said, qr/\b$_\b/, "the area $_ is named" for 1, 2, 4;
    unlike $said, qr/example\.com/, 'but not the customer';
};

done_testing;
