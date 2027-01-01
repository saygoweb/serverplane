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

/**
 * @noinspection PhpDocMissingThrowsInspection PhpUnhandledExceptionInspection
 */

declare(strict_types=1);

namespace ServerPlane\Config;

use ArrayAccess;
use ServerPlane\Exception\Exception;
use ReflectionObject;
use ReflectionProperty;

/**
 * Class ArrayConfig
 *
 * This class provides an interface to manage easily a set of configuration
 * parameters from an array.
 *
 * This class implements the ArrayAccess and Iterator interfaces to improve
 * the access to the configuration parameters.
 *
 * With this class, you can access to your data like:
 *
 * - An array
 * - Via object properties
 * - Via setter and getter methods
 *
 * The old name of a renamed parameter works like the new one. It is not listed,
 * except after listOldNames(), and never by toArray().
 *
 * @package ServerPlane\Config
 */
class ArrayConfig implements ArrayAccess
{
    /**
     * Parameters that were renamed, by their old names. Plugins may use those
     * until ServerPlane 2.0.0. The same list is in
     * engine/PerlLib/ServerPlane/InstalledNames.pm
     */
    const OLD_NAMES = [
        'IMSCP_USER'           => 'SERVERPLANE_USER', // old name
        'IMSCP_GROUP'          => 'SERVERPLANE_GROUP', // old name
        'IMSCP_HOMEDIR'        => 'SERVERPLANE_HOMEDIR', // old name
        'BACKUP_IMSCP'         => 'BACKUP_SERVERPLANE', // old name
        'PORT_IMSCP_DAEMON'    => 'PORT_SERVERPLANE_DAEMON', // old name
        'IMSCP_SUPPORT_SYSTEM' => 'SERVERPLANE_SUPPORT_SYSTEM' // old name
    ];

    /**
     * @var bool Whether listOldNames() is at work
     */
    private static $listing = false;

    /**
     * Loads all configuration parameters from an array
     *
     * @param array $parameters Configuration parameters
     */
    public function __construct(array $parameters)
    {
        foreach ($parameters as $parameter => $value) {
            $this->{$parameter} = $value;
        }
    }

    /**
     * Get the new name of a configuration parameter
     *
     * @param mixed $key Configuration parameter key name, old or new
     * @return mixed
     */
    protected static function newName($key)
    {
        return self::OLD_NAMES[$key] ?? $key;
    }

    /**
     * PHP overloading on inaccessible members
     *
     * @param string $key Configuration parameter key name
     * @return mixed Configuration parameter value
     */
    public function __get($key)
    {
        if (self::$listing) {
            // Only in here does PHP let a reference make a property, in a class
            // that has this method
            $this->{$key} = &$this->{static::newName($key)};
        }

        return $this->get($key);
    }

    /**
     * Make a property for the old name of each parameter that has one
     *
     * For plugins that turn this object into an array with a cast, which sees
     * the properties only. Each is a reference to the one by the new name.
     *
     * @return void
     */
    public function listOldNames()
    {
        self::$listing = true;
        try {
            foreach (self::OLD_NAMES as $old => $new) {
                if (property_exists($this, $new) && !property_exists($this, $old)) {
                    $this->{$old};
                }
            }
        } finally {
            self::$listing = false;
        }
    }

    /**
     * PHP overloading on inaccessible members
     *
     * @param string $key Configuration parameter key name
     * @param mixed $value Configuration parameter value
     * @return void
     */
    public function __set($key, $value)
    {
        $this->{static::newName($key)} = $value;
    }

    /**
     * PHP isset() overloading on inaccessible members
     *
     * @param string $key Configuration parameter key name
     * @return boolean
     */
    public function __isset($key)
    {
        $name = static::newName($key);
        return $name !== $key && isset($this->{$name});
    }

    /**
     * PHP unset() overloading on inaccessible members
     *
     * @param string $key Configuration parameter key name
     * @return void
     */
    public function __unset($key)
    {
        $this->del($key);
    }

    /**
     * Getter method to retrieve a configuration parameter value
     *
     *
     * @param string $key Configuration parameter key name
     * @return mixed Configuration parameter value
     */
    public function get($key)
    {
        $name = static::newName($key);
        if (!$this->exists($name)) {
            throw new Exception("Configuration variable `$key` is missing.");
        }

        return $this->$name;
    }

    /**
     * Checks whether configuration parameters exists.
     *
     * @param string $key Configuration parameter key name
     * @return boolean TRUE if configuration parameter exists, FALSE otherwise
     */
    public function exists($key)
    {
        return property_exists($this, static::newName($key));
    }

    /**
     * Deletes a configuration parameters
     *
     * @param string $key Configuration parameter key name
     * @return void
     */
    public function del($key)
    {
        unset($this->{static::newName($key)});
    }

    /**
     * Merge the given configuration object
     *
     * All keys in this object that don't exist in the second object will be
     * left untouched.
     *
     * This method is not recursive.
     *
     * @param ArrayConfig $config
     * @return void
     */
    public function merge(ArrayConfig $config)
    {
        foreach ($config as $key => $value) {
            $this->set($key, $value);
        }
    }

    /**
     * Sets a configuration parameter
     *
     * @param string $key Configuration parameter key name
     * @param mixed $value Configuration parameter value
     * @return void
     */
    public function set($key, $value)
    {
        $this->{static::newName($key)} = $value;
    }

    /**
     * Return an associative array that contains all configuration parameters
     *
     * @return array Array that contains configuration parameters
     */
    public function toArray()
    {
        $ref = new ReflectionObject($this);
        $properties = $ref->getProperties(ReflectionProperty::IS_PUBLIC);
        $array = [];

        foreach ($properties as $property) {
            $name = $property->name;
            if (!isset(self::OLD_NAMES[$name])) {
                $array[$name] = $this->{$name};
            }
        }

        return $array;
    }

    /**
     * Assigns a value to the specified offset
     *
     * @param mixed $offset The offset to assign the value to
     * @param mixed $value The value to set.
     * @return void
     */
    public function offsetSet($offset, $value)
    {
        $this->set($offset, $value);
    }

    /**
     * Returns the value at specified offset
     *
     * @param mixed $offset The offset to retrieve
     * @return mixed Offset value
     * @throws Exception
     */
    public function offsetGet($offset)
    {
        return $this->get($offset);
    }

    /**
     * Whether or not an offset exists
     *
     * @param mixed $offset An offset to check for existence
     * @return boolean TRUE on success or FALSE on failure
     */
    public function offsetExists($offset)
    {
        return $this->exists($offset);
    }

    /**
     * Unset an offset
     *
     * @param mixed $offset The offset to unset
     * @return void
     */
    public function offsetUnset($offset)
    {
        unset($this->{$offset});
    }
}
