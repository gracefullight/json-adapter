using System.Data;
using System.Data.Common;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Data.SqlClient;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// Shared conformance suite (conformance/ at the repository root):
/// one language-neutral fixture (conformance/fixture.json) and one JSON file
/// per case (conformance/cases/*.json), run here against the .NET adapter in
/// process, in the existing dotnet CI job. The database is reseeded from the
/// fixture's schema before every case (and every repeat step), the adapter
/// config is built from the fixture, and the auth hook (fixture
/// <c>auth.header</c>) selects the outcome per request header. Failures report
/// the case file name. Exact comparison by default;
/// <c>{"$matcher":"anyOf",...}</c> remains for rolled-back insert ids
/// (contract B.2.2), and <c>{"$matcher":"generatedFileName"}</c> /
/// <c>{"$matcher":"generatedUrl"}</c> match the server-generated upload
/// name/path (contract B.9); <c>{"$matcher":"keysetCursor",...}</c> checks a
/// minted keyset cursor decodes to the expected values (contract B.6);
/// <c>{"$matcher":"problem",...}</c> is still understood but no case uses
/// it. Upload cases go to the /upload endpoint
/// with the fixture's upload policy, stored into a per-case scratch directory
/// removed with the factory.
/// </summary>
[Collection(UploadSweepCollection.Name)]
public sealed class ConformanceTests
{
    private static readonly string Root = FindRoot();
    private static readonly JsonObject Fixture = JsonNode.Parse(File.ReadAllText(Path.Combine(Root, "conformance", "fixture.json")))!.AsObject();

    private static string FindRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !Directory.Exists(Path.Combine(dir.FullName, "conformance", "cases")))
        {
            dir = dir.Parent;
        }
        return dir?.FullName ?? throw new InvalidOperationException("conformance/cases not found above the test output");
    }

    /// <summary>
    /// When the JA_CONFORMANCE_SQLSERVER environment variable names the
    /// SQL Server data source, this harness runs the same cases against a
    /// real SQL Server (the dotnet-sqlserver-conformance CI job) instead of
    /// per-case SQLite files: the sqlserver schema variant, the
    /// ja_conf_main / ja_conf_other databases, and the offset_fetch paging
    /// dialect. Unset (the hand-written suite's default), everything stays
    /// SQLite exactly as before. The variable is read only here, in test
    /// code; production code gains no new setting.
    /// </summary>
    private static string? SqlServerConnectionString(string database)
    {
        if (Environment.GetEnvironmentVariable("JA_CONFORMANCE_SQLSERVER") is not { Length: > 0 } server)
        {
            return null;
        }
        var password = Environment.GetEnvironmentVariable("JA_CONFORMANCE_SA_PASSWORD") ?? "";
        return $"Server={server};Database={database};User Id=sa;Password={password};TrustServerCertificate=True;Encrypt=False";
    }

    private static bool SqlServerMode => SqlServerConnectionString("master") is not null;

    private static void RegisterSqlServerFactory()
    {
        try
        {
            DbProviderFactories.GetFactory("Microsoft.Data.SqlClient");
        }
        catch (ArgumentException)
        {
            DbProviderFactories.RegisterFactory("Microsoft.Data.SqlClient", SqlClientFactory.Instance);
        }
    }

    public static IEnumerable<object[]> CaseFiles()
    {
        var files = Directory.GetFiles(Path.Combine(Root, "conformance", "cases"), "*.json").OrderBy(f => f, StringComparer.Ordinal);
        return files.Select(f => new object[] { Path.GetFileName(f) });
    }

    [Theory]
    [MemberData(nameof(CaseFiles))]
    public async Task ConformanceCase(string fileName)
    {
        var caseJson = JsonNode.Parse(File.ReadAllText(Path.Combine(Root, "conformance", "cases", fileName)))!.AsObject();
        var failures = new List<string>();

        // One factory (and database pair) per case: the auth hook reads the
        // request headers itself, so repeat/after steps can run against the
        // same adapter and observe the state the first request left behind.
        // Reseed once, before the first step only.
        ResetSweepGate();
        string dbFile;
        string otherFile;
        if (SqlServerMode)
        {
            RegisterSqlServerFactory();
            EnsureSqlServerDatabases();
            // On SQL Server the case's databases are the shared
            // ja_conf_main / ja_conf_other pair (the ASP SQL Server run's
            // databases) and the adapter's main/other connections point at
            // them; the per-case SQLite file paths below stay unused.
            dbFile = "";
            otherFile = "";
            ReseedSqlServer("ja_conf_main");
            ReseedSqlServer("ja_conf_other");
        }
        else
        {
            var probe = new JsonAdapterFactory(configureServices: _ => { });
            dbFile = probe.DbFile;
            otherFile = dbFile + ".other";
            probe.Dispose();
            Reseed(dbFile);
            Reseed(otherFile);
        }

        // Generated upload paths captured from earlier steps of this case,
        // by "<folder>|<extension>", so a later exact expectation can name
        // the file an earlier upload stored (contract B.9).
        var generatedPaths = new Dictionary<string, string>(StringComparer.Ordinal);
        JsonNode? SubstituteGenerated(JsonNode? node)
        {
            // Work on a deep clone: a JsonNode that already has a parent
            // cannot be reassigned into another slot, and mutating the
            // parsed case would corrupt later steps.
            node = node?.DeepClone();
            if (node is JsonObject obj)
            {
                foreach (var key in obj.Select(pair => pair.Key).ToList())
                {
                    obj[key] = SubstituteGenerated(obj[key]);
                }
                return obj;
            }
            if (node is JsonArray arr)
            {
                for (var i = 0; i < arr.Count; i++)
                {
                    arr[i] = SubstituteGenerated(arr[i]);
                }
                return arr;
            }
            if (node is JsonValue value && value.TryGetValue(out string? text) && text is not null
                && text.Contains("$GENERATED_", StringComparison.Ordinal))
            {
                // The token may be embedded ("doc/$GENERATED_DOC_TXT"):
                // replace it with the captured path's file name.
                var replaced = System.Text.RegularExpressions.Regex.Replace(
                    text,
                    @"\$GENERATED_([A-Za-z0-9]+)_([A-Za-z0-9]+)",
                    match =>
                    {
                        var key = match.Groups[1].Value.ToLowerInvariant() + "|" + match.Groups[2].Value.ToLowerInvariant();
                        if (generatedPaths.TryGetValue(key, out var captured))
                        {
                            var slash = captured.LastIndexOf('/');
                            return slash < 0 ? captured : captured[(slash + 1)..];
                        }
                        return match.Value;
                    });
                if (replaced != text)
                {
                    return JsonValue.Create(replaced);
                }
            }
            return node?.DeepClone();
        }

        var uploadScratch = Path.Combine(Path.GetTempPath(), "ja_conf_uploads_" + Guid.NewGuid().ToString("N"));
        using var factory = new JsonAdapterFactory(
            configureServices: services => services.AddSingleton<IJsonAdapterAuth>(_ => new HeaderAuth()),
            extraConfig: BuildExtraConfig(dbFile, otherFile, uploadScratch),
            isolateConfig: true);
        using var client = factory.CreateClient();
        SeedCaseUploads(caseJson, dbFile, uploadScratch);

        string? keysetCursor = null;
        async Task RunStepAsync(JsonObject? request, JsonObject? expect, string label)
        {
            if (request is null || expect is null)
            {
                return;
            }
            using var httpRequest = BuildRequest(request);
            using var response = await client.SendAsync(httpRequest);
            var body = JsonNode.Parse(await response.Content.ReadAsStringAsync());
            if (body is JsonObject bodyObject)
            {
                var generatedPath = (string?)bodyObject["path"];
                var folderName = (string?)bodyObject["folder"];
                var storedFile = (string?)bodyObject["file"];
                if (!string.IsNullOrEmpty(generatedPath) && !string.IsNullOrEmpty(folderName) && !string.IsNullOrEmpty(storedFile))
                {
                    var extension = Path.GetExtension(storedFile).TrimStart('.');
                    generatedPaths[folderName.ToLowerInvariant() + "|" + extension.ToLowerInvariant()] = generatedPath;
                }
            }
            var foundCursor = FindKeysetCursor(body);
            if (foundCursor is not null)
            {
                keysetCursor = foundCursor;
            }
            if ((int)response.StatusCode != (int?)expect["status"])
            {
                failures.Add($"{fileName} ({label}): status {(int)response.StatusCode}, expected {(int?)expect["status"]}; body {body}");
                return;
            }
            if (expect["headers"] is JsonObject expectedHeaders)
            {
                foreach (var (name, value) in expectedHeaders)
                {
                    // A {"$matcher":"requestId"} expectation (contract B.8):
                    // the generated id is present and matches the documented
                    // shape, never an exact value.
                    if (value is JsonObject matcher && (string?)matcher["$matcher"] == "requestId")
                    {
                        string? generated = response.Headers.TryGetValues(name, out var gv) ? gv.FirstOrDefault() : null;
                        if (generated is null || !System.Text.RegularExpressions.Regex.IsMatch(generated, "^[A-Za-z0-9._-]{1,64}$"))
                        {
                            failures.Add($"{fileName} ({label}): header {name} '{generated}', expected a generated request id");
                        }
                        continue;
                    }
                    string? actual = name.Equals("content-type", StringComparison.OrdinalIgnoreCase)
                        ? response.Content.Headers.ContentType?.ToString()
                        : name.Equals("cache-control", StringComparison.OrdinalIgnoreCase)
                            ? (response.Headers.CacheControl?.NoStore == true ? "no-store" : null)
                            : name.Equals("x-content-type-options", StringComparison.OrdinalIgnoreCase)
                                ? (response.Headers.TryGetValues("X-Content-Type-Options", out var v) ? v.FirstOrDefault() : null)
                                : response.Headers.TryGetValues(name, out var hv) ? string.Join(", ", hv) : null;
                    if (!string.Equals(actual, (string?)value, StringComparison.Ordinal))
                    {
                        failures.Add($"{fileName} ({label}): header {name} '{actual}', expected '{value}'");
                    }
                }
            }
            var expectedBody = SubstituteGenerated(expect["body"]?.DeepClone());
            if (!Matches(expectedBody, body, generatedPaths))
            {
                failures.Add($"{fileName} ({label}): body {body}, expected {expect["body"]}");
            }
        }

        try
        {
            await RunStepAsync(caseJson["request"]?.AsObject(), caseJson["expect"]?.AsObject(), "request");
            if (caseJson["repeat"] is JsonObject repeat)
            {
                await RunStepAsync(repeat, caseJson["expect_repeat"]?.AsObject(), "repeat");
            }
            if (caseJson["steps"] is JsonArray steps)
            {
                // Keyset walk (contract B.6): each step replays the previous
                // response's page.next as its `after` (after the repeat, so
                // an insert between pages is already in place).
                var cursor = keysetCursor;
                var expectSteps = caseJson["expect_steps"] as JsonArray;
                for (var i = 0; i < steps.Count; i++)
                {
                    var step = steps[i]!.AsObject();
                    if (cursor is not null)
                    {
                        if (step["body"]?["read"] is JsonObject bodyRead)
                        {
                            bodyRead["after"] = cursor;
                        }
                        else if (step["body"]?["reads"] is JsonArray batchEntries && batchEntries.Count > 0)
                        {
                            // The keyset entry is the one declaring `after`.
                            foreach (var entryNode in batchEntries)
                            {
                                var entry = entryNode!.AsObject();
                                if (entry.ContainsKey("after"))
                                {
                                    entry["after"] = cursor;
                                }
                            }
                        }
                        else if (step["query"] is JsonObject query)
                        {
                            query["after"] = cursor;
                        }
                    }
                    await RunStepAsync(step, expectSteps?[i]?.AsObject(), $"step {i}");
                    cursor = keysetCursor;
                }
            }
            if (caseJson["after"] is JsonObject after)
            {
                await RunStepAsync(after, caseJson["expect_after"]?.AsObject(), "after");
            }
        }
        finally
        {
            if (!SqlServerMode)
            {
                try { File.Delete(otherFile); } catch (IOException) { }
            }
            try { Directory.Delete(uploadScratch, recursive: true); } catch (IOException) { }
        }

        Assert.True(failures.Count == 0, string.Join("\n", failures));
    }

    /// <summary>Finds a minted keyset cursor (page.next), descending into batch-read results.</summary>
    private static string? FindKeysetCursor(JsonNode? node)
    {
        if (node is JsonObject obj)
        {
            if (obj["page"]?["next"] is JsonValue nextValue && nextValue.TryGetValue(out string? nextText) && nextText is not null)
            {
                return nextText;
            }
            if (obj["results"] is JsonArray results)
            {
                foreach (var entry in results)
                {
                    var found = FindKeysetCursor(entry?["body"]);
                    if (found is not null)
                    {
                        return found;
                    }
                }
            }
        }
        return null;
    }

    /// <summary>
    /// Seeds a case's tracking rows (<c>seed_uploads</c>: path, claimed, and
    /// an optional created_at — an old created_at drives the sweep without a
    /// production seam) and its files in the scratch folders
    /// (<c>seed_files</c>), so claim and sweep cases start from a known
    /// uploads table (contract B.9). Rows go into the <c>main</c> database
    /// the tracking connection names.
    /// </summary>
    private static void SeedCaseUploads(JsonObject caseJson, string dbFile, string uploadScratch)
    {
        if (caseJson["seed_uploads"] is JsonArray rows && rows.Count > 0)
        {
            if (SqlServerMode)
            {
                SeedCaseUploadsSqlServer(rows);
            }
            else
            {
                SeedCaseUploadsSqlite(rows, dbFile);
            }
        }
        if (caseJson["seed_files"] is JsonArray files)
        {
            foreach (var fileNode in files)
            {
                var file = fileNode!.AsObject();
                var dir = Path.Combine(uploadScratch, (string?)file["folder"] ?? "");
                Directory.CreateDirectory(dir);
                File.WriteAllText(Path.Combine(dir, (string?)file["name"] ?? ""), "seeded");
            }
        }
    }

    private static void SeedCaseUploadsSqlite(JsonArray rows, string dbFile)
    {
        using var connection = new SqliteConnection("Data Source=" + dbFile + ";Pooling=False");
        connection.Open();
        foreach (var rowNode in rows)
        {
            var row = rowNode!.AsObject();
            var createdAt = (string?)row["created_at"] ?? DateTime.UtcNow.ToString("yyyy-MM-dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture);
            using var command = connection.CreateCommand();
            command.CommandText = "INSERT INTO ja_uploads (path, claimed, created_at) VALUES ($path, $claimed, $created_at)";
            var pathParam = command.CreateParameter();
            pathParam.ParameterName = "$path";
            pathParam.Value = (string?)row["path"] ?? "";
            command.Parameters.Add(pathParam);
            var claimedParam = command.CreateParameter();
            claimedParam.ParameterName = "$claimed";
            claimedParam.Value = (int?)row["claimed"] ?? 0;
            command.Parameters.Add(claimedParam);
            var createdParam = command.CreateParameter();
            createdParam.ParameterName = "$created_at";
            createdParam.Value = createdAt;
            command.Parameters.Add(createdParam);
            command.ExecuteNonQuery();
        }
    }

    private static void SeedCaseUploadsSqlServer(JsonArray rows)
    {
        using var connection = new SqlConnection(SqlServerConnectionString("ja_conf_main"));
        connection.Open();
        foreach (var rowNode in rows)
        {
            var row = rowNode!.AsObject();
            var createdAtText = (string?)row["created_at"];
            var createdAt = createdAtText is null
                ? DateTime.UtcNow
                : DateTime.Parse(createdAtText, System.Globalization.CultureInfo.InvariantCulture);
            using var command = connection.CreateCommand();
            command.CommandText = "INSERT INTO ja_uploads (path, claimed, created_at) VALUES (@path, @claimed, @created_at)";
            var pathParam = command.CreateParameter();
            pathParam.ParameterName = "@path";
            pathParam.Value = (string?)row["path"] ?? "";
            command.Parameters.Add(pathParam);
            var claimedParam = command.CreateParameter();
            claimedParam.ParameterName = "@claimed";
            claimedParam.Value = ((int?)row["claimed"] ?? 0) != 0;
            command.Parameters.Add(claimedParam);
            var createdParam = command.CreateParameter();
            createdParam.ParameterName = "@created_at";
            createdParam.Value = createdAt;
            command.Parameters.Add(createdParam);
            command.ExecuteNonQuery();
        }
    }

    /// <summary>
    /// Resets the upload sweep's once-per-interval gate (a static in
    /// production) by reflection, so each case's sweep can run in this test
    /// process without a production test seam (contract B.9.3).
    /// </summary>
    private static void ResetSweepGate()
    {
        var field = typeof(UploadHandler).GetField("LastSweep",
            System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.NonPublic);
        field?.SetValue(null, DateTimeOffset.MinValue);
    }

    private static void Reseed(string path)
    {
        using var connection = new SqliteConnection("Data Source=" + path + ";Pooling=False");
        connection.Open();
        var schema = string.Join("\n", File.ReadAllLines(SchemaPath()).Where(line => !line.TrimStart().StartsWith("--", StringComparison.Ordinal)));
        foreach (var statement in schema.Split(';'))
        {
            var text = statement.Trim();
            if (text.Length == 0)
            {
                continue;
            }
            using var command = connection.CreateCommand();
            command.CommandText = text;
            command.ExecuteNonQuery();
        }
    }

    private static string SchemaPath()
    {
        var dialects = Fixture["schema"]!["dialects"]!.AsObject();
        var dialectKey = SqlServerMode ? "sqlserver" : "sqlite";
        var file = (string?)dialects[dialectKey] ?? (string?)Fixture["schema"]!["file"];
        return Path.Combine(Root, "conformance", file!);
    }

    /// <summary>
    /// Creates ja_conf_main / ja_conf_other on the SQL Server when absent
    /// (the ASP SQL Server run creates the same pair): the harness's reseed
    /// drops and recreates the tables per case, so the databases need no
    /// cleanup beyond this.
    /// </summary>
    private static void EnsureSqlServerDatabases()
    {
        using var connection = new SqlConnection(SqlServerConnectionString("master"));
        connection.Open();
        foreach (var database in new[] { "ja_conf_main", "ja_conf_other" })
        {
            using var command = connection.CreateCommand();
            command.CommandText = $"IF DB_ID(N'{database}') IS NULL CREATE DATABASE [{database}];";
            command.ExecuteNonQuery();
        }
    }

    /// <summary>
    /// Reseeds one SQL Server database from the fixture's sqlserver schema
    /// variant, statement by statement (SqlClient batching would reject the
    /// schema file's CREATE TABLE ... IDENTITY statements mixed with other
    /// statements in one batch in some orders, so each statement runs on
    /// its own like the SQLite reseed does).
    /// </summary>
    private static void ReseedSqlServer(string database)
    {
        using var connection = new SqlConnection(SqlServerConnectionString(database));
        connection.Open();
        var schema = string.Join("\n", File.ReadAllLines(SchemaPath()).Where(line => !line.TrimStart().StartsWith("--", StringComparison.Ordinal)));
        foreach (var statement in schema.Split(';'))
        {
            var text = statement.Trim();
            if (text.Length == 0)
            {
                continue;
            }
            using var command = connection.CreateCommand();
            command.CommandText = text;
            command.ExecuteNonQuery();
        }
    }

    private static Dictionary<string, string?> BuildExtraConfig(string dbFile, string otherFile, string uploadScratch)
    {
        var config = new Dictionary<string, string?>();
        var paging = Fixture["paging"]!.AsObject();
        var filters = Fixture["filters"]!.AsObject();
        config["JsonAdapter:Debug"] = "false";
        config["JsonAdapter:Paging:DefaultSize"] = paging["default_size"]!.ToString();
        config["JsonAdapter:Paging:MaxSize"] = paging["max_size"]!.ToString();
        if (paging["max_rows"] is not null)
        {
            config["JsonAdapter:Paging:MaxRows"] = paging["max_rows"]!.ToString();
        }
        config["JsonAdapter:Filters:MaxInValues"] = filters["max_in_values"]!.ToString();
        if (SqlServerMode)
        {
            // SQL Server paging dialect: the same offset_fetch setting the
            // ASP SQL Server run uses. No other adapter setting changes.
            config["JsonAdapter:Paging:Dialect"] = "offset_fetch";
        }

        var connections = Fixture["connections"]!.AsObject();
        foreach (var (connName, connNode) in connections)
        {
            if (SqlServerMode)
            {
                var database = connName == "other" ? "ja_conf_other" : "ja_conf_main";
                config[$"JsonAdapter:Connections:{connName}:Provider"] = "Microsoft.Data.SqlClient";
                config[$"JsonAdapter:Connections:{connName}:ConnectionString"] = SqlServerConnectionString(database);
            }
            else
            {
                var path = connName == "other" ? otherFile : dbFile;
                config[$"JsonAdapter:Connections:{connName}:Provider"] = "Microsoft.Data.Sqlite";
                config[$"JsonAdapter:Connections:{connName}:ConnectionString"] = "Data Source=" + path + ";Pooling=False";
            }
            var table = (string?)connNode!["idempotency_table"];
            if (table is not null)
            {
                config[$"JsonAdapter:Connections:{connName}:IdempotencyTable"] = table;
            }
        }

        // The shared manifest (contract B.3.2): the fixture's queries live
        // in conformance/manifest.json and load through the adapter's own
        // Manifest support at startup, so the suite proves every
        // adapter reads the same file the same way. The fixture's
        // `inline_queries` are the one declared-inline set (case 140's
        // duplicate probe); the factory's base config is replaced by
        // isolateConfig, so nothing else inline leaks in.
        var manifest = (string?)Fixture["manifest"] ?? "conformance/manifest.json";
        config["JsonAdapter:Manifest"] = Path.Combine(Root, manifest);
        if (Fixture["inline_queries"] is JsonObject inlineQueries)
        {
            foreach (var (name, node) in inlineQueries)
            {
                var q = node!.AsObject();
                var prefix = $"JsonAdapter:Queries:{name}";
                config[$"{prefix}:Kind"] = (string?)q["kind"];
                config[$"{prefix}:Connection"] = (string?)q["connection"];
                config[$"{prefix}:Sql"] = (string?)q["sql"];
                IndexList(config, $"{prefix}:Params", q["params"]);
                IndexList(config, $"{prefix}:ArrayParams", q["array_params"]);
                IndexList(config, $"{prefix}:ServerParams", q["server_params"]);
                IndexList(config, $"{prefix}:Filters", q["filters"]);
                if (q["keyset"] is JsonArray keyset)
                {
                    for (var i = 0; i < keyset.Count; i++)
                    {
                        var entry = keyset[i]!.AsObject();
                        config[$"{prefix}:Keyset:{i}:Column"] = (string?)entry["column"];
                        config[$"{prefix}:Keyset:{i}:Order"] = (string?)entry["order"];
                    }
                }
                if (q["timeout"] is not null)
                {
                    config[$"{prefix}:Timeout"] = q["timeout"]!.ToString();
                }
                if (q["max_rows"] is not null)
                {
                    config[$"{prefix}:MaxRows"] = q["max_rows"]!.ToString();
                }
            }
        }

        // Upload policy from the fixture: folders point at the per-case
        // scratch directory; the adapter refuses an upload into a folder
        // that does not exist, so create each here. The factory runs with
        // isolateConfig so the shipped appsettings.json's indexed upload
        // lists cannot merge by index with the fixture's (they would leak
        // gif/webp/csv entries the fixture forbids; case 76).
        if (Fixture["uploads"] is JsonObject uploads)
        {
            foreach (var (folderName, folderNode) in uploads["folders"]!.AsObject())
            {
                var dir = Path.Combine(uploadScratch, folderName);
                Directory.CreateDirectory(dir);
                var folder = folderNode!.AsObject();
                config[$"JsonAdapter:Uploads:Folders:{folderName}:Dir"] = dir;
                config[$"JsonAdapter:Uploads:Folders:{folderName}:Url"] = (string?)folder["url"];
            }
            config["JsonAdapter:Uploads:DefaultType"] = (string?)uploads["default_type"];
            if (uploads["tracking"] is JsonObject tracking)
            {
                config["JsonAdapter:Uploads:Tracking:Connection"] = (string?)tracking["connection"];
                config["JsonAdapter:Uploads:Tracking:Table"] = (string?)tracking["table"];
                if (tracking["ttl_hours"] is not null)
                {
                    config["JsonAdapter:Uploads:Tracking:TtlHours"] = tracking["ttl_hours"]!.ToString();
                }
            }
            foreach (var (typeName, typeNode) in uploads["types"]!.AsObject())
            {
                var type = typeNode!.AsObject();
                IndexList(config, $"JsonAdapter:Uploads:Types:{typeName}:Extensions", type["extensions"]);
                IndexList(config, $"JsonAdapter:Uploads:Types:{typeName}:MimeTypes", type["mime_types"]);
                if (type["max_size"] is not null)
                {
                    config[$"JsonAdapter:Uploads:Types:{typeName}:MaxSize"] = type["max_size"]!.ToString();
                }
                if (type["max_width"] is not null)
                {
                    config[$"JsonAdapter:Uploads:Types:{typeName}:MaxWidth"] = type["max_width"]!.ToString();
                }
                if (type["max_height"] is not null)
                {
                    config[$"JsonAdapter:Uploads:Types:{typeName}:MaxHeight"] = type["max_height"]!.ToString();
                }
            }
        }

        return config;
    }

    private static void IndexList(Dictionary<string, string?> config, string prefix, JsonNode? node)
    {
        if (node is not JsonArray array)
        {
            return;
        }
        for (var i = 0; i < array.Count; i++)
        {
            config[$"{prefix}:{i}"] = (string?)array[i];
        }
    }

    private static HttpRequestMessage BuildRequest(JsonObject request)
    {
        var methodText = (string?)request["method"] ?? "GET";
        var method = methodText.Equals("GET", StringComparison.OrdinalIgnoreCase) ? HttpMethod.Get
            : methodText.Equals("POST", StringComparison.OrdinalIgnoreCase) ? HttpMethod.Post
            : new HttpMethod(methodText.ToUpperInvariant());
        if (IsUploadRequest(request))
        {
            return BuildUploadRequest(request, method);
        }
        var uri = "/json_adapter";
        if (request["query"] is JsonObject query)
        {
            var parts = new List<string>();
            foreach (var (key, value) in query)
            {
                string text = key is "params" or "filter"
                    ? (value?.ToJsonString() ?? "")
                    : value is JsonValue v && v.TryGetValue(out bool b) ? (b ? "true" : "false") : value?.ToString() ?? "";
                parts.Add(Uri.EscapeDataString(key) + "=" + Uri.EscapeDataString(text));
            }
            if (parts.Count > 0)
            {
                uri += "?" + string.Join("&", parts);
            }
        }
        var httpRequest = new HttpRequestMessage(method, uri);
        if (request["headers"] is JsonObject headers)
        {
            foreach (var (name, value) in headers)
            {
                if (name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                httpRequest.Headers.TryAddWithoutValidation(name, (string?)value);
            }
        }
        if (request["body"] is not null)
        {
            var contentType = request["headers"]?.AsObject().TryGetPropertyValue("Content-Type", out var ct) == true
                && ct is not null ? (string?)ct : "application/json; charset=utf-8";
            // StringContent takes a bare media type; the charset parameter
            // is what Encoding.UTF8 adds. A case's explicit Content-Type is
            // sent verbatim (case 38 sends text/plain).
            var mediaType = contentType!.Split(';')[0].Trim();
            httpRequest.Content = new StringContent(request["body"]!.ToJsonString(), Encoding.UTF8, mediaType);
        }
        return httpRequest;
    }

    /// <summary>
    /// An upload case is one with an <c>upload</c> block (multipart), or the
    /// not-multipart upload (case 81: a POST naming the upload fields with a
    /// non-multipart content type). Everything else is a query case.
    /// </summary>
    private static bool IsUploadRequest(JsonObject request)
    {
        if (request["upload"] is not null)
        {
            return true;
        }
        var methodText = (string?)request["method"] ?? "GET";
        if (!methodText.Equals("POST", StringComparison.OrdinalIgnoreCase) || request["body"] is not JsonObject body)
        {
            return false;
        }
        var contentType = request["headers"]?.AsObject().TryGetPropertyValue("Content-Type", out var ct) == true && ct is not null
            ? (string?)ct : null;
        if (contentType is null || contentType.Contains("multipart/form-data", StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }
        return body.ContainsKey("folder") || body.ContainsKey("type");
    }

    /// <summary>
    /// Builds the multipart upload request for a case: the form fields, then
    /// the file part (bytes from bytes_base64 or a named fixture under
    /// conformance/files) with its declared content type. A case without a
    /// file part sends fields only. Headers ride as ordinary request headers;
    /// the declared content type of the file part is a part header, never the
    /// request content type.
    /// </summary>
    private static HttpRequestMessage BuildUploadRequest(JsonObject request, HttpMethod method)
    {
        var httpRequest = new HttpRequestMessage(method, "/upload");
        if (request["headers"] is JsonObject headers)
        {
            foreach (var (name, value) in headers)
            {
                if (name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                httpRequest.Headers.TryAddWithoutValidation(name, (string?)value);
            }
        }
        if (request["upload"] is not JsonObject upload)
        {
            // Not multipart (case 81): the JSON body rides verbatim, so the
            // adapter sees a non-multipart content type.
            var contentType = request["headers"]?.AsObject().TryGetPropertyValue("Content-Type", out var ct2) == true && ct2 is not null
                ? (string?)ct2 : "application/json; charset=utf-8";
            var mediaType = contentType!.Split(';')[0].Trim();
            httpRequest.Content = new StringContent(request["body"]!.ToJsonString(), Encoding.UTF8, mediaType);
            return httpRequest;
        }
        var form = new MultipartFormDataContent();
        if (upload["fields"] is JsonObject fields)
        {
            foreach (var (name, value) in fields)
            {
                form.Add(new StringContent((string?)value ?? ""), name);
            }
        }
        if (upload["file"] is JsonObject file)
        {
            var bytes = UploadFileBytes(file);
            var fileContent = new ByteArrayContent(bytes);
            var declared = (string?)file["content_type"] ?? "application/octet-stream";
            fileContent.Headers.ContentType = MediaTypeHeaderValue.Parse(declared);
            form.Add(fileContent, "file", (string?)file["name"] ?? "");
        }
        httpRequest.Content = form;
        return httpRequest;
    }

    private static byte[] UploadFileBytes(JsonObject file)
    {
        if (file["fixture"] is not null)
        {
            var name = Path.GetFileName((string?)file["fixture"]);
            return File.ReadAllBytes(Path.Combine(Root, "conformance", "files", name!));
        }
        return Convert.FromBase64String((string?)file["bytes_base64"] ?? "");
    }

    private static bool Matches(JsonNode? expected, JsonNode? actual, IReadOnlyDictionary<string, string>? generatedPaths = null)
    {
        if (expected is JsonObject expectedObject && expectedObject.TryGetPropertyValue("$matcher", out var matcherNode))
        {
            var matcher = (string?)matcherNode;
            if (matcher == "anyOf")
            {
                return expectedObject["of"] is JsonArray options && options.Any(option => Matches(option, actual));
            }
            if (matcher == "generatedFileName")
            {
                if (actual is not JsonValue nameValue || !nameValue.TryGetValue(out string? name) || name is null)
                {
                    return false;
                }
                var extension = (string?)expectedObject["extension"] ?? "";
                // A plain generated name only: a hex stem (adapters differ
                // in its length), one dot, the validated extension — no
                // separator or dot segment survives (B.9).
                var dot = name.LastIndexOf('.');
                return dot > 0
                    && name[(dot + 1)..] == extension
                    && name[..dot].Length >= 8
                    && name[..dot].All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');
            }
            if (matcher == "generatedUploadPath")
            {
                if (actual is not JsonValue pathValue || !pathValue.TryGetValue(out string? path) || path is null)
                {
                    return false;
                }
                var folder = (string?)expectedObject["folder"] ?? "";
                var extension = (string?)expectedObject["extension"] ?? "";
                var key = folder.ToLowerInvariant() + "|" + extension.ToLowerInvariant();
                if (generatedPaths is not null && generatedPaths.TryGetValue(key, out var captured))
                {
                    return string.Equals(path, captured, StringComparison.Ordinal);
                }
                // Before any capture (a body that IS the upload response) the
                // shape alone proves the matcher: <folder>/<hex>.<ext>.
                var prefix = folder + "/";
                if (!path.StartsWith(prefix, StringComparison.Ordinal))
                {
                    return false;
                }
                var tail = path[prefix.Length..];
                var dot = tail.LastIndexOf('.');
                return dot > 0
                    && tail[..dot].Length >= 8
                    && tail[..dot].All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f')
                    && tail[(dot + 1)..] == extension;
            }
            if (matcher == "falsy")
            {
                // claimed is an integer-like 0/1 column on every database
                // (contract B.9.1); only falsiness is checked.
                return actual is JsonValue falsyValue
                    && (falsyValue.TryGetValue(out bool flag) && !flag
                        || falsyValue.TryGetValue(out long number) && number == 0
                        || falsyValue.TryGetValue(out string? text) && text == "0");
            }
            if (matcher == "truthy")
            {
                // claimed is an integer-like 0/1 column on every database
                // (contract B.9.1); only truthiness is checked.
                return actual is JsonValue truthyValue
                    && (truthyValue.TryGetValue(out bool flag) && flag
                        || truthyValue.TryGetValue(out long number) && number == 1
                        || truthyValue.TryGetValue(out string? text) && text == "1");
            }
            if (matcher == "anyTimestamp")
            {
                // created_at is adapter-written "now" text (or a driver
                // timestamp); only its presence is checked.
                return actual is JsonValue timestampValue
                    && (timestampValue.TryGetValue(out string? timestamp) && !string.IsNullOrEmpty(timestamp)
                        || timestampValue.TryGetValue(out long _)
                        || timestampValue.TryGetValue(out double _));
            }
            if (matcher == "generatedUrl")
            {
                if (actual is not JsonValue urlValue || !urlValue.TryGetValue(out string? url) || url is null)
                {
                    return false;
                }
                var prefix = (string?)expectedObject["prefix"] ?? "";
                if (!url.StartsWith(prefix, StringComparison.Ordinal))
                {
                    return false;
                }
                var tail = url[prefix.Length..];
                var dot = tail.LastIndexOf('.');
                return dot > 0
                    && tail[..dot].Length >= 8
                    && tail[..dot].All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f')
                    && tail[(dot + 1)..].All(c => char.IsLetterOrDigit(c));
            }
            if (matcher == "keysetCursor")
            {
                // The minted cursor must decode to exactly the expected
                // values (contract B.6): base64url of {v: 1, values: [...]}.
                if (actual is not JsonValue cursorValue || !cursorValue.TryGetValue(out string? cursor) || cursor is null)
                {
                    return false;
                }
                foreach (var ch in cursor)
                {
                    if (ch is not (>= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '_'))
                    {
                        return false;
                    }
                }
                try
                {
                    var standard = cursor.Replace('-', '+').Replace('_', '/');
                    standard += new string('=', (4 - standard.Length % 4) % 4);
                    var bytes = Convert.FromBase64String(standard);
                    var decoded = JsonNode.Parse(bytes) as JsonObject;
                    return decoded is not null
                        && decoded.Count == 2
                        && (int?)decoded["v"] == 1
                        && Matches(expectedObject["values"], decoded["values"]);
                }
                catch (FormatException)
                {
                    return false;
                }
                catch (JsonException)
                {
                    return false;
                }
            }
            if (matcher == "problem")
            {
                return actual is JsonObject problem
                    && (string?)problem["type"] == "about:blank"
                    && (int?)problem["status"] == (int?)expectedObject["status"]
                    && (string?)problem["code"] == (string?)expectedObject["code"]
                    && (expectedObject["title"] is null || Matches(expectedObject["title"], problem["title"]))
                    && !problem.ContainsKey("detail");
            }
            return false;
        }
        if (expected is JsonObject expectedObj)
        {
            if (actual is not JsonObject actualObj || actualObj.Count != expectedObj.Count)
            {
                return false;
            }
            return expectedObj.All(pair => actualObj.TryGetPropertyValue(pair.Key, out var value) && Matches(pair.Value, value, generatedPaths));
        }
        if (expected is JsonArray expectedArr)
        {
            return actual is JsonArray actualArr && actualArr.Count == expectedArr.Count
                && expectedArr.Zip(actualArr).All(pair => Matches(pair.First, pair.Second, generatedPaths));
        }
        if (expected is null)
        {
            return actual is null || (actual is JsonValue value && value.GetValueKind() == JsonValueKind.Null);
        }
        if (actual is null)
        {
            return false;
        }
        if (expected.GetValueKind() == JsonValueKind.Number && actual.GetValueKind() == JsonValueKind.Number)
        {
            return expected.GetValue<double>() == actual.GetValue<double>();
        }
        if (expected.GetValueKind() == JsonValueKind.String && actual.GetValueKind() == JsonValueKind.Number)
        {
            return double.TryParse(expected.GetValue<string>(), out var number) && number == actual.GetValue<double>();
        }
        if (expected.GetValueKind() == JsonValueKind.Number && actual.GetValueKind() == JsonValueKind.String)
        {
            return double.TryParse(actual.GetValue<string>(), out var number) && number == expected.GetValue<double>();
        }
        return JsonNode.DeepEquals(expected.DeepClone(), actual.DeepClone());
    }

    /// <summary>
    /// Test-side auth hook driven by the fixture's auth header
    /// (X-Conformance-Auth): allow / allow-server (supplies the fixture's
    /// server values) / allow-bare (supplies nothing) /
    /// deny / unauthenticated, plus the per-step deny header
    /// (X-Conformance-Deny-Step) for batch cases. No production code is
    /// touched; the hook is test observation only.
    /// </summary>
    private sealed class HeaderAuth : IJsonAdapterAuth
    {
        public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
        {
            var headers = context.Http.Request.Headers;
            var mode = headers.TryGetValue("X-Conformance-Auth", out var values) ? values.ToString() : "allow";
            // "none" is the fixture's no-hook-configured value: with no hook
            // registered the adapter refuses writes (403) and lets reads run
            // (contract B.8). This harness always registers the hook, so it
            // reproduces that behaviour for the none cases.
            if (mode == "none")
            {
                return Task.FromResult(new JsonAdapterAuthOutcome
                {
                    // No hook configured (contract B.8): writes and uploads
                    // are refused 403; reads run.
                    Result = context.Operation is "write" or "upload" ? JsonAdapterAuthResult.Deny : JsonAdapterAuthResult.Allow,
                });
            }
            var entry = Fixture["auth"]!["values"]!.AsObject().TryGetPropertyValue(mode, out var node) ? node!.AsObject() : null;
            var resultText = entry is null ? "allow" : (string?)entry["result"];

            if (headers.TryGetValue("X-Conformance-Deny-Step", out var denied) && context.Name == denied.ToString())
            {
                return Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Deny });
            }

            return resultText switch
            {
                "deny" => Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Deny }),
                "unauthenticated" => Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Unauthenticated }),
                "allow-bare" => Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Allow }),
                _ => Task.FromResult(new JsonAdapterAuthOutcome
                {
                    Result = JsonAdapterAuthResult.Allow,
                    ServerParams = ServerParamsFrom(entry),
                }),
            };
        }

        private static Dictionary<string, object?> ServerParamsFrom(JsonObject? entry)
        {
            var result = new Dictionary<string, object?>();
            if (entry?["params"] is JsonObject parameters)
            {
                foreach (var (key, value) in parameters)
                {
                    result[key] = value?.GetValueKind() switch
                    {
                        JsonValueKind.Number => value.GetValue<long>(),
                        JsonValueKind.String => value.GetValue<string>(),
                        JsonValueKind.True => true,
                        JsonValueKind.False => false,
                        _ => null,
                    };
                }
            }
            return result;
        }
    }
}
