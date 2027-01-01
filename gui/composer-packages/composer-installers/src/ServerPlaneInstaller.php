<?php

namespace ServerPlane\Composer;

class ServerPlaneInstaller extends AbstractInstaller
{
    protected $locations = [
        'plugin' => 'plugins/{$name}/',
        'theme'  => 'themes/{$name}/',
        'tool'   => 'public/tools/{$name}/',
    ];
}
