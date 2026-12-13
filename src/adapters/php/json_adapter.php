<?php

declare(strict_types=1);

/**
 * JsonAdapter query endpoint. Deploy next to the built JsonAdapter script,
 * with a config.php beside it (copy config.example.php). The contract it
 * implements is docs/backend-contract.md in the repository root.
 *
 * A request without X-JA-Version, or with X-JA-Version: 3, is served; any
 * other present value is refused with 400 bad_request.
 */

require_once __DIR__ . '/src/http.php';
require_once __DIR__ . '/src/database.php';
require_once __DIR__ . '/src/query.php';

ja_run_endpoint(static function (array $config): array {
    $method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
    $headers = ja_request_headers();
    ja_check_protocol_version($headers);
    if ($method === 'GET') {
        parse_str($_SERVER['QUERY_STRING'] ?? '', $query);
        return ja_handle_query($config, $method, $query, null, null, null, ja_request_header_value($headers, 'X-Request-Id'));
    }
    $rawBody = file_get_contents('php://input');
    return ja_handle_query(
        $config,
        $method,
        [],
        $rawBody === false ? '' : $rawBody,
        ja_request_header_value($headers, 'Content-Type'),
        ja_request_header_value($headers, 'Idempotency-Key'),
        ja_request_header_value($headers, 'X-Request-Id'),
    );
}, __DIR__);
