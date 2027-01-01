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
                # What the tables are like, without a lock that stops customers
                qw/ --single-transaction --quick --hex-blob --routines --events --triggers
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

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
