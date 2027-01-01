#!/usr/bin/perl

# Unit tests for ServerPlane::InstalledNames: the links that keep the i-MSCP
# paths working, made in a temporary directory.

use strict;
use warnings;
use File::Basename 'dirname';
use File::Find 'find';
use File::Path 'make_path';
use File::Temp;
use FindBin;
use Test::More;
use ServerPlane::InstalledNames;

my $REPO = "$FindBin::Bin/../../..";

# Warnings and errors go to STDERR too when a run ends; read them here instead
my @messages;
{
    no warnings 'redefine';
    *ServerPlane::InstalledNames::warning = sub { push @messages, "warning: $_[0]"; };
    *ServerPlane::InstalledNames::error = sub { push @messages, "error: $_[0]"; };
}

# A function, by its full name
sub call
{
    my ( $name, @args ) = @_;
    @messages = ();
    no strict 'refs';
    &{"ServerPlane::InstalledNames::$name"}( @args );
}

my @PAIRS = map { call( $_ ) } qw/ directories files commands /;
my @INIT = map { [ "/etc/init.d/$_->[0]", "/etc/init.d/$_->[1]" ] } call( 'services' );

# A server with everything installed, or all but what @without matches
sub server
{
    my ( @without ) = @_;
    my $root = File::Temp->newdir();
    my %directory = map { $_->[1] => 1 } call( 'directories' );
    for my $path ( map { $_->[1] } @PAIRS, @INIT ) {
        next if grep { $path =~ $_ } @without;
        make_path( $directory{$path} ? "$root$path" : dirname( "$root$path" ));
        next if $directory{$path};
        open my $h, '>', "$root$path" or die "$path: $!";
        print {$h} $path;
        close $h;
    }
    $root;
}

# Path => link target, or what it is
sub tree
{
    my ( $root ) = @_;
    my %tree;
    find( { no_chdir => 1, wanted => sub {
        $tree{ substr( $_, length $root ) } = -l $_ ? '-> ' . readlink( $_ ) : -d _ ? 'dir' : 'file';
    } }, "$root" );
    \%tree;
}

subtest 'the lists' => sub {
    my %seen;
    for ( @PAIRS, @INIT ) {
        my ( $old, $new ) = @{ $_ };
        like( $old, qr{^/.*/[^/]*imscp[^/]*$}, "$old is an old path" );
        unlike( $new, qr/imscp/, '  and its target a new one' );
        ok( !$seen{$old}++, '  listed once' );
    }

    is_deeply(
        call( 'settings' ),
        {
            IMSCP_USER           => 'SERVERPLANE_USER',
            IMSCP_GROUP          => 'SERVERPLANE_GROUP',
            IMSCP_HOMEDIR        => 'SERVERPLANE_HOMEDIR',
            BACKUP_IMSCP         => 'BACKUP_SERVERPLANE',
            PORT_IMSCP_DAEMON    => 'PORT_SERVERPLANE_DAEMON',
            IMSCP_SUPPORT_SYSTEM => 'SERVERPLANE_SUPPORT_SYSTEM'
        },
        'the settings'
    );
    is_deeply(
        [ call( 'services' ) ],
        [ map { [ "imscp_$_", "serverplane_$_" ] } qw/ daemon mountall panel traffic / ],
        'the services'
    );

    # Each engine script that can be run has its old name
    my %new = map { $_->[1] => 1 } call( 'commands' );
    for my $script ( split /\n/, `cd '$REPO' && find engine -name 'serverplane-*' -type f` ) {
        # engine/tools/install.xml puts this one elsewhere
        my $path = $script =~ m{/(serverplane-dpkg-post-invoke\.pl)$} ? "/usr/local/sbin/$1" : "/var/www/serverplane/$script";
        ok( delete $new{$path}, "$script has an old name" );
    }
    is_deeply( [ keys %new ], [ '/usr/local/sbin/serverplane_panel' ], 'and nothing that is not there has' );

    # The units say the same
    for ( call( 'services' ) ) {
        my ( $old, $new ) = @{ $_ };
        open my $h, '<', "$REPO/configs/debian/default/systemd/$new.service" or die "$new: $!";
        my ( $install ) = do { local $/; <$h> } =~ /^\[Install\]\n(.*)/ms;
        like( $install, qr/^Alias=\Q$old\E\.service$/m, "$new.service has the alias $old" );
    }
};

subtest 'made' => sub {
    my $root = server();
    my $before = tree( $root );
    is( call( 'createLinks', "$root" ), 0, 'createLinks()' );
    is_deeply( \@messages, [], '  without complaint' );

    for ( @PAIRS, @INIT ) {
        my ( $old, $new ) = @{ $_ };
        ok( -l "$root$old", "$old is a link" ) or next;
        unlike( readlink( "$root$old" ), qr{^/}, '  a relative one' );
        ok( -e "$root$old" && ( stat _ )[1] == ( stat "$root$new" )[1], "  to $new" );
    }

    my $after = tree( $root );
    is( call( 'createLinks', "$root" ), 0, 'a second time' );
    is_deeply( \@messages, [], '  without complaint' );
    is_deeply( tree( $root ), $after, '  changes nothing' );

    is( call( 'removeLinks', "$root" ), 0, 'removeLinks()' );
    is_deeply( tree( $root ), $before, '  leaves what there was' );
    is( call( 'removeLinks', "$root" ), 0, 'and a second time' );
};

subtest 'targets that come later' => sub {
    my $root = server( qr/fastcgi/, qr{/etc/dovecot} );
    is( call( 'createLinks', "$root" ), 0, 'createLinks()' );
    ok( !-l "$root/etc/nginx/imscp_fastcgi.conf", 'no link to nothing' );
    ok( !-e "$root/etc/dovecot", 'no directory is made' );

    make_path( "$root/etc/nginx", "$root/etc/dovecot/serverplane.d" );
    open my $h, '>', "$root/etc/nginx/serverplane_fastcgi.conf" or die $!;
    close $h;
    is( call( 'createLinks', "$root" ), 0, 'once they are there' );
    ok( -e "$root/etc/nginx/imscp_fastcgi.conf", 'the file' );
    ok( -e "$root/etc/dovecot/imscp.d", 'the directory' );
};

subtest 'something else is at the old path' => sub {
    my $root = server();
    make_path( "$root/etc/imscp", "$root/srv/elsewhere" );
    open my $h, '>', "$root/etc/imscp/imscp.conf" or die $!;
    print {$h} "IMSCP_USER = vu\n";
    close $h;
    open $h, '>', "$root/etc/nginx/imscp_fastcgi.conf" or die $!;
    close $h;
    symlink '/srv/elsewhere', "$root/var/log/imscp" or die $!;
    my $before = tree( $root );

    is( call( 'createLinks', "$root" ), 0, 'createLinks()' );
    is( scalar @messages, 3, 'three warnings' ) or diag( join "\n", @messages );
    for my $path ( qw{ /etc/imscp /etc/nginx/imscp_fastcgi.conf /var/log/imscp } ) {
        ok( ( grep { /^warning: \Q$root$path\E isn't a link/ } @messages ), "one names $path" );
    }
    my $after = tree( $root );
    is( $after->{$_}, $before->{$_}, "$_ is as it was" ) for sort keys %{ $before };
    is( -s "$root/etc/imscp/imscp.conf", 16, 'with its contents' );
    ok( -l "$root/var/www/imscp", 'the others are made' );

    is( call( 'removeLinks', "$root" ), 0, 'removeLinks()' );
    is_deeply( tree( $root ), $before, '  removes only those' );
};

subtest 'links of someone else' => sub {
    my $root = server();
    # Made by hand, or left by a migration: absolute, by way of .., dangling
    symlink "$root/etc/serverplane", "$root/etc/imscp" or die $!;
    symlink '../../var/log/serverplane', "$root/var/log/imscp" or die $!;
    symlink 'serverplane-old', "$root/var/www/imscp" or die $!;
    my $before = tree( $root );

    call( 'createLinks', "$root" );
    my $after = tree( $root );
    is( $after->{$_}, $before->{$_}, "$_ is as it was" ) for qw{ /etc/imscp /var/log/imscp /var/www/imscp };
    is_deeply( [ map { m{\Q$root\E(\S+)} } @messages ], [ '/var/www/imscp' ], 'a warning for the one that leads elsewhere' );

    call( 'removeLinks', "$root" );
    $after = tree( $root );
    ok( !$after->{$_}, "$_ led to the new name and is gone" ) for qw{ /etc/imscp /var/log/imscp };
    is( $after->{'/var/www/imscp'}, '-> serverplane-old', 'the other stays' );
};

subtest 'removed when the targets are gone' => sub {
    my $root = server();
    call( 'createLinks', "$root" );
    rename "$root/etc/serverplane", "$root/gone1" or die $!;
    rename "$root/var/www/serverplane", "$root/gone2" or die $!;
    is( call( 'removeLinks', "$root" ), 0, 'removeLinks()' );
    ok( !-l "$root$_", "$_ is gone" ) for qw{ /etc/imscp /var/www/imscp };
};

subtest 'names' => sub {
    is( call( 'setting', 'IMSCP_USER' ), 'SERVERPLANE_USER', 'an old setting' );
    is( call( 'setting', 'SERVERPLANE_USER' ), 'SERVERPLANE_USER', 'a new one' );
    is( call( 'setting', 'OTHER' ), 'OTHER', 'another' );
    is( call( 'service', 'imscp_panel' ), 'serverplane_panel', 'an old service' );
    is( call( 'service', 'imscp_panel.service' ), 'serverplane_panel.service', 'an old unit' );
    is( call( 'service', $_ ), $_, $_ ) for qw/ serverplane_panel nginx imscp_network imscp_panel.socket /;

    my %h = ( IMSCP_USER => 'a', IMSCP_GROUP => 'b', SERVERPLANE_GROUP => 'c', BACKUP_IMSCP => 'no', BACKUP_SERVERPLANE => '', X => 1 );
    call( 'renameSettings', \%h );
    is_deeply(
        \%h, { SERVERPLANE_USER => 'a', SERVERPLANE_GROUP => 'c', BACKUP_SERVERPLANE => 'no', X => 1 },
        'renameSettings()'
    );

    %h = ( IMSCP_USER => 'a', SERVERPLANE_USER => 'b', X => 1 );
    call( 'tieSettings', \%h );
    is_deeply( \%h, { SERVERPLANE_USER => 'b', X => 1 }, 'tieSettings() keeps what is there' );
    $h{'IMSCP_USER'} = 'c';
    call( 'tieSettings', \%h );
    is( $h{'SERVERPLANE_USER'}, 'c', '  the old name is the new one' );
    ok( exists $h{'IMSCP_USER'}, '  to exists' );
    is( delete $h{'IMSCP_USER'}, 'c', '  and delete' );
    is_deeply( \%h, { X => 1 }, '  which leave no second entry' );
};

done_testing();
