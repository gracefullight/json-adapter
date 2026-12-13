<%
' JsonAdapter Classic ASP adapter configuration.
'
' Copy this file to config.asp (keep it private) and adjust it. Setup and the
' auth hook are described in README.md; the full contract lives in
' ../../../docs/backend-contract.md.
'
' This adapter is verified by the static checks (scripts/check-asp.py)
' and by the conformance suite on IIS Express in CI (the
' asp-conformance job) and by hand (see ../../../conformance/README.md).
' Test it in your IIS environment.
'
' Every setting lives at the top level of the returned dictionary. An old
' configuration shape (a nested block, a separate queries dictionary, the
' old 2.x settings, or a renamed helper call) is reported by the
' configuration check and refused as a configuration problem; it is never
' read or merged.

' Records one renamed-helper use. The stubs below call this so the
' configuration check can report the problem in plain words; the value
' they return never serves a query.
Sub JaLegacyHelperProblem(sentence)
    Dim bucket, idx
    If JA_LEGACY_PROBLEMS Is Nothing Then
        Set JA_LEGACY_PROBLEMS = Server.CreateObject("Scripting.Dictionary")
        JA_LEGACY_PROBLEMS.Add "__count", 0
    End If
    idx = CLng(JA_LEGACY_PROBLEMS("__count"))
    JA_LEGACY_PROBLEMS.Add CStr(idx), sentence
    JA_LEGACY_PROBLEMS("__count") = idx + 1
End Sub

Dim JA_LEGACY_PROBLEMS
Set JA_LEGACY_PROBLEMS = Nothing

Function JaConfig()
    Dim cfg, auth, paging, filters, uploads, folders, docFolder, types, imageType, docType
    Dim connections, queries

    Set cfg = Server.CreateObject("Scripting.Dictionary")

    ' true adds a "detail" field to error responses so setup problems are
    ' visible. Development only: production keeps details in the log.
    cfg.Add "debug", False

    ' Absolute path to a log file OUTSIDE the web root, or "" for no log file.
    ' The default writes nothing: a log inside the web root (the old
    ' Server.MapPath("ja_adapter.log") default) could be downloaded from IIS.
    ' A relative path, or one that resolves under the web root, is refused
    ' (nothing is written). Keep the file in e.g. C:\inetpub\logs\ or App_Data.
    cfg.Add "log", ""

    ' Authentication hook the integrating site implements. It receives a
    ' Dictionary with: method, is_write (operation <> "read"), operation
    ' ("read", "write" or "upload"), name (query name for read/write, Null
    ' for upload), server (Request.ServerVariables), headers (Dictionary),
    ' request_id.
    '
    ' Return value: True = allow, False = deny (403), Null =
    ' unauthenticated (401). A hook that raises is treated as deny (403)
    ' and logged. Return Null when the caller has no authenticated
    ' identity. To supply server parameter values (JaQueryDef's
    ' server_params) alongside an allow, return
    ' JaAuthAllowWithParams(values) instead of True; a plain True supplies
    ' nothing, so a query declaring server parameters is refused with 403
    ' until the hook supplies them.
    '
    ' While "enabled" is False the adapter refuses every write and every
    ' upload; reads still run, unauthenticated - configure the hook if a query
    ' must not be exposed to anonymous users. When enabled, the hook also
    ' guards reads.
    Set auth = Server.CreateObject("Scripting.Dictionary")
    auth.Add "enabled", False
    cfg.Add "auth", auth

    ' Default query time limit in whole seconds for every query
    ' (contract B.3.1), applied as Command.CommandTimeout on every query
    ' statement. A query's own timeout (JaQueryTimeout below) overrides
    ' it. Unset (or commented out) means no limit. A value that is not a
    ' positive whole number is reported by the configuration check and
    ' treated as unset at request time.
    ' cfg.Add "query_timeout", 30

    ' Shared query manifest (contract B.3.2): path to one neutral JSON file
    ' whose "queries" object holds the query definitions
    ' (kind/connection/sql/params/server_params/array_params/filters/
    ' keyset/timeout) every adapter can load. Connections are named in the
    ' file -- no secrets belong there; this config keeps the connection
    ' strings, upload and idempotency settings. Absent (the default) reads
    ' no manifest. Inline queries below keep working alongside it; a name
    ' declared in both places is a configuration problem (the check reports
    ' it, that query answers 500), and a missing or unparsable manifest is
    ' reported by the check and makes only the manifest queries
    ' unavailable. A relative path resolves under the web root. The adapter
    ' stats the file per request and re-reads it only when it changed
    ' (only the raw text is cached in Application state -- plain values,
    ' never objects, which IIS refuses there), so an edited manifest takes
    ' effect on the next request. The JSON Schema lives at
    ' ../../../docs/query-manifest.schema.json.
    ' cfg.Add "query_manifest", "C:\inetpub\app\queries.manifest.json"

    ' Read paging bounds.
    ' dialect: "limit" (MySQL/PostgreSQL/SQLite, default) or "offset_fetch" (SQL Server 2012+).
    ' max_rows (optional): the row cap for unpaged reads (contract B.6); an
    ' unpaged read yielding more rows than this answers 400 too_many_rows
    ' ("Too many rows"). A query's own JaQueryMaxRows overrides it; unset
    ' (the commented-out default here) means no cap. Paged and keyset reads
    ' are never capped this way.
    Set paging = Server.CreateObject("Scripting.Dictionary")
    paging.Add "default_size", 20
    paging.Add "max_size", 100
    paging.Add "dialect", "limit"
    ' paging.Add "max_rows", 1000
    cfg.Add "paging", paging

    ' Longest value list an in/notin filter may carry.
    Set filters = Server.CreateObject("Scripting.Dictionary")
    filters.Add "max_in_values", 100
    cfg.Add "filters", filters

    ' ------------------------------------------------------------------
    ' Named database connections. Requests have no host: each query names
    ' its connection. A query may instead carry "connection_string"
    ' directly. A plain connection string keeps working unchanged; wrap it
    ' in JaConnectionDef(connStr, table) to also name the idempotency
    ' table for keyed writes on that connection (contract B.2.4). The site
    ' creates the table -- the adapter never creates or cleans it -- and a
    ' keyed write whose connection names no table is refused with 400; an
    ' invalid identifier here is 500.
    '     CREATE TABLE ja_idempotency_keys (
    '       idempotency_key NVARCHAR(128) NOT NULL PRIMARY KEY,
    '       fingerprint NVARCHAR(MAX) NOT NULL,
    '       response_body NVARCHAR(MAX) NULL,
    '       created_at VARCHAR(19) NOT NULL
    '     );
    ' ASP stores the canonical fingerprint TEXT (there is no reliable hash
    ' function in Classic ASP), which grows with the request -- the column
    ' must hold it whole. A short or fixed-length (padded) fingerprint
    ' column truncates or pads the text, so every repeat fingerprints
    ' differently and answers 409 idempotency_mismatch instead of replaying.
    ' created_at is "YYYY-MM-DD HH:MM:SS" LOCAL server time (Classic ASP has
    ' no reliable UTC clock); compare cleanup windows against the same
    ' clock, e.g. DELETE FROM ja_idempotency_keys
    ' WHERE created_at < DateAdd('d', -7, Now()) formatted the same way.
    Set connections = Server.CreateObject("Scripting.Dictionary")
    connections.Add "main", "Provider=SQLOLEDB;Data Source=localhost;Initial Catalog=app;User ID=app;Password=change-me;"
    ' connections.Add "main", JaConnectionDef("Provider=SQLOLEDB;Data Source=localhost;Initial Catalog=app;User ID=app;Password=change-me;", "ja_idempotency_keys")
    cfg.Add "connections", connections

    ' Query allowlist: name -> JaQueryDef(kind, connection, sql, params, filters).
    '   kind     : "read" (GET) or "write" (POST JSON body)
    '   sql      : fixed SQL with :name placeholders only
    '   params   : allowed client parameter names; each must be sent exactly once
    '   filters  : allowed filter columns for reads; SQL needs one {filters}
    '              marker directly after WHERE (Empty when no filters)
    ' Server parameters (values only from the auth hook, via
    ' JaAuthAllowWithParams; a client sending one is refused 400 and a declared
    ' one the hook did not supply is refused 403) are declared by wrapping the
    ' definition in JaServerParams(def, Array("userId")) - see getOwnUser.
    ' Array parameters (names from params sent as a JSON array of scalars;
    ' each :name occurrence expands into one bound ? per element) are declared
    ' by wrapping the definition in JaArrayParams(def, Array("ids")) - see
    ' getUsersByIds.
    Set queries = Server.CreateObject("Scripting.Dictionary")

    ' Read query without filters: GET ?name=getUser&params={"id":7}
    queries.Add "getUser", JaQueryDef( _
        "read", "main", _
        "SELECT id, name, age FROM users WHERE id = :id", _
        Array("id"), Empty)

    ' Read query with an array parameter: the client sends
    ' params={"ids":[1,2]} and :ids expands into one bound ? per element.
    queries.Add "getUsersByIds", JaArrayParams(JaQueryDef( _
        "read", "main", _
        "SELECT id, name, age FROM users WHERE id IN (:ids)", _
        Array("ids"), Empty), Array("ids"))

    ' Write query with an array parameter: params={"ids":[1,2]}.
    queries.Add "deactivateUsers", JaArrayParams(JaQueryDef( _
        "write", "main", _
        "UPDATE users SET age = 0 WHERE id IN (:ids)", _
        Array("ids"), Empty), Array("ids"))

    ' Read query with filters and paging:
    ' GET ?name=listUsers&params={"status":"active"}&filter=[{"column":"age","op":"gte","value":18}]&page=1&size=20
    queries.Add "listUsers", JaQueryDef( _
        "read", "main", _
        "SELECT id, name, age, status FROM users WHERE status = :status AND {filters}", _
        Array("status"), Array("name", "age", "created_at"))

    ' Read query with keyset (cursor) paging (contract B.6): the client sends
    ' after= for the first page and after=<page.next> for later pages; the
    ' columns must be NOT NULL and together unique (here created_at, then
    ' the primary key id).
    queries.Add "listUsersKeyset", JaKeyset(JaQueryDef( _
        "read", "main", _
        "SELECT id, name, age, created_at FROM users WHERE {filters}", _
        Array(), Array("id", "name", "age", "status", "created_at")), _
        Array(JaKeysetColumn("created_at", "desc"), JaKeysetColumn("id", "desc")))

    ' Write query: POST {"name":"updateUser","params":{"name":"Grace","id":7}}
    queries.Add "updateUser", JaQueryDef( _
        "write", "main", _
        "UPDATE users SET name = :name WHERE id = :id", _
        Array("name", "id"), Empty)

    ' Write query that inserts and reports insertId.
    queries.Add "insertUser", JaQueryDef( _
        "write", "main", _
        "INSERT INTO users (name, age) VALUES (:name, :age)", _
        Array("name", "age"), Empty)

    ' Read whose owner id comes only from the auth hook: JaServerParams
    ' declares the server parameters; the client sends no userId, and the hook
    ' supplies it via JaAuthAllowWithParams.
    queries.Add "getOwnUser", JaServerParams(JaQueryDef( _
        "read", "main", _
        "SELECT id, name, age FROM users WHERE id = :userId AND {filters}", _
        Array(), Empty), Array("userId"))

    cfg.Add "queries", queries

    ' Renamed-helper uses recorded above land here so the configuration
    ' check reports each one; an old config that only renamed its helpers
    ' still fails the check and its queries answer as broken definitions.
    If Not JA_LEGACY_PROBLEMS Is Nothing Then
        cfg.Add "__legacy_helper_problems", JA_LEGACY_PROBLEMS
    End If

    ' Uploads: the policy lives here; client claims are ignored.
    Set uploads = Server.CreateObject("Scripting.Dictionary")

    ' folder name the client sends => server directory (+ optional public url).
    ' Keep dir outside the web root, or disable script execution in it.
    Set folders = Server.CreateObject("Scripting.Dictionary")
    Set docFolder = Server.CreateObject("Scripting.Dictionary")
    docFolder.Add "dir", "C:\inetpub\storage\uploads\doc"
    docFolder.Add "url", "/storage/uploads/doc"
    folders.Add "doc", docFolder
    uploads.Add "folders", folders

    ' type hint used when the client sends no type
    uploads.Add "default_type", "document"

    ' rule groups keyed by the client type hint
    Set types = Server.CreateObject("Scripting.Dictionary")

    Set imageType = Server.CreateObject("Scripting.Dictionary")
    imageType.Add "extensions", Array("jpg", "jpeg", "png", "gif", "webp")
    imageType.Add "mime_types", Array("image/jpeg", "image/png", "image/gif", "image/webp")
    imageType.Add "max_size", 10485760
    imageType.Add "max_width", 4000
    imageType.Add "max_height", 4000
    types.Add "image", imageType

    Set docType = Server.CreateObject("Scripting.Dictionary")
    docType.Add "extensions", Array("pdf", "txt", "csv")
    docType.Add "mime_types", Array("application/pdf", "text/plain", "text/csv")
    docType.Add "max_size", 20971520
    types.Add "document", docType

    uploads.Add "types", types

    ' Upload tracking (contract B.9): opt-in. The site creates the
    ' table in the named connection's database; a successful upload then
    ' inserts its row (path, unclaimed, now) before answering 201, the
    ' response gains a "path" field ("<folder>/<file>") a later write/batch
    ' claims with its top-level "uploads" array, and each upload
    ' opportunistically sweeps unclaimed files older than the TTL (sweep
    ' interval and per-sweep bound are fixed by the contract). Without these
    ' entries nothing changes: no "path" field, and a write carrying
    ' "uploads" is refused with 400.
    '     CREATE TABLE ja_uploads (
    '       path NVARCHAR(512) NOT NULL PRIMARY KEY,
    '       claimed BIT NOT NULL DEFAULT 0,
    '       created_at VARCHAR(19) NOT NULL
    '     );
    ' created_at is "YYYY-MM-DD HH:MM:SS" LOCAL server time (Classic ASP has
    ' no reliable UTC clock; the sweep compares against the same clock).
    '     uploads.Add "tracking_connection", "main"
    '     uploads.Add "tracking_table", "ja_uploads"
    '     uploads.Add "tracking_ttl_hours", 24
    cfg.Add "uploads", uploads

    Set JaConfig = cfg
End Function

' Query definition (docs/backend-contract.md B.3).
Function JaQueryDef(kind, connection, sql, params, filterColumns)
    Dim q
    Set q = Server.CreateObject("Scripting.Dictionary")
    q.Add "kind", kind
    q.Add "connection", connection
    q.Add "sql", sql
    q.Add "params", params
    q.Add "filters", filterColumns
    q.Add "array_params", Empty
    q.Add "server_params", Empty
    Set JaQueryDef = q
End Function

' A named connection with its idempotency table (contract B.2.4):
' JaConnectionDef(connStr, table) returns a Dictionary the connections map
' accepts beside a plain connection string, which keeps working unchanged:
'   connections.Add "main", JaConnectionDef("Provider=...", "ja_idempotency_keys")
' The table is created by the site (see the CREATE TABLE example above); a
' query may instead carry its own "idempotency_table" entry.
Function JaConnectionDef(connectionString, idempotencyTable)
    Dim c
    Set c = Server.CreateObject("Scripting.Dictionary")
    c.Add "connection_string", CStr(connectionString)
    c.Add "idempotency_table", CStr(idempotencyTable)
    Set JaConnectionDef = c
End Function

' Declares the array parameters of a query (contract B.4): names from the
' query's params that the client sends as a JSON array of scalars. Each :name
' occurrence in the SQL expands into one bound ? per element, for reads and
' writes and when the name appears twice. Chains onto a JaQueryDef result
' and returns it, so existing five-argument JaQueryDef calls keep working
' unchanged:
'   queries.Add "getUsersByIds", JaArrayParams(JaQueryDef(...), Array("ids"))
' An empty list, more than filters.max_in_values elements, a non-scalar
' element, a scalar sent here, or an array sent for a scalar parameter is
' refused with 400 bad_request; server parameters stay scalar.
Function JaArrayParams(queryDef, arrayParams)
    If JaIsDict(queryDef) Then
        If queryDef.Exists("array_params") Then queryDef.Remove "array_params"
        queryDef.Add "array_params", arrayParams
    End If
    Set JaArrayParams = queryDef
End Function

' Declares the server parameters of a query (contract B.4): names whose
' values come only from the auth hook (JaAuthAllowWithParams), never from the
' client. Chains onto a JaQueryDef result and returns it, so existing
' five-argument JaQueryDef calls keep working unchanged:
'   queries.Add "getOwnUser", JaServerParams(JaQueryDef(...), Array("userId"))
Function JaServerParams(queryDef, serverParams)
    If JaIsDict(queryDef) Then
        If queryDef.Exists("server_params") Then queryDef.Remove "server_params"
        queryDef.Add "server_params", serverParams
    End If
    Set JaServerParams = queryDef
End Function

' Declares the per-statement time limit of a query in whole seconds
' (contract B.3.1): the limit is applied as Command.CommandTimeout on every
' statement the query runs (a paged read's COUNT and page query each get it;
' every batch step gets its own query's limit). Chains onto a JaQueryDef
' result and returns it, so existing five-argument JaQueryDef calls keep
' working unchanged:
'   queries.Add "listUsers", JaQueryTimeout(JaQueryDef(...), 10)
' Unset means the config's top-level "query_timeout" default applies, and
' both unset means no limit. A statement stopped by the limit answers
' 504 timeout where ADO reports it distinguishably (else 500).
Function JaQueryTimeout(queryDef, timeoutSeconds)
    If JaIsDict(queryDef) Then
        If queryDef.Exists("timeout") Then queryDef.Remove "timeout"
        queryDef.Add "timeout", timeoutSeconds
    End If
    Set JaQueryTimeout = queryDef
End Function

' Declares the row cap of an unpaged read in whole rows (contract B.6):
' an unpaged read of the query yielding more rows than this answers 400
' too_many_rows ("Too many rows"). Chains onto a JaQueryDef result and
' returns it, so existing five-argument JaQueryDef calls keep working
' unchanged:
'   queries.Add "listUsers", JaQueryMaxRows(JaQueryDef(...), 500)
' Unset means the paging dictionary's "max_rows" default applies, and
' both unset means no cap. Paged and keyset reads are never capped.
Function JaQueryMaxRows(queryDef, maxRows)
    If JaIsDict(queryDef) Then
        If queryDef.Exists("max_rows") Then queryDef.Remove "max_rows"
        queryDef.Add "max_rows", maxRows
    End If
    Set JaQueryMaxRows = queryDef
End Function

' One keyset column (contract B.6): a { column, order } Dictionary where
' order is "asc" or "desc", for JaKeyset below.
Function JaKeysetColumn(column, orderValue)
    Dim c
    Set c = Server.CreateObject("Scripting.Dictionary")
    c.Add "column", CStr(column)
    c.Add "order", CStr(orderValue)
    Set JaKeysetColumn = c
End Function

' Declares the keyset (cursor) paging columns of a read (contract B.6):
' an ordered list of 1 to 3 JaKeysetColumn entries. The client selects
' keyset paging with `after` (empty for the first page, then the page.next
' cursor). The columns MUST be NOT NULL and together identify a row
' uniquely — end with a unique key (for example the primary key). Chains
' onto a JaQueryDef result and returns it, so existing five-argument
' JaQueryDef calls keep working unchanged:
'   queries.Add "listUsersKeyset", JaKeyset(JaQueryDef(...), _
'       Array(JaKeysetColumn("created_at", "desc"), JaKeysetColumn("id", "desc")))
Function JaKeyset(queryDef, keysetColumns)
    If JaIsDict(queryDef) Then
        If queryDef.Exists("keyset") Then queryDef.Remove "keyset"
        queryDef.Add "keyset", keysetColumns
    End If
    Set JaKeyset = queryDef
End Function

' ---------------------------------------------------------------------
' Renamed helpers. An old config.asp that still calls one of these names
' must update the call: each stub only records a configuration problem
' (reported by the configuration check, like any other) and returns an
' empty Dictionary that never serves a query.
' ---------------------------------------------------------------------

Function JaV3QueryDef(kind, connection, sql, params, filterColumns)
    JaLegacyHelperProblem "JaV3QueryDef was renamed to JaQueryDef: update config.asp"
    Set JaV3QueryDef = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3ConnectionDef(connectionString, idempotencyTable)
    JaLegacyHelperProblem "JaV3ConnectionDef was renamed to JaConnectionDef: update config.asp"
    Set JaV3ConnectionDef = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3ServerParams(queryDef, serverParams)
    JaLegacyHelperProblem "JaV3ServerParams was renamed to JaServerParams: update config.asp"
    Set JaV3ServerParams = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3ArrayParams(queryDef, arrayParams)
    JaLegacyHelperProblem "JaV3ArrayParams was renamed to JaArrayParams: update config.asp"
    Set JaV3ArrayParams = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3Keyset(queryDef, keysetColumns)
    JaLegacyHelperProblem "JaV3Keyset was renamed to JaKeyset: update config.asp"
    Set JaV3Keyset = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3KeysetColumn(column, orderValue)
    JaLegacyHelperProblem "JaV3KeysetColumn was renamed to JaKeysetColumn: update config.asp"
    Set JaV3KeysetColumn = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3QueryTimeout(queryDef, timeoutSeconds)
    JaLegacyHelperProblem "JaV3QueryTimeout was renamed to JaQueryTimeout: update config.asp"
    Set JaV3QueryTimeout = Server.CreateObject("Scripting.Dictionary")
End Function

Function JaV3QueryMaxRows(queryDef, maxRows)
    JaLegacyHelperProblem "JaV3QueryMaxRows was renamed to JaQueryMaxRows: update config.asp"
    Set JaV3QueryMaxRows = Server.CreateObject("Scripting.Dictionary")
End Function

' Example auth hook. Copy into config.asp and set auth("enabled") = True when
' you wire it up. It receives a Dictionary context.
'
' Function JaAuthAllow(context)
'     Dim allowedOrigins, origin, referer, parts, scheme, hostName, port
'     JaAuthAllow = False
'
'     ' Require a signed-in session.
'     If IsEmpty(Session("user")) Then Exit Function
'     If Session("user") = "" Then
'         ' Distinguish "no identity" (401) from "denied" (403):
'         ' return Null when the request is anonymous.
'         JaAuthAllow = Null
'         Exit Function
'     End If
'
'     ' Reads: allow any signed-in user (tighten as needed).
'     If Not context("is_write") Then
'         JaAuthAllow = True
'         Exit Function
'     End If
'
'     ' Writes: same-origin check. Compare the exact origin (scheme + host +
'     ' port), never a prefix. A prefix check would let
'     ' https://your-site.example.evil.com through.
'     allowedOrigins = Array("https://your-site.example")
'
'     origin = ""
'     If context("headers").Exists("Origin") Then origin = CStr(context("headers")("Origin"))
'
'     If origin = "" Then
'         referer = ""
'         If context("headers").Exists("Referer") Then referer = CStr(context("headers")("Referer"))
'         origin = JaOriginFromUrl(referer) ' see inc/ja_http.asp
'     End If
'
'     If origin = "" Then Exit Function ' No Origin and no Referer: refuse the write.
'     JaAuthAllow = JaArrayContains(allowedOrigins, origin)
' End Function
%>
