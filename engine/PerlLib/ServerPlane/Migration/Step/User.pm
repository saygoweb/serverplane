=head1 NAME

 ServerPlane::Migration::Step::User - Rename the panel's system user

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

package ServerPlane::Migration::Step::User;

use strict;
use warnings;
use ServerPlane::Compat;
use ServerPlane::Migration::Files qw/ expand move putBack rewrite saved slurp /;
use ServerPlane::Migration::Names;
use ServerPlane::Migration::Services;

=head1 DESCRIPTION

 The user and its group keep their numeric IDs, so nothing of what they own
 changes. Dovecot doesn't start with a group that doesn't exist, and Postfix
 can't answer mail then: their files follow at once, because the server may be
 restarted before the installer writes them anew.

 A user that has another name, by the configuration, keeps it.

=cut

my ( $OLD, $NEW ) = ( ServerPlane::Migration::Names::OLD_USER, ServerPlane::Migration::Names::NEW_USER );
my $CRONTABS = '/var/spool/cron/crontabs';

=head1 CLASS METHODS

=over 4

=item name( ), description( ), apply( $context ), undo( $context )

 See ServerPlane::Migration

=cut

sub name
{
    'User';
}

sub description
{
    'Rename the system user and its group';
}

sub apply
{
    my ( $class, $context ) = @_;

    if ( my $user = _only( $context, 'passwd', 'user', $OLD, $NEW )) {
        $context->run( [ 'usermod', '-l', $NEW, '-d', ServerPlane::Migration::Names::convertPath( $user->[5] ), $OLD ] );
    }
    # The installer would try to move the home of the panel's web user
    for ( _accounts( $context->path( '/etc/passwd' ))) {
        my ( $name, $home ) = @{ $_ }[0, 5];
        my $new = ServerPlane::Migration::Names::convertPath( $home );
        $context->run( [ 'usermod', '-d', $new, $name ] ) if $new ne $home;
    }
    $context->run( [ 'groupmod', '-n', $NEW, $OLD ] ) if _only( $context, 'group', 'group', $OLD, $NEW );
    $class->nameGroup( $context );
    _further( $context, $OLD, $NEW );
}

sub undo
{
    my ( undef, $context ) = @_;

    $context->run( [ 'usermod', '-l', $OLD, $NEW ] ) if _only( $context, 'passwd', 'user', $NEW, $OLD );
    # The installer gives the panel's users and the customers' another comment
    for ( _accounts( $context->backup( 'accounts/passwd' ))) {
        my ( $name, $id, $comment, $home ) = @{ $_ }[0, 2, 4, 5];
        my $is = ServerPlane::Migration::Names::account( $context, 'passwd', $name ) or next;
        $context->run( [ 'usermod', '-c', $comment, '-d', $home, $name ] )
            if $is->[2] == $id && "$is->[4]:$is->[5]" =~ /serverplane/i && "$is->[4]:$is->[5]" ne "$comment:$home";
    }
    $context->run( [ 'groupmod', '-n', $OLD, $NEW ] ) if _only( $context, 'group', 'group', $NEW, $OLD );
    _nameGroup( $context, $NEW, $OLD );
    _further( $context, $NEW, $OLD );
}

=item nameGroup( $context )

 Write the group's new name into the files of the mail services, if it has that
 name. Undoing the installer needs it too, when it has put the old files back

=cut

sub nameGroup
{
    my ( undef, $context ) = @_;

    _nameGroup( $context, $OLD, $NEW ) if ServerPlane::Migration::Names::account( $context, 'group', $NEW );
}

=back

=head1 PRIVATE FUNCTIONS

=over 4

=item _only( $context, $database, $what, $from, $to )

 Return arrayref|undef The account $from, undef if there is none. Die if there
                       are both

=cut

sub _only
{
    my ( $context, $database, $what, $from, $to ) = @_;

    my $account = ServerPlane::Migration::Names::account( $context, $database, $from ) or return undef;
    die( "There is a $what $OLD and a $what $NEW. Remove the one that isn't the panel's.\n" )
        if ServerPlane::Migration::Names::account( $context, $database, $to );
    $account;
}

=item _accounts( $file )

 Return list of arrayrefs, the fields of the lines of a file like /etc/passwd

=cut

sub _accounts
{
    map { [ split /:/, $_, -1 ] } split /\n/, slurp( $_[0] );
}

=item _nameGroup( $context, $from, $to )

=cut

sub _nameGroup
{
    my ( $context, $from, $to ) = @_;

    my $changed = 0;
    for my $file ( expand( $context, '/etc/dovecot/*.conf', '/etc/dovecot/conf.d/*.conf', '/etc/postfix/master.cf' )) {
        my $change = sub {
            $_[0] =~ s/^(\s*group\s*=\s*)\Q$from\E(?=\s*$)/$1$to/gmr =~ s/(\buser=[^\s:]+:)\Q$from\E(?=\s)/$1$to/gr;
        };
        my ( $path, $saved ) = ( $context->path( $file ), saved( $context, $file ));
        rewrite( $context, $path, $change ) or next;
        # Only the time may differ now
        putBack( $context, $file ) if $to eq $OLD && -f $saved && slurp( $saved ) eq slurp( $path );
        $changed = 1 if $file =~ /postfix/;
    }
    # Dovecot has looked the group up when it was started
    $context->run( [ 'postfix', 'reload' ] ) if $changed && ServerPlane::Migration::Services::isActive( $context, 'postfix' );
}

=item _further( $context, $from, $to )

 What else goes by the name of the user

=cut

sub _further
{
    my ( $context, $from, $to ) = @_;

    my $user = ServerPlane::Migration::Names::account( $context, 'passwd', $to );
    return unless $user;

    my ( $crontab, $new ) = map { $context->path( "$CRONTABS/$_" ) } $from, $to;
    move( $crontab, $new ) if -f $crontab;
    for ( expand( $context, '/etc/subuid', '/etc/subgid' )) {
        rewrite( $context, $context->path( $_ ), sub { $_[0] =~ s/^\Q$from\E(?=:)/$to/gmr } );
    }
}

=back

=cut

ServerPlane::Compat::loaded( __PACKAGE__ );
1;
__END__
