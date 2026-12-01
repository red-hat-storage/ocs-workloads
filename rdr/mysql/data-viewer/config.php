<?php
// Connection settings. Every value can be overridden through the container
// environment (see data-viewer_all.yaml); defaults match what the RDR
// data writer provisions (database, table and the read-only 'dataviewer' user).
function dv_env($name, $default)
{
    $value = getenv($name);
    return ($value === false || $value === '') ? $default : $value;
}

define('DB_HOST', dv_env('DV_DB_HOST', 'mysql'));
define('DB_NAME', dv_env('DV_DB_NAME', 'mydatabase'));
define('DB_USER', dv_env('DV_DB_USER', 'dataviewer'));
define('DB_PASS', dv_env('DV_DB_PASS', 'dataviewer'));
define('DB_PORT', (int) dv_env('DV_DB_PORT', 3306));

// Table name is interpolated into SQL, so only allow plain identifiers.
$dvTable = dv_env('DV_DB_TABLE_NAME', 'WORKLOAD');
if (!preg_match('/^[A-Za-z0-9_]+$/', $dvTable)) {
    $dvTable = 'WORKLOAD';
}
define('DB_TABLE', $dvTable);

// Report failures through return values instead of PHP warnings/exceptions.
mysqli_report(MYSQLI_REPORT_OFF);

/**
 * Send an error response and stop. Scripts that serve JSON set $DV_JSON = true
 * before including this file so the browser receives parseable output.
 */
function dv_fail($message, $status = 503)
{
    global $DV_JSON;
    http_response_code($status);
    if (!empty($DV_JSON)) {
        header('Content-Type: application/json');
        echo json_encode(['error' => $message]);
    } else {
        header('Content-Type: text/plain; charset=utf-8');
        echo $message;
    }
    exit;
}

// Short connect timeout: during a failover the DB service may be unreachable
// and we want the page to report that quickly instead of hanging.
$db = mysqli_init();
$db->options(MYSQLI_OPT_CONNECT_TIMEOUT, 5);
if (!@$db->real_connect(DB_HOST, DB_USER, DB_PASS, DB_NAME, DB_PORT)) {
    dv_fail('Database connection failed: ' . mysqli_connect_error());
}
$db->set_charset('utf8mb4');
