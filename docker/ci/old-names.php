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

// The loop above asks for the present file names
$old = 'iMSCP\\Assertion\\AdminCanViewImscpUpdatesAssertion'; // old name
$check(class_exists($old) && (new ReflectionClass($old))->getName()
    === 'ServerPlane\\Assertion\\AdminCanViewServerplaneUpdatesAssertion', 'a class whose own name has changed');

// A plugin's classes are loaded once, whichever namespace is asked for first.
// These plugins live in a temporary directory, not in the panel's.
$plugins = sys_get_temp_dir() . '/old-names.' . bin2hex(random_bytes(6));
mkdir($plugins, 0700);
register_shutdown_function(function () use ($plugins) {
    array_map('unlink', glob("$plugins/*/*.php"));
    array_map('rmdir', glob("$plugins/*"));
    rmdir($plugins);
});
$loader = require '/var/www/imscp/gui/vendor/autoload.php';
$loader->addPsr4('ServerPlane\\Plugin\\', $plugins);
$loader->addPsr4('iMSCP\\Plugin\\', $plugins);

$write = function ($name, $code) use ($plugins) {
    mkdir("$plugins/$name");
    file_put_contents("$plugins/$name/$name.php", "<?php\n$code\n");
};

foreach ([
    ['CiOldA', 'iMSCP', ['iMSCP', 'ServerPlane'], 'an old plugin, old name first'],
    ['CiOldB', 'iMSCP', ['ServerPlane', 'iMSCP'], 'an old plugin, new name first'],
    ['CiNewA', 'ServerPlane', ['iMSCP', 'ServerPlane'], 'a new plugin, old name first'],
    ['CiNewB', 'ServerPlane', ['ServerPlane', 'iMSCP'], 'a new plugin, new name first'],
] as [$name, $declared, $order, $what]) {
    $write($name, "namespace $declared\\Plugin\\$name;\nclass $name {}");
    $got = [];
    foreach ($order as $namespace) {
        $class = "$namespace\\Plugin\\$name\\$name";
        $got[] = class_exists($class) ? get_class(new $class()) : null;
    }
    $check($got === array_fill(0, 2, "$declared\\Plugin\\$name\\$name"), $what);
}

// Plugin A names a class of plugin B by the other namespace than B declares, in
// a type hint and with instanceof. PHP does not autoload for those, so nothing
// but the loading of the class can have declared that name.
$write('CiHintOld', "namespace iMSCP\\Plugin\\CiHintOld;\nclass CiHintOld {}");
$write('CiHintNew', "namespace ServerPlane\\Plugin\\CiHintNew;\nclass CiHintNew {}");
$old = new iMSCP\Plugin\CiHintOld\CiHintOld();
$new = new ServerPlane\Plugin\CiHintNew\CiHintNew();
$check($old instanceof ServerPlane\Plugin\CiHintOld\CiHintOld, 'instanceof the new name, for an old plugin');
$check($new instanceof iMSCP\Plugin\CiHintNew\CiHintNew, 'instanceof the old name, for a new plugin');
foreach ([
    ['a type hint by the new name, for an old plugin', $old, function (ServerPlane\Plugin\CiHintOld\CiHintOld $b) {}],
    ['a type hint by the old name, for a new plugin', $new, function (iMSCP\Plugin\CiHintNew\CiHintNew $b) {}],
] as [$what, $plugin, $hinted]) {
    try {
        $hinted($plugin);
        $check(true, $what);
    } catch (TypeError $e) {
        $check(false, "$what: " . $e->getMessage());
    }
}

// The order of PluginManager::pluginGet(), for a class without a namespace
$write('CiGlobal', 'class iMSCP_Plugin_CiGlobal {}');
$check(!class_exists('ServerPlane\\Plugin\\CiGlobal\\CiGlobal')
    && !class_exists('iMSCP\\Plugin\\CiGlobal\\CiGlobal')
    && class_exists('iMSCP_Plugin_CiGlobal'), 'a plugin class without a namespace');

// A plugin's own autoloader still gets its turn
spl_autoload_register(function ($class) {
    if ($class === 'iMSCP\\Plugin\\CiLate\\Library') {
        eval('namespace iMSCP\\Plugin\\CiLate; class Library {}');
    }
});
$check(class_exists('iMSCP\\Plugin\\CiLate\\Library')
    && class_exists('ServerPlane\\Plugin\\CiLate\\Library'), "a class from a plugin's own autoloader");

$check(!class_exists('ServerPlane\\Plugin\\CiNone\\CiNone')
    && !class_exists('iMSCP\\Plugin\\CiNone\\CiNone'), 'an unknown plugin class is still unknown');

exit($failed ? 1 : 0);
