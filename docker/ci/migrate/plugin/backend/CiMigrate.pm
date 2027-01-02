package Plugin::CiMigrate;

# Puts a header into every customer's site: it is there as long as the engine
# loads the plugin when it writes the sites

use strict;
use warnings;
use iMSCP::Database;
use iMSCP::EventManager;
use parent 'Common::SingletonClass';

sub _init
{
    my ( $self ) = @_;

    iMSCP::EventManager->getInstance()->register( 'afterHttpdBuildConf', sub {
        my ( $template, $name ) = @_;
        ${ $template } =~ s/^(\s*)(?=ServerAlias)/$1Header always set X-Plugin works\n$1/mg if $name eq 'domain.tpl';
        0;
    } );
    $self;
}

# The engine loads only plugins that have this
sub run
{
    0;
}

# The sites that are there already
sub enable
{
    my $dbh = iMSCP::Database->factory()->getRawDb();
    $dbh->do( "UPDATE $_->[0] SET $_->[1] = 'tochange' WHERE $_->[1] = 'ok'" ) for
        [ 'domain', 'domain_status' ], [ 'subdomain', 'subdomain_status' ],
        [ 'domain_aliasses', 'alias_status' ], [ 'subdomain_alias', 'subdomain_alias_status' ];
    0;
}

1;
