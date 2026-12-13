using System.Data.Common;
using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace JsonAdapter.Tests;

/// <summary>
/// Boots the adapter with an in-memory config and a fresh SQLite database per
/// instance — the same way the PHP suite runs against SQLite. The keys mirror
/// the JsonAdapter section of appsettings.json; extraConfig entries override
/// the base ones. Paging defaults (size 2, max 3) and the filter cap (3) are
/// deliberately small so the caps are cheap to exercise.
/// </summary>
public sealed class JsonAdapterFactory : WebApplicationFactory<Program>
{
    private static readonly object SqliteGate = new();
    private static bool sqliteRegistered;

    private readonly Dictionary<string, string?> config;
    private readonly Action<IServiceCollection>? configureServices;
    private readonly bool isolateConfig;

    public string DbFile { get; }

    public string? UploadDir { get; }

    public JsonAdapterFactory(
        Action<IServiceCollection>? configureServices = null,
        bool debug = false,
        bool withUploads = false,
        Dictionary<string, string?>? extraConfig = null,
        bool isolateConfig = false)
    {
        this.isolateConfig = isolateConfig;
        RegisterSqlite();
        DbFile = Path.Combine(Path.GetTempPath(), "ja_test_" + Guid.NewGuid().ToString("N") + ".db");
        if (withUploads)
        {
            UploadDir = Path.Combine(Path.GetTempPath(), "ja_uploads_" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(UploadDir);
        }
        SeedDatabase();
        // An isolated factory's in-memory config is the only source (the
        // conformance harness builds its world from the fixture manifest),
        // so the base queries must not leak in beside it: under the one
        // top-level Queries section they would share names with the
        // manifest queries and read as duplicates.
        config = isolateConfig
            ? new Dictionary<string, string?>()
            : BuildConfig(DbFile, UploadDir, debug);
        if (extraConfig is not null)
        {
            foreach (var (key, value) in extraConfig)
            {
                config[key] = value;
            }
        }
        this.configureServices = configureServices;
    }

    private void SeedDatabase()
    {
        using var connection = new SqliteConnection("Data Source=" + DbFile);
        connection.Open();
        using var command = connection.CreateCommand();
        command.CommandText = """
            CREATE TABLE users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                age INTEGER,
                created_at TEXT
            );
            INSERT INTO users (name, age, created_at) VALUES ('alice', 30, '2026-01-01');
            INSERT INTO users (name, age, created_at) VALUES ('bob', 40, '2026-02-01');
            INSERT INTO users (name, age, created_at) VALUES ('carol', 20, '2026-03-01');
            INSERT INTO users (name, age, created_at) VALUES ('dave', 50, '2026-04-01');
            CREATE TABLE ja_idempotency_keys (
                idempotency_key TEXT PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                response_body TEXT NULL,
                created_at TEXT NOT NULL
            );
            CREATE TABLE ja_uploads (
                path TEXT PRIMARY KEY,
                claimed INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL
            );
            """;
        command.ExecuteNonQuery();
    }

    public static Dictionary<string, string?> BuildConfig(string dbFile, string? uploadDir, bool debug)
    {
        var config = new Dictionary<string, string?>
        {
            ["JsonAdapter:Debug"] = debug ? "true" : "false",
            ["JsonAdapter:Paging:DefaultSize"] = "2",
            ["JsonAdapter:Paging:MaxSize"] = "3",
            ["JsonAdapter:Filters:MaxInValues"] = "3",
            ["JsonAdapter:Connections:main:Provider"] = "Microsoft.Data.Sqlite",
            ["JsonAdapter:Connections:main:ConnectionString"] = "Data Source=" + dbFile + ";Pooling=False",
            ["JsonAdapter:Connections:main:IdempotencyTable"] = "ja_idempotency_keys",
            // A second connection onto the same database file, so a batch mixing
            // connections can be refused (and verified to have run nothing).
            ["JsonAdapter:Connections:other:Provider"] = "Microsoft.Data.Sqlite",
            ["JsonAdapter:Connections:other:ConnectionString"] = "Data Source=" + dbFile + ";Pooling=False",
            ["JsonAdapter:Queries:getUser:Kind"] = "read",
            ["JsonAdapter:Queries:getUser:Connection"] = "main",
            ["JsonAdapter:Queries:getUser:Sql"] = "SELECT id, name, age FROM users WHERE id = :id",
            ["JsonAdapter:Queries:getUser:Params:0"] = "id",
            ["JsonAdapter:Queries:getUsersByIds:Kind"] = "read",
            ["JsonAdapter:Queries:getUsersByIds:Connection"] = "main",
            ["JsonAdapter:Queries:getUsersByIds:Sql"] = "SELECT id, name, age FROM users WHERE id IN (:ids) ORDER BY id",
            ["JsonAdapter:Queries:getUsersByIds:Params:0"] = "ids",
            ["JsonAdapter:Queries:getUsersByIds:ArrayParams:0"] = "ids",
            ["JsonAdapter:Queries:getUsersByIdsTwice:Kind"] = "read",
            ["JsonAdapter:Queries:getUsersByIdsTwice:Connection"] = "main",
            ["JsonAdapter:Queries:getUsersByIdsTwice:Sql"] = "SELECT id, name, age FROM users WHERE id IN (:ids) OR id IN (:ids) ORDER BY id",
            ["JsonAdapter:Queries:getUsersByIdsTwice:Params:0"] = "ids",
            ["JsonAdapter:Queries:getUsersByIdsTwice:ArrayParams:0"] = "ids",
            ["JsonAdapter:Queries:deactivateUsers:Kind"] = "write",
            ["JsonAdapter:Queries:deactivateUsers:Connection"] = "main",
            ["JsonAdapter:Queries:deactivateUsers:Sql"] = "UPDATE users SET age = 0 WHERE id IN (:ids)",
            ["JsonAdapter:Queries:deactivateUsers:Params:0"] = "ids",
            ["JsonAdapter:Queries:deactivateUsers:ArrayParams:0"] = "ids",
            ["JsonAdapter:Queries:listUsers:Kind"] = "read",
            ["JsonAdapter:Queries:listUsers:Connection"] = "main",
            ["JsonAdapter:Queries:listUsers:Sql"] = "SELECT id, name, age FROM users WHERE {filters} ORDER BY id",
            ["JsonAdapter:Queries:listUsers:Filters:0"] = "id",
            ["JsonAdapter:Queries:listUsers:Filters:1"] = "name",
            ["JsonAdapter:Queries:listUsers:Filters:2"] = "age",
            ["JsonAdapter:Queries:listUsersKeyset:Kind"] = "read",
            ["JsonAdapter:Queries:listUsersKeyset:Connection"] = "main",
            ["JsonAdapter:Queries:listUsersKeyset:Sql"] = "SELECT id, name, age, created_at FROM users WHERE {filters}",
            ["JsonAdapter:Queries:listUsersKeyset:Filters:0"] = "id",
            ["JsonAdapter:Queries:listUsersKeyset:Filters:1"] = "name",
            ["JsonAdapter:Queries:listUsersKeyset:Filters:2"] = "age",
            ["JsonAdapter:Queries:listUsersKeyset:Filters:3"] = "created_at",
            ["JsonAdapter:Queries:listUsersKeyset:Keyset:0:Column"] = "created_at",
            ["JsonAdapter:Queries:listUsersKeyset:Keyset:0:Order"] = "desc",
            ["JsonAdapter:Queries:listUsersKeyset:Keyset:1:Column"] = "id",
            ["JsonAdapter:Queries:listUsersKeyset:Keyset:1:Order"] = "desc",
            ["JsonAdapter:Queries:insertUser:Kind"] = "write",
            ["JsonAdapter:Queries:insertUser:Connection"] = "main",
            ["JsonAdapter:Queries:insertUser:Sql"] = "INSERT INTO users (name, age) VALUES (:name, :age)",
            ["JsonAdapter:Queries:insertUser:Params:0"] = "name",
            ["JsonAdapter:Queries:insertUser:Params:1"] = "age",
            ["JsonAdapter:Queries:updateUser:Kind"] = "write",
            ["JsonAdapter:Queries:updateUser:Connection"] = "main",
            ["JsonAdapter:Queries:updateUser:Sql"] = "UPDATE users SET age = :age WHERE id = :id",
            ["JsonAdapter:Queries:updateUser:Params:0"] = "age",
            ["JsonAdapter:Queries:updateUser:Params:1"] = "id",
            ["JsonAdapter:Queries:getOwnUser:Kind"] = "read",
            ["JsonAdapter:Queries:getOwnUser:Connection"] = "main",
            ["JsonAdapter:Queries:getOwnUser:Sql"] = "SELECT id, name, age FROM users WHERE id = :userId",
            ["JsonAdapter:Queries:getOwnUser:ServerParams:0"] = "userId",
            ["JsonAdapter:Queries:renameOwnUser:Kind"] = "write",
            ["JsonAdapter:Queries:renameOwnUser:Connection"] = "main",
            ["JsonAdapter:Queries:renameOwnUser:Sql"] = "UPDATE users SET name = :name WHERE id = :userId",
            ["JsonAdapter:Queries:renameOwnUser:Params:0"] = "name",
            ["JsonAdapter:Queries:renameOwnUser:ServerParams:0"] = "userId",
            ["JsonAdapter:Queries:insertUserOther:Kind"] = "write",
            ["JsonAdapter:Queries:insertUserOther:Connection"] = "other",
            ["JsonAdapter:Queries:insertUserOther:Sql"] = "INSERT INTO users (name, age) VALUES (:name, :age)",
            ["JsonAdapter:Queries:insertUserOther:Params:0"] = "name",
            ["JsonAdapter:Queries:insertUserOther:Params:1"] = "age",
        };
        if (uploadDir is not null)
        {
            config["JsonAdapter:Uploads:Folders:doc:Dir"] = uploadDir;
            config["JsonAdapter:Uploads:Folders:doc:Url"] = "/storage/doc";
            config["JsonAdapter:Uploads:DefaultType"] = "document";
            config["JsonAdapter:Uploads:Types:image:Extensions:0"] = "png";
            config["JsonAdapter:Uploads:Types:image:MimeTypes:0"] = "image/png";
            config["JsonAdapter:Uploads:Types:image:MaxSize"] = "1000";
            config["JsonAdapter:Uploads:Types:image:MaxWidth"] = "2";
            config["JsonAdapter:Uploads:Types:image:MaxHeight"] = "2";
            config["JsonAdapter:Uploads:Types:document:Extensions:0"] = "txt";
            config["JsonAdapter:Uploads:Types:document:MimeTypes:0"] = "text/plain";
            config["JsonAdapter:Uploads:Types:document:MaxSize"] = "100";
        }
        return config;
    }

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        if (isolateConfig)
        {
            // Clear the default sources (appsettings.json ships in the test
            // output and its indexed upload lists merge by index with ours,
            // leaking entries the fixture policy forbids) so this factory's
            // in-memory config is the only source. The conformance harness
            // uses it; the hand-written tests keep the shipped file.
            builder.ConfigureAppConfiguration((_, configuration) => configuration.Sources.Clear());
        }
        builder.ConfigureAppConfiguration((_, configuration) => configuration.AddInMemoryCollection(config));
        if (configureServices is not null)
        {
            builder.ConfigureServices(configureServices);
        }
    }

    protected override void Dispose(bool disposing)
    {
        base.Dispose(disposing);
        try
        {
            File.Delete(DbFile);
        }
        catch (IOException)
        {
        }
        if (UploadDir is not null)
        {
            try
            {
                Directory.Delete(UploadDir, true);
            }
            catch (IOException)
            {
            }
        }
    }

    private static void RegisterSqlite()
    {
        lock (SqliteGate)
        {
            if (!sqliteRegistered)
            {
                DbProviderFactories.RegisterFactory("Microsoft.Data.Sqlite", SqliteFactory.Instance);
                sqliteRegistered = true;
            }
        }
    }
}

/// <summary>A factory plus its client, disposed together per test.</summary>
public sealed class AdapterHarness : IDisposable
{
    public JsonAdapterFactory Factory { get; }
    public HttpClient Client { get; }

    public AdapterHarness(
        Action<IServiceCollection>? configureServices = null,
        bool debug = false,
        Dictionary<string, string?>? extraConfig = null)
    {
        Factory = new JsonAdapterFactory(configureServices, debug, extraConfig: extraConfig);
        Client = Factory.CreateClient();
    }

    public void Dispose()
    {
        Client.Dispose();
        Factory.Dispose();
    }
}

/// <summary>A harness with the upload folder configured; auth defaults to AllowAllAuth.</summary>
public sealed class UploadHarness : IDisposable
{
    public JsonAdapterFactory Factory { get; }
    public HttpClient Client { get; }
    public string UploadDir => Factory.UploadDir!;

    public UploadHarness(
        Action<IServiceCollection>? configureServices = null,
        Dictionary<string, string?>? extraConfig = null)
    {
        configureServices ??= services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>();
        Factory = new JsonAdapterFactory(configureServices, withUploads: true, extraConfig: extraConfig);
        Client = Factory.CreateClient();
    }

    public void Dispose()
    {
        Client.Dispose();
        Factory.Dispose();
    }

    public Task<(int Status, JsonObject Body)> UploadAsync(string? fileName, byte[]? content, params (string Key, string Value)[] fields)
    {
        return TestHttp.PostUploadAsync(Client, fileName, content, fields);
    }

}
