# Shared conformance suite

One language-neutral fixture and one JSON file per case describe the whole
contract (docs/backend-contract.md Part B). The suite holds 148 cases. Every adapter — PHP,
.NET, JSP today, Classic ASP on IIS Express — runs the same
cases, so behaviour drift between adapters is caught by the suite rather
than noticed by a person.

## Layout

- `manifest.json` — the shared query manifest (contract B.3.2): the
  query definitions (kind, connection, sql, params, server_params,
  array_params, filters, keyset, timeout, max_rows, plus the generator-only
  `param_types`/`row` type hints on a few queries), the one file every
  adapter loads. `fixture.json` names it under `manifest`; the three
  in-process harnesses and `generate-asp-config.mjs` (in its
  `manifest-only` mode) load it through each adapter's manifest setting,
  so the suite proves all four adapters read the same file the same way.
- `fixture.json` — the test world, described once in neutral data:
  connections (with their idempotency table, or none),
  paging bounds (`paging`), the filter bound (`filters.max_in_values`),
  the upload policy (`uploads`: the folders a client may name — public url
  prefix per folder, directory supplied by each harness/deployment — the
  `default_type`, and the per-type allowed extensions, MIME types, size
  limit and image dimension limits), and
  what the auth hook does for which request: the header
  `fixture.auth.header` (`X-Conformance-Auth`) selects `allow`, `deny`,
  `unauthenticated`, `allow` with server values (`allow-server`,
  `allow-server-bob-3`), `allow-bare` (the old-style boolean hook that
  supplies nothing), or `none` (no hook configured at all). The separate
  `X-Conformance-Deny-Step` header denies one named batch step. The four
  seed users are listed under `schema.seed`.
- `test/conformance-schema.sql` — schema + seed in SQL the databases under
  test accept (SQLite, H2, MySQL, PostgreSQL). Where the DDL must differ,
  `test/conformance-schema-sqlserver.sql` is the SQL Server variant. The
  query SQL in `fixture.json` itself is portable.
- `cases/*.json` — one request and one expected response each: method,
  query string, headers, JSON body; expected status, the response headers
  that matter, and the JSON body. `state` names the database state the case
  needs (`seed` — a fresh reseed before each case — is the only state today).
  A case may add `repeat`/`expect_repeat` (the same request sent again right
  after, for idempotency) and `after`/`expect_after` (a follow-up read that
  proves what the first request did or did not change — batch rollback,
  denial, and so on). Comparison is exact by default. An upload case sends
  a multipart request instead: `request.upload` with `fields` (the form
  fields), and one optional `file` part (`name`, `content_type`, and the
  bytes as `bytes_base64` or as a `fixture` name under `conformance/files/`).
  A keyset-walk case (contract B.6) instead carries `steps`/`expect_steps`:
  each step replays the previous response's `page.next` as its `after` (GET
  query, body-read object, or first batch-read entry), so a walk returns
  every row exactly once and an insert between pages (case 118, via
  `repeat`) proves nothing shifts or repeats.
  Uploaded files land in a per-run scratch directory each harness creates
  and removes; the HTTP runner's reset hook clears the deployed folders
  (see below).
- `run-http.mjs` — the HTTP runner (below).

## Matchers

Two families remain in use, only where a value is genuinely volatile:

- `{"$matcher":"anyOf","of":[...]}` — the actual value must deep-equal one
  of the listed options. Used only in case 62 for the insert id after a
  rolled-back insert: insert ids are assigned by the database, not the
  adapter, and gaps after a rollback are normal — SQLite returns the id to
  the pool, H2 sequences skip past it (contract B.2.2). Clients must not
  assume insert ids are consecutive.
- `{"$matcher":"generatedFileName","extension":"png"}` and
  `{"$matcher":"generatedUrl","prefix":"/storage/images/"}` — the upload
  success body's generated name and the path built from it (contract B.9).
  The name must be a plain hex-stem server-generated name (adapters differ
  in its length) ending in the one validated extension (no separator or
  dot segment survives — this is what cases 83/84 assert about path
  separators and double extensions), and
  the url must be the configured folder prefix plus that generated name.
  Everything else in the upload body (folder, size) is compared exactly.
- `{"$matcher":"keysetCursor","values":[...]}` — a minted keyset cursor
  (contract B.6) decoded as base64url `{v: 1, values: [...]}` and checked
  against the expected values, so walk steps replay the adapter's own minted
  cursor instead of a fixture-hardcoded one.

The runners still understand one more matcher, which no case uses any more:

- `{"$matcher":"requestId"}` — used only for the `x-request-id` response
  header expectation (contract B.8): the actual value must be present and
  match `^[A-Za-z0-9._-]{1,64}$`. A generated id is random, so its exact
  value is never compared; a valid client-supplied id is compared exactly
  like any other header. The HTTP runner and all three in-process harnesses
  understand it. Cases 131–137 cover the header on a read, a write, a
  problem, an upload and a replay, a valid id echoed, an invalid one
  replaced, and the generated shape. No conformance case exercises a time
  limit (B.3.1): a real limit needs a slow statement, so each adapter pins
  its timeout path in its own tests (PHP driver-error classification, .NET
  provider-exception classification, JSP JDBC `setQueryTimeout` on H2) and
  the fixture's `timeout: 30` entries on `getUser`/`insertUser` only prove
  a configured limit leaves fast queries unchanged.
- `{"$matcher":"problem","status":415,"code":"unsupported_type","title":{...}}`
  — a problem body checked field by field: `type` is `about:blank`, the
  status and code match, the title matches (itself possibly an `anyOf`), and
  `detail` is absent (debug is off). This was needed while the contract left
  the 415 title open; B.7 now fixes one title per problem code, so problem
  bodies are compared exactly like everything else.

Everything else is compared exactly, including which keys exist: a problem
body with a stray `detail`, or a write result with a stale `insertId`,
fails.

## Running in CI (in process)

Each adapter has one harness test that loads the fixture, builds that
adapter's own config from it, reseeds the database before every case, and
runs every case against the adapter in process — inside the existing php,
dotnet and java CI jobs, with no workflow changes:

- PHP: `src/adapters/php/tests/ConformanceTest.php` (SQLite, `ja_handle_query`
  dispatched exactly as `json_adapter.php` does,
  including version selection).
- .NET: `src/adapters/cs/JsonAdapter.Tests/ConformanceTests.cs` (SQLite through the
  test host, config built from the fixture). The same harness also runs
  against a real SQL Server through SqlClient (`dotnet-sqlserver-conformance`
  job, below), selected by the `JA_CONFORMANCE_SQLSERVER` environment
  variable (test code only; production settings are unchanged) with the
  `offset_fetch` paging dialect and the SQL Server schema variant.
- JSP: `src/adapters/jsp/src/test/java/com/jsonadapter/ConformanceTest.java` (H2).

Failures report the case file name. The per-adapter hand-written tests stay;
this suite complements them by pinning the adapters to each other.

## Running against a deployed adapter (HTTP)

`run-http.mjs` is plain Node, no new dependencies:

```
node conformance/run-http.mjs <base-url> [--reset <reset-url-or-command>] [--seed-uploads <url>]
```

`<base-url>` is the deployed query endpoint, for example
`http://localhost:8080/json_adapter.php`, `http://localhost:8080/json_adapter`
or `http://localhost/json_adapter.asp`. Once before every case (never
between its repeat/after steps, which observe the state the request step
left — exactly like the in-process harnesses) the runner resets the
database through `--reset`:

- an HTTP URL: it sends a GET with no body; the endpoint must reseed and
  answer 2xx; or
- anything else: a shell command that reseeds, run through the shell, e.g.
  `--reset "sqlite3 /srv/app.db < conformance/test/conformance-schema.sql"`.

The reset must run the fixture's schema file for the deployed database's
dialect (`conformance/test/*.sql`) on both the `main` and `other`
connections' databases if they differ. It must also clear the deployed
adapter's upload folders (the per-folder directories in its config — for
the fixture, one directory per folder under its storage root) so uploads
from earlier cases do not linger. For Classic ASP it must also clear the
sweep stamp (`Application("ja_uploads_last_sweep")` — the contract's
at-most-once-per-hour sweep would otherwise stay claimed by an earlier
upload case and the sweep cases (95/96) could not pass in one run).
Exit code is non-zero on any failure.

Cases 90–97 carry `seed_uploads`/`seed_files` (tracking rows and files
the claim/sweep cases start from; the in-process harnesses insert them
directly). Against a deployed adapter the runner POSTs
`{"uploads": [...], "files": [...]}` JSON to `--seed-uploads` after the
reset, before the case's first step; that endpoint must insert the rows
into the tracking table (`created_at` defaulting to now when a row omits
it) and create the files in the configured upload folders, then answer
2xx. Cases without seed data send nothing.

Upload cases are sent to the upload endpoint derived from `<base-url>`:
the file name's `json_adapter` part becomes `upload` (`.php`/`.asp`
extensions kept, `.NET`'s bare `json_adapter` becomes `/upload`).

## Deploying the fixture per adapter

What the deployed adapter needs is always the same: both connections from
`fixture.json` as real databases (each seeded with the schema above), the
fixture's paging/filter bounds, debug off, and an auth hook that reads the
fixture's auth header. Per adapter:

- **PHP**: copy `src/adapters/php/config.example.php` to `config.php` next to
  `json_adapter.php`; set `hosts.main` to the fixture database with
  `idempotency_table` named, `hosts.other` to the second database with no
  table, `paging`/`filters` from the fixture, top-level `manifest` pointing at
  `conformance/manifest.json` (the shared manifest, contract B.3.2 — no
  inline `queries`), `uploads` from the fixture (each folder's `dir` a
  writable scratch directory, its `url` the fixture prefix), and the auth
  hook below. Serve with any PHP web server or `php -S`.
- **.NET**: set the `JsonAdapter` section (`Connections`,
  `Manifest` pointing at `conformance/manifest.json`, `Paging`,
  `Filters`, `Uploads`) from the fixture in appsettings (each upload
  folder's `Dir` a writable scratch directory; no inline `Queries`),
  and register the auth hook below as the `IJsonAdapterAuth` implementation.
- **JSP**: write a `jsonadapter.config` (JSONC or properties) with `hosts`
  from the fixture (DSN/JNDI, `idempotency_table` — note the JSP lookup
  scans every host's queries, so a manifest query's `connection` field
  decides the database), `queryManifest` pointing at
  `conformance/manifest.json`, `paging`/`filters` from the fixture,
  `uploads` from the fixture (each folder's `dir` a writable scratch
  directory), and `auth.hook` naming the hook below.
- **Classic ASP**: use `conformance/asp-site/run-asp-conformance.ps1`
  (below) — it generates the config, never by hand, and builds the whole
  scratch deployment. The generator invocation it wraps is:

  ```
  node conformance/generate-asp-config.mjs \
    "Provider=MSDASQL;DSN=ja_main;" \
    "Provider=MSDASQL;DSN=ja_other;" \
    queries.manifest.json manifest-duplicate
  ```

  The `manifest-only` mode (arguments four and five: the manifest path and
  the mode) emits no inline queries and points `query_manifest` at the
  shared manifest beside `config.asp` — copy `conformance/manifest.json`
  there as `queries.manifest.json`, so the deployed ASP adapter reads the
  same file the in-process harnesses load. Without `manifest-only` the
  generator emits the inline declarations exactly as before. The
  `manifest-duplicate` mode additionally declares the fixture's
  `inline_queries` (case 140's duplicate probe) inline beside the manifest
  pointer, so an IIS run exercises the duplicate rule through the ASP
  manifest-loading path: the probe answers `500 server_error` and the
  configuration check reports it. The IIS conformance deployment uses
  `manifest-duplicate` so case 140 runs there too.

  The generator takes the main connection string as its first argument and
  the `other` connection's as its second (`other` carries no idempotency
  table in the fixture, which the generated config reflects). It emits the
  paging dialect `offset_fetch` for SQL Server; the SQLite deployment sets
  the deployed copy's dialect to `limit`. The generated config carries the
  fixture's upload policy (`uploads`): each folder's `dir` is a starter
  path under `C:\ja-storage\<folder>` — the script points the deployed
  copy's folder dirs at writable scratch directories outside the web root
  (and creates them). For a hand deployment, copy the adapter under
  src/adapters/asp/ to an IIS site, put the generated `config.asp` beside
  `json_adapter.asp` (it is the private, uncommitted deployment file),
  create the database and run the matching schema file on it, and allow
  the IIS app-pool identity write access.

### The conformance auth hook

Every adapter's hook does the same thing with the fixture headers
(`X-Conformance-Auth`, `X-Conformance-Deny-Step`): `deny` → deny,
`unauthenticated` → unauthenticated, `allow-server` → allow supplying
`userId: 2`, `allow-server-bob-3` → allow supplying `userId: 3`,
`allow-bare` → allow supplying nothing (the old-style boolean form), and
absent/`allow` → allow. `none` is not a hook behaviour: it means no hook is
configured, which only the in-process harnesses exercise (a deployed adapter
either has its hook or refuses writes; the HTTP runner's `none` cases are
for deployments willing to run without one for the read case and expecting
the write case to be refused).

### A reset endpoint

The runner only needs something that re-runs the schema file and clears the
deployed adapter's upload folders. For Classic ASP the repository carries
one: `conformance/asp-site/reset.asp` (with `seed-uploads.asp` beside it),
templated with the deployment's schema path, connection strings and
storage root by `run-asp-conformance.ps1` — never deploy either page on a
real site. On any adapter, `--reset` can also point at a shell command
(documented above).

## Classic ASP notes

The Classic ASP suite runs in CI on a GitHub-hosted Windows runner
(`asp-conformance` job in `.github/workflows/ci.yml`): IIS Express +
SQLite through ODBC, driven by the same script below. The static checks
(`scripts/check-asp.py` and the CI `asp` job) still cover the adapter
sources. The generated `config.asp` follows
`src/adapters/asp/config.example.asp` exactly (same helper functions, copied into
the output) plus the conformance `JaAuthAllow`.

### Running the suite on a Windows machine

Everything a run needs now lives in the repository under
`conformance/asp-site/`: the `reset.asp` and `seed-uploads.asp` templates,
the `applicationhost.config` template, and `run-asp-conformance.ps1`,
which builds a scratch site from `src/adapters/asp` plus the generated
config, registers the driver and DSNs, starts IIS Express on
`127.0.0.1`, runs the suite with `--reset` and `--seed-uploads`, stops
IIS Express, and returns the runner's exit code. The same script runs on
a developer machine and in CI:

```
powershell -ExecutionPolicy Bypass -File conformance/asp-site/run-asp-conformance.ps1
```

Prerequisites (the script installs nothing system-wide and needs no
administrator rights; everything lands per-user under `-WorkDir`, default
`%TEMP%\ja-asp-conformance`):

- Node.js on `PATH`.
- IIS Express: found automatically in a Visual Studio install
  (`Common7\IDE\IISExpress\iisexpress.exe`), in
  `%ProgramFiles%\IIS Express`, or in a previous per-user extraction of
  `iisexpress_amd64_en-US.msi` (`msiexec /a … TARGETDIR=…`). Pass
  `-IisExpressExe` to point at one explicitly; the `WowOnly\` copy serves
  a 32-bit worker and then also needs the 32-bit driver.
- The ch-werner SQLite ODBC driver 0.99991: when `-SqliteOdbcExe` is not
  given, the script downloads `sqliteodbc_w64.exe` (and `sqliteodbc.exe`
  for a 32-bit worker) from ch-werner.de, verifies the SHA-256 pinned in
  the script before touching it, extracts the NSIS payload with 7-Zip
  (the installer is never run), and registers the ANSI `sqlite3odbc.dll`
  plus the `ja_main` / `ja_other` user DSNs under
  `HKCU\Software\ODBC` (and `HKCU\Software\WOW6432Node\ODBC` for the
  32-bit worker) — the Unicode `sqliteodbcu.dll` failed to connect on the
  machine this was verified on; the ANSI DLL works through
  `Provider=MSDASQL;DSN=...`. Passing `-SqliteOdbcExe <path>` reuses an
  already-downloaded installer after the same checksum check. The
  GitHub Windows runner already provides IIS Express (Visual Studio
  component), Node.js and 7-Zip; the CI job installs only this driver.
- 7-Zip (`7z.exe` on `PATH`, in `%ProgramFiles%\7-Zip`, or bundled with a
  driver package) for the payload extraction above.

What the script does, in order: recreate the scratch site (adapter copy,
generated `config.asp` in `manifest-duplicate` mode with the paging
dialect set to `limit` for SQLite and the upload folder dirs, adapter log
and storage root pointed at the scratch directories; the shared manifest
beside it as `queries.manifest.json`; `reset.asp` / `seed-uploads.asp`
with the run's schema path, connection strings and storage root
substituted), recreate empty `ja_main.db` / `ja_other.db` files, start
IIS Express bound to `127.0.0.1:<Port>` (default 18080) with the templated
`applicationhost.config`, poll `reset.asp` with real requests until it
answers (first requests can 503 while the worker starts), then run:

```
node conformance/run-http.mjs http://127.0.0.1:18080/json_adapter.asp --reset http://127.0.0.1:18080/reset.asp --seed-uploads http://127.0.0.1:18080/seed-uploads.asp
```

IIS Express is stopped afterwards in all cases and the scratch site is
removed (`-KeepSite` keeps it for debugging; the database files, logs
under `logs\` — IIS Express output, IIS HTTP log and the runner log — and
the extracted driver stay either way). Re-running is safe: the site,
DSNs and database files are rebuilt/repointed from scratch. After
editing adapter includes, re-run the script (it restarts IIS Express —
a running instance can serve a stale compiled template otherwise).

The reset page opens each DSN and executes the schema file's statements
one by one (ODBC allows one statement per Execute; it strips CRs and
`--` comment lines when splitting), deletes every file in the configured
upload folder dirs so uploads from earlier cases do not linger, clears
the sweep stamp (`Application("ja_uploads_last_sweep")` — see above), and
answers 200. The seed page reads the runner's POSTed `{uploads, files}`
JSON for cases 90–97 and inserts the tracking rows (with the row's
`created_at`, else now) and creates the seeded files. Neither page must
ever be deployed on a real site.

With SQL Server Express instead, keep the generator's `offset_fetch`
dialect, point the connection strings at `localhost\SQLEXPRESS`, and
have the reset page execute
`conformance/test/conformance-schema-sqlserver.sql` — that is the
separate SQL Server CI run (`asp-sqlserver-conformance` job, below),
not this script's SQLite path. `run-asp-conformance.ps1` carries that
mode as `-SqlServer`, and `run-asp-conformance-sqlserver.ps1` is its
entry point: it installs SQLEXPRESS when nothing answers, creates the
`ja_conf_main` / `ja_conf_other` databases, runs the same script in
`-SqlServer` mode, then drives one inline `jaSlowProbe` query (declared
only in the deployed config, never in the shared manifest) whose slow
recursive-CTE statement must be stopped by its 1-second `timeout` and
answer `504 timeout` (contract B.3.1) — the real time-limit check the
SQLite driver cannot exercise (see below). The windows-2022 image
ships no usable engine (its Visual Studio 2022 LocalDB Runtime carries
`SqlLocalDB.exe` and LocalDB binaries but no LocalDB registry keys, so
`(localdb)\` connections are refused), so when SQLEXPRESS does not
answer the wrapper installs it from a pinned, SHA-256-verified source
— `SQLEXPR_x64_ENU.exe` 16.0.1000.6, a silent named-instance install.
On a developer machine with SQLEXPRESS already installed that step is
skipped.

### Running the .NET suite on SQL Server in CI

The `dotnet-sqlserver-conformance` job in `.github/workflows/ci.yml`
runs the same 148 cases against SQL Server 2022 through SqlClient
(`ConformanceTests` with `JA_CONFORMANCE_SQLSERVER` set): the in-process
harness points the `main`/`other` connections at `ja_conf_main` /
`ja_conf_other` (created when absent, reseeded from
`conformance/test/conformance-schema-sqlserver.sql` before every case),
selects the `offset_fetch` paging dialect, and registers the SqlClient
factory — no other adapter setting changes. The engine runs as a
service container (`mcr.microsoft.com/mssql/server`, pinned by digest,
health-checked) on `ubuntu-latest`; the only container settings are the
ones the image itself requires to start (licence acceptance and the `sa`
password, a throwaway value written in the workflow). Case 148 (a paged
read keeps the query's own ORDER BY) runs here exactly as in the SQLite
run.

### Running the SQL Server suite in CI

The `asp-sqlserver-conformance` job in `.github/workflows/ci.yml` runs
the same 148 cases against IIS Express + SQL Server Express through
SQLOLEDB (`conformance/asp-site/run-asp-conformance-sqlserver.ps1`,
which delegates the scratch-site build to `run-asp-conformance.ps1
-SqlServer`): the generated config keeps the `offset_fetch` paging
dialect, both connections point at `localhost\SQLEXPRESS` databases
`ja_conf_main` / `ja_conf_other` (created by the wrapper before the
run), and the reset page executes
`conformance/test/conformance-schema-sqlserver.sql` on both. The job
then asserts the real time limit above. The runner image provides
IIS Express, Node.js and SQLOLEDB but no usable engine, so the wrapper
installs SQLEXPRESS from the pinned installer before the suite runs;
`timeout-minutes: 25` bounds the job.

The first run of the old manual procedure (2025 / 2026-12-12) found and
fixed the adapter bugs recorded in `CHANGELOG.md` under "3.2.0"; the
suite passed 69/69 against IIS Express + SQLite ODBC since. The second
run (2026-12-12, same machine and tooling, adapter now in
`src/adapters/asp` served through the shared manifest in
`manifest-duplicate` mode) ran all 140 cases: 17 passed before any fix
(153 failures), found the bugs now recorded under "3.3.0" in
`CHANGELOG.md`, and passes 140/140 since — now also in CI on every pull
request and push to `main` (`asp-conformance` job).
The upload cases (70–88) run the same way against `upload.asp`: the
generated config's upload folders point at writable scratch
directories, and the reset page clears them between cases. Upload
tracking, claiming, and the sweep (89–97) run with a `seed-uploads.asp`
endpoint beside `reset.asp` (see above). The body-read and batch-read
cases (98–114) run the same way against `json_adapter.asp` — they are
the IIS coverage for the ASP body-read change (the Method-POST auth
context, the JSON-typed paging fields, and the per-entry batch results);
`scripts/check-asp.py` guards the same behaviours statically. The
keyset cases (115–130) run the same way — they are the IIS coverage for
the ASP keyset change (the `after`-presence dispatch, the hand-rolled
base64url cursor codec, the portable condition bound through the
extra-values channel, and JaKeysetProblems in the configuration check).
The unpaged-read row-cap cases (141–147) run the same way — they are the
IIS coverage for the ASP `max_rows` change (the Exists-guarded
`JaEffectiveMaxRows` reader, the capped recordset reader that abandons
the extra row and always Closes it, and `JaMaxRowsValue` in the
configuration check). The request-id and time-limit cases (131–137) run the same way; a real
time limit cannot be exercised through the ch-werner SQLite ODBC driver
(it accepts `CommandTimeout` but does not enforce it — verified by hand
with a 13-second recursive-CTE statement under a 1-second limit), so on
this SQLite run the timeout path stays pinned by each adapter's own
tests and `scripts/check-asp.py`. The SQL Server run
(`asp-sqlserver-conformance`, above) exercises a real limit: its
`jaSlowProbe` check asserts a statement stopped by `CommandTimeout`
answers `504 timeout`.

## Adding a case

Add `conformance/cases/NN-topic.json` (next number), name the state it
needs, and write the request and the exact expected response. If the
contract is silent on what an adapter should do, do not guess: leave the
case out and record the disagreement in the pull request instead.
Violations the contract already decides are adapter bugs — fix the adapter
in the same change.
