<?php

use ServerPlane\Event\Event;
use PHPUnit\Framework\TestCase;

// Lives in gui/include/Intl.php, which needs the translator
if (!function_exists('i18n_getJsTranslations')) {
    function i18n_getJsTranslations()
    {
        return '{}';
    }
}

require_once __DIR__ . '/../../gui/src/Event/EventDescription.php';
require_once __DIR__ . '/../../gui/src/Event/Event.php';
require_once __DIR__ . '/../../gui/include/Layout.php';

final class LayoutBrandTest extends TestCase
{
    private const DEFAULT_MARK = '/themes/default/assets/images/serverplane-mark.svg';
    private const NAME = '<span class="brand-name">ServerPlane</span>';

    protected function setUp(): void
    {
        // The real registry needs Zend, which these tests do not load. The stub
        // is the one VersionUpdateTest declares, whichever test runs first.
        class_exists('ServerPlane\\Registry', false) || eval(
            'namespace ServerPlane; class Registry { public static $config;'
            . ' public static function get($index) { return self::$config; } }'
        );
        \ServerPlane\Registry::$config = [
            'DEBUG'                => 0,
            'THEME_ASSETS_VERSION' => 1,
            'USER_INITIAL_THEME'   => 'default',
            'ROOT_TEMPLATE_PATH'   => __DIR__ . '/../../gui/themes/default',
            'ISP_LOGO_PATH'        => '/ispLogos'
        ];
        $_SESSION = ['user_theme' => 'default'];

        // A notice would end up in the page
        set_error_handler(static function ($level, $message) {
            throw new ErrorException($message, 0, $level);
        }, E_NOTICE | E_WARNING);
    }

    protected function tearDown(): void
    {
        restore_error_handler();
    }

    public function testDefaultMarkIsFollowedByTheProductName(): void
    {
        $this->assertSame(self::NAME, layout_brandName(self::DEFAULT_MARK));
    }

    public function testUploadedLogoHasNoName(): void
    {
        $this->assertSame('', layout_brandName('/ispLogos/abc.png'));
    }

    public function testThemeNeedNotBeInTheSession(): void
    {
        $_SESSION = [];

        $this->assertSame(self::NAME, layout_brandName(self::DEFAULT_MARK));
        $this->assertSame('', layout_brandName('/ispLogos/abc.png'));
    }

    public function testLayoutWithoutSessionAssignsNoLogoOrName(): void
    {
        unset($_SESSION);
        $tpl = new class {
            public $vars = [];

            public function assign(array $vars): void
            {
                $this->vars = $vars;
            }

            public function parse($namespace, $name): void
            {
            }
        };

        layout_init(new Event('onTest', ['templateEngine' => $tpl]));

        $this->assertSame('', $tpl->vars['ISP_LOGO']);
        $this->assertSame('', $tpl->vars['ISP_LOGO_NAME']);
        $this->assertSame('', $tpl->vars['ISP_LOGO_ALT']);
    }
}
