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
use ServerPlane::Migration::Panel;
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
        [ "the engine's marks", \&_checkMarks ],
        [ 'the users of jobs', \&_checkCronUsers ]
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
        next unless ServerPlane::Migration::Services::isInstalled( $context, $_ );
        $self->_fail( "The service $_ doesn't run, and it did before the migration. See systemctl status $_." );
    }
}

sub _checkConfigurations
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    $self->_fail( ServerPlane::Migration::Services::faults( $context, ServerPlane::Migration::Interim->customerServices( $context )));
}

sub _checkPanel
{
    my ( $self ) = @_;

    my $problem = ServerPlane::Migration::Panel->problem( $self->{'context'} );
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
        my $text = "The number of $_ is $is->{$_}, and was $was->{$_} before the migration.";
        $self->_fail( $text ) if $is->{$_} < $was->{$_};
        # An administrator has ways around the panel, and so has a plugin
        $self->{'context'}->say( $text ) if $is->{$_} > $was->{$_};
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

    $self->_fail( ServerPlane::Migration::Checks->new( $self->{'context'} )->settle( "$ROOT/engine/serverplane-rqst-mngr" ));
}

=item _checkMail( )

 Postfix knows each address that has mail, and its domain. As soon as this has
 passed, it refuses for good what it doesn't know. The domains of a disabled
 customer aren't there, and weren't before

=cut

sub _checkMail
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my $host = lc( $context->config()->{'SERVER_HOSTNAME'} // '' );
    my ( %addresses, %domains );
    for ( @{ $context->dbh()->selectall_arrayref(
        "SELECT mail_addr, mail_type FROM mail_users WHERE status = 'ok' AND " . ServerPlane::Migration::Checks::belongs( 'mail_users' )
    ) } ) {
        my ( $address, $type ) = ( lc $_->[0], $_->[1] );
        my ( $domain ) = $address =~ /\@([^\@]+)\z/ or next;
        # Mail for the server itself is in /etc/aliases, unless it is forwarded
        next if $domain eq $host && $type !~ /_forward/;
        $addresses{$address} = 1;
        $domains{$domain} = 1 if $domain ne $host;
    }
    delete @domains{ map { lc } @{ $context->dbh()->selectcol_arrayref( <<'EOT' ) } };
SELECT domain_name FROM domain WHERE domain_status = 'disabled'
UNION SELECT alias_name FROM domain_aliasses WHERE alias_status = 'disabled'
UNION SELECT CONCAT(subdomain_name, '.', domain_name) FROM subdomain JOIN domain USING (domain_id)
    WHERE subdomain_status = 'disabled'
UNION SELECT CONCAT(subdomain_alias_name, '.', alias_name) FROM subdomain_alias JOIN domain_aliasses USING (alias_id)
    WHERE subdomain_alias_status = 'disabled'
EOT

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

=item _checkCronUsers( )

 cron ignores a whole file that names a user who doesn't exist

=cut

sub _checkCronUsers
{
    my ( $self ) = @_;

    my $context = $self->{'context'};
    my %exists;
    # cron doesn't look at files with other names
    for my $path ( grep { m{/[\w-]+\z} && -f $context->path( $_ ) } expand( $context, '/etc/crontab', '/etc/cron.d/*' )) {
        # A mistake that was there before isn't ours
        my $saved = saved( $context, $path );
        my %was = map { $_ => 1 } -f $saved
            ? grep { $_ ne ServerPlane::Migration::Names::OLD_USER } ServerPlane::Migration::Names::cronUsers( slurp( $saved )) : ();
        my %users = map { $_ => 1 } ServerPlane::Migration::Names::cronUsers( slurp( $context->path( $path )));
        for my $user ( grep { !$was{$_} } sort keys %users ) {
            $exists{$user} //= do {
                $context->run( [ 'getent', 'passwd', $user ], status => \my $status );
                $status == 0 ? 1 : 0;
            };
            $self->_fail( "cron ignores $path, because there is no user $user. Correct the name in it." ) unless $exists{$user};
        }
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
