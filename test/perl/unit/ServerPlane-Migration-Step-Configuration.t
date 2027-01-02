#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::Configuration.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-Configuration.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Files 'saved';
use ServerPlane::Migration::Step::Configuration;
use ServerPlaneTest::Migration qw/ server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::Configuration';

my $CONF = "IMSCP_USER = imscp\nCONF_DIR = /etc/imscp\nDATABASE_NAME = imscp\nDATABASE_USER = imscp_user\nSERVER_HOSTNAME = imscp.example.com\n";

# The directories have their new names already
sub old
{
    my %files = (
        'imscp.conf'           => $CONF,
        'imscp-db-keys'        => 'KEYS',
        'bind/bind.data'       => "BIND_DB_MASTER_DIR = /var/cache/bind/imscp/master\nBIND_MODE = master\n",
        'proftpd/proftpd.data' => "FTPD_SQL_USER = proftpd_x\n",
        'listeners.d/10_x.pl'  => "# /etc/imscp\n",
        @_
    );
    my $s = server( ( map { ( "/etc/serverplane/$_" => $files{$_} ) } keys %files ), '/etc/imscp' => { link => 'serverplane' },
        '/etc/nginx/imscp_fastcgi.conf' => 'F' );
    chmod 0640, $s->path( "/etc/serverplane/$_" ) for keys %files;
    spew( saved( $s, "/etc/imscp/$_" ), $files{$_}, 0640 ) for keys %files;
    spew( saved( $s, '/etc/nginx/imscp_fastcgi.conf' ), 'F', 0644 );
    $s;
}

subtest 'interruptions' => sub { survives( $STEP, \&old ); };

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    my $is = $s->contents();
    my $dir = '/etc/serverplane';
    is $is->{"$dir/serverplane.conf"}, "file 640 SERVERPLANE_USER = serverplane\nCONF_DIR = /etc/serverplane\n"
        . "DATABASE_NAME = imscp\nDATABASE_USER = imscp_user\nSERVER_HOSTNAME = imscp.example.com\n", 'the main file is converted';
    is $is->{"$dir/imscp.conf"}, 'link serverplane.conf', 'its old name is a link';
    is $is->{"$dir/serverplane-db-keys"}, 'file 640 KEYS', 'the keys';
    is $is->{"$dir/imscp-db-keys"}, 'link serverplane-db-keys', 'their old name';
    ok !grep( /_services\.pem/, keys %{ $is } ), 'nothing is made for a file that is missing';
    is $is->{'/etc/nginx/serverplane_fastcgi.conf'}, 'file 644 F', "the file that the webmails' nginx files include";
    is $is->{"$dir/bind/bind.data"}, "file 640 BIND_DB_MASTER_DIR = /var/cache/bind/serverplane/master\nBIND_MODE = master\n",
        'the files of the services';
    is $is->{"$dir/listeners.d/10_x.pl"}, "file 640 # /etc/imscp\n", "not an administrator's listener";
    is $s->config()->{'IMSCP_USER'}, 'serverplane', 'it can be read by the old names of the settings';
};

subtest 'never without a configuration' => sub {
    my $s = old();
    my $rename = \&ServerPlane::Migration::Files::_rename;
    my @wrong;
    no warnings 'redefine';
    local *ServerPlane::Migration::Files::_rename = sub {
        $rename->( @_ );
        for ( qw/ imscp.conf imscp-db-keys / ) {
            push @wrong, "$_ after $_[1]" unless -s $s->path( "/etc/imscp/$_" );
        }
    };
    $STEP->apply( $s );
    $STEP->undo( $s );
    is "@wrong", '', 'for the programs of the old version either';
};

done_testing;
