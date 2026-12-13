using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// Provider portability of the engine (contract B.3/B.6): :name
/// placeholders are rewritten to @name so SqlClient and MySqlConnector bind
/// them too (:: casts stay casts), and Paging.Dialect selects LIMIT/OFFSET or
/// OFFSET/FETCH for the paged read.
/// </summary>
public sealed class PortabilityTests
{
    [Fact]
    public void NamedParametersAreRewrittenToAtNames()
    {
        Assert.Equal(
            "SELECT id, name FROM users WHERE id = @id AND status = @status",
            QueryEngine.RewriteParameters("SELECT id, name FROM users WHERE id = :id AND status = :status"));
    }

    [Fact]
    public void RepeatedParameterIsRewrittenEverywhere()
    {
        Assert.Equal(
            "SELECT * FROM t WHERE a = @id OR b = @id",
            QueryEngine.RewriteParameters("SELECT * FROM t WHERE a = :id OR b = :id"));
    }

    [Fact]
    public void DoubleColonCastsAreNotParameters()
    {
        // The cast's second colon is not a parameter (no @:id), and the
        // parameter before it is still rewritten.
        Assert.Equal(
            "SELECT @p::int AS value, x::text FROM t WHERE id = @id",
            QueryEngine.RewriteParameters("SELECT :p::int AS value, x::text FROM t WHERE id = :id"));
    }

    [Fact]
    public void InternalPagingNamesAreRewrittenToo()
    {
        Assert.Equal(
            "SELECT * FROM (SELECT * FROM t WHERE n = @n) AS ja_page LIMIT @ja_limit OFFSET @ja_offset",
            QueryEngine.RewriteParameters("SELECT * FROM (SELECT * FROM t WHERE n = :n) AS ja_page LIMIT :ja_limit OFFSET :ja_offset"));
    }

    [Fact]
    public void SqlWithoutNamedParametersIsUnchanged()
    {
        Assert.Equal(
            "SELECT id FROM users WHERE age > 30",
            QueryEngine.RewriteParameters("SELECT id FROM users WHERE age > 30"));
    }

    [Fact]
    public async Task LimitDialectIsTheDefaultForPagedReads()
    {
        using var harness = new AdapterHarness();
        var (status, body) = await TestHttp.GetAsync(harness.Client,
            ("name", "listUsers"), ("page", "2"), ("size", "2"));

        Assert.Equal(200, status);
        Assert.Equal(2, (int?)((JsonObject)body["page"]!)["page"]);
        Assert.Equal(2, ((JsonArray)body["data"]!).Count);
    }

    [Fact]
    public async Task OffsetFetchDialectPagesWithFetch()
    {
        // SQLite does not accept OFFSET/FETCH, so this only proves the option
        // reaches the SQL: the read fails as a server error instead of
        // silently ignoring the setting.
        using var harness = new AdapterHarness(extraConfig: new Dictionary<string, string?>
        {
            ["JsonAdapter:Paging:Dialect"] = "offset_fetch",
        });
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "listUsers"), ("page", "1"), ("size", "2")));

        await TestHttp.AssertProblemAsync(response, 500, "server_error");
    }

    [Fact]
    public async Task UnknownDialectFallsBackToLimit()
    {
        using var harness = new AdapterHarness(extraConfig: new Dictionary<string, string?>
        {
            ["JsonAdapter:Paging:Dialect"] = "nonsense",
        });
        var (status, body) = await TestHttp.GetAsync(harness.Client,
            ("name", "listUsers"), ("page", "1"), ("size", "2"));

        Assert.Equal(200, status);
        Assert.Equal(2, ((JsonArray)body["data"]!).Count);
    }

    [Fact]
    public async Task PageAboveTheCapIsClampedTo10000()
    {
        using var harness = new AdapterHarness();
        var (status, body) = await TestHttp.GetAsync(harness.Client,
            ("name", "listUsers"), ("page", "10001"), ("size", "2"));

        Assert.Equal(200, status);
        Assert.Equal(QueryEngine.MaxPage, (int?)((JsonObject)body["page"]!)["page"]);
        Assert.Empty((JsonArray)body["data"]!);
    }

    [Fact]
    public async Task WriteQueryWithAFiltersMarkerIsAServerError()
    {
        using var harness = new AdapterHarness(
            services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>(),
            extraConfig: new Dictionary<string, string?>
            {
                ["JsonAdapter:Queries:badWrite:Kind"] = "write",
                ["JsonAdapter:Queries:badWrite:Connection"] = "main",
                ["JsonAdapter:Queries:badWrite:Sql"] = "UPDATE users SET name = :name WHERE {filters}",
                ["JsonAdapter:Queries:badWrite:Params:0"] = "name",
            });
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"badWrite","params":{"name":"x"}}""", "application/json"));

        await TestHttp.AssertProblemAsync(response, 500, "server_error");
    }
}
