<?php
// Stands in for gui/include/serverplane-lib.php when UpdatePagesTest runs a panel
// page in a PHP process of its own. The page's functions exist by the time it
// requires this file, so this calls the one that is tested, prints what came
// of it and ends the page there.
//
// Environment: CHECK_FUNCTION, CHECK_CACHE_PATH.

namespace ServerPlane {
    class Registry
    {
        public static function get($index)
        {
            return ['Version' => '1.6.8', 'CHECK_FOR_UPDATES' => 1, 'DATE_FORMAT' => 'Y-m-d'];
        }
    }

    class TemplateEngine
    {
        public $vars = [];

        public function assign($name, $value = NULL)
        {
            $this->vars = array_merge($this->vars, is_array($name) ? $name : [$name => $value]);
        }
    }
}

namespace {
    define('CACHE_PATH', getenv('CHECK_CACHE_PATH'));
    define('SERVERPLANE_SETUP', true);
    require __DIR__ . '/../bootstrap.php';
    require __DIR__ . '/../../../gui/src/Update/AbstractUpdate.php';
    require __DIR__ . '/../../../gui/src/Update/VersionUpdate.php';

    $messages = [];
    function set_page_message($message, $level = 'info')
    {
        $GLOBALS['messages'][] = [$level, strip_tags($message)];
    }

    function_exists('tohtml') || eval('function tohtml($string) { return htmlspecialchars((string)$string); }');

    $tpl = new ServerPlane\TemplateEngine();
    getenv('CHECK_FUNCTION')($tpl);
    echo json_encode(['messages' => $messages, 'vars' => $tpl->vars]);
    exit;
}
