# .NET adapter

An implementation of the JsonAdapter backend contract
([../../../docs/backend-contract.md](../../../docs/backend-contract.md)) as an ASP.NET
Core minimal API on .NET 10: one small project, ADO.NET through
`System.Data.Common` so any provider works (SQLite via Microsoft.Data.Sqlite
is used by the tests), parameterized commands only, and no other dependency.

## Endpoints

| Path | What it does |
| --- | --- |
| `/json_adapter` | query endpoint (GET reads, POST writes, batch writes and body reads) |
| `POST /upload` | upload endpoint (multipart) |

A request with no `X-JA-Version` header, or with `X-JA-Version: 3`, is
served by the one protocol below; any other present value is refused with
`400 bad_request`. The wire format is specified in
[docs/backend-contract.md](../../../docs/backend-contract.md) Part B and
[docs/openapi.yaml](../../../docs/openapi.yaml).

## Files

| Path | What it is |
| --- | --- |
| `JsonAdapter/Program.cs` | the two endpoints, version selection and service wiring |
| `JsonAdapter/JsonAdapterOptions.cs` | the `JsonAdapter` config section |
| `JsonAdapter/QueryEngine.cs` | query allowlist, filters, paging, ADO.NET execution |
| `JsonAdapter/ConfigCheck.cs` | the configuration check run at application start |
| `JsonAdapter/LegacyConfigCheck.cs` | reports leftover old-shape settings the adapter no longer reads |
| `JsonAdapter/JaProblem.cs` | RFC 9457 problem details for errors |
| `JsonAdapter/JaDatabase.cs` | connection/insert-id/row plumbing |
| `JsonAdapter/UploadHandler.cs` | upload policy |
| `JsonAdapter/FileSignature.cs` | magic-byte content detection |
| `JsonAdapter/ImageDimensions.cs` | header-level image dimension decoding |
| `JsonAdapter/IJsonAdapterAuth.cs` | the auth hook interface |
| `JsonAdapter/SameOriginAuth.cs` | example same-origin hook |
| `JsonAdapter/appsettings.json` | documented configuration |
| `JsonAdapter.Tests/` | xUnit suite (`WebApplicationFactory` + SQLite) |

## Setup

1. Reference or deploy `src/adapters/cs/JsonAdapter` (host it with Kestrel behind a
   reverse proxy, or under IIS — see below). The endpoints are `/json_adapter`
   and `/upload`.
2. Edit the `JsonAdapter` section of `appsettings.json` (or your environment
   equivalent): the connections and the query allowlist.
   `Provider` is the `DbProviderFactories` invariant name, e.g.
   `Microsoft.Data.Sqlite`, `Npgsql`, `MySqlConnector`, `Microsoft.Data.SqlClient`.
3. Register the provider factory at startup before the first query —
   `DbProviderFactories` has no registry entry until someone registers one:

   ```csharp
   DbProviderFactories.RegisterFactory("Microsoft.Data.Sqlite", SqliteFactory.Instance);
   ```

   (The shipped `Program.cs` does not register a provider: pick the one your
   deployment uses. The test project registers SQLite itself.)
4. Register your `IJsonAdapterAuth` (see below). While nothing is registered
   the adapter refuses every write and every upload; reads
   still run, unauthenticated — configure the hook if a query must not be
   exposed to anonymous users.
5. Make sure the process can write to the configured upload directories, and
   that they live outside the web root (or have script execution disabled).

## Upgrading an existing configuration

There is one configuration, at the top level of the `JsonAdapter` section —
there is no separate v3 block any more, and 2.x settings are not read.

- Move every key that was inside the old `"V3"` block to the top level of
  `JsonAdapter`, keeping its key name: `Connections` (with each connection's
  `IdempotencyTable`), `Queries`, `Manifest` and `QueryTimeout` now sit
  directly under `JsonAdapter`. Delete the `"V3"` wrapper itself. Note that
  `Queries` now means the current query definitions (`Kind`, `Connection`,
  named `:name` parameters), not the old 2.x allowlist.
- Delete the 2.x settings: `DefaultHost` and the whole `Hosts` section
  (2.x host definitions with `?` placeholders, `Write`/`Custom` query keys
  and `ja_host` selection are gone).
- Deployed 2.x pages must move to the promise API before the server is
  upgraded, or stay on 3.3.0: a request carrying `X-JA-Version: 2` is now
  refused with `400 bad_request` like any other unknown version.

The configuration check still runs at startup and reports, in the same
error-level log lines as every other configuration problem, a leftover v3
block ("the v3 block is no longer read: move its contents to the top
level") and recognisable 2.x settings or query definitions ("2.x settings
are no longer supported: \<which\>"). The old shapes are never read — no
alias, no fallback, no merge.

### Sites that implement `IJsonAdapterAuth` or reference adapter types

The auth interface changed: every site that implements `IJsonAdapterAuth`
must update its hook before upgrading — the old three methods are gone and
there is one method to implement instead. This will not compile against
the old signatures; there is no compatibility shim.

Before:

```csharp
Task<bool> AuthorizeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default);
Task<JsonAdapterAuthResult> AuthorizeV3Async(JsonAdapterAuthContext context, CancellationToken cancellationToken = default); // default: wraps AuthorizeAsync
Task<JsonAdapterAuthOutcome> AuthorizeV3OutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default); // default: wraps AuthorizeV3Async
```

After (the one method to implement):

```csharp
Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default);
```

The one-line change a site has to make: rename its hook method to
`AuthorizeOutcomeAsync` and return a `JsonAdapterAuthOutcome` instead of a
`bool` or a bare enum. For example, a boolean hook that returned
`Task.FromResult(allowed)` now returns
`Task.FromResult(new JsonAdapterAuthOutcome { Result = allowed ? JsonAdapterAuthResult.Allow : JsonAdapterAuthResult.Deny })`,
and a hook that overrode `AuthorizeV3OutcomeAsync` to supply server
parameters only renames the method (its `JsonAdapterAuthOutcome` return is
unchanged). `JsonAdapterAuthContext.Operation` is now always set
(`read`/`write`/`upload`; it was null on 2.x calls), and `RequestId`
always carries the request id.

Other public types a site may reference in its own code were renamed the
same way (find-and-replace is enough):

| Before | After |
| --- | --- |
| `JsonAdapterV3QueryOptions` | `JsonAdapterQueryOptions` |
| `JsonAdapterV3Options` (the `options.V3` block) | deleted — its members (`Connections`, `Queries`, `Manifest`, `QueryTimeout`, …) now sit directly on `JsonAdapterOptions` |
| `JsonAdapterHostOptions` and the 2.x `JsonAdapterQueryOptions` shape (`Sql`/`Write`/`Custom`/`Filters`) | deleted — use `JsonAdapterConnectionOptions` and the current `JsonAdapterQueryOptions` (`Kind`/`Connection`/`Sql`/`Params`/…) |
| `QueryEngineV3` | `QueryEngine` |
| `V3ConfigCheck` | `ConfigCheck` |
| `JaV3Response` | `JaResponse` |

## Config

`appsettings.json` documents every key. The short version:

- `Connections.<name>` — `Provider`, `ConnectionString` and an optional
  `IdempotencyTable` for keyed writes on that connection. The client never
  names a connection; each query declares the one it uses.
- `Queries.<name>` — the query allowlist, keyed by the query name the client
  sends. Each query has `Kind` (`read` runs on GET, `write` on POST; a
  mismatch is refused with `405 wrong_method`), `Connection`, `Sql` with
  named `:name` placeholders, `Params` (the client parameter names it
  accepts), and optional `ArrayParams`, `ServerParams`, `Filters`, `Keyset`,
  `Timeout` and `MaxRows`.
- `Manifest` (optional) — path to the shared query manifest (contract
  B.3.2: one neutral JSON file whose `queries` object holds the same
  definitions in the manifest's spelling — `kind`, `connection`, `sql`,
  `params`, `array_params`, `server_params`, `filters`, `keyset`,
  `timeout`, `max_rows`; the format is
  [../../../docs/query-manifest.schema.json](../../../docs/query-manifest.schema.json)).
  The file holds no secrets — connections are named there and the
  connection strings stay in this configuration — so a site running .NET
  and another adapter writes the queries once. The manifest merges into
  `Queries` at startup, before the configuration check; inline queries
  keep working alongside it, a name declared in both places is reported by
  the check and answers `500 server_error`, and a missing or unparsable
  manifest is reported by the check and makes only the manifest queries
  unavailable (inline ones keep serving). Manifest queries are validated
  by the check with the same rules as inline ones.
- `QueryTimeout` (optional) — the default per-statement time limit in whole
  seconds for every query (contract B.3.1); a query's own `Timeout` wins
  and unset means no limit. The limit is applied per statement as
  `DbCommand.CommandTimeout` (a paged read's COUNT and page query each get
  it; bookkeeping statements never carry it). A statement the driver
  reports as stopped answers `504 timeout` (title `Query timeout`;
  a batch timeout rolls back and carries `step`, a batch-read timeout
  fails only that entry). Recognised signals (ADO.NET): a `TimeoutException`
  anywhere in the inner chain, a provider type whose name contains
  `TimeoutExpired`, or provider error `-2` or `3024`; SQL Server error 105
  is a syntax error and never matches. Anything else stays `500`. The
  configuration check requires positive integers.
- `Sql` carries only named `:name` placeholders (a double colon is a cast,
  not a parameter). The engine rewrites them to `@name` before binding, the
  marker SqlClient, MySqlConnector, Microsoft.Data.Sqlite and Npgsql all
  accept (a `::` cast is left untouched). Values are bound by name, never
  concatenated; a request value outside `Params`, or a declared name the
  request omits, is `400`. The subset listed in `ArrayParams` (optional)
  instead takes a JSON array of scalars: each `:name` expands into one bound
  `@name` placeholder per element — for reads and writes and when the name
  appears twice — and an empty list, more than `Filters.MaxInValues`
  elements, a non-scalar element, a scalar sent there, or an array sent for
  a scalar parameter is `400`. `ServerParams` (optional) lists names whose values
  come only from the auth hook on allow — never from the client (sending one
  is `400`; a declared one the hook did not supply is `403 forbidden`).
- A write query must not contain a `{filters}` marker: writes take no client
  filters, so it is refused with `500 server_error` (a configuration error)
  instead of reaching the database as literal text.
- A read that accepts dynamic conditions contains the `{filters}` marker
  exactly once, directly after `WHERE`, and lists the columns under
  `Filters`. Filters are objects `{column, op, value}` with the canonical
  operators `eq, ne, lt, lte, gt, gte, in, notin, between, like` (strictly
  lowercase); filter bindings are named `:ja_f0…`, so request parameter
  names starting with `ja_f` are reserved and refused.
- `Paging` — `DefaultSize` and `MaxSize` for reads, the optional `MaxRows`
  default row cap for unpaged reads (a query's own `MaxRows` overrides it;
  unset means no cap; over the cap answers `400 too_many_rows`, title
  `Too many rows`), and `Dialect`
  (`limit` by default, or `offset_fetch` for SQL Server's
  `OFFSET … FETCH NEXT`; on that dialect a query's own top-level
  `ORDER BY` is kept on the page query itself — see Notes). Reads page only when `page` is present:
  `page`/`size` must be integers (`page < 1`, `size < 1` or a non-integer
  is `400`), `size` above `Paging.MaxSize` is clamped, a missing `size`
  uses `Paging.DefaultSize`, and `size` without `page` is ignored. A paged
  read answers `{ data, page: { page, size, total } }`. The optional
  `total` field (`"true"` by default, or `"false"`) controls the COUNT:
  with a total requested the COUNT and the page query run on one connection
  in one transaction (at `IsolationLevel.RepeatableRead` where the
  configured provider name says MySQL/MariaDB, PostgreSQL or SQLite; every
  other provider, SQL Server included, keeps its default isolation level,
  never raised — prefer `total=false` when exact totals are not needed).
  `total=false` runs no COUNT: it fetches `size + 1` rows, returns at most
  `size`, and answers `page.hasMore` with no `total`. Any other `total`
  value with `page` present is `400 bad_request`; `total` without `page`
  is ignored exactly like `size`. A read query may instead declare `Keyset`
  — an ordered list of 1 to 3 `{ Column, Order }` entries (`Order` is `asc`
  or `desc`) — and the client selects cursor paging by sending `after`
  (empty for the first page, then the previous `page.next` cursor; `size`
  defaults and clamps as above, and no COUNT ever runs). `after` beside
  `page` or `total`, or on a query without a keyset, is `400 bad_request`,
  as is a malformed cursor. The keyset columns MUST be `NOT NULL` and
  together identify a row uniquely (end with a unique key); a keyset
  column missing from, or `NULL` in, a result row is `500 server_error`.
- `Filters.MaxInValues` — the longest value list an in/notin filter accepts.
- Writes are `POST` with an `application/json` body `{ name, params }` (a
  non-JSON content type is `415 unsupported_type`) and answer
  `{ affected, insertId? }`, with `insertId` only for an `INSERT`/`REPLACE`
  whose id the database reported.
- A `{ batch: [...] }` body runs 1 to 50 write steps in ONE database
  transaction on one connection: the auth hook runs for every step and every
  step's parameters are validated before the transaction starts, then the steps
  run in order and either all commit or all roll back. A step may declare
  `expect: { "affected": n }` (a mismatch rolls the batch back with
  `409 batch_failed`), and a parameter value may be `{ "$insertId": k }` to
  bind an earlier step's insert id (the only object allowed as a parameter
  value, and only inside a batch). Every batch failure tied to one step carries
  its zero-based index in the problem body's `step` field. Statements that
  commit implicitly (for example MySQL DDL) cannot be rolled back. See contract
  B.2.3.
- A write or batch `POST` may carry an `Idempotency-Key: <key>` header
  (1 to 128 visible ASCII characters; anything else is `400 bad_request`).
  Name the connection's idempotency table on the connection itself
  (`Connections.<name>.IdempotencyTable`) — the site creates the table
  (key primary key, request fingerprint, stored response body,
  created-at; see contract B.2.4 for the CREATE TABLE examples and a
  cleanup statement to schedule), and the adapter never creates or cleans
  it. The key row commits or rolls back with the write on the same
  connection: a repeat with the same fingerprint answers the stored body
  with `Idempotency-Replayed: true` and runs nothing (auth still runs
  first), a different fingerprint is `409 idempotency_mismatch`, a key
  whose first request is still running is `409 idempotency_in_progress`,
  and a keyed request whose connection names no table is `400 bad_request`.
  Reads ignore the header; uploads carrying it are `400 bad_request`.
  Cross-origin, allow the header in `Access-Control-Allow-Headers`
  wherever `X-JA-Version` is allowed. See contract B.2.4.
- A read may also travel as `POST { "read": { name, params?, filter?, page?, size?, total?, after? } }`
  with real JSON types, answered exactly like the same GET read, and as
  `{ "reads": [ entry, ... ] }` (1 to 20 independent entries answering
  `{ "results": [ { "status", "body" }, ... ] }`). See contracts B.2.5/B.2.6.
- Every response carries `X-Request-Id` (contract B.8): a request header
  of 1 to 64 characters from `A-Z a-z 0-9 . _ -` is echoed, anything else
  generates a random id. The same id appears in every log line and in the
  auth hook context (`RequestId`); bodies gain no field. Cross-origin,
  expose it through `Access-Control-Expose-Headers: X-Request-Id` and
  allow the request header through `Access-Control-Allow-Headers`.
- `Uploads.Folders` — the client folder name mapped to a server directory
  and an optional public URL.
- `Uploads.Types` — allowed extensions, content-detected MIME types,
  `MaxSize` and image dimension limits, keyed by the client `type` hint.
- Upload tracking (contract B.9) is opt-in: set `Uploads.Tracking`
  (`Connection`, `Table`, optional `TtlHours`) — the site creates the table
  (path primary key, `claimed` as an integer 0/1 flag, created-at; see
  contract B.9.1 for the CREATE TABLE examples) and the adapter never
  creates it. A tracked upload inserts its row before answering `201` (a
  failed insert deletes the file and answers `500`) and the body gains
  `path` (`<folder>/<file>`); a write or batch body `"uploads": ["<path>", ...]`
  (1 to 50) claims those rows inside its transaction — an unknown or
  already-claimed path rolls everything back with `409 upload_unclaimed`,
  and `uploads` without tracking for the write's connection is
  `400 bad_request`. Each upload also sweeps unclaimed files older than
  the TTL (24 hours by default; at most once per hour via a static, at
  most 100 per sweep) without ever failing the upload. Without
  `Uploads.Tracking` nothing changes.
- Uploads answer `201 Created` with the bare data object
  (`{ file, folder, size, url?, path? }`).

Every failure is an RFC 9457 problem details document —
`application/problem+json; charset=utf-8` with `type`, `title`, `status` and
a stable `code`: `bad_request`, `unauthenticated`, `forbidden`,
`unknown_query`, `wrong_method`, `batch_failed`, `too_many_rows`, `too_large`,
`unsupported_type`, `server_error`, each with its one fixed title (contract
B.7). `detail` is added only when `Debug` is on.
A batch failure tied to one step also carries that step's zero-based index in
a `step` field. Every response
carries `Cache-Control: no-store` and `X-Content-Type-Options: nosniff`.

## Auth hook

```csharp
builder.Services.AddSingleton<IJsonAdapterAuth, SameOriginAuth>();
```

`SameOriginAuth` is the shipped example: reads pass, and on writes it
compares the exact request origin — the `Origin` header, or the scheme +
host + port parsed from `Referer` — against `JsonAdapter:Auth:AllowedOrigins`
and refuses when neither header is present. Exact equality only: a prefix or
substring check would let `https://your-site.example.evil.com` through.

```json
"Auth": { "AllowedOrigins": ["https://your-site.example"] }
```

Implement `IJsonAdapterAuth` yourself for a session or token check instead;
it runs for every query request and every upload. `x-ja-callfrom` is
client-controlled and never sufficient on its own.
ASP.NET Core sessions are read-only here in effect: the shipped
`SameOriginAuth` does not touch `HttpContext.Session`, and the adapter
never enables session middleware itself. If your own hook reads
`HttpContext.Session`, add session middleware explicitly and know that
concurrent requests sharing one session no longer queue the way PHP's or
Classic ASP's session lock queues them — keep the read cheap and do not
hold a session lock across the database work.

Sites upgrading a hook written against the old `AuthorizeAsync` / `AuthorizeV3Async` / `AuthorizeV3OutcomeAsync` methods: see "Sites that implement `IJsonAdapterAuth`" above for the old and new signatures and the one-line change. The hook's `AuthorizeOutcomeAsync` returns a `JsonAdapterAuthOutcome` whose
`Result` — `Allow`, `Deny` or `Unauthenticated` — decides between running
the request, `403 forbidden` and `401 unauthenticated`. Reads may also
arrive in a POST body (contract B.2.5) or as batch-read entries (B.2.6):
the hook is then called per read with `Operation` `read`, `IsWrite` false
and `Method` `POST`. Key the hook on the operation, not the HTTP method — a
hook that treats every POST as a write will refuse legitimate body reads. A
throwing hook refuses with 403, and the hook context carries `Operation`
(`read`/`write`/`upload`), `Name` (the query name; null for uploads) and
`RequestId`. While no hook is registered, reads run and every write and
upload is refused with 403.

On Allow, a hook may also supply server parameter values (contract B.4) by
returning a `JsonAdapterAuthOutcome` whose `ServerParams` holds scalars
keyed by name; the adapter binds them to the query's declared `ServerParams`
through the same named path as client values, for reads and writes.
Returning the bare enum supplies nothing; a declared server parameter with
no supplied scalar is refused with `403 forbidden` and the query never
runs. A client that sends a server parameter name is refused with
`400 bad_request`; server values never appear in responses or problem
details when `Debug` is off.

## Hosting under IIS so the client URL lines up

The client calls `<script dir>/json_adapter.php` and
`<script dir>/upload.php`; the .NET endpoints have no `.php` suffix. Either
serve the built adapter script from a directory whose `.php` requests are
rewritten to the endpoints (URL Rewrite):

```xml
<rule name="JsonAdapter endpoints" stopProcessing="true">
  <match url="^(json_adapter|upload)\.php$" />
  <action type="Rewrite" url="/{R:1}" />
</rule>
```

or move the endpoints: map the routes you want in `Program.cs`
(`app.Map("/json_adapter.php", ...)` works too). IIS checklist: install the
ASP.NET Core Hosting Bundle (ANCM), set the app pool to **No Managed Code**,
and give the pool identity read/write access to the upload directories.

## Tests

```bash
dotnet test src/adapters/cs
```

xUnit boots the app with `WebApplicationFactory` and runs the whole contract
against a fresh SQLite database per test — no database server needed. The
tests cover the allowlist, unknown name, filter column/operator refusal,
injection attempts, writes refused without the auth hook, strict paging
(including keyset paging) and its caps, batch writes, idempotency keys,
upload tracking and claiming, the upload refusals
(extension, spoofed content type, unknown folder, oversize file and image),
the configuration check (including the leftover-old-shape reports),
problem details, version selection, and conformance against
`docs/openapi.yaml` and the shared cases under `conformance/`.

## Notes

- Paging and COUNT(*) wrap the query as
  `SELECT * FROM (<query>) LIMIT :ja_limit OFFSET :ja_offset` — SQLite,
  PostgreSQL and MySQL accept it; SQL Server uses `Paging.Dialect:
  "offset_fetch"` for `OFFSET :ja_offset ROWS FETCH NEXT :ja_limit ROWS ONLY`.
  SQL Server rejects `ORDER BY` inside a derived table (error 1033), so
  on the `offset_fetch` dialect a query with its own top-level `ORDER BY`
  is paged by appending `OFFSET/FETCH` to the original statement (the
  author's order decides the pages); the COUNT wraps the statement with
  that `ORDER BY` tail removed, a keyset read strips the inner tail
  before wrapping (the keyset columns define the order there), and a
  query without a top-level `ORDER BY` keeps the `ORDER BY (SELECT NULL)`
  wrap. The `limit` dialect's SQL is unchanged.
- `insertId` is read from the driver's well-known property
  (`LastInsertRowId` for SQLite, `LastInsertedId` for MySQL); providers
  without one report no `insertId`, as the contract allows. It is reported
  (a number, not a string) only for an `INSERT`/`REPLACE` write, and omitted
  when the driver has none. Insert ids are assigned by the database; gaps
  after a rollback are normal.
- Named parameters are rewritten from `:name` to `@name` and bound as
  `ParameterName = "@id"` for `:id` — the marker Microsoft.Data.Sqlite,
  Npgsql, MySqlConnector and Microsoft.Data.SqlClient all accept. The
  rewrite skips `::` casts; adjust `QueryEngine.RewriteParameters` if a
  provider wants another prefix.
