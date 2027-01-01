=head1 NAME

 ServerPlane::Migration::Database - The panel's databases and the SQL users, for the steps of serverplane-migrate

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

package ServerPlane::Migration::Database;

use strict;
use warnings;
use ServerPlane::Compat;
use JSON::PP ();
use ServerPlane::Migration::Files qw/ load makeDir remove save /;

=head1 DESCRIPTION

 The panel's tools keep databases of their own, whose structure the installer
 changes too. Customers' databases are never touched.

 The password is only ever in a file for root, and nothing of this is logged.

=cut

# Users that the installer makes, with a random part at the end of the name
my $OWN_USER = qr/^(?:authdaemon|dovecot|pma|proftpd|rainloop|roundcube|sasl|vlogger|vsftpd)_/;

=head1 PUBLIC FUNCTIONS

=over 4

=item databases( $context )

 Return list Names of the panel's database and of those of its tools

=cut

sub databases
{
    my ( $context ) = @_;

    my $name = $context->config()->{'DATABASE_NAME'};
    @{ $context->dbh()->selectcol_arrayref(
        'SELECT schema_name FROM information_schema.schemata WHERE schema_name IN (?, ?, ?, ?) ORDER BY schema_name',
        undef, $name, map { "${name}_$_" } qw/ pma rainloop roundcube /
    ) };
}

=item backup( $context )

 Write dumps of these databases, and how to create all SQL users

=cut

sub backup
{
    my ( $context ) = @_;

    makeDir( $context->backup( 'sql' ));
    my $program = _program( $context, qw/ mariadb-dump mysqldump / );
    my @databases;
    for my $name ( databases( $context )) {
        my $file = $context->backup( sprintf 'sql/%d.sql', scalar @databases );
        my $new = "$file.new";
        remove( $new );
        _withPassword( $context, sub {
            $context->run( [
                $program, $_[0],
                # No lock that stops customers. Not --events, which fails when the
                # event scheduler is disabled: the panel and its tools have none
                qw/ --single-transaction --quick --hex-blob --routines --triggers
                    --default-character-set=utf8mb4 -- /, $name
            ], outputTo => $new );
        } );
        _isComplete( $new ) or die( "The dump of the database $name is not complete\n" );
        rename $new, $file or die( "Couldn't rename $new to $file: $!\n" );
        push @databases, { name => $name, tables => [ _tables( $context, $name ) ] };
    }
    save( $context->backup( 'databases.json' ), _json( \@databases ));
    save( $context->backup( 'sql-users.json' ), _json( [ _users( $context ) ] ));
}

=item restore( $context )

 Make the databases and the SQL users what they were when backup() was called

=cut

sub restore
{
    my ( $context ) = @_;

    my $saved = load( $context->backup( 'databases.json' )) or die( "The backup has no databases\n" );
    my $program = _program( $context, qw/ mariadb mysql / );
    for my $number ( 0 .. $#{ $saved } ) {
        my ( $name, $tables ) = @{ $saved->[$number] }{qw/ name tables /};
        my $dbh = $context->dbh();
        $dbh->do( 'CREATE DATABASE IF NOT EXISTS ' . $dbh->quote_identifier( $name ));
        # A dump drops each of its tables before it creates it
        _withPassword( $context, sub {
            $context->run(
                [ $program, $_[0], '--default-character-set=utf8mb4', '--', $name ],
                inputFrom => $context->backup( "sql/$number.sql" )
            );
        } );

        $dbh = $context->dbh();
        my %known = map { $_ => 1 } @{ $tables };
        $dbh->do( 'SET FOREIGN_KEY_CHECKS = 0' );
        for ( @{ $dbh->selectall_arrayref(
            'SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = ?', undef, $name
        ) } ) {
            my ( $table, $type ) = @{ $_ };
            $dbh->do( sprintf 'DROP %s %s.%s', $type =~ /VIEW/ ? 'VIEW' : 'TABLE', map { $dbh->quote_identifier( $_ ) } $name, $table )
                unless $known{$table};
        }
        $dbh->do( 'SET FOREIGN_KEY_CHECKS = 1' );
    }

    my %known = map { $_->{'name'} => 1 } @{ $saved };
    my $dbh = $context->dbh();
    $dbh->do( 'DROP DATABASE ' . $dbh->quote_identifier( $_ )) for grep { !$known{$_} } databases( $context );
    _restoreUsers( $context );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _json( $data )

=cut

sub _json
{
    JSON::PP->new()->canonical()->pretty()->encode( $_[0] );
}

=item _program( $context, @names )

 MariaDB is giving its programs names of their own

 Return string Path of the first one that there is

=cut

sub _program
{
    my ( $context, @names ) = @_;

    for ( @names ) {
        my $path = $context->path( "/usr/bin/$_" );
        return $path if -x $path;
    }
    die( sprintf( "There is no %s in /usr/bin\n", join ' and no ', @names ));
}

=item _withPassword( $context, \&code )

 Param coderef \&code Gets the option that makes a program of the SQL server
                      connect as the panel does. It must be the first one

=cut

sub _withPassword
{
    my ( $context, $code ) = @_;

    my $config = $context->config();
    my %client = ( user => $config->{'DATABASE_USER'}, password => $context->databasePassword() );
    $client{'host'} = $config->{'DATABASE_HOST'} if length( $config->{'DATABASE_HOST'} // '' );
    $client{'port'} = $config->{'DATABASE_PORT'}
        if ( $client{'host'} // 'localhost' ) ne 'localhost' && length( $config->{'DATABASE_PORT'} // '' );

    my $file = $context->backup( 'client.cnf' );
    save( $file, join '', "[client]\n", map { sprintf qq{%s = "%s"\n}, $_, $client{$_} =~ s/(["\\])/\\$1/gr } sort keys %client );
    my $ok = eval { $code->( "--defaults-extra-file=$file" ); 1 };
    my $error = $@;
    remove( $file );
    $ok or die( $error );
}

=item _isComplete( $file )

 Return bool Whether the program got to the end of the dump

=cut

sub _isComplete
{
    my ( $file ) = @_;

    open my $fh, '<:raw', $file or die( "Couldn't read $file: $!\n" );
    seek $fh, -200, 2 or seek $fh, 0, 0;
    local $/;
    ( <$fh> // '' ) =~ /^-- Dump completed/m;
}

=item _tables( $context, $database )

 Return list Names of its tables and views

=cut

sub _tables
{
    my ( $context, $database ) = @_;

    @{ $context->dbh()->selectcol_arrayref(
        'SELECT table_name FROM information_schema.tables WHERE table_schema = ? ORDER BY table_name', undef, $database
    ) };
}

=item _users( $context )

 Return list of { user, host, create, grants }

=cut

sub _users
{
    my ( $context ) = @_;

    my $dbh = $context->dbh();
    my @users;
    for ( @{ $dbh->selectall_arrayref( 'SELECT User, Host FROM mysql.user ORDER BY User, Host' ) } ) {
        my ( $user, $host ) = @{ $_ };
        # MariaDB has roles in the same table
        next unless length $host;
        my $name = $dbh->quote( $user ) . '@' . $dbh->quote( $host );
        my ( $create, $grants ) = eval {
            ( scalar $dbh->selectrow_array( "SHOW CREATE USER $name" ), $dbh->selectcol_arrayref( "SHOW GRANTS FOR $name" ))
        };
        unless ( $grants ) {
            $context->say( "The grants of the SQL user $name can't be read, so they are not in the backup." );
            next;
        }
        push @users, { user => $user, host => $host, create => $create, grants => $grants };
    }
    @users;
}

=item _restoreUsers( $context )

 The statements have hashed passwords, and aren't logged

=cut

sub _restoreUsers
{
    my ( $context ) = @_;

    my $dbh = $context->dbh();
    my $self = $context->config()->{'DATABASE_USER'};
    my %now = map { ( "$_->{'user'}\@$_->{'host'}" => $_ ) } _users( $context );
    for my $was ( @{ load( $context->backup( 'sql-users.json' )) // [] } ) {
        my $is = delete $now{"$was->{'user'}\@$was->{'host'}"};
        my $name = $dbh->quote( $was->{'user'} ) . '@' . $dbh->quote( $was->{'host'} );
        next if $is && $is->{'create'} eq $was->{'create'} && "@{ $is->{'grants'} }" eq "@{ $was->{'grants'} }";

        $dbh->do( $is ? $was->{'create'} =~ s/^CREATE USER/ALTER USER/r : $was->{'create'} );
        # Without grants this connection could not give any
        $dbh->do( "REVOKE ALL PRIVILEGES, GRANT OPTION FROM $name" ) if $is && $was->{'user'} ne $self;
        $dbh->do( $_ ) for @{ $was->{'grants'} };
    }

    my %customer = map { $_ => 1 } @{ $dbh->selectcol_arrayref( 'SELECT sqlu_name FROM sql_user' ) };
    for ( grep { $_->{'user'} =~ $OWN_USER && !$customer{ $_->{'user'} } } map { $now{$_} } sort keys %now ) {
        $dbh->do( sprintf 'DROP USER %s@%s', map { $dbh->quote( $_ ) } @{ $_ }{qw/ user host /} );
    }
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
