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
        'iMSCP_Validate_Uri'                       => 'ServerPlane\\Validate\\Uri',
        // Classes whose own name has changed, not only the namespace
        'iMSCP\\Assertion\\AdminCanViewImscpUpdatesAssertion'
                                                   => 'ServerPlane\\Assertion\\AdminCanViewServerplaneUpdatesAssertion'
    ];

    /**
     * Attach the autoloader that makes core classes known under their old names.
     *
     * PHP does not autoload for type hints and instanceof, so an old name must
     * exist as soon as its class does: whenever a core class is loaded, its
     * aliases are declared with it. It is prepended, to run before Composer's.
     *
     * @return void
     */
    public static function register(): void
    {
        $classLoader = self::getClassLoader();
        $srcDir = realpath(__DIR__ . '/..') . DIRECTORY_SEPARATOR;
        $legacy = [];
        foreach (self::$map as $old => $new) {
            $legacy[$new][] = $old;
        }

        spl_autoload_register(
            function (string $class) use ($classLoader, $srcDir, $legacy) {
                if (isset(self::$map[$class])) {
                    class_exists(self::$map[$class]);
                    return;
                }

                if (strncmp($class, 'iMSCP\\', 6) === 0) {
                    $new = 'ServerPlane\\' . substr($class, 6);
                    if (self::isCore($classLoader, $srcDir, $new)) {
                        class_exists($new);
                    } elseif (strncmp($class, 'iMSCP\\Plugin\\', 13) === 0) {
                        self::loadPluginClass($classLoader, $class, $new);
                    }
                    return;
                }

                if (strncmp($class, 'ServerPlane\\', 12) !== 0) {
                    return;
                }

                if (self::isCore($classLoader, $srcDir, $class)) {
                    $classLoader->loadClass($class);
                    self::aliasCore($class, $legacy[$class] ?? []);
                } elseif (strncmp($class, 'ServerPlane\\Plugin\\', 19) === 0) {
                    self::loadPluginClass(
                        $classLoader, $class, 'iMSCP\\' . substr($class, 12)
                    );
                }
            },
            true,
            true
        );

        // The classes that brought us here were loaded before the autoloader
        foreach (array_merge(
            get_declared_classes(), get_declared_interfaces(), get_declared_traits()
        ) as $class) {
            if (strncmp($class, 'ServerPlane\\', 12) === 0
                && self::isCore($classLoader, $srcDir, $class)
            ) {
                self::aliasCore($class, $legacy[$class] ?? []);
            }
        }
    }

    /**
     * Declare the old names of a loaded core class.
     *
     * @param string $class
     * @param string[] $legacy iMSCP_* names of the class
     * @return void
     */
    private static function aliasCore(string $class, array $legacy): void
    {
        $legacy[] = 'iMSCP\\' . substr($class, 12);
        foreach ($legacy as $old) {
            self::alias($class, $old);
        }
    }

    /**
     * Load a class of a plugin, once, under both of its names.
     *
     * A plugin declares its classes in one of the two namespaces, and Composer
     * maps both to the same files: left to it, asking for the other name would
     * include the file again.
     *
     * @param ClassLoader $classLoader
     * @param string $class Requested class
     * @param string $twin Its name in the other namespace
     * @return void
     */
    private static function loadPluginClass(
        ClassLoader $classLoader, string $class, string $twin
    ): void
    {
        if (!self::isDeclared($twin)) {
            $file = $classLoader->findFile($class);
            if ($file === false) {
                return; // A later autoloader may know it
            }

            if (!in_array(realpath($file), get_included_files(), true)) {
                $classLoader->loadClass($class);
            }

            if (!self::isDeclared($class) && !self::isDeclared($twin)) {
                // The file declares something else, such as iMSCP_Plugin_*:
                // keep Composer, which comes next, from including it again
                $classLoader->addClassMap([$class => false]);
            }
        }

        // Both names now: PHP does not ask for the other one later, when it is
        // in a type hint or instanceof
        if (self::isDeclared($twin)) {
            self::alias($twin, $class);
        } elseif (self::isDeclared($class)) {
            self::alias($class, $twin);
        }
    }

    /**
     * Give a loaded class another name, unless that name is taken.
     *
     * @param string $class
     * @param string $alias
     * @return void
     */
    private static function alias(string $class, string $alias): void
    {
        if (!self::isDeclared($alias)) {
            class_alias($class, $alias);
        }
    }

    /**
     * Is there a class, interface or trait of this name already?
     *
     * @param string $name
     * @return bool
     */
    private static function isDeclared(string $name): bool
    {
        return class_exists($name, false) || interface_exists($name, false)
            || trait_exists($name, false);
    }

    /**
     * Is the given class one of the panel's own?
     *
     * @param ClassLoader $classLoader
     * @param string $srcDir
     * @param string $class
     * @return bool
     */
    private static function isCore(
        ClassLoader $classLoader, string $srcDir, string $class
    ): bool
    {
        $file = $classLoader->findFile($class);

        return $file !== false
            && strncmp((string)realpath($file), $srcDir, strlen($srcDir)) === 0;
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
}
