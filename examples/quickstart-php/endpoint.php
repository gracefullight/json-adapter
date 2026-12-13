<?php

declare(strict_types=1);

/**
 * Local endpoint wrapper for the quickstart example.
 *
 * The real PHP adapter endpoint (json_adapter.php in src/adapters/php)
 * loads its configuration from a `config.php` file beside it. In a real
 * deployment the endpoint and its config sit together in your adapter
 * directory. This example keeps the adapter referenced in place and its
 * own config here, so this tiny wrapper does the two jobs `json_adapter.php`
 * would do itself:
 *
 *   1. load the adapter sources from src/adapters/php (no copies), and
 *   2. load this folder's config.php and hand it to the same
 *      request handler the adapter endpoint uses.
 *
 * On a real site you would deploy the adapter folder as-is (endpoint and
 * config.php side by side) and point the client at that json_adapter.php.
 */

$adapterDir = __DIR__ . '/../../src/adapters/php';

require_once $adapterDir . '/src/http.php';
require_once $adapterDir . '/src/database.php';
require_once $adapterDir . '/src/query.php';

$config = require __DIR__ . '/config.php';

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$headers = ja_request_headers();

try {
    ja_check_protocol_version($headers);
    if ($method === 'GET') {
        parse_str($_SERVER['QUERY_STRING'] ?? '', $query);
        $result = ja_handle_query(
            $config,
            $method,
            $query,
            null,
            null,
            null,
            ja_request_header_value($headers, 'X-Request-Id'),
        );
    } else {
        $rawBody = file_get_contents('php://input');
        $result = ja_handle_query(
            $config,
            $method,
            [],
            $rawBody === false ? '' : $rawBody,
            ja_request_header_value($headers, 'Content-Type'),
            ja_request_header_value($headers, 'Idempotency-Key'),
            ja_request_header_value($headers, 'X-Request-Id'),
        );
    }
} catch (JaProblem $e) {
    ja_log($config, 'refused: ' . $e->errorCode, $e->getMessage());
    ja_send_problem(
        $e->status,
        ja_error_body($config, $e->title, $e->status, $e->errorCode, $e->getMessage(), $e->step),
    );
    return;
} catch (Throwable $e) {
    $detail = get_class($e) . ': ' . $e->getMessage();
    ja_log($config, 'uncaught exception', $detail);
    ja_send_problem(500, ja_error_body($config, 'Server error', 500, 'server_error', $detail));
    return;
}

$status = $result[0];
$body = $result[1];
$contentType = $result[2] ?? 'application/json; charset=utf-8';
$extraHeaders = is_array($result[3] ?? null) ? $result[3] : [];
ja_send_json($status, $body, $contentType, $extraHeaders);
