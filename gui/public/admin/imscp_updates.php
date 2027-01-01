<?php
// Old name of serverplane_updates.php, kept for links in plugins and bookmarks
// until ServerPlane 2.0.0.

$query = $_SERVER['QUERY_STRING'] ?? '';
header('Location: serverplane_updates.php' . ($query === '' ? '' : "?$query"), true, 301);
