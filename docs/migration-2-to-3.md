> The 2.x API was removed in the next 3.x release. Pages that still need it
> stay on 3.3.0.

# Migrating from JsonAdapter 2.x

The 2.x client API and the v2 server protocol are removed in the next 3.x
release. Deployments which still need them stay on 3.3.0. Per-adapter upgrade
notes are in [CHANGELOG.md](../CHANGELOG.md) under "Unreleased".

A request without an `X-JA-Version` header, or with `X-JA-Version: 3`, is
served; any other present value, including `2`, is refused with
`400 bad_request`.

**Upgrade the client bundle together with the server files.** A site that
replaces only the server adapter but keeps an old client bundle will receive
responses it cannot parse, and its pages will break. Deploy the new client
file and the new server files in the same release.

The wire contract is [backend-contract.md](backend-contract.md) and
[openapi.yaml](openapi.yaml).

## Client

Configure it once, then call `query`, `mutate` and
`upload` instead of `get`, `post`/`put`/`delete` and `file.upload`.

``` js
import * as db from '@gracefullight/json-adapter';

db.configure({
  endpoint: '/common/adapter/json_adapter.php',
  // uploadEndpoint defaults to the query endpoint with its extension
  // (upload.php, upload.jsp, upload.asp, or /upload for /json_adapter)
  headers: () => ({ 'X-CSRF-Token': document.querySelector('meta[name=csrf]').content }),
  credentials: 'same-origin',
  timeout: 10000,
});
```

| 2.x | 3.0 |
| --- | --- |
| `db.get({ host, name, param })` | `db.query(name, params)` |
| `db.post` / `db.put` / `db.delete` | `db.mutate(name, params)` with a write query defined on the server |
| `db.filter(col, sign, value)` then `db.get(...)` | `db.query(name, params, { filter: [...] })` (or `db.where(col, op, value)`) |
| `db.get({ paging: { page, size } })` | `db.query(name, params, { page, size })` |
| `db.promise.start()` / `db.promise.end()` | `Promise.all([...])` |
| `db.file.upload({ target, folder }, cb)` | `db.upload(fileInput, { folder })` |
| `db.debug(true)` | `db.configure({ logLevel: 'debug' })` (or `db.setLogLevel`) |

Differences to know about:

* There is no global filter queue: filters are passed per call, and the
  operators are the canonical `eq, ne, lt, lte, gt, gte, in, notin, between,
  like` (the old `sign` aliases such as `i`, `ni`, `btw` are gone).
* Errors reject with a `JsonAdapterError` (`status`, `code`, `title`,
  `detail`, `response`) instead of resolving through a jQuery-style deferred.
  Transport failures use status `0` with `network_error`, `timeout`,
  `aborted` or `bad_response`.
* The endpoint is configurable at runtime (`db.configure({ endpoint })`).
  Without it, the IIFE build still detects the script directory; in ESM/CJS
  bundles `query`, `mutate` and `upload` reject until it is configured.
* `db.upload` takes a `File`, `Blob` or file input, has no iframe fallback,
  and reports progress through `onProgress` (XMLHttpRequest) when given.

## Server

The protocol is served by the endpoint files: a request with no
`X-JA-Version` header, or with `X-JA-Version: 3`, is served; any other present
value, including `2`, is refused with `400 bad_request`. There is one server
configuration per adapter — move every call site and definition together.

The general shape is the same in every adapter: a query is a named entry
with a `kind` (`read` or `write`), a connection, fixed SQL with named
`:name` placeholders and the optional `{filters}` marker for reads, the
declared parameter names and the allowed filter columns. Reads are `GET`
(`name`, `params`, `filter`, `page`, `size`), writes are `POST` with a JSON
body `{ "name", "params" }`.

A query may also declare array parameters: names from `params` that the
client sends as a JSON array of scalars (for an `IN` list, for example).
The adapter expands each `:name` occurrence into one bound placeholder per
element — for reads and writes, and when the same name appears twice — and
never concatenates values into SQL. An empty array, more elements than
`filters.max_in_values` (default 100), a non-scalar element, a scalar sent
for an array parameter, or an array sent for a scalar parameter is refused
with `400 bad_request` in every adapter. Server parameters stay scalar.
Each adapter spells the declaration itself (`array_params` in PHP and JSP,
`ArrayParams` in .NET, `JaV3ArrayParams(def, names)` in Classic ASP), as
shown in the per-adapter sections below.

### PHP (`src/adapters/php/config.example.php`)

Queries live under the top-level `queries` key of `config.php`;
`connection` names a key under `hosts` (its DSN is reused), and
`manifest` / `query_timeout` are top-level too:

``` php
'queries' => [
    'listUsers' => [
        'kind' => 'read',
        'connection' => 'main',
        'sql' => 'SELECT id, name FROM users WHERE {filters} ORDER BY id',
        'params' => [],
        'filters' => ['id', 'name'],
    ],
    'updateUser' => [
        'kind' => 'write',
        'connection' => 'main',
        'sql' => 'UPDATE users SET name = :name WHERE id = :id',
        'params' => ['name', 'id'],
    ],
    'getUsersByIds' => [
        'kind' => 'read',
        'connection' => 'main',
        'sql' => 'SELECT id, name FROM users WHERE id IN (:ids)',
        'params' => ['ids'],
        'array_params' => ['ids'],
    ],
],
```

The auth hook returns a three-value result (`true` allow, `false` deny -> 403,
`null` unauthenticated -> 401) and receives the context fields `operation` and
`name`. On allow it
may also supply server parameter values for a query declaring
`server_params` by returning `['allow' => true, 'params' => ['userId' => 7]]`;
the bare boolean supplies nothing, so such a query is refused with `403
forbidden` until the hook supplies the values (the client never sends them;
sending one is `400 bad_request`).

### .NET (`src/adapters/cs/JsonAdapter/appsettings.json`)

`Connections` holds the databases by name and `Queries` the allowlist,
both directly under `JsonAdapter` (`JsonAdapter:Connections`,
`JsonAdapter:Queries`, `JsonAdapter:Manifest`, `JsonAdapter:QueryTimeout`):

``` json
"JsonAdapter": {
  "Connections": {
    "main": { "Provider": "Microsoft.Data.Sqlite", "ConnectionString": "Data Source=json_adapter.db" }
  },
  "Queries": {
    "getUser": {
      "Kind": "read",
      "Connection": "main",
      "Sql": "SELECT id, name FROM users WHERE id = :id",
      "Params": ["id"]
    },
    "getUsersByIds": {
      "Kind": "read",
      "Connection": "main",
      "Sql": "SELECT id, name FROM users WHERE id IN (:ids)",
      "Params": ["ids"],
      "ArrayParams": ["ids"]
    }
  }
}
```

`Paging.Dialect` (`limit` | `offset_fetch`) picks `LIMIT/OFFSET` or
`OFFSET ... FETCH NEXT` for the paged reads. `IJsonAdapterAuth` has the
single method `AuthorizeOutcomeAsync`, whose `JsonAdapterAuthOutcome`
carries `Result` (`Allow`, `Deny`, `Unauthenticated`). A query may declare
`ServerParams` whose values come only from the hook: return a
`JsonAdapterAuthOutcome` with `ServerParams` alongside `Allow`.

### JSP (`src/adapters/jsp/src/main/resources/jsonadapter.example.jsonc`)

A query is a normal entry under `hosts.<name>.queries` that declares
`kind`, `connection`, `params` and `filters` (the shared manifest and the
default time limit are the top-level `queryManifest` / `queryTimeout`):

``` json
"listUsers": {
  "kind": "read",
  "connection": "main",
  "sql": "SELECT id, name FROM users WHERE {filters} ORDER BY id",
  "params": [],
  "filters": ["id", "name"]
},
"getUsersByIds": {
  "kind": "read",
  "connection": "main",
  "sql": "SELECT id, name FROM users WHERE id IN (:ids)",
  "params": ["ids"],
  "array_params": ["ids"]
}
```

The hook class may implement the boolean `JsonAdapterAuth` (unchanged) or
the three-value `JsonAdapterAuthorizer` (`ALLOW`, `DENY`, `UNAUTHENTICATED`).
A query may declare `server_params` whose values come only from the hook:
implement `JsonAdapterServerParams` as well and return the values after an
`ALLOW`. Hooks without it supply nothing, unchanged.

### Classic ASP (`src/adapters/asp/config.example.asp`)

Queries live in `cfg("queries")`, built with `JaV3QueryDef` (the helper
name on `main` today), and `cfg("connections")` maps names to ADO connection
strings:

``` asp
Set queries3 = Server.CreateObject("Scripting.Dictionary")
queries3.Add "listUsers", JaV3QueryDef( _
    "read", "main", _
    "SELECT id, name FROM users WHERE {filters}", _
    Array(), Array("id", "name"))
queries3.Add "getUsersByIds", JaV3ArrayParams(JaV3QueryDef( _
    "read", "main", _
    "SELECT id, name FROM users WHERE id IN (:ids)", _
    Array("ids"), Empty), Array("ids"))
cfg.Add "queries", queries3
```

The hook (`JaAuthAllow`) returns `True` (allow), `False` (deny -> 403) or
`Null` (unauthenticated -> 401). A query may declare server parameters by wrapping its definition in
`JaV3ServerParams(def, names)`; the hook supplies their values on allow by
returning `JaAuthAllowWithParams(values)` instead of `True`. A plain `True`
supplies nothing, unchanged.

## Behaviour the adapters agree on

* Filter `op` is matched case-sensitively in canonical lowercase.
* `page` is rejected below 1 and capped at 10000; `size` is clamped to the
  configured maximum.
* An image over the configured width/height is `413 too_large`.
* A write query whose SQL contains `{filters}` is `500 server_error` (a
  configuration error).
