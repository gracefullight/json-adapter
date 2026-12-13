using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// The auth hook (contract B.8): three outcomes — Allow runs, Deny answers
/// 403 forbidden, Unauthenticated answers 401 unauthenticated. Without a
/// hook, writes are refused and reads run. The hook sees the operation
/// (read/write/upload) and query name.
/// </summary>
public sealed class AuthTests
{
    [Fact]
    public async Task ReadsWithoutAnAuthHookRun()
    {
        using var harness = new AdapterHarness(configureServices: _ => { });
        var (status, body) = await TestHttp.GetAsync(harness.Client, ("name", "listUsers"));

        Assert.Equal(200, status);
        Assert.Equal(4, ((JsonArray)body["data"]!).Count);
    }

    [Fact]
    public async Task WritesWithoutAnAuthHookAreA403Problem()
    {
        using var harness = new AdapterHarness(configureServices: _ => { });
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"insertUser","params":{"name":"eve","age":1}}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task AnAllowingHookRunsTheWrite()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["name"] = "insertUser",
            ["params"] = new JsonObject { ["name"] = "eve", ["age"] = 1 },
        });

        Assert.Equal(200, status);
        Assert.Equal(1, (int?)body["affected"]);
    }

    [Fact]
    public async Task ADenyingHookRefusesTheWrite()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, DenyAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"insertUser","params":{"name":"eve","age":1}}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task UnauthenticatedIsA401Problem()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Unauthenticated }));
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"insertUser","params":{"name":"eve","age":1}}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 401, "unauthenticated");
    }

    [Fact]
    public async Task ExplicitDenyIsA403Problem()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Deny }));
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"insertUser","params":{"name":"eve","age":1}}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task AThrowingHookIsA403Problem()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, ThrowingAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"insertUser","params":{"name":"eve","age":1}}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task DenyAlsoBlocksReads()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Deny }));
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "listUsers")));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task TheHookSeesOperationAndQueryName()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Allow }));
        var auth = (ResultAuth)harness.Factory.Services.GetRequiredService<IJsonAdapterAuth>();

        var (readStatus, _) = await TestHttp.GetAsync(harness.Client, ("name", "listUsers"));
        Assert.Equal(200, readStatus);
        Assert.NotNull(auth.LastContext);
        Assert.Equal("read", auth.LastContext!.Operation);
        Assert.Equal("listUsers", auth.LastContext.Name);
        Assert.False(auth.LastContext.IsWrite);

        var (writeStatus, _) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["name"] = "insertUser",
            ["params"] = new JsonObject { ["name"] = "eve", ["age"] = 1 },
        });
        Assert.Equal(200, writeStatus);
        Assert.Equal("write", auth.LastContext!.Operation);
        Assert.Equal("insertUser", auth.LastContext.Name);
        Assert.True(auth.LastContext.IsWrite);
    }

    [Fact]
    public async Task ServerParameterIsBoundFromTheHookForARead()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ServerParamsAuth { Params = new Dictionary<string, object?> { ["userId"] = 2 } }));
        var (status, body) = await TestHttp.GetAsync(harness.Client, ("name", "getOwnUser"));

        Assert.Equal(200, status);
        var row = (JsonObject)((JsonArray)body["data"]!)[0]!;
        Assert.Equal(2, (int?)row["id"]);
        Assert.Equal("bob", (string?)row["name"]);
    }

    [Fact]
    public async Task ServerParameterIsBoundFromTheHookForAWrite()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ServerParamsAuth { Params = new Dictionary<string, object?> { ["userId"] = 2 } }));
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["name"] = "renameOwnUser",
            ["params"] = new JsonObject { ["name"] = "robert" },
        });

        Assert.Equal(200, status);
        Assert.Equal(1, (int?)body["affected"]);
        var (_, read) = await TestHttp.GetAsync(harness.Client, ("name", "getUser"), ("params", """{"id":2}"""));
        Assert.Equal("robert", (string?)((JsonObject)((JsonArray)read["data"]!)[0]!)["name"]);
    }

    [Fact]
    public async Task ClientSentServerParameterIsA400Problem()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ServerParamsAuth { Params = new Dictionary<string, object?> { ["userId"] = 2 } }));
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getOwnUser"), ("params", """{"userId":1}""")));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task MissingServerParameterIsA403ProblemAndNeverRuns()
    {
        using var harness = new AdapterHarness(configureServices: _ => { });
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getOwnUser")));
        var body = await TestHttp.AssertProblemAsync(response, 403, "forbidden");
        Assert.Null(body["data"]);
    }

    [Fact]
    public async Task OldStyleHookStillWorksAndSuppliesNothing()
    {
        // A hook returning the bare Allow outcome still runs a query
        // without server parameters...
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var (status, _) = await TestHttp.GetAsync(harness.Client, ("name", "getUser"), ("params", """{"id":1}"""));
        Assert.Equal(200, status);

        // ...and supplies nothing, so a server-parameter query is refused.
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getOwnUser")));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

}
