<?php

use ServerPlane\Update\DatabaseUpdate;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/../../gui/src/Update/AbstractUpdate.php';
require_once __DIR__ . '/../../gui/src/Update/DatabaseUpdate.php';

/**
 * Update 289 gives the rows of the config table that are named after i-MSCP
 * their new names.
 */
final class DatabaseUpdateTest extends TestCase
{
    private const OLD_PORT = '9876;tcp;i-MSCP-Daemon;1;127.0.0.1';
    private const NEW_PORT = '9876;tcp;ServerPlane-Daemon;1;127.0.0.1';

    public function testRevisions(): void
    {
        $class = new ReflectionClass(DatabaseUpdate::class);
        $last = $class->getDefaultProperties()['lastUpdate'];
        $this->assertTrue($class->hasMethod("r$last"), "r$last() exists");
        $this->assertFalse($class->hasMethod('r' . ($last + 1)), "r$last() is the last one");

        $sql = file_get_contents(__DIR__ . '/../../configs/debian/default/database/database.sql');
        $this->assertStringContainsString("('DATABASE_REVISION', '$last')", $sql);
        $this->assertStringContainsString("('PORT_SERVERPLANE_DAEMON', '" . self::NEW_PORT . "')", $sql);
    }

    #[DataProvider('configs')]
    public function testUpdate289(array $before, array $after): void
    {
        $db = new PDO('sqlite::memory:');
        $db->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $db->exec('CREATE TABLE config (name varchar(191) NOT NULL PRIMARY KEY, value text NOT NULL)');
        foreach ($before as $name => $value) {
            $db->prepare('INSERT INTO config VALUES (?, ?)')->execute([$name, $value]);
        }

        $update = (new ReflectionClass(DatabaseUpdate::class))->newInstanceWithoutConstructor();
        $method = new ReflectionMethod($update, 'r289');
        foreach ($method->invoke($update) as $query) {
            // The same statement in SQLite's words
            $db->exec(str_replace('UPDATE IGNORE ', 'UPDATE OR IGNORE ', $query));
        }

        $rows = $db->query('SELECT name, value FROM config')->fetchAll(PDO::FETCH_KEY_PAIR);
        ksort($rows);
        $this->assertSame($after, $rows);
    }

    public static function configs(): array
    {
        $other = ['PORT_FTP' => '21;tcp;FTP;1;0.0.0.0'];

        return [
            'renamed'          => [
                $other + ['PORT_IMSCP_DAEMON' => self::OLD_PORT, 'IMSCP_SUPPORT_SYSTEM' => '0'],
                $other + ['PORT_SERVERPLANE_DAEMON' => self::NEW_PORT, 'SERVERPLANE_SUPPORT_SYSTEM' => '0']
            ],
            "the admin's port" => [
                ['PORT_IMSCP_DAEMON' => '1234;tcp;My daemon;0;0.0.0.0'],
                ['PORT_SERVERPLANE_DAEMON' => '1234;tcp;My daemon;0;0.0.0.0']
            ],
            'both: the new one stays' => [
                [
                    'PORT_IMSCP_DAEMON'          => self::OLD_PORT, 'PORT_SERVERPLANE_DAEMON' => '1;tcp;New;1;0.0.0.0',
                    'SERVERPLANE_SUPPORT_SYSTEM' => '1', 'IMSCP_SUPPORT_SYSTEM' => '0'
                ],
                ['PORT_SERVERPLANE_DAEMON' => '1;tcp;New;1;0.0.0.0', 'SERVERPLANE_SUPPORT_SYSTEM' => '1']
            ],
            'nothing to do'    => [$other, $other]
        ];
    }
}
