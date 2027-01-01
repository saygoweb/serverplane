<?php

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\Attributes\IgnoreDeprecations;
use PHPUnit\Framework\TestCase;
use ServerPlane\Config\ArrayConfig;
use ServerPlane\Config\DbConfig;
use ServerPlane\Config\FileConfig;
use ServerPlane\Database\DatabaseMySQL;

require_once __DIR__ . '/../../gui/src/Exception/Exception.php';
require_once __DIR__ . '/../../gui/src/Config/ArrayConfig.php';
require_once __DIR__ . '/../../gui/src/Config/FileConfig.php';
class_exists(DatabaseMySQL::class, false) || eval(
    // What DbConfig uses of the class, on SQLite
    'namespace ServerPlane\Database; class DatabaseMySQL {
        public $pdo;
        public function prepare($sql) { return $this->pdo->prepare($sql); }
        public function execute($stmt, $parameters = NULL) {
            if (is_string($stmt)) { return $this->pdo->query($stmt); }
            $stmt->execute((array)$parameters);
            return $stmt;
        }
    }'
);
// PHP 8 wants __serialize() next to Serializable; the panel runs on PHP 7.4
$level = error_reporting(error_reporting() & ~E_DEPRECATED);
require_once __DIR__ . '/../../gui/src/Config/DbConfig.php';
error_reporting($level);

/**
 * Settings that were renamed work by their old names, for plugins.
 *
 * Parameters are dynamic properties, which PHP 8.2 deprecates and the panel's
 * PHP 7.4 doesn't.
 */
#[IgnoreDeprecations]
final class OldSettingsTest extends TestCase
{
    public static function names(): array
    {
        $names = [];
        foreach (ArrayConfig::OLD_NAMES as $old => $new) {
            $names[$old] = [$old, $new];
        }
        return $names;
    }

    public function testListIsTheEngines(): void
    {
        $perl = file_get_contents(__DIR__ . '/../../engine/PerlLib/ServerPlane/InstalledNames.pm');
        preg_match('/^my %SETTINGS = \((.*?)^\);/ms', $perl, $list);
        preg_match_all("/^\s*(\w+)\s*=> '(\w+)'/m", $list[1], $names);
        $this->assertSame(ArrayConfig::OLD_NAMES, array_combine($names[1], $names[2]));
    }

    private function file(string $content): FileConfig
    {
        $file = tempnam(sys_get_temp_dir(), 'conf');
        file_put_contents($file, $content);
        try {
            return new FileConfig($file);
        } finally {
            unlink($file);
        }
    }

    private function db(array $rows): DbConfig
    {
        $db = new DatabaseMySQL();
        $db->pdo = new PDO('sqlite::memory:');
        $db->pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
        $db->pdo->exec('CREATE TABLE config (name varchar(191) NOT NULL PRIMARY KEY, value text NOT NULL)');
        foreach ($rows as $name => $value) {
            $db->pdo->prepare('INSERT INTO config VALUES (?, ?)')->execute([$name, $value]);
        }
        return $this->quiet($db);
    }

    // Its destructor clears the cache of a running panel
    private function quiet(DatabaseMySQL $db): DbConfig
    {
        return new class($db) extends DbConfig {
            public $connection;

            public function __construct($db)
            {
                $this->connection = $db;
                parent::__construct($db);
            }

            public function rows(): array
            {
                return $this->connection->pdo->query('SELECT name, value FROM config')
                    ->fetchAll(PDO::FETCH_KEY_PAIR);
            }

            public function __destruct()
            {
            }
        };
    }

    private function assertWorksByBothNames(ArrayConfig $config, string $old, string $new): void
    {
        $this->assertSame('one', $config[$old]);
        $this->assertSame('one', $config[$new]);
        $this->assertSame('one', $config->{$old});
        $this->assertSame('one', $config->get($old));
        $this->assertTrue(isset($config[$old]));
        $this->assertTrue(isset($config->{$old}));
        $this->assertTrue($config->exists($old));
        $this->assertSame(['FIRST', $new], array_keys($config->toArray()), 'the old name is not listed');

        $config[$old] = 'two';
        $this->assertSame('two', $config[$new]);
        $config[$new] = 'three';
        $this->assertSame('three', $config[$old]);
        $config->{$old} = 'four';
        $this->assertSame('four', $config->{$new});
        $config->set($old, 'five');
        $this->assertSame('five', $config->get($new));
        $listed = [];
        foreach ($config as $key => $value) {
            $listed[] = $key;
        }
        $this->assertNotContains($old, $listed);
        $this->assertContains($new, $listed);
    }

    private function assertAbsentUntilSet(ArrayConfig $config, string $old, string $new): void
    {
        $this->assertFalse(isset($config[$old]));
        $this->assertFalse(isset($config->{$old}));
        $this->assertFalse($config->exists($old));
        try {
            $config[$old];
            $this->fail('reading it throws');
        } catch (ServerPlane\Exception\Exception $e) {
            $this->assertStringContainsString("`$old` is missing", $e->getMessage());
        }

        $config[$old] = 'new';
        $this->assertSame('new', $config[$new]);
        unset($config[$old]);
        $this->assertFalse(isset($config[$new]));
    }

    #[DataProvider('names')]
    public function testFile(string $old, string $new): void
    {
        $this->assertWorksByBothNames($this->file("FIRST = 1\n$new = one\n"), $old, $new);
        $this->assertWorksByBothNames($this->file("FIRST = 1\n$old = one\n"), $old, $new);
        $this->assertWorksByBothNames($this->file("FIRST = 1\n$old = x\n$new = one\n"), $old, $new);
        $this->assertWorksByBothNames($this->file("FIRST = 1\n$new = one\n$old = x\n"), $old, $new);
        $this->assertAbsentUntilSet($this->file("FIRST = 1\n"), $old, $new);
    }

    #[DataProvider('names')]
    public function testDatabase(string $old, string $new): void
    {
        $this->assertWorksByBothNames($config = $this->db(['FIRST' => '1', $new => 'one']), $old, $new);
        $this->assertEquals(['FIRST' => '1', $new => 'five'], $config->rows());

        $this->assertAbsentUntilSet($config = $this->db(['FIRST' => '1']), $old, $new);
        $this->assertEquals(['FIRST' => '1'], $config->rows());
        $config[$old] = 'added';
        $this->assertEquals(['FIRST' => '1', $new => 'added'], $config->rows());
    }

    #[DataProvider('names')]
    public function testDatabaseBeforeItsUpdate(string $old, string $new): void
    {
        $config = $this->db(['FIRST' => '1', $old => 'one']);
        $this->assertSame('one', $config[$new]);

        // From the panel's cache
        $cached = $config->serialize();
        $config->unserialize($cached);
        $this->assertSame(['FIRST' => '1', $new => 'one'], $config->toArray());

        $this->assertWorksByBothNames($config, $old, $new);
        $this->assertSame('five', $config->rows()[$new], 'what is written has the new name');

        $config = $this->db(['FIRST' => '1', $old => 'x', $new => 'one']);
        $this->assertWorksByBothNames($config, $old, $new);

        $config = $this->db(['FIRST' => '1', $old => 'one']);
        unset($config[$new]);
        $this->assertEquals(['FIRST' => '1'], $config->rows(), 'it is gone by either name');
    }

    public function testMerge(): void
    {
        $file = $this->file("FIRST = 1\nSERVERPLANE_SUPPORT_SYSTEM = 1\n");
        $file->merge($this->db(['IMSCP_SUPPORT_SYSTEM' => '0'])); // as Application::mergeConfig() does
        $this->assertSame('0', $file['IMSCP_SUPPORT_SYSTEM']);
        $this->assertSame('0', $file['SERVERPLANE_SUPPORT_SYSTEM']);
        $this->assertSame(['FIRST', 'SERVERPLANE_SUPPORT_SYSTEM'], array_keys($file->toArray()));
    }

    // SGW_GraphQL reads the panel's configuration that way
    public function testCastToArray(): void
    {
        $file = $this->file("SERVERPLANE_USER = one\nFIRST = 1\nSERVERPLANE_SUPPORT_SYSTEM = 1\n");
        $file->listOldNames();
        $file->listOldNames();

        $array = (array)$file;
        $this->assertSame('1', $array['IMSCP_SUPPORT_SYSTEM'] ?? null);
        $this->assertSame('1', $array['SERVERPLANE_SUPPORT_SYSTEM']);
        $this->assertArrayNotHasKey('BACKUP_IMSCP', $array, 'a parameter that is not set');

        $file['SERVERPLANE_USER'] = 'two';
        $this->assertSame('two', ((array)$file)['IMSCP_USER']);
        $file->IMSCP_USER = 'three';
        $this->assertSame('three', $file->SERVERPLANE_USER);
        $this->assertSame(['SERVERPLANE_USER', 'FIRST', 'SERVERPLANE_SUPPORT_SYSTEM'], array_keys($file->toArray()));
    }

    public function testFileOfTheEnvironment(): void
    {
        $file = tempnam(sys_get_temp_dir(), 'conf');
        file_put_contents($file, "SERVERPLANE_USER = someone\n");
        try {
            putenv("IMSCP_CONF=$file");
            $this->assertSame('someone', (new FileConfig())['IMSCP_USER']);
        } finally {
            putenv('IMSCP_CONF');
            unlink($file);
        }
    }
}
