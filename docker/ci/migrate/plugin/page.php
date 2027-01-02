<?php
require_once 'imscp-lib.php';

$plugin = iMSCP_Registry::get('pluginManager')->pluginGet('CiMigrate');
echo $plugin->getConfigParam('greeting'), ', ', exec_query('SELECT note FROM ci_migrate')->fetchRow()['note'], "\n";
