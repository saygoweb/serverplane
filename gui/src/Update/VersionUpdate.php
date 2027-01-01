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
 * @noinspection
 * PhpUnhandledExceptionInspection
 * PhpDocMissingThrowsInspection
 */

declare(strict_types=1);

namespace ServerPlane\Update;

use ServerPlane\Registry;

/**
 * Class VersionUpdate
 * @package ServerPlane\Update
 */
class VersionUpdate extends AbstractUpdate
{
    /**
     * Seconds to wait after a failed request to GitHub before the next one
     */
    const RETRY_DELAY = 3600;

    /**
     * @var VersionUpdate
     */
    protected static $instance;

    /**
     * @var array|null Update info
     */
    protected $updateInfo;

    /**
     * @var bool Whether $updateInfo is an older release, used because the last
     *           request to GitHub gave none
     */
    private $checkFailing = false;

    /**
     * Singleton - Make new unavailable
     */
    protected function __construct()
    {

    }

    /**
     * Implements Singleton design pattern
     *
     * @return VersionUpdate
     */
    public static function getInstance()
    {
        if (NULL === self::$instance) {
            self::$instance = new self();
        }

        return self::$instance;
    }

    /**
     * Whether a release tag is newer than the installed version
     *
     * Only plain X.Y.Z versions are compared, so an installation from a git
     * branch is never offered an update.
     *
     * @param string $tag Release tag
     * @param string $installed Installed version
     * @return bool
     */
    public static function isNewer(string $tag, string $installed): bool
    {
        $release = '/^\d+\.\d+\.\d+$/';
        return preg_match($release, $tag) && preg_match($release, $installed)
            && version_compare($tag, $installed, '>');
    }

    /**
     * Parse a release as returned by the GitHub API
     *
     * @param string|bool $body Reply body, or false if the request failed
     * @return array|null Release info, or null if $body is not a release
     */
    public static function parseRelease($body): ?array
    {
        $info = is_string($body) ? json_decode($body, true) : null;
        return is_array($info) && isset($info['tag_name']) ? $info : null;
    }

    /**
     * @inheritdoc
     */
    public function isAvailableUpdate()
    {
        $updateInfo = $this->getUpdateInfo();

        return is_array($updateInfo) && self::isNewer(
            (string)$updateInfo['tag_name'],
            (string)Registry::get('config')['Version']
        );
    }

    /**
     * Whether the last call of getUpdateInfo(), which isAvailableUpdate() makes
     * too, gave an older cached release because the checks are failing
     *
     * @return bool
     */
    public function isCheckFailing(): bool
    {
        return $this->checkFailing;
    }

    /**
     * @inheritdoc
     */
    public function getNextUpdate()
    {
        $updateInfo = $this->getUpdateInfo();
        if (is_array($updateInfo) && isset($updateInfo['tag_name'])) {
            list($version, $build) = array_pad(
                explode('-', $updateInfo['tag_name']), 2, '0000000000'
            );
            return "$version-$build";
        }

        // We are safe here
        return $this->getLastAppliedUpdate();
    }

    /**
     * Request the latest release from the GitHub API
     *
     * @return string|bool Reply body, or false if the request failed
     */
    protected function fetchLatestRelease()
    {
        $context = stream_context_create([
            'http' => [
                'method'           => 'GET',
                'protocol_version' => '1.1',
                'header'           => [
                    'Host: api.github.com',
                    'Accept: application/vnd.github.v3+json',
                    'User-Agent: ServerPlane',
                    'Connection: close'
                ],
                'timeout'          => 5
            ]
        ]);

        return @file_get_contents(
            'https://api.github.com/repos/saygoweb/serverplane/releases/latest',
            false,
            $context
        );
    }

    /**
     * Get the cached release when GitHub gives none, however old it is
     *
     * @param string $file Cache file
     * @param string $error Error to set if there is no usable cached release
     * @return array|bool Release info, or false if there is none
     */
    private function getOlderUpdateInfo(string $file, string $error)
    {
        $updateInfo = self::parseRelease(@file_get_contents($file));
        if ($updateInfo === null) {
            $this->setError($error);
            return false;
        }

        $this->updateInfo = $updateInfo;
        $this->checkFailing = true;
        return $this->updateInfo;
    }

    /**
     * Get update info from GitHub (using the GitHub API)
     *
     * After a failed request, no other is made for RETRY_DELAY seconds, so that
     * the pages which check for updates don't all wait for GitHub.
     *
     * @param bool $forceReload Whether data must be reloaded from Github
     * @return array|bool An array containing update info on success, false on
     *                    failure
     */
    public function getUpdateInfo($forceReload = false)
    {
        if (!$forceReload && NULL !== $this->updateInfo) {
            return $this->updateInfo;
        }

        $this->checkFailing = false;
        clearstatcache();
        $file = CACHE_PATH . '/serverplane_info.json';
        $failedFile = CACHE_PATH . '/serverplane_info.failed';
        if ($forceReload
            || !file_exists($file)
            || strtotime('+1 day', filemtime($file)) < time()
        ) {
            if (!$forceReload
                && file_exists($failedFile)
                && filemtime($failedFile) + self::RETRY_DELAY > time()
            ) {
                return $this->getOlderUpdateInfo(
                    $file, tr('Unable to get update info from GitHub')
                );
            }

            // Retrieving latest release info from GitHub
            $info = $this->fetchLatestRelease();

            // Anything but a release must not reach the cache file
            if (self::parseRelease($info) === null) {
                if (!@touch($failedFile)) {
                    write_log(
                        sprintf('Unable to create %s', $failedFile),
                        E_USER_WARNING
                    );
                }

                return $this->getOlderUpdateInfo($file, $info === false
                    ? tr('Unable to get update info from GitHub')
                    : tr('Invalid payload received from GitHub')
                );
            }

            @unlink($failedFile);

            if (file_exists($file)) {
                if (!@unlink($file)) {
                    $this->setError(tr('Unable to delete ServerPlane info file.'));
                    write_log(
                        sprintf('Unable to delete ServerPlane info file.'),
                        E_USER_ERROR
                    );
                    return false;
                }
            }

            if (@file_put_contents($file, $info, LOCK_EX) === false) {
                write_log(
                    sprintf('Unable to create ServerPlane info file.'),
                    E_USER_ERROR
                );
            } else {
                write_log(
                    sprintf('New ServerPlane info file has been created.'),
                    E_USER_NOTICE
                );
            }
        } elseif (($info = file_get_contents($file)) === false) {
            $this->setError(tr('Unable to load ServerPlane info file.'));
            write_log(sprintf(
                'Unable to load ServerPlane info file.'), E_USER_ERROR
            );
            return false;
        }

        $updateInfo = self::parseRelease($info);
        if ($updateInfo === null) {
            $this->setError(tr('Invalid payload received from GitHub'));
            return false;
        }

        $this->updateInfo = $updateInfo;
        return $this->updateInfo;
    }

    /**
     * @inheritdoc
     */
    public function getLastAppliedUpdate()
    {
        $cfg = Registry::get('config');
        if (stripos($cfg['Version'], 'git') === false) {
            return $cfg['Version'] . '-' . $cfg['Build'] ?: '0000000000';
        }

        // Case where the version in use has not been officially released
        //(eg. git branch).
        return '999.999.999-0000000000';
    }

    /**
     * @inheritdoc
     */
    public function applyUpdates()
    {
        $this->setError(
            'ServerPlane version update can be initiated through the ServerPlane installer only.'
        );
        return false;
    }

    /**
     * Singleton - Make clone unavailable
     *
     * @return void
     */
    protected function __clone()
    {

    }
}
