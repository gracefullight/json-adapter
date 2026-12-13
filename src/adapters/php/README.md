# PHP adapter

The reference implementation of the JsonAdapter backend contract
([../../../docs/backend-contract.md](../../../docs/backend-contract.md)) in plain PHP:
8.2 or newer, PDO with prepared statements, no framework, and no Composer
runtime dependency. It serves one protocol from one pair of endpoint files:
no `X-JA-Version` header, or `X-JA-Version: 3`, is served, and any other
present value is refused with `400 bad_request`. The API is also described
as an OpenAPI 3.1 document ([../../../docs/openapi.yaml](../../../docs/openapi.yaml))
that every adapter must conform to; `tests/OpenApiConformanceTest.php`
validates this adapter's real responses against it.

## Files

| Path | What it is |
| --- | --- |
| `json_adapter.php` | query endpoint (GET/POST) |
| `upload.php` | upload endpoint (multipart POST) |
| `config.example.php` | documented configuration; copy to `config.php` |
| `src/http.php` | request parsing, JSON responses, logging, auth hook, version selection |
| `src/database.php` | opening the configured PDO connections |
| `src/query.php` | query engine: named queries/params, filters, strict paging |
| `src/check.php` | configuration check: validates every query definition ahead of requests |
| `bin/check-config.php` | command-line check script (deploy step): prints problems, exits non-zero when any exist |
| `src/upload_handler.php` | upload policy |
| `tests/` | PHPUnit suite |

## Setup

1. Deploy this folder (or copy its files) to the directory the built
   JsonAdapter script is served from — the client calls
   `<script dir>/json_adapter.php` and `<script dir>/upload.php`.
2. Copy `config.example.php` to `config.php` and fill in the DSN and the
   query allowlist. `config.php` is git-ignored; never commit credentials.
3. Point `auth.hook` at your session and same-origin/token check. While it
   is `null`, the adapter refuses every write and every upload; reads still
   run, unauthenticated — configure the hook if a query must not be exposed
   to anonymous users.
4. Make sure PHP can write to the configured upload directories, and that
   they live outside the web root (or have script execution disabled).
5. php.ini expectations: the `pdo_*` extension for your database plus
   `pdo_sqlite` for the tests, `fileinfo` enabled, and
   `upload_max_filesize`/`post_max_size` at or above the largest `max_size`
   you configure.
6. Check the configuration as a deploy step, before requests arrive:

   ```bash
   php src/adapters/php/bin/check-config.php path/to/config.php
   ```

   It validates every query definition (kinds, connections, SQL,
   placeholders, declared parameters, `{filters}` markers, filter columns,
   engine-generated parameter names, idempotency table names and the paging
   dialect) and prints one plain sentence per problem, prefixed with the
   query name. It exits non-zero while any problem exists, so a deploy
   script can refuse a broken configuration; it never opens a database
   connection. A broken query still answers its usual 500 when a request
   for it arrives — the check only reports it earlier (contract Part B,
   "configuration check").

## Config

`config.example.php` documents every key with comments. The short version:

- `hosts.<name>` — DSN, credentials and per-connection tables (such as the
  idempotency table for keyed writes). Each query names its connection.
- `queries.<name>` — the allowlist: `kind` (`read` or `write`), `connection`,
  `sql` (with named `:name` placeholders), `params` (the allowed parameter
  names) and `filters` (the columns dynamic conditions may use). A query
  that accepts dynamic conditions contains the `{filters}` marker exactly
  once, directly after `WHERE`; the adapter replaces it with the validated
  conditions, or with `1 = 1` when there are none. Filters sent to a query
  without the marker are refused.
- `paging` — `default_size` and `max_size` for reads. The client sends
  `page`/`size` (see "Paging" below); both values are capped. The optional
  `max_rows` caps the rows of an unpaged read (see "Paging" below); unset
  means no cap.
- `uploads.folders` — the client folder name mapped to a server directory
  and an optional public URL.
- `uploads.types` — allowed extensions, MIME types, `max_size` and image
  dimension limits, keyed by the client `type` hint.

## Auth hook

```php
'auth' => [
    'hook' => function (array $context): ?bool {
        // Read-and-close: session_start() without releasing the lock
        // makes PHP serialize every later request from this user until
        // this script ends. The hook only reads the session, so release
        // the lock at once and let parallel requests run.
        session_start(['read_and_close' => true]);
        if (empty($_SESSION['user'])) {
            return null;
        }
        if ($context['operation'] === 'read') {
            return true;
        }
        // Writes must come from this site. Compare the exact origin
        // (scheme + host + port), never a prefix: a prefix check would
        // let https://your-site.example.evil.com through.
        $allowedOrigins = ['https://your-site.example'];
        $origin = $context['headers']['Origin'] ?? '';
        if ($origin === '' && isset($context['headers']['Referer'])) {
            $parts = parse_url($context['headers']['Referer']);
            $origin = isset($parts['scheme'], $parts['host'])
                ? $parts['scheme'] . '://' . $parts['host']
                  . (isset($parts['port']) ? ':' . $parts['port'] : '')
                : '';
        }
        return $origin !== '' && in_array($origin, $allowedOrigins, true);
    },
],
```

It runs for every query request and every upload, and returns one of three
values (see below). On writes, enforce same-origin by comparing the exact origin — the
`Origin` header, or the scheme + host + port parsed from `Referer` — against
a configured allowlist (a prefix check such as
`str_starts_with($origin, 'https://your-site.example')` is bypassed by
`https://your-site.example.evil.com`), or require a per-session token.
`x-ja-callfrom` is client-controlled and never sufficient on its own.

Reads may also arrive in a POST body (contract B.2.5) or as batch-read
entries (B.2.6): the hook is then called per read with `operation` `read`,
`is_write` false and `method` `POST`. Key the hook on the operation, not the
HTTP method — a hook that treats every POST as a write will refuse legitimate
body reads.

The hook returns one of three values: `true` allows, `false` refuses with
`403 forbidden`, and `null` refuses with `401 unauthenticated`. The hook
also receives `operation` (`read`, `write` or `upload`) and `name` (the query
name; `null` for uploads) in its context. A hook that throws is treated as
`403` and logged.

On allow, the hook may also supply server parameter values (contract B.4)
for a query that declares `server_params`: return
`['allow' => true, 'params' => ['userId' => $id]]` and the adapter binds them
through the same named-parameter path as client values, for reads and writes.
A hook returning the bare `true`/`false`/`null` supplies nothing and keeps
working unchanged; a declared server parameter it did not supply is refused
with `403 forbidden` and the query never runs. A client that sends a server
parameter name is refused with `400 bad_request`; the value is never taken
from the client. Server values never appear in responses or problem details
when debug is off.

## Protocol

No `X-JA-Version` header, or `X-JA-Version: 3`, is served; any other present
value (including `2`) is `400 bad_request`. The full rules are
[../../../docs/backend-contract.md](../../../docs/backend-contract.md) Part B; the
OpenAPI description is [../../../docs/openapi.yaml](../../../docs/openapi.yaml).

### Config

Queries are declared under the top-level `queries.<name>` (see
`config.example.php`):

```php
'queries' => [
    'listUsers' => [
        'kind' => 'read',          // read: GET, write: POST
        'connection' => 'main',    // a key under hosts
        'sql' => 'SELECT id, name FROM users WHERE {filters} ORDER BY id',
        'params' => [],           // allowed :name parameters
        'filters' => ['id', 'name'], // allowed filter columns
    ],
    'updateUser' => [
        'kind' => 'write',
        'connection' => 'main',
        'sql' => 'UPDATE users SET name = :name WHERE id = :id',
        'params' => ['name', 'id'],
    ],
],
'manifest' => '/srv/app/queries.manifest.json', // optional shared manifest
'query_timeout' => 30,                          // optional default timeout (seconds)
```

- `kind` decides the operation; the client never sends a type, host or raw
  query. A kind/method mismatch is `405 wrong_method`.
- `sql` uses only named `:name` placeholders. A `{filters}` marker (once,
  after `WHERE`) is required for a read that accepts filters; filters sent
  to a query without it are refused.
- `params` lists the allowed client parameter names. A missing declared
  parameter or an unknown one is `400 bad_request`; values are scalars bound
  by name — except for the names listed in `array_params` (optional, a subset
  of `params`): those take a JSON array of scalars and every `:name` in the
  SQL expands into one bound placeholder per element (for `IN` lists), for
  reads and writes and when the name appears twice. An empty list, more than
  `filters.max_in_values` elements (default 100), a non-scalar element, a
  scalar sent for an array parameter, or an array sent for a scalar parameter
  is `400 bad_request`. `server_params` (optional) lists names whose values come only from
  the auth hook on allow — never from the client (sending one is `400`; a
  declared one the hook did not supply is `403 forbidden` and the query never
  runs).
- `filters` lists the allowed filter columns. Each filter is
  `{column, op, value}` with `op` one of `eq`, `ne`, `lt`, `lte`, `gt`,
  `gte`, `in`, `notin`, `between`, `like`.
- `timeout` (optional, whole seconds) bounds each statement the query runs;
  `query_timeout` sets one default for all queries and a query's own
  `timeout` overrides it. Unset means no limit. PDO has no portable timeout,
  so enforcement is per driver: **pgsql** (`SET LOCAL statement_timeout`
  inside a transaction), **mysql** (`MAX_EXECUTION_TIME`, `SELECT`
  statements only) and **sqlsrv** (the query-timeout attribute) enforce it;
  **sqlite and every other driver do not** — the configuration check
  reports a limit configured for such a driver as not enforced. A statement
  stopped by the limit answers `504 timeout` (title `Query timeout`) only
  for these signals: pgsql SQLSTATE `57014`, MySQL driver code `3024`, or
  sqlsrv SQLSTATE `HYT00` (SQL Server error 105 is a syntax error and never
  matches); everything else stays `500 server_error`.
  A paged read's COUNT and page query each get the limit; a batch step
  stopped by it rolls the whole batch back and carries its `step`.
- **Shared manifest**: point `manifest` at one neutral JSON file whose
  `queries` object holds the same definitions (the format is
  [../../../docs/query-manifest.schema.json](../../../docs/query-manifest.schema.json),
  contract B.3.2), and this adapter loads its queries from it. The file
  holds no secrets — connections are named and the DSNs/credentials stay in
  `config.php` — so a site running PHP and another adapter writes the
  queries once. Inline `queries` keep working alongside it; a name
  declared in both places is reported by `check-config.php` and answers
  `500 server_error`, and a missing or unparsable manifest is reported by
  the check and makes only the manifest queries unavailable (inline ones
  keep serving). Manifest queries are validated by the check with the same
  rules as inline ones.
- Every response carries `X-Request-Id`: a request header of 1 to 64
  characters from `A-Z a-z 0-9 . _ -` is echoed, anything else generates a
  random id. The same id appears in every log line (as `request_id=`) and in
  the auth hook context (`request_id`); bodies gain no field. Cross-origin, expose it through
  `Access-Control-Expose-Headers: X-Request-Id` and allow the request
  header through `Access-Control-Allow-Headers`.

### Requests

```text
GET  json_adapter.php?name=getUser&params=%7B%22id%22%3A7%7D
GET  json_adapter.php?name=listUsers&filter=%5B%7B%22column%22%3A%22age%22%2C%22op%22%3A%22gte%22%2C%22value%22%3A18%7D%5D&page=1&size=20
POST json_adapter.php        {"name":"updateUser","params":{"id":7,"name":"Grace"}}
POST json_adapter.php        {"batch":[{"name":"insertOrder","params":{"customer":"Ada"}},{"name":"insertLine","params":{"orderId":{"$insertId":0}},"expect":{"affected":1}}]}
POST upload.php              multipart/form-data (folder, file, optional type)
```

Reads answer `{data}` or, with `page`, `{data, page: {page, size, total}}`.
Writes answer `{affected}`, plus `insertId` only for an `INSERT`/`REPLACE`
whose id the driver reported (never a stale connection-scoped id).
Uploads answer `201` with `{file, folder, size, url?}`.

A batch body runs 1 to 50 write steps in ONE PDO transaction on one
connection: the auth hook runs for every step and every step's parameters are
validated before the transaction starts, then the steps run in order and either
all commit or all roll back. A step may declare `expect: {"affected": n}` (a
mismatch rolls the batch back with `409 batch_failed`), and a parameter value
may be `{"$insertId": k}` to bind an earlier step's insert id (the only object
allowed as a parameter value, and only inside a batch). Every batch failure
tied to one step carries its zero-based index in the problem body's `step`
field. Statements that commit implicitly (for example MySQL DDL) cannot be
rolled back. See contract B.2.3.

A write or batch `POST` may carry an `Idempotency-Key: <key>` header
(1 to 128 visible ASCII characters; anything else is `400 bad_request`).
Name the connection's idempotency table in the host config
(`'idempotency_table' => 'ja_idempotency_keys'`) — the site creates the
table (key primary key, request fingerprint, stored response body,
created-at; see contract B.2.4 for the CREATE TABLE examples and a cleanup
statement to schedule), and the adapter never creates or cleans it. The key
row commits or rolls back with the write on the same connection: a repeat
with the same fingerprint answers the stored body with
`Idempotency-Replayed: true` and runs nothing (auth still runs first), a
different fingerprint is `409 idempotency_mismatch`, a key whose first
request is still running is `409 idempotency_in_progress`, and a keyed
request whose connection names no table is `400 bad_request`. Reads ignore
the header; uploads carrying it are `400 bad_request`. Cross-origin, allow
the header in `Access-Control-Allow-Headers` wherever `X-JA-Version` is
allowed. See contract B.2.4.

Upload tracking (contract B.9) is opt-in: name a tracking table and its
connection under `uploads.tracking` (`'connection' => 'main'`, `'table' =>
'ja_uploads'`, optional `'ttl_hours'`) — the site creates the table (path
primary key, `claimed` as an integer 0/1 flag, created-at; see contract
B.9.1 for the CREATE TABLE examples) and the adapter never creates it. A tracked upload
inserts its row before answering `201` (a failed insert deletes the file
and answers `500`) and the body gains `path` (`<folder>/<file>`); a write
or batch body `"uploads": ["<path>", ...]` (1 to 50) claims those rows
inside its transaction — an unknown or already-claimed path rolls
everything back with `409 upload_unclaimed`, and `uploads` without
tracking for the write's connection is `400 bad_request`. Each upload
also sweeps unclaimed files older than the TTL (24 hours by default; at
most once per hour, at most 100 per sweep, tracked by a `ja_sweep_stamp`
file in the first upload folder) without ever failing the upload. Without
`uploads.tracking` nothing changes.

### Errors

Errors are RFC 9457 problem details: `Content-Type:
application/problem+json; charset=utf-8` with `{type: "about:blank", title,
status, code}`, plus `detail` only when `debug` is on. The codes are
`bad_request` (400), `unauthenticated` (401), `forbidden` (403),
`unknown_query` (404), `wrong_method` (405), `too_many_rows` (400),
`too_large` (413),
`unsupported_type` (415) and `server_error` (500). Every response keeps
`Cache-Control: no-store` and `X-Content-Type-Options: nosniff`.

### Paging

Paging happens only when `page` is present. `page` and `size` must be
integers; `page < 1`, a non-integer `page`/`size`, or `size < 1` is
`400 bad_request`. `size` above `paging.max_size` is clamped, `page` is capped
at 10000, a missing `size` uses `paging.default_size`, and `size` without
`page` is ignored. The optional `total` field (`"true"` by default, or
`"false"`) controls the COUNT: with a total requested the COUNT and the page
query run on one connection in one transaction (at `REPEATABLE READ` on
PostgreSQL, where PDO supports it; MySQL/MariaDB defaults to it and SQLite
transactions are snapshots; every other driver keeps its default isolation
level, never raised, so `total` can still drift under concurrent writes on
SQL Server and others — prefer `total=false` there when exact totals are not
needed). `total=false` runs no COUNT: it fetches `size + 1` rows, returns at
most `size`, and answers `page.hasMore` with no `total`. Any other `total`
value with `page` present is `400 bad_request`; `total` without `page` is
ignored exactly like `size`. A read query may instead declare a `keyset` —
an ordered list of 1 to 3 `['column' => ..., 'order' => 'asc'|'desc']`
entries — and the client selects cursor paging by sending `after` (empty
for the first page, then the previous `page.next` cursor; `size` defaults
and clamps as above, and no COUNT ever runs). The adapter wraps the filtered
SQL and adds the portable row-value condition
(`(c1 > ?) OR (c1 = ? AND c2 > ?)`, `<` for desc), the ORDER BY and a
`size + 1` LIMIT, all cursor values bound — no OFFSET grows with depth.
`after` beside `page` or `total`, or on a query without a keyset, is
`400 bad_request`, as is a malformed cursor. The keyset columns MUST be
`NOT NULL` and together identify a row uniquely (end with a unique key);
a keyset column missing from, or `NULL` in, a result row is
`500 server_error`.

An unpaged read can be capped with `paging.max_rows` (an adapter-wide
default) or a query's own `max_rows`, which overrides it — both positive
whole numbers, unset means no cap. The cap applies only to the plain
`{data}` shape (GET reads, body reads, and each batch-read entry, where an
over-cap entry gets its own problem and the others still run); paged and
keyset reads are never capped this way. The SQL is not rewritten: rows are
read until `max_rows + 1`, then the read answers `400 too_many_rows`
(title `Too many rows`; the detail names the cap and paging only when
`debug` is on). Exactly `max_rows` rows succeeds.

## Tests

PHPUnit runs against SQLite and is a Composer dev dependency only — the
adapter itself never needs Composer:

```bash
cd src/adapters/php
composer install
vendor/bin/phpunit
```
