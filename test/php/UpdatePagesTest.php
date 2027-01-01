<?php

declare(strict_types=1);

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

/**
 * What admin/serverplane_updates.php and admin/index.php say about updates, for each
 * state of the cached release. No case makes a request: the cache is fresh, or
 * a failed request is less than an hour old.
 */
final class UpdatePagesTest extends TestCase
{
    private const NEWER = '1.6.9';
    private const INSTALLED = '1.6.8';
    private const FAILED = ['static_warning', 'Unable to get update info from GitHub'];

    private $cache;

    protected function setUp(): void
    {
        $this->cache = sys_get_temp_dir() . '/serverplane-pages-' . getmypid();
        mkdir($this->cache);
    }

    protected function tearDown(): void
    {
        array_map('unlink', glob($this->cache . '/*'));
        rmdir($this->cache);
    }

    public static function states(): array
    {
        $offer = ['static_info', 'A new ServerPlane version is available'];
        $error = ['error', 'Unable to get update info from GitHub'];

        // Cached release, whether the last check failed, then what is shown:
        // the release on the updates page, and the messages of both pages
        return [
            'newer release, checks work'      => [self::NEWER, false, self::NEWER, [], [$offer]],
            'newer release, checks fail'      => [self::NEWER, true, self::NEWER, [self::FAILED], [$offer, self::FAILED]],
            'no newer release, checks work'   => [
                self::INSTALLED, false, null, [['static_info', 'No update available']], []
            ],
            'no newer release, checks fail'   => [self::INSTALLED, true, null, [self::FAILED], [self::FAILED]],
            'no cached release, checks fail'  => [null, true, null, [$error], [$error]]
        ];
    }

    #[DataProvider('states')]
    public function testPages(?string $cached, bool $failed, ?string $shown, array $updates, array $index): void
    {
        if ($cached !== null) {
            file_put_contents($this->cache . '/serverplane_info.json', json_encode([
                'tag_name' => $cached, 'published_at' => '2027-01-01T00:00:00Z', 'body' => '',
                'tarball_url' => 'tar', 'zipball_url' => 'zip'
            ]));
        }
        if ($failed) {
            touch($this->cache . '/serverplane_info.failed');
            $cached === null || touch($this->cache . '/serverplane_info.json', time() - 2 * 86400);
        }

        $page = $this->runPage('serverplane_updates.php', 'admin_generatePage');
        $this->assertSame($updates, $page['messages']);
        $this->assertSame($shown, $page['vars']['RELEASE_VERSION'] ?? null);
        $this->assertSame($shown === null, isset($page['vars']['UPDATE_INFO']));

        $this->assertSame($index, $this->runPage('index.php', 'admin_generateUpdateMessages')['messages']);
    }

    private function runPage(string $page, string $function): array
    {
        $output = shell_exec(sprintf(
            'CHECK_FUNCTION=%s CHECK_CACHE_PATH=%s %s -d include_path=%s %s 2>&1',
            $function,
            escapeshellarg($this->cache),
            escapeshellarg(PHP_BINARY),
            escapeshellarg(__DIR__ . '/stubs'),
            escapeshellarg(__DIR__ . '/../../gui/public/admin/' . $page)
        ));
        $result = json_decode((string)$output, true);
        $this->assertIsArray($result, (string)$output);
        return $result;
    }
}
