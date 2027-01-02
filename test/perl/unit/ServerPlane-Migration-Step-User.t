#!/usr/bin/perl

# Unit tests for ServerPlane::Migration::Step::User.
#
# Run with: test/run.sh unit test/perl/unit/ServerPlane-Migration-Step-User.t

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ServerPlane::Migration::Files 'saved';
use ServerPlane::Migration::Step::User;
use ServerPlaneTest::Migration qw/ error server slurp spew survives /;
use Test::More;

my $STEP = 'ServerPlane::Migration::Step::User';

# What usermod does to the files
sub modify
{
    my ( $s, $arguments ) = @_;
    my $path = $s->path( '/etc/passwd' );
    my %field = ( -l => 0, -c => 4, -d => 5 );
    my @arguments = @{ $arguments };
    my $name = pop @arguments;
    my $found = 0;
    my $text = slurp( $path );
    my %change = @arguments;
    $text =~ s{^\Q$name\E:.*$}{
        $found = 1;
        my @fields = split /:/, $&, -1;
        $fields[ $field{$_} // die "option $_" ] = $change{$_} for keys %change;
        join ':', @fields
    }me;
    return 6 unless $found;
    spew( $path, $text );
    spew( $s->path( '/etc/group' ), slurp( $s->path( '/etc/group' )) =~ s/([:,])\Q$name\E(?=,|$)/$1$change{'-l'}/gmr ) if $change{'-l'};
    0;
}

# And groupadd, gpasswd and groupdel
sub groups
{
    my ( $name, $s, $arguments ) = @_;
    my $path = $s->path( '/etc/group' );
    my $text = slurp( $path );
    my $group = $arguments->[-1];
    if ( $name eq 'groupadd' ) {
        die "arguments @{ $arguments }" unless "@{ $arguments }" =~ /^-o -g (\d+) \w+$/;
        return 9 if $text =~ /^\Q$group\E:/m;
        $text .= "$group:x:$1:\n";
    } elsif ( $name eq 'gpasswd' ) {
        $text =~ s/^(\Q$group\E:x:\d+:).*$/$1$arguments->[1]/m or return 3;
    } else {
        # Without -f it refuses to remove the primary group of a user
        return 8 unless $arguments->[0] eq '-f';
        $text =~ s/^\Q$group\E:.*\n//m or return 6;
    }
    spew( $path, $text );
    0;
}

sub old
{
    my %files = (
        '/etc/passwd' => "imscp:x:1000:1000:i-MSCP master user:/var/local/imscp:/bin/false\nvu2000:x:1001:1001:i-MSCP Control Panel Web User:/var/www/imscp/gui:/bin/false\n",
        '/etc/group'  => "imscp:x:1000:vu2000,vmail\nmail:x:8:imscp,vu2000\n",
        '/etc/subuid' => "imscp:100000:65536\n",
        '/etc/subgid' => "imscp:100000:65536\n",
        '/var/spool/cron/crontabs/imscp' => "5 5 * * * /bin/true\n",
        '/etc/dovecot/dovecot.conf'      => "service quota-warning {\n    group = imscp\n}\npostmaster_address = postmaster\@imscp\n",
        '/etc/postfix/master.cf'         => "imscp-arpl unix - n n - - pipe\n flags=O user=vmail:imscp argv=/var/www/imscp/x\n",
        @_
    );
    my $s = server( %files );
    for ( grep { defined $files{$_} } keys %files ) {
        spew( saved( $s, $_ ), $files{$_} );
        utime 1000, 1000, saved( $s, $_ );
    }
    spew( $s->backup( 'accounts/passwd' ), $files{'/etc/passwd'} );
    $s->{'active'} = { postfix => 1 };
    $s->{'answers'} = { usermod => \&modify, map { my $name = $_; ( $name => sub { groups( $name, @_ ) } ) } qw/ groupadd gpasswd groupdel / };
    $s;
}

subtest 'interruptions' => sub {
    # The line of the group moves to the end
    no warnings 'redefine';
    my $contents = \&ServerPlaneTest::Migration::contents;
    local *ServerPlaneTest::Migration::contents = sub {
        my $is = $contents->( @_ );
        $is->{'/etc/group'} = join "\n", sort split /\n/, $is->{'/etc/group'} =~ s/^file \d+ //r;
        $is;
    };
    survives( $STEP, \&old );
};

subtest 'applied' => sub {
    my $s = old();
    $STEP->apply( $s );
    is slurp( $s->path( '/etc/passwd' )),
        "serverplane:x:1000:1000:i-MSCP master user:/var/local/serverplane:/bin/false\n"
            . "vu2000:x:1001:1001:i-MSCP Control Panel Web User:/var/www/serverplane/gui:/bin/false\n",
        "the user has its new name and home, and the same ID; the web user has its new home, which the installer can't give it";
    is slurp( $s->path( '/etc/group' )), "mail:x:8:serverplane,vu2000\nserverplane:x:1000:vu2000,vmail\n", 'the groups';
    is slurp( $s->path( '/etc/subuid' )), "serverplane:100000:65536\n", 'its further IDs';
    ok -f $s->path( '/var/spool/cron/crontabs/serverplane' ) && !-e $s->path( '/var/spool/cron/crontabs/imscp' ), 'its crontab';
    is slurp( $s->path( '/etc/dovecot/dovecot.conf' )),
        "service quota-warning {\n    group = serverplane\n}\npostmaster_address = postmaster\@imscp\n",
        'Dovecot would start, if the server were restarted now';
    like slurp( $s->path( '/etc/postfix/master.cf' )), qr/^imscp-arpl .*\n flags=O user=vmail:serverplane argv=\/var\/www\/imscp\/x$/m,
        'Postfix would run the messenger';
    ok $s->ran( qr/^postfix reload$/ ), 'it does so now';
    $STEP->undo( $s );
    is(( stat $s->path( '/etc/postfix/master.cf' ))[9], 1000, 'the saved file comes back, with its time' );
};

subtest 'Dovecot can always start' => sub {
    my $s = old();
    my $run = \&ServerPlaneTest::Migration::run;
    my $rename = \&ServerPlane::Migration::Files::_rename;
    my @wrong;
    my $look = sub {
        my ( $group ) = slurp( $s->path( '/etc/dovecot/dovecot.conf' )) =~ /group = (\w+)/;
        push @wrong, "@_" unless slurp( $s->path( '/etc/group' )) =~ /^$group:x:1000:vu2000,vmail$/m;
    };
    no warnings 'redefine';
    local *ServerPlaneTest::Migration::run = sub { my @result = $run->( @_ ); $look->( @{ $_[1] } ); $result[0] };
    local *ServerPlane::Migration::Files::_rename = sub { $rename->( @_ ); $look->( @_ ) };
    $STEP->apply( $s );
    is_deeply \@wrong, [], 'its group exists at any time';
    $STEP->keepOldGroup( $s );
    spew( $s->path( '/etc/dovecot/dovecot.conf' ), slurp( saved( $s, '/etc/dovecot/dovecot.conf' )));
    $look->( 'the old files are back' );
    $STEP->undo( $s );
    is_deeply \@wrong, [], 'on the way back, too';
    is slurp( $s->path( '/etc/group' )), "mail:x:8:imscp,vu2000\nimscp:x:1000:vu2000,vmail\n", 'there is one group at the end';
};

subtest 'after the installer' => sub {
    my $s = old();
    $STEP->apply( $s );
    modify( $s, [ '-c', 'ServerPlane master user', 'serverplane' ] );
    modify( $s, [ '-c', 'ServerPlane Control Panel Web User', 'vu2000' ] );
    $STEP->undo( $s );
    like slurp( $s->path( '/etc/passwd' )), qr{^imscp:x:1000:1000:i-MSCP master user:/var/local/imscp:}m, 'its name, comment and home';
    like slurp( $s->path( '/etc/passwd' )), qr{^vu2000:x:1001:1001:i-MSCP Control Panel Web User:/var/www/imscp/gui:}m, "the web user's too";
};

subtest 'another user' => sub {
    my $s = old( '/etc/passwd' => "panel:x:1000:1000::/var/local/imscp:/bin/false\n", '/etc/group' => "panel:x:1000:\n" );
    $STEP->apply( $s );
    is slurp( $s->path( '/etc/passwd' )), "panel:x:1000:1000::/var/local/serverplane:/bin/false\n", 'keeps its name, and gets its new home';

    $s = old( '/etc/passwd' => "imscp:x:1:1::/:/x\nserverplane:x:2:2::/:/x\n" );
    like error( sub { $STEP->apply( $s ) } ), qr/^There is a user imscp and a user serverplane/, 'both are there';

    $s = old( '/etc/group' => "imscp:x:1000:\nserverplane:x:2:\n" );
    like error( sub { $STEP->apply( $s ) } ), qr/^There is a group imscp and a group serverplane/, 'both groups, with different IDs';
};

done_testing;
