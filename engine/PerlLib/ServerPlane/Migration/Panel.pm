=head1 NAME

 ServerPlane::Migration::Panel - The panel: closed to others, open again, and whether it works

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

package ServerPlane::Migration::Panel;

use strict;
use warnings;
use ServerPlane::Compat;
use Cwd 'realpath';
use ServerPlane::Migration::Files qw/ expand remove rewrite save slurp /;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 While the server is being moved only the server itself can use the panel,
 whatever rules the administrator has for it: going back restores the panel's
 database, and what somebody had changed in the panel would be lost. And the
 server itself has to be let in, to see whether the panel works.

 nginx takes rules for addresses from the innermost block that has any. So there
 are lines at the beginning of the panel's server blocks, where they come before
 the administrator's. The installer writes these files anew, and keeps the lines.
 A file for all of nginx' sites does the same for those without rules.

=cut

# nginx includes it in http {}. The installer doesn't touch it
my $GUARD = '/etc/nginx/conf.d/00_serverplane_migration.conf';
my @SITES = ( '/etc/nginx/sites-available/00_master*', '/etc/nginx/sites-enabled/00_master*' );

my $HEAD = "# The server is being moved to ServerPlane. serverplane-migrate removes this file.\n";

# Apache may make the panel's tools available on customers' sites: then the
# request comes from this server, for somebody else
my $PROXIED = <<'EOT_PROXIED';
set_real_ip_from 127.0.0.1;
set_real_ip_from ::1;
real_ip_header X-Forwarded-For;
EOT_PROXIED

my $CLOSED = <<'EOT_CLOSED';
allow 127.0.0.1;
allow ::1;
deny all;
EOT_CLOSED

# "return" comes before any rule about addresses, also those of a location
my $LINES = <<'EOT_LINES';

    # serverplane-migrate BEGIN. It removes these lines at the end
    if ($remote_addr !~ "^(?:(?:::ffff:)?127\.0\.0\.1|::1)$") {
        return 403;
    }
    allow 127.0.0.1;
    allow ::1;
    # serverplane-migrate END
EOT_LINES
my $BLOCK = qr/\n[ \t]*# serverplane-migrate BEGIN\b.*?# serverplane-migrate END\n/s;
my $SERVER = qr/^[ \t]*server\s*\{/m;

# Seconds to wait until nginx has closed or opened the panel
our $PATIENCE = 10;

=head1 CLASS METHODS

=over 4

=item close( $context )

 Close the panel to others, if it isn't closed

 Return void, die when that isn't possible. Then nginx' files are as they were

=cut

sub close
{
    my ( $class, $context ) = @_;

    my $guard = $context->path( $GUARD );
    my %was = map { $_ => slurp( $_ ) } grep { -f $_ } $guard, _sites( $context );

    # An administrator's file may have told nginx already where the addresses
    # are, and it refuses to be told twice. Without these lines the panel is
    # closed as well, if not for the tools on customers' sites.
    my @contents = ( $was{$guard} // (), map { "$HEAD$_$CLOSED" } $PROXIED, '' );
    while ( defined( my $content = shift @contents )) {
        my $changed = ( $was{$guard} // '' ) ne $content;
        save( $guard, $content, 0644 ) if $changed;
        rewrite( $context, $_, \&_addLines ) and $changed = 1 for _sites( $context );
        return unless ServerPlane::Migration::Services::isActive( $context, 'nginx' );
        $context->run( [ 'nginx', '-t', '-q' ], status => \my $status );
        next if $status;

        # An earlier try may have ended after the files were changed
        ServerPlane::Migration::Services::reloadNginx( $context ) if $changed || _others( $context ) ne 'refused';
        # nginx goes on with its old processes for a moment
        my $end = time + $PATIENCE;
        while ( _others( $context ) eq 'let in' ) {
            time < $end or _putBack( $context, $guard, \%was ), die(
                "the panel still lets others in. See nginx's configuration for it, and sites of your own that lead to it\n"
            );
            sleep 1;
        }
        return;
    }

    _putBack( $context, $guard, \%was );
    die( "nginx finds faults in its configuration. See nginx -t\n" );
}

=item open( $context )

 Open the panel again. nginx is told in any case: an earlier try may have ended
 after the files were changed.

 Return void, die on failure

=cut

sub open
{
    my ( undef, $context ) = @_;

    rewrite( $context, $_, sub { $_[0] =~ s/$BLOCK//gr } ) for _sites( $context );
    remove( $context->path( $GUARD ));
    ServerPlane::Migration::Services::reloadNginx( $context );

    return unless ServerPlane::Migration::Services::isActive( $context, 'nginx' );
    my $end = time + $PATIENCE;
    while ( _others( $context ) eq 'refused' ) {
        # Somebody may have rules of their own
        return $context->say( "The panel answers this server's own address with \"403 Forbidden\". See nginx's configuration if that isn't intended." )
            if time >= $end;
        sleep 1;
    }
}

=item carryOver( $old, $new )

 For the installer

 Param string $old The content of a panel's file that is going to be replaced
 Param string $new The new one
 Return string The new one, with our lines if the old one has them

=cut

sub carryOver
{
    my ( undef, $old, $new ) = @_;

    $old =~ $BLOCK ? _addLines( $new ) : $new;
}

=item problem( $context )

 Fetch the login page from this server itself, to which the panel is never
 closed. This works with the version 1.6 too

 Return string|undef What is wrong with it

=cut

sub problem
{
    my ( undef, $context ) = @_;

    my $config = $context->config();
    my @schemes = ( $config->{'BASE_SERVER_VHOST_PREFIX'} // '' ) =~ /^https/ ? 'https' : 'http';
    # An administrator may send everybody to the other one
    push @schemes, 'https' if $schemes[0] eq 'http' && ( $config->{'PANEL_SSL_ENABLED'} // '' ) eq 'yes';

    my @problems;
    for ( @schemes ) {
        my $problem = _problemOf( _fetch( $context, $_ )) // return undef;
        push @problems, $problem;
    }
    $problems[0];
}

=item problemWhenClosed( $context )

 Before anything is changed: what problem() would say while the panel is closed,
 as far as that can be told. The administrator's rules for addresses don't count
 then, unless they are for a location, or nginx refuses somebody without them.

 Return string|undef

=cut

sub problemWhenClosed
{
    my ( $class, $context ) = @_;

    my $problem = $class->problem( $context ) // return undef;
    return $problem unless $problem =~ /ERROR 403\b/;

    for my $file ( _sites( $context )) {
        my $depth = 0;
        for ( slurp( $file ) =~ s/#.*//gr =~ /([^{};]*[{};])/g ) {
            return $problem if $depth > 1 && /^\s*deny\s/ || /^\s*return\s+403\b/;
            $depth += /\{\z/ ? 1 : /\}\z/ ? -1 : 0;
        }
    }
    undef;
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _sites( $context )

 Return list Paths of the files with the panel's server blocks, each once

=cut

sub _sites
{
    my ( $context ) = @_;

    my %files = map { realpath( $_ ) => 1 } grep { -f $_ } map { $context->path( $_ ) } expand( $context, @SITES );
    sort keys %files;
}

=item _addLines( $content )

=cut

sub _addLines
{
    $_[0] =~ s/$BLOCK//gr =~ s/($SERVER)/$1$LINES/gr;
}

=item _putBack( $context, $guard, \%was )

=cut

sub _putBack
{
    my ( $context, $guard, $was ) = @_;

    for my $file ( grep { $_ ne $guard } keys %{ $was } ) {
        rewrite( $context, $file, sub { $was->{$file} } );
    }
    defined $was->{$guard} ? save( $guard, $was->{$guard}, 0644 ) : remove( $guard );
    # It refuses what is wrong, and goes on with what it has
    eval { ServerPlane::Migration::Services::reloadNginx( $context ) };
}

=item _others( $context )

 What the panel says to somebody with this server's own address in the network.
 Without one, to somebody whose request a proxy on this server passes on

 Return string refused, let in, or silent when it can't be reached that way

=cut

sub _others
{
    my ( $context ) = @_;

    my $config = $context->config();
    my $ip = $config->{'BASE_SERVER_IP'} // '';
    ( $ip ) = grep { !/^127\./ } split ' ', $context->run( [ 'hostname', '-I' ], status => \my $ignored )
        if $ip =~ /^(?:0\.0\.0\.0|127\..*|::1?|)\z/;
    my $scheme = ( $config->{'BASE_SERVER_VHOST_PREFIX'} // '' ) =~ /^https/ ? 'https' : 'http';
    my ( undef, $errors ) = _fetch( $context, $scheme, defined $ip ? $ip : ( undef, '--header=X-Forwarded-For: 192.0.2.1' ));

    return 'let in' unless defined $errors;
    return 'refused' if $errors =~ /ERROR 403\b/;
    $errors =~ /ERROR \d|redirections? exceeded/ ? 'let in' : 'silent';
}

=item _problemOf( $page, $errors )

=cut

sub _problemOf
{
    my ( $page, $errors ) = @_;

    if ( defined $errors ) {
        my ( $reason ) = $errors =~ /(ERROR \d+: .+?)\.?$/m;
        $reason //= $errors =~ /redirections? exceeded/ ? 'it sends everybody to another address'
            : $errors =~ /Authentication Failed/ ? 'it asks for a password'
            : $errors =~ s/\s+/ /gr =~ s/^ |[. ]+\z//gr || 'wget failed';
        return "The panel's login page can't be fetched: $reason.";
    }
    return "The panel's login page shows an error of PHP." if $page =~ /\b(?:Fatal|Parse) error\b/;
    return "The panel answers, but not with its login page." unless $page =~ /<input\b[^>]*\bname="uname"/;
    undef;
}

=item _fetch( $context, $scheme [, $from [, @options ] ] )

 Param string|undef $from Address to ask from, and to ask. That of this server for
                         itself by default
 Param list @options More for wget
 Return list The panel's login page, and what wget says if it failed

=cut

sub _fetch
{
    my ( $context, $scheme, $from, @options ) = @_;

    my $config = $context->config();
    my $port = $config->{ 'BASE_SERVER_VHOST_' . uc( $scheme ) . '_PORT' } // '';
    my $host = $from;
    unless ( defined $from ) {
        my $ip = $config->{'BASE_SERVER_IP'} // '';
        # Whatever address nginx listens on, the request comes from one that is let in
        $from = $ip =~ /:/ ? '::1' : '127.0.0.1';
        $host = $ip eq '' || $ip eq '0.0.0.0' ? $from : $ip;
    }
    $host = "[$host]" if $host =~ /:/;

    my $page = $context->run(
        [
            'wget', '--no-verbose', '--output-document=-', '--no-check-certificate', '--no-proxy', '--tries=1', '--timeout=60',
            '--max-redirect=0', "--bind-address=$from", @options, '--header=Host: ' . ( $config->{'BASE_SERVER_VHOST'} // '' ),
            # As an administrator: in maintenance mode others get another page
            "$scheme://$host:$port/index.php?admin=1"
        ],
        status => \my $status, stderr => \my $errors
    );
    ( $page, $status ? $errors // '' : undef );
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
