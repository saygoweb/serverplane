<?php

use iMSCP\Update\VersionUpdate;
use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

require_once __DIR__ . '/../../gui/src/Update/AbstractUpdate.php';
require_once __DIR__ . '/../../gui/src/Update/VersionUpdate.php';

/**
 * Stands in for the https stream wrapper, so that no test reaches GitHub
 */
final class FakeGitHub
{
    /** @var string|false Reply body, or false for a failed request */
    public static $reply = false;
    public static $requests = [];
    public $context;
    private $body;

    public function stream_open($path): bool
    {
        self::$requests[] = [$path, stream_context_get_options($this->context)];
        $this->body = self::$reply;
        return $this->body !== false;
    }

    public function stream_read($length): string
    {
        $chunk = (string)substr($this->body, 0, $length);
        $this->body = (string)substr($this->body, $length);
        return $chunk;
    }

    public function stream_eof(): bool
    {
        return $this->body === '';
    }

    public function stream_stat()
    {
        return false;
    }

    public function stream_set_option(): bool
    {
        return false;
    }
}

final class VersionUpdateTest extends TestCase
{
    private $cacheFile;

    public static function setUpBeforeClass(): void
    {
        defined('CACHE_PATH') || define('CACHE_PATH', sys_get_temp_dir() . '/serverplane-cache-' . getmypid());
        // Makes write_log() a no-op; there is no database to log to
        defined('IMSCP_SETUP') || define('IMSCP_SETUP', true);
        is_dir(CACHE_PATH) || mkdir(CACHE_PATH);
    }

    protected function setUp(): void
    {
        $this->cacheFile = CACHE_PATH . '/serverplane_info.json';
        @unlink($this->cacheFile);
        (new ReflectionProperty(VersionUpdate::class, 'instance'))->setValue(null, null);
        FakeGitHub::$reply = false;
        FakeGitHub::$requests = [];
        stream_wrapper_unregister('https');
        stream_wrapper_register('https', FakeGitHub::class);
    }

    protected function tearDown(): void
    {
        stream_wrapper_restore('https');
        @unlink($this->cacheFile);
    }

    public static function versionCases(): array
    {
        return [
            'same release'          => ['1.6.8', '1.6.8', false],
            'newer patch'           => ['1.6.10', '1.6.9', true],
            'newer minor'           => ['1.7.0', '1.6.9', true],
            'older release'         => ['1.6.8', '1.6.9', false],
            'installed from git'    => ['1.6.8', 'Git 1.5.x', false],
            'tag with build suffix' => ['1.6.9-2018120800', '1.6.8', false],
            'tag with a prefix'     => ['v1.6.9', '1.6.8', false],
        ];
    }

    #[DataProvider('versionCases')]
    public function testIsNewer(string $tag, string $installed, bool $expected): void
    {
        $this->assertSame($expected, VersionUpdate::isNewer($tag, $installed));
    }

    #[DataProvider('versionCases')]
    public function testIsAvailableUpdate(string $tag, string $installed, bool $expected): void
    {
        // The real registry needs Zend, which these tests do not load
        class_exists('iMSCP\\Registry', false) || eval(
            'namespace iMSCP; class Registry { public static $config;'
            . ' public static function get($index) { return self::$config; } }'
        );
        \iMSCP\Registry::$config = ['Version' => $installed];
        file_put_contents($this->cacheFile, json_encode(['tag_name' => $tag]));

        $this->assertSame($expected, VersionUpdate::getInstance()->isAvailableUpdate());
    }

    public function testParseRelease(): void
    {
        $this->assertNull(VersionUpdate::parseRelease(false));
        $this->assertNull(VersionUpdate::parseRelease(''));
        $this->assertNull(VersionUpdate::parseRelease('<html>'));
        $this->assertNull(VersionUpdate::parseRelease('"1.6.9"'));
        $this->assertNull(VersionUpdate::parseRelease('{"message":"Not Found"}'));
        $this->assertSame('1.6.9', VersionUpdate::parseRelease('{"tag_name":"1.6.9"}')['tag_name']);
    }

    public function testGetUpdateInfoAsksForTheLatestServerPlaneRelease(): void
    {
        FakeGitHub::$reply = '{"tag_name":"1.6.9"}';

        $this->assertSame(['tag_name' => '1.6.9'], VersionUpdate::getInstance()->getUpdateInfo());
        $this->assertSame(FakeGitHub::$reply, file_get_contents($this->cacheFile));

        [$url, $options] = FakeGitHub::$requests[0];
        $this->assertSame('https://api.github.com/repos/saygoweb/serverplane/releases/latest', $url);
        $this->assertContains('User-Agent: ServerPlane', $options['http']['header']);
        $this->assertSame(30, $options['http']['timeout']);
        $this->assertArrayNotHasKey('timeout', $options['http']['header']);
        // TLS verification is left at PHP's defaults
        $this->assertArrayNotHasKey('ssl', $options);
    }

    public static function badReplies(): array
    {
        return [
            'request failed' => [false, 'Unable to get update info from GitHub'],
            'not JSON'       => ['<html>', 'Invalid payload received from GitHub'],
            'not a release'  => ['{"message":"Not Found"}', 'Invalid payload received from GitHub'],
        ];
    }

    #[DataProvider('badReplies')]
    public function testGetUpdateInfoLeavesTheCacheAloneOnABadReply($reply, string $error): void
    {
        file_put_contents($this->cacheFile, '{"tag_name":"1.6.9"}');
        FakeGitHub::$reply = $reply;
        $update = VersionUpdate::getInstance();

        $this->assertFalse($update->getUpdateInfo(true));
        $this->assertSame($error, $update->getError());
        $this->assertSame('{"tag_name":"1.6.9"}', file_get_contents($this->cacheFile));
    }

    public function testGetUpdateInfoReadsAFreshCache(): void
    {
        file_put_contents($this->cacheFile, '{"tag_name":"1.6.9"}');

        $this->assertSame(['tag_name' => '1.6.9'], VersionUpdate::getInstance()->getUpdateInfo());
        $this->assertSame([], FakeGitHub::$requests);
    }

    public static function badCaches(): array
    {
        return [
            'empty'         => [''],
            'truncated'     => ['{"tag_name":'],
            'not a release' => ['{"message":"Not Found"}'],
        ];
    }

    #[DataProvider('badCaches')]
    public function testGetUpdateInfoRejectsABadCache(string $cached): void
    {
        file_put_contents($this->cacheFile, $cached);
        $update = VersionUpdate::getInstance();

        $this->assertFalse($update->getUpdateInfo());
        $this->assertSame('Invalid payload received from GitHub', $update->getError());
    }
}
