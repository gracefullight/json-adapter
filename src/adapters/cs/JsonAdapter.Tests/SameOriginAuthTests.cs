using System.Net.Http.Json;
using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// SameOriginAuth is the CSRF example shipped with the adapter: it compares the
/// exact Origin (or the scheme+host+port of Referer) against the configured
/// allowlist, and refuses writes when neither header is present. Lookalikes are
/// the point of these tests — a prefix or substring match would let them pass.
/// </summary>
public sealed class SameOriginAuthTests
{
    private const string Site = "https://your-site.example";

    private static AdapterHarness Harness()
        => new(services =>
        {
            services.AddSingleton<IJsonAdapterAuth, SameOriginAuth>();
            services.Configure<JsonAdapterOptions>(options => options.Auth.AllowedOrigins.Add(Site));
        });

    private static async Task<HttpResponseMessage> PostInsertAsync(AdapterHarness harness, string? origin = null, string? referer = null)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "/json_adapter")
        {
            Content = JsonContent.Create(InsertUserPayload()),
        };
        if (origin is not null)
        {
            request.Headers.Add("Origin", origin);
        }
        if (referer is not null)
        {
            request.Headers.Add("Referer", referer);
        }
        return await harness.Client.SendAsync(request);
    }

    [Fact]
    public async Task WriteFromTheAllowedOriginRuns()
    {
        using var harness = Harness();
        using var response = await PostInsertAsync(harness, origin: Site);
        TestHttp.AssertSafetyHeaders(response);
        Assert.Equal(200, (int)response.StatusCode);
        var (_, body) = await TestHttp.ReadSuccessAsync(response);
        Assert.Equal(1, body["affected"]!.GetValue<int>());
    }

    [Fact]
    public async Task WriteFromALookalikeOriginIsRefused()
    {
        using var harness = Harness();
        foreach (var origin in (string[])["https://your-site.example.evil.com", "https://evil.example", "http://your-site.example"])
        {
            using var response = await PostInsertAsync(harness, origin: origin);
            await TestHttp.AssertProblemAsync(response, 403, "forbidden");
        }
    }

    [Fact]
    public async Task WriteFromTheAllowedOriginWithItsDefaultPortMatches()
    {
        using var harness = Harness();
        using var response = await PostInsertAsync(harness, origin: Site + ":443");
        Assert.Equal(200, (int)response.StatusCode);
    }

    [Fact]
    public async Task WriteFromANonDefaultPortIsRefused()
    {
        using var harness = Harness();
        using var response = await PostInsertAsync(harness, origin: Site + ":8443");
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task WriteWithoutOriginOrRefererIsRefused()
    {
        using var harness = Harness();
        using var response = await PostInsertAsync(harness);
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
    }

    [Fact]
    public async Task WriteFromASiteRefererRuns()
    {
        using var harness = Harness();
        using var response = await PostInsertAsync(harness, referer: Site + "/list?id=7");
        Assert.Equal(200, (int)response.StatusCode);
    }

    [Fact]
    public async Task WriteFromALookalikeRefererIsRefused()
    {
        using var harness = Harness();
        foreach (var referer in (string[])["https://your-site.example.evil.com/list", "https://evil.example/"])
        {
            using var response = await PostInsertAsync(harness, referer: referer);
            await TestHttp.AssertProblemAsync(response, 403, "forbidden");
        }
    }

    [Fact]
    public async Task ReadIsNotHeldToAnOrigin()
    {
        using var harness = Harness();
        var (status, body) = await TestHttp.GetAsync(harness.Client, ("name", "listUsers"));
        Assert.Equal(200, status);
        Assert.Equal(4, ((JsonArray)body["data"]!).Count);
    }

    private static JsonObject InsertUserPayload() => new()
    {
        ["name"] = "insertUser",
        ["params"] = new JsonObject { ["name"] = "csrf", ["age"] = 1 },
    };
}
