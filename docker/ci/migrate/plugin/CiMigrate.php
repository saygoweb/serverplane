<?php

namespace iMSCP\Plugin\CiMigrate;

use iMSCP\Plugin\AbstractPlugin;
use iMSCP\Plugin\PluginManager;

/**
 * Has a page, a table of its own, a setting, and a part in the engine
 */
class CiMigrate extends AbstractPlugin
{
    public function install(PluginManager $pluginManager)
    {
        exec_query('CREATE TABLE ci_migrate (note VARCHAR(50))');
        exec_query("INSERT INTO ci_migrate VALUES ('kept by the plugin')");
    }

    public function getRoutes()
    {
        return ['/ci-migrate' => __DIR__ . '/page.php'];
    }
}
