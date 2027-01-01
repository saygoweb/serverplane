<?php
/**
 * The panel's i-MSCP names, on an installed server: docker/ci/smoke-test.sh runs
 * this. Exits 1 if a name a plugin may use is missing or is a second class.
 */

require '/var/www/imscp/gui/include/imscp-lib.php';

$failed = 0;
$check = function ($ok, $what) use (&$failed) {
    echo $ok ? 'ok' : 'NOT OK', " - $what\n";
    $failed += $ok ? 0 : 1;
};

$app = ServerPlane\Registry::get('ServerPlane_Application');
$check($app === iMSCP\Registry::get('iMSCP_Application'), 'the application, under both registry keys');
$check($app instanceof iMSCP\Application, 'instanceof, for a class loaded before the autoloader');

// PHP does not autoload for a type hint, so these fail if nothing declared the
// old names when the class was loaded.
$event = new ServerPlane\Event\Event('x');
try {
    (function (iMSCP\Event\Event $a, iMSCP_Events_Event $b) {})($event, $event);
    $check(true, 'type hints');
} catch (TypeError $e) {
    $check(false, 'type hints: ' . $e->getMessage());
}

$check(iMSCP_Events_Aggregator::getInstance() === ServerPlane\Event\EventAggregator::getInstance(), 'one event aggregator');
$check(get_class(new iMSCP\Event\Event('x')) === 'ServerPlane\Event\Event', 'get_class() gives the new name');
$check(!class_exists('iMSCP\NoSuchClass'), 'an unknown class is still unknown');

$src = '/var/www/imscp/gui/src/';
$files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($src, FilesystemIterator::SKIP_DOTS));
$missing = [];
$count = 0;
foreach ($files as $file) {
    if ($file->getExtension() !== 'php') {
        continue;
    }
    $count++;
    $class = 'iMSCP\\' . strtr(substr($file->getPathname(), strlen($src), -4), '/', '\\');
    if (!class_exists($class) && !interface_exists($class) && !trait_exists($class)) {
        $missing[] = $class;
    }
}
$check($count > 50 && !$missing, "$count classes by their old names " . implode(', ', $missing));

exit($failed ? 1 : 0);
