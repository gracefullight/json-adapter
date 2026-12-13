<?php

declare(strict_types=1);

require_once __DIR__ . '/http.php';

/**
 * Opening the configured database connections. The contract is specified
 * in docs/backend-contract.md (repository root).
 */

const JA_MAX_PAGE = 10000;


function ja_open_database(array $host): PDO
{
    $dsn = $host['dsn'] ?? '';
    if (!is_string($dsn) || $dsn === '') {
        throw new JaProblem('Server error', 500, 'server_error', 'host dsn is missing');
    }
    $options = is_array($host['options'] ?? null) ? $host['options'] : [];
    $options[PDO::ATTR_ERRMODE] = PDO::ERRMODE_EXCEPTION;
    $options[PDO::ATTR_DEFAULT_FETCH_MODE] = PDO::FETCH_ASSOC;
    if (!isset($options[PDO::ATTR_EMULATE_PREPARES])) {
        $options[PDO::ATTR_EMULATE_PREPARES] = false;
    }
    try {
        return new PDO($dsn, $host['user'] ?? null, $host['password'] ?? null, $options);
    } catch (PDOException $e) {
        throw new JaProblem('Server error', 500, 'server_error', 'database connection failed: ' . $e->getMessage());
    }
}
