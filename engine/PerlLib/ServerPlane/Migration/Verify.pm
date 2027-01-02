=head1 NAME

 ServerPlane::Migration::Verify - Whether the server works as ServerPlane, with all that it had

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

package ServerPlane::Migration::Verify;

use strict;
use warnings;
use ServerPlane::Compat;
use JSON::PP ();
use ServerPlane::InstalledNames;
use ServerPlane::Migration::Checks;
use ServerPlane::Migration::Files qw/ expand load save saved slurp /;
use ServerPlane::Migration::Interim;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 The last thing before the way back is closed and the panel is opened. Nothing is
 changed here, except that pending work of the engine is done. Each check tells
 what is wrong, and all of them are made.

=cut

my $COUNTS = 'counts.json';
my $ROOT = '/var/www/serverplane';
my $TABLES = '/etc/postfix/serverplane';

# What the customers and the administrators have: name => tables
my %COUNTED = (
    'accounts'       => [ 'admin' ],
    'domains'        => [ 'domain' ],
    'domain aliases' => [ 'domain_aliasses' ],
    'subdomains'     => [ 'subdomain', 'subdomain_alias' ],
    'mail accounts'  => [ 'mail_users' ],
    'FTP users'      => [ 'ftp_users' ],
    'SQL databases'  => [ 'sql_database' ],
    'SQL users'      => [ 'sql_user' ]
);

# How to test the configuration of what was running: [ service, command ].
# Courier has no such test
my @TESTS = (
    [ qr/^apache2\z/, [ 'apache2ctl', 'configtest' ] ],
    [ qr/^nginx\z/, [ 'nginx', '-t', '-q' ] ],
    [ qr/^(?:bind9|named)\z/, [ 'named-checkconf' ] ],
    [ qr/^postfix\z/, [ 'postfix', 'check' ] ],
    [ qr/^dovecot\z/, [ 'doveconf', '-n' ] ]
);

my @FILES = ( '/etc/bind/named.conf*', '/etc/cron.d/*', '/etc/network/interfaces', '/etc/network/interfaces.d/*' );

=head1 PUBLIC METHODS

=over 4

=item new( $context )

 Param ServerPlane::Migration::Context $context
 Return ServerPlane::Migration::Verify

=cut

sub new
{
    my ( $class, $context ) = @_;

    bless { context => $context, failures => [] }, $class;
}

=item snapshot( )

 Write down what is counted. For the step Backup, before anything has changed

=cut

sub snapshot
{
    my ( $self ) = @_;

    save( $self->{'context'}->backup( $COUNTS ), JSON::PP->new()->canonical()->pretty()->encode( {
        counts => $self->_counts(), plugins => $self->_plugins()
    } ));
}

=item run( )

 Return list What is wrong, in sentences. Never with a customer's name: they get
             into the log

=cut

sub run
{
    my ( $self ) = @_;

    $self->{'failures'} = [];
    $self->_check( @{ $_ } ) for (
        [ 'the services', \&_checkServices ],
        [ 'the configuration of the services', \&_checkConfigurations ],
        [ 'the panel', \&_checkPanel ],
        [ "the engine's marks", \&_checkMarks ]
    );
    # Without the database all of the others would say the same
    return @{ $self->{'failures'} } unless $self->_check( 'the database', \&_checkDatabase );
    $self->_check( @{ $_ } ) for (
        [ 'the numbers of accounts', \&_checkCounts ],
        [ 'the plugins', \&_checkPlugins ],
        [ "the engine's work", \&_checkItems ],
        [ 'the addresses for mail', \&_checkMail ]
    );
    @{ $self->{'failures'} };
}

=item panelProblem( $context )

 Fetch the login page from this server itself, to which it is never closed. This
 works with the version 1.6 too

 Return string|undef What is wrong with it

=cut

sub panelProblem
{
    my ( undef, $context ) = @_;

    my ( $page, $errors ) = _fetch( $context );
    if ( defined $errors ) {
        my ( $reason ) = $errors =~ /(ERROR \d+: .+?)\.?$/m;
        return sprintf( "The panel's login page can't be fetched: %s.", $reason // ( $errors =~ s/\s+/ /gr =~ s/^ | \z//gr || 'wget failed' ));
    }
    return "The panel's login page shows an error of PHP." if $page =~ /\b(?:Fatal|Parse) error\b/;
    return "The panel answers, but not with its login page." unless $page =~ /<input\b[^>]*\bname="uname"/;
    undef;
}

=item isClosedToOthers( $context )

 Return bool Whether the panel refuses somebody whose request a proxy on this
             server passes on. That is how it is closed: see the step Close

=cut

sub isClosedToOthers
{
    my ( undef, $context ) = @_;

    my ( undef, $errors ) = _fetch( $context, '--header=X-Forwarded-For: 192.0.2.1' );
    ( $errors // '' ) =~ /ERROR 403\b/;
}

=back

=head1 PRIVATE METHODS

=over 4

=item _check( $subject, $method )

 A check that can't be made is a failure

 Return bool Whether it could be made

=cut

sub _check
{
    my ( $self, $subject, $method ) = @_;

    return 1 if eval { $self->$method(); 1 };
    ( my $reason = $@ ) =~ s/\s+\z//;
    $self->_fail( "Couldn't check $subject: $reason" );
    0;
}

sub _fail
{
    my ( $self, @texts ) = @_;

    push @{ $self->{'failures'} }, @texts;
}

=item _checkServices( )

 The new ones run, no old one is left, and customers have what they had

=cut

sub _checkServices
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    for ( ServerPlane::InstalledNames::services()) {
        my ( $old, $new ) = @{ $_ };
        $self->_fail( "The service $new doesn't run. See systemctl status $new." )
            unless ServerPlane::Migration::Services::isActive( $context, $new );
        $self->_fail( "The service $old of version 1.6 is still installed." )
            if ServerPlane::Migration::Services::hasOldUnit( $context, $old );
    }
    for ( ServerPlane::Migration::Interim->customerServices( $context )) {
        next if ServerPlane::Migration::Services::isActive( $context, $_ );
        # The installer may have removed a version of PHP, or what was replaced
        next unless $context->run( [ 'systemctl', 'show', '--property=LoadState', "$_.service" ] ) =~ /=loaded$/m;
        $self->_fail( "The service $_ doesn't run, and it did before the migration. See systemctl status $_." );
    }
}

sub _checkConfigurations
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my @services = ServerPlane::Migration::Interim->customerServices( $context );
    for ( @TESTS ) {
        my ( $service, $command ) = @{ $_ };
        next unless grep { $_ =~ $service } @services;
        my $output = $context->run( $command, status => \my $status, stderr => \my $errors );
        next unless $status;
        # named-checkconf writes to stdout
        my ( $first ) = grep { length && !/^AH00558/ } split /\n/, "$errors\n$output";
        $self->_fail( sprintf( '%s finds a fault in its configuration: %s', "@{ $command }", $first // "status $status" ));
    }
}

sub _checkPanel
{
    my ( $self ) = @_;

    my $problem = ref( $self )->panelProblem( $self->{'context'} );
    $self->_fail( "$problem See /var/log/serverplane_panel.log and the logs in /var/log/nginx." ) if defined $problem;
}

sub _checkDatabase
{
    my ( $self ) = @_;

    # With the password that the configuration has, decrypted
    $self->{'context'}->dbh()->selectrow_array( "SELECT value FROM config WHERE name = 'DATABASE_REVISION'" )
        // die( "it has no revision\n" );
}

=item _checkCounts( ), _checkPlugins( ), _checkItems( )

=cut

sub _checkCounts
{
    my ( $self ) = @_;

    my $was = $self->_snapshot()->{'counts'};
    my $is = $self->_counts();
    for ( sort keys %{ $was } ) {
        $self->_fail( "The number of $_ is $is->{$_}, and was $was->{$_} before the migration." ) if $is->{$_} != $was->{$_};
    }
}

sub _checkPlugins
{
    my ( $self ) = @_;

    my %is = map { $_ => 1 } @{ $self->_plugins() };
    $self->_fail( "The plugin $_ isn't enabled any more. See Settings / Plugins in the panel." )
        for grep { !$is{$_} } @{ $self->_snapshot()->{'plugins'} };
}

sub _checkItems
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my @problems = ServerPlane::Migration::Checks->new( $context )->items();
    if ( grep { /\d+ pending/ } @problems ) {
        $context->run( [ '/usr/bin/perl', "$ROOT/engine/serverplane-rqst-mngr" ], status => \my $ignored );
        @problems = ServerPlane::Migration::Checks->new( $context )->items();
    }
    $self->_fail( @problems );
}

=item _checkMail( )

 Postfix knows each address that has mail, and its domain. As soon as this has
 passed, it refuses for good what it doesn't know

=cut

sub _checkMail
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my $host = lc( $context->config()->{'SERVER_HOSTNAME'} // '' );
    my ( %addresses, %domains );
    for ( @{ $context->dbh()->selectall_arrayref( "SELECT mail_addr, mail_type FROM mail_users WHERE status = 'ok'" ) } ) {
        my ( $address, $type ) = ( lc $_->[0], $_->[1] );
        my ( $domain ) = $address =~ /\@([^\@]+)\z/ or next;
        # Mail for the server itself is in /etc/aliases, unless it is forwarded
        next if $domain eq $host && $type !~ /_forward/;
        $addresses{$address} = 1;
        $domains{$domain} = 1 if $domain ne $host;
    }

    my $missing = sub {
        my ( $wanted, @tables ) = @_;
        my @left = sort keys %{ $wanted };
        for my $table ( @tables ) {
            last unless @left;
            # 1: it has none of them
            my $found = $context->run( [ 'postmap', '-q', '-', "hash:$TABLES/$table" ],
                input => join( '', map { "$_\n" } @left ), status => \my $status, stderr => \my $errors
            );
            die( "postmap failed: $errors\n" ) if $status > 1 || $errors =~ /fatal/;
            my %found = map { ( lc( ( split /\t/ )[0] ) => 1 ) } split /\n/, $found;
            @left = grep { !$found{$_} } @left;
        }
        scalar @left;
    };
    my $count = $missing->( \%addresses, 'aliases' );
    $self->_fail( "Postfix doesn't know $count of the mail addresses in the database." ) if $count;
    $count = $missing->( \%domains, 'domains', 'relay_domains' );
    $self->_fail( "Postfix doesn't know $count of the domains that have mail addresses." ) if $count;
}

=item _checkMarks( )

 The engine finds its entries by these comments: with two of the same it would
 change one of them, and with an old one cron would have a job twice

=cut

sub _checkMarks
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my $cron = ServerPlane::Migration::Names::OLD_CRON;
    $self->_fail( "The jobs of version 1.6 are still in $cron." ) if -e $context->path( $cron );
    for my $path ( grep { -f $context->path( $_ ) } expand( $context, @FILES )) {
        my $content = slurp( $context->path( $path ));
        $self->_fail( "$path has entries with marks of version 1.6." )
            if ServerPlane::Migration::Names::convertMarkers( $content ) ne $content;
        # What was there twice before isn't ours
        my $saved = saved( $context, $path );
        my $was = _entries( -f $saved ? ServerPlane::Migration::Names::convertMarkers( slurp( $saved )) : '' );
        my $is = _entries( $content );
        $self->_fail( "$path has the entry $_ $is->{$_} times." )
            for grep { $is->{$_} > 1 && $is->{$_} > ( $was->{$_} // 0 ) } sort keys %{ $is };
    }
}

=item _snapshot( ), _counts( ), _plugins( )

=cut

sub _snapshot
{
    my ( $self ) = @_;

    load( $self->{'context'}->backup( $COUNTS )) // die( "The numbers from before the migration are missing\n" );
}

sub _counts
{
    my ( $self ) = @_;

    my %counts;
    for my $name ( keys %COUNTED ) {
        $counts{$name} += ( $self->{'context'}->dbh()->selectrow_array( "SELECT COUNT(*) FROM $_" ) )[0] for @{ $COUNTED{$name} };
    }
    \%counts;
}

sub _plugins
{
    my ( $self ) = @_;

    $self->{'context'}->dbh()->selectcol_arrayref( "SELECT plugin_name FROM plugin WHERE plugin_status = 'enabled' ORDER BY plugin_name" );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _fetch( $context, @options )

 Param list @options More for wget
 Return list The panel's first page, and what wget says if it failed

=cut

sub _fetch
{
    my ( $context, @options ) = @_;

    my $config = $context->config();
    my $scheme = ( $config->{'BASE_SERVER_VHOST_PREFIX'} // '' ) =~ /^https/ ? 'https' : 'http';
    my $port = $config->{ 'BASE_SERVER_VHOST_' . uc( $scheme ) . '_PORT' } // '';
    my $ip = $config->{'BASE_SERVER_IP'} // '';
    # Whatever address nginx listens on, the request comes from one that is let in
    my $from = $ip =~ /:/ ? '::1' : '127.0.0.1';
    my $host = $ip eq '' || $ip eq '0.0.0.0' ? $from : $ip;
    $host = "[$host]" if $host =~ /:/;

    my $page = $context->run(
        [
            'wget', '--no-verbose', '--output-document=-', '--no-check-certificate', '--no-proxy', '--tries=1', '--timeout=60',
            '--max-redirect=0', "--bind-address=$from", @options, "--header=Host: $config->{'BASE_SERVER_VHOST'}", "$scheme://$host:$port/"
        ],
        status => \my $status, stderr => \my $errors
    );
    ( $page, $status ? $errors // '' : undef );
}

=item _entries( $content )

 Return hashref Name of an entry => how often it begins

=cut

sub _entries
{
    my ( $content ) = @_;

    my %found;
    $found{$_}++ for $content =~ m{^[ \t]*(?:\#|//) serverplane (\[[^\]\n]*\]) entry BEGIN\b}mg;
    \%found;
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
