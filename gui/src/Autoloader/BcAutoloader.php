<?php
/**
 * i-MSCP - internet Multi Server Control Panel
 * Copyright (C) 2010-2019 by Laurent Declercq <l.declercq@nuxwin.com>
 *
 * This program is free software; you can redistribute it and/or
 * modify it under the terms of the GNU General Public License
 * as published by the Free Software Foundation; either version 2
 * of the License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.
 */

declare(strict_types=1);

namespace ServerPlane\Autoloader;

use ArrayObject;
use Composer\Autoload\ClassLoader;
use RuntimeException;

/**
 * Class BcAutoloader - Alias legacy i-MSCP classes/interfaces to the news
 * @package ServerPlane\Autoloader
 */
class BcAutoloader
{
    /**
     * @var array Maps legacy i-MSCP classes/interface to the news
     */
    private static $map = [
        // library/iMSCP
        'iMSCP_Application'                        => 'ServerPlane\\Application',
        'iMSCP_Authentication'                     => 'ServerPlane\\Authentication\\AuthService',
        'iMSCP_Database'                           => 'ServerPlane\\Database\\DatabaseMySQL',
        'iMSCP_Events'                             => 'ServerPlane\\Event\\Events',
        'iMSCP_Exception'                          => 'ServerPlane\\Exception\\Exception',
        'iMSCP_Net'                                => 'ServerPlane\\Net',
        'iMSCP_PHPini'                             => 'ServerPlane\\PhpEditor',
        'iMSCP_Registry'                           => 'ServerPlane\\Registry',
        'iMSCP_Services'                           => 'ServerPlane\\Services',
        'iMSCP_SystemInfo'                         => 'ServerPlane\\SystemInfo',
        'iMSCP_Update'                             => 'ServerPlane\\Update\\AbstractUpdate',
        'iMSCP_Validate'                           => 'ServerPlane\\Validate\\CommonValidation',
        'iMSCP_pTemplate'                          => 'ServerPlane\\TemplateEngine',
        // library/iMSCP/Authentication
        'iMSCP_Authentication_AuthEvent'           => 'ServerPlane\\Authentication\\AuthEvent',
        'iMSCP_Authentication_Result'              => 'ServerPlane\\Authentication\\AuthResult',
        // library/iMSCP/Config
        'iMSCP_Config_Handler_Db'                  => 'ServerPlane\\Config\\DbConfig',
        'iMSCP_Config_Handler_File'                => 'ServerPlane\\Config\\FileConfig',
        'iMSCP_Config_Handler'                     => 'ServerPlane\\Config\\ArrayConfig',
        // library/iMSCP/Database
        'iMSCP_Database_Events_Database'           => 'ServerPlane\\Database\\DatabaseEvent',
        'iMSCP_Database_Events_Statement'          => 'ServerPlane\\Database\\DatabaseStatementEvent',
        'iMSCP_Database_ResultSet'                 => 'ServerPlane\\Database\\DatabaseResultSet',
        // library/iMSCP/Events
        'iMSCP_Events_Listener_Exception'          => 'ServerPlane\\Event\\Listener\\ListenerException',
        'iMSCP_Events_Listener_PriorityQueue'      => 'ServerPlane\\Event\\Listener\\PriorityQueue',
        'iMSCP_Events_Listener_ResponseCollection' => 'ServerPlane\\Event\\Listener\\ResponseCollection',
        'iMSCP_Events_Listener_SplPriorityQueue'   => 'ServerPlane\\Event\\Listener\\SplPriorityQueue',
        'iMSCP_Events_Manager_Exception'           => 'ServerPlane\\Event\\EventManagerException',
        'iMSCP_Events_Manager_Interface'           => 'ServerPlane\\Event\\EventManagerInterface',
        'iMSCP_Events_Aggregator'                  => 'ServerPlane\\Event\\EventAggregator',
        'iMSCP_Events_Description'                 => 'ServerPlane\\Event\\EventDescription',
        'iMSCP_Events_Event'                       => 'ServerPlane\\Event\\Event',
        'iMSCP_Events_Exception'                   => 'ServerPlane\\Event\\EventException',
        'iMSCP_Events_Listener'                    => 'ServerPlane\\Event\\Listener\\EventListener',
        'iMSCP_Events_Manager'                     => 'ServerPlane\\Event\\EventManager',
        // library/iMSCP/Exception
        'iMSCP_Exception_Writer_Abstract'          => 'ServerPlane\\Exception\\AbstractExceptionWriter',
        'iMSCP_Exception_Writer_Browser'           => 'ServerPlane\\Exception\\BrowserExceptionWriter',
        'iMSCP_Exception_Writer_Mail'              => 'ServerPlane\\Exception\\MailExceptionWriter',
        'iMSCP_Exception_Database'                 => 'ServerPlane\\Database\\DatabaseException',
        'iMSCP_Exception_Event'                    => 'ServerPlane\\Exception\\ExceptionEvent',
        'iMSCP_Exception_Handler'                  => 'ServerPlane\\Exception\\ExceptionHandler',
        'iMSCP_Exception_Production'               => 'ServerPlane\\Exception\\ProductionException',
        // library/iMSCP/Filter
        'iMSCP_Filter_Compress_Gzip'               => 'ServerPlane\\Filter\\GzipFilter',
        // library/iMSCP/I18n
        'iMSCP_I18n_Parser_Exception'              => 'ServerPlane\\I18n\\ParserException',
        'iMSCP_I18n_Parser_Gettext'                => 'ServerPlane\\I18n\\GettextParser',
        // library/iMSCP/Plugin
        'iMSCP_Plugin_Exception_ActionStopped'     => 'ServerPlane\\Plugin\\PluginActionStoppedException',
        'iMSCP_Plugin_Action'                      => 'ServerPlane\\Plugin\\AbstractPlugin',
        'iMSCP_Plugin_Bruteforce'                  => 'ServerPlane\\Plugin\\BruteForce',
        'iMSCP_Plugin_Exception'                   => 'ServerPlane\\Plugin\\PluginException',
        'iMSCP_Plugin_Manager'                     => 'ServerPlane\\Plugin\\PluginManager',
        // library/iMSCP/Update
        'iMSCP_Update_Database'                    => 'ServerPlane\\Update\\DatabaseUpdate',
        'iMSCP_Update_Exception'                   => 'ServerPlane\\Update\\UpdateException',
        'iMSCP_Update_Version'                     => 'ServerPlane\\Update\\VersionUpdate',
        // library/iMSCP/Uri
        'iMSCP_Uri_Exception'                      => 'ServerPlane\\Uri\\UriException',
        'iMSCP_Uri_Redirect'                       => 'ServerPlane\\Uri\\UriRedirect',
        // library/iMSCP/Utility
        'iMSCP_Utility_OpcodeCache'                => 'ServerPlane\\Utility\\OpcodeCache',
        // library/iMSCP/Validate
        'iMSCP_Validate_Uri'                       => 'ServerPlane\\Validate\\Uri'
    ];

    /**
     * Attach autoloaders for managing legacy i-MSCP core artifacts.
     *
     * We attach two autoloaders:
     *
     * - The first autoloader is prepended to the stack of autoloaders to handle
     *   new classes and add aliases for legacy classes. PHP expects any
     *   interfaces implemented, classes extended, or traits used when declaring
     *   class_alias() to exist and/or be autoloadable already at the time of
     *   declaration. If not, it will raise a fatal error. This autoloader helps
     *   mitigate errors in such situation.
     *
     * - The second autoloader is appended to the stack of autoloaders to create
     *   aliases for legacy classes.
     *
     * @return void
     */
    public static function register(): void
    {
        $loaded = new ArrayObject(array());

        spl_autoload_register(self::createPrependAutoloader(
            self::getClassLoader(),
            $loaded
        ), true, true);

        spl_autoload_register(
            self::createAppendAutoloader($loaded), true, true
        );
    }

    /**
     * Get composer autoloader.
     *
     * @return ClassLoader
     * @throws RuntimeException
     */
    private static function getClassLoader()
    {
        if (file_exists(__DIR__ . '/../../vendor/autoload.php')) {
            return include __DIR__ . '/../../vendor/autoload.php';
        }

        throw new RuntimeException("Couldn't get composer autoloader.");
    }

    /**
     * Create autoloader to handles new classes and add aliases for legacy
     * classes.
     *
     * @param ClassLoader $classLoader
     * @param ArrayObject $loaded
     * @return callable
     */
    private static function createPrependAutoloader(
        ClassLoader $classLoader, ArrayObject $loaded
    ): callable
    {
        return function ($class) use ($classLoader, $loaded) {
            if (isset($loaded[$class])) {
                return;
            }

            if (false === ($legacy = array_search($class, static::$map))) {
                return;
            }

            if ($classLoader->loadClass($class)) {
                class_alias($class, $legacy);
            }
        };
    }

    /**
     * Create autoloader to create aliases for legacy classes.
     *
     * @param ArrayObject $loaded
     * @return callable
     */
    private static function createAppendAutoloader(
        ArrayObject $loaded
    ): callable
    {
        return function ($class) use ($loaded) {
            if (!isset(self::$map[$class])) {
                return;
            }

            $alias = self::$map[$class];
            $loaded[$alias] = true;

            if (class_exists($alias)
                || interface_exists($alias)
                || trait_exists($alias)
            ) {
                class_alias($alias, $class);
            }
        };
    }
}
