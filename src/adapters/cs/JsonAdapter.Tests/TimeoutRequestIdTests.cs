using System.Data.Common;
using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// Query time limits (contract B.3.1) and request ids (contract B.8) for
/// .NET. The limit is applied as DbCommand.CommandTimeout (a property the
/// engines set in QueryEngine.Prepare); SQLite has no wall-clock wait
/// without a slow database, so the timeout classification is pinned with
/// fake provider exceptions — a test-side double, never a production seam —
/// and a real configured limit is proved harmless on SQLite. The request
/// id is exercised end to end through the test host.
/// </summary>
public sealed class TimeoutRequestIdTests
{
    /// <summary>A fake provider timeout: the type name alone classifies it.</summary>
    private sealed class QueryTimeoutExpiredException(string message) : Exception(message);

    /// <summary>A fake SqlClient-style failure carrying the -2 timeout number.</summary>
    private sealed class FakeSqlTimeoutException : Exception
    {
        public FakeSqlTimeoutException(string message) : base(message)
        {
        }

        public int Number => -2;
    }

    /// <summary>A fake SQL Server 105 failure: "Unclosed quotation mark" -- a syntax error, never a timeout.</summary>
    private sealed class FakeSql105Exception : Exception
    {
        public FakeSql105Exception(string message) : base(message)
        {
        }

        public int Number => 105;
    }

    /// <summary>A fake MySQL-style failure carrying the 3024 error number.</summary>
    private sealed class FakeMySqlException : Exception
    {
        public FakeMySqlException(string message) : base(message)
        {
        }

        public int Number => 3024;
    }

    [Fact]
    public void TimeoutClassificationMatchesProviderTimeouts()
    {
        Assert.True(QueryEngine.IsTimeoutError(new QueryTimeoutExpiredException("expired")));
        Assert.True(QueryEngine.IsTimeoutError(new FakeMySqlException("interrupted")));
        Assert.True(QueryEngine.IsTimeoutError(new InvalidOperationException("outer", new QueryTimeoutExpiredException("inner"))));
        Assert.False(QueryEngine.IsTimeoutError(new InvalidOperationException("ordinary failure")));
        Assert.False(QueryEngine.IsTimeoutError(new Exception("3024 mentioned in text only")));
        // SqlClient timeout number -2.
        Assert.True(QueryEngine.IsTimeoutError(new FakeSqlTimeoutException("timeout expired")));
        // A wrapped TimeoutException (Npgsql's shape).
        Assert.True(QueryEngine.IsTimeoutError(new InvalidOperationException("command failed", new TimeoutException("timeout"))));
        Assert.True(QueryEngine.IsTimeoutError(new TimeoutException("direct")));
        // SQL Server error 105 is a syntax error, never a timeout.
        Assert.False(QueryEngine.IsTimeoutError(new FakeSql105Exception("Unclosed quotation mark after the character string ''.")));
    }

    [Fact]
    public void RequestIdValidationShape()
    {
        Assert.True(JaRequestId.IsValid("abc.DEF_1-2"));
        Assert.False(JaRequestId.IsValid(""));
        Assert.False(JaRequestId.IsValid("has spaces"));
        Assert.False(JaRequestId.IsValid(new string('a', 65)));
        Assert.True(JaRequestId.IsValid(new string('a', 64)));
        Assert.Matches("^[0-9a-f]{32}$", JaRequestId.Generate());
        Assert.Equal("abc-123", JaRequestId.Resolve("abc-123"));
        Assert.Matches("^[0-9a-f]{32}$", JaRequestId.Resolve("not valid!"));
    }

    [Fact]
    public async Task ReadEchoesValidRequestIdAndGeneratesOtherwise()
    {
        using var harness = new AdapterHarness();
        using var request = new HttpRequestMessage(HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getUser"), ("params", """{"id":2}""")));
        request.Headers.Add("X-Request-Id", "cs-req-1");
        using var response = await harness.Client.SendAsync(request);
        Assert.Equal(200, (int)response.StatusCode);
        Assert.True(response.Headers.TryGetValues("X-Request-Id", out var echoed));
        Assert.Equal("cs-req-1", echoed.First());

        using var generated = await TestHttp.SendAsync(harness.Client, HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getUser"), ("params", """{"id":2}""")));
        Assert.True(generated.Headers.TryGetValues("X-Request-Id", out var made));
        Assert.Matches("^[0-9a-f]{32}$", made.First());
    }

    [Fact]
    public async Task InvalidRequestIdIsReplacedAndProblemStillCarriesOne()
    {
        using var harness = new AdapterHarness();
        using var request = new HttpRequestMessage(HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "missing")));
        request.Headers.Add("X-Request-Id", "not valid!");
        using var response = await harness.Client.SendAsync(request);
        Assert.Equal(404, (int)response.StatusCode);
        Assert.True(response.Headers.TryGetValues("X-Request-Id", out var made));
        Assert.Matches("^[0-9a-f]{32}$", made.First());
    }

    [Fact]
    public async Task RequestIdReachesAuthContext()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Allow }));
        var auth = (ResultAuth)harness.Factory.Services.GetRequiredService<IJsonAdapterAuth>();
        using var request = new HttpRequestMessage(HttpMethod.Get,
            "/json_adapter?" + TestHttp.Query(("name", "getUser"), ("params", """{"id":2}""")));
        request.Headers.Add("X-Request-Id", "ctx-req-9");
        using var response = await harness.Client.SendAsync(request);
        Assert.Equal(200, (int)response.StatusCode);
        Assert.NotNull(auth.LastContext);
        Assert.Equal("ctx-req-9", auth.LastContext!.RequestId);
        Assert.True(response.Headers.TryGetValues("X-Request-Id", out var echoed));
        Assert.Equal("ctx-req-9", echoed.First());
    }

    [Fact]
    public async Task ConfiguredTimeoutStillRunsOnSqlite()
    {
        // SQLite enforces CommandTimeout by interrupting after the limit;
        // a generous configured limit changes nothing for a fast query.
        var extra = new Dictionary<string, string?>
        {
            ["JsonAdapter:Queries:getUser:Timeout"] = "30",
            ["JsonAdapter:QueryTimeout"] = "30",
        };
        using var harness = new AdapterHarness(extraConfig: extra);
        var (status, body) = await TestHttp.GetAsync(harness.Client, ("name", "getUser"), ("params", """{"id":2}"""));
        Assert.Equal(200, status);
        Assert.Equal("bob", (string?)body["data"]![0]!["name"]);
    }

}
