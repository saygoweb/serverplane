<?php

use ServerPlane\Update\VersionUpdate;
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

/**
 * Takes its replies from the test instead of from GitHub
 */
final class OfflineVersionUpdate extends VersionUpdate
{
    /** @var string|false Reply body, or false for a failed request */
    public static $reply = false;
    public static $requests = 0;

    public function __construct()
    {
    }

    protected function fetchLatestRelease()
    {
        self::$requests++;
        return self::$reply;
    }
}

final class VersionUpdateTest extends TestCase
{
    private const RELEASE = '{"tag_name":"1.6.9"}';
    private const OLD_RELEASE = '{"tag_name":"1.6.8"}';

    private $cacheFile;
    private $failedFile;

    public static function setUpBeforeClass(): void
    {
        defined('CACHE_PATH') || define('CACHE_PATH', sys_get_temp_dir() . '/serverplane-cache-' . getmypid());
        // Makes write_log() a no-op; there is no database to log to
        defined('SERVERPLANE_SETUP') || define('SERVERPLANE_SETUP', true);
        is_dir(CACHE_PATH) || mkdir(CACHE_PATH);
    }

    protected function setUp(): void
    {
        $this->cacheFile = CACHE_PATH . '/serverplane_info.json';
        $this->failedFile = CACHE_PATH . '/serverplane_info.failed';
        @unlink($this->cacheFile);
        @unlink($this->failedFile);
        (new ReflectionProperty(VersionUpdate::class, 'instance'))->setValue(null, null);
        FakeGitHub::$reply = false;
        FakeGitHub::$requests = [];
        OfflineVersionUpdate::$reply = false;
        OfflineVersionUpdate::$requests = 0;
        stream_wrapper_unregister('https');
        stream_wrapper_register('https', FakeGitHub::class);
    }

    protected function tearDown(): void
    {
        stream_wrapper_restore('https');
        @unlink($this->cacheFile);
        @unlink($this->failedFile);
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
        class_exists('ServerPlane\\Registry', false) || eval(
            'namespace ServerPlane; class Registry { public static $config;'
            . ' public static function get($index) { return self::$config; } }'
        );
        \ServerPlane\Registry::$config = ['Version' => $installed];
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
        $this->assertSame(5, $options['http']['timeout']);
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
    public function testABadReplyIsReportedAndNotRepeated($reply, string $error): void
    {
        OfflineVersionUpdate::$reply = $reply;
        $update = new OfflineVersionUpdate();

        $this->assertFalse($update->getUpdateInfo());
        $this->assertSame($error, $update->getError());
        $this->assertFileExists($this->failedFile);
        $this->assertFileDoesNotExist($this->cacheFile);

        // The next page load
        $update = new OfflineVersionUpdate();
        $this->assertFalse($update->getUpdateInfo());
        $this->assertSame('Unable to get update info from GitHub', $update->getError());
        $this->assertSame(1, OfflineVersionUpdate::$requests);
    }

    #[DataProvider('badReplies')]
    public function testABadReplyFallsBackToTheOlderCachedRelease($reply): void
    {
        $this->cacheStaleRelease(self::OLD_RELEASE);
        OfflineVersionUpdate::$reply = $reply;

        // Right after the failure, then during the back-off
        for ($load = 0; $load < 2; $load++) {
            $update = new OfflineVersionUpdate();
            $this->assertSame(['tag_name' => '1.6.8'], $update->getUpdateInfo());
            $this->assertEmpty($update->getError());
            // Also when the release comes from memory
            $update->getUpdateInfo();
            $this->assertTrue($update->isCheckFailing());
        }

        $this->assertSame(1, OfflineVersionUpdate::$requests);
        $this->assertSame(self::OLD_RELEASE, file_get_contents($this->cacheFile));
    }

    public function testAStaleCacheThatIsNotAReleaseIsNotUsed(): void
    {
        $this->cacheStaleRelease('{"message":"Not Found"}');

        for ($load = 0; $load < 2; $load++) {
            $update = new OfflineVersionUpdate();
            $this->assertFalse($update->getUpdateInfo());
            $this->assertSame('Unable to get update info from GitHub', $update->getError());
        }

        $this->assertSame(1, OfflineVersionUpdate::$requests);
    }

    public function testARequestIsMadeAgainAnHourAfterAFailure(): void
    {
        OfflineVersionUpdate::$reply = self::RELEASE;

        touch($this->failedFile, time() - 3500);
        $this->assertFalse((new OfflineVersionUpdate())->getUpdateInfo());
        $this->assertSame(0, OfflineVersionUpdate::$requests);

        touch($this->failedFile, time() - 3601);
        $this->assertSame(['tag_name' => '1.6.9'], (new OfflineVersionUpdate())->getUpdateInfo());
        $this->assertSame(1, OfflineVersionUpdate::$requests);
    }

    public function testAnotherFailureStartsANewHour(): void
    {
        touch($this->failedFile, time() - 3601);

        $this->assertFalse((new OfflineVersionUpdate())->getUpdateInfo());
        $this->assertFalse((new OfflineVersionUpdate())->getUpdateInfo());
        $this->assertSame(1, OfflineVersionUpdate::$requests);
    }

    public function testASuccessClearsTheFailureMarker(): void
    {
        $this->cacheStaleRelease(self::OLD_RELEASE);
        touch($this->failedFile, time() - 3601);
        OfflineVersionUpdate::$reply = self::RELEASE;

        $this->assertSame(['tag_name' => '1.6.9'], (new OfflineVersionUpdate())->getUpdateInfo());
        $this->assertFileDoesNotExist($this->failedFile);
        $this->assertSame(self::RELEASE, file_get_contents($this->cacheFile));
    }

    public function testForceReloadBypassesTheBackOff(): void
    {
        $this->cacheStaleRelease(self::OLD_RELEASE);
        touch($this->failedFile);
        OfflineVersionUpdate::$reply = self::RELEASE;
        $update = new OfflineVersionUpdate();

        $this->assertSame(['tag_name' => '1.6.8'], $update->getUpdateInfo());
        $this->assertSame(0, OfflineVersionUpdate::$requests);
        $this->assertSame(['tag_name' => '1.6.9'], $update->getUpdateInfo(true));
        $this->assertSame(1, OfflineVersionUpdate::$requests);
        $this->assertFileDoesNotExist($this->failedFile);
        $this->assertFalse($update->isCheckFailing());
    }

    private function cacheStaleRelease(string $content): void
    {
        file_put_contents($this->cacheFile, $content);
        touch($this->cacheFile, time() - 2 * 86400);
    }

    public function testGetUpdateInfoReadsAFreshCache(): void
    {
        file_put_contents($this->cacheFile, '{"tag_name":"1.6.9"}');

        $this->assertSame(['tag_name' => '1.6.9'], VersionUpdate::getInstance()->getUpdateInfo());
        $this->assertFalse(VersionUpdate::getInstance()->isCheckFailing());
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
