<?php

use PHPUnit\Framework\TestCase;

// Lives in gui/include/Input.php, which needs Zend's escaper
if (!function_exists('tohtml')) {
    function tohtml($string, $escapeType = 'html')
    {
        return htmlspecialchars((string)$string, ENT_QUOTES);
    }
}

require_once __DIR__ . '/../../gui/include/View.php';

final class CustomMenuTest extends TestCase
{
    private const ROW = [
        'menu_order' => '1', 'menu_name' => 'Help & more', 'menu_link' => 'https://help.test/', 'menu_target' => '_blank'
    ];

    public function testPageHasTheTargetOfTheMenu(): void
    {
        $this->assertSame([
            'order'  => '1',
            'label'  => 'Help &amp; more',
            'uri'    => 'https://help.test/',
            'target' => '_blank',
            'class'  => 'custom_link'
        ], customMenuPage(self::ROW));
    }

    /** Zend_Navigation_Page::setTarget() accepts nothing but a string or null */
    public function testMenuWithoutTargetOpensInTheSameWindow(): void
    {
        foreach (['', null] as $none) {
            $this->assertSame('_self', customMenuPage(['menu_target' => $none] + self::ROW)['target']);
        }
    }
}
