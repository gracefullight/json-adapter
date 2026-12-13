using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json.Nodes;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// HTTP helpers for the endpoints: no X-JA-Version header is sent unless a
/// test overrides it, and the readers pin the exact success and problem
/// content types the contract demands.
/// </summary>
internal static class TestHttp
{
    public static string Query(params (string Key, string Value)[] parts)
    {
        return string.Join("&", parts.Select(p => Uri.EscapeDataString(p.Key) + "=" + Uri.EscapeDataString(p.Value)));
    }

    public static async Task<(int Status, JsonObject Body)> SendAsync(
        HttpClient client,
        HttpMethod method,
        JsonObject payload,
        Action<HttpRequestMessage>? configure = null)
    {
        using var request = new HttpRequestMessage(method, "/json_adapter")
        {
            Content = JsonContent.Create(payload),
        };
        configure?.Invoke(request);
        using var response = await client.SendAsync(request);
        return await ReadAsync(response);
    }

    public static async Task<(int Status, JsonObject Body)> PostUploadAsync(
        HttpClient client,
        string? fileName,
        byte[]? content,
        params (string Key, string Value)[] fields)
    {
        return await PostUploadAsync(client, fileName, content, version: null, fields);
    }

    public static async Task<(int Status, JsonObject Body)> PostUploadAsync(
        HttpClient client,
        string? fileName,
        byte[]? content,
        string? version,
        params (string Key, string Value)[] fields)
    {
        using var form = new MultipartFormDataContent();
        if (content is not null && fileName is not null)
        {
            var fileContent = new ByteArrayContent(content);
            fileContent.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
            form.Add(fileContent, "file", fileName);
        }
        foreach (var (key, value) in fields)
        {
            form.Add(new StringContent(value), key);
        }
        using var request = new HttpRequestMessage(HttpMethod.Post, "/upload") { Content = form };
        if (version is not null)
        {
            request.Headers.Add("X-JA-Version", version);
        }
        using var response = await client.SendAsync(request);
        return await ReadAsync(response);
    }

    public static async Task<(int Status, JsonObject Body)> ReadAsync(HttpResponseMessage response) => await ReadBodyAsync(response);

    public static async Task<(int Status, JsonObject Body)> ReadBodyAsync(HttpResponseMessage response)
    {
        var json = await response.Content.ReadAsStringAsync();
        var body = Assert.IsType<JsonObject>(JsonNode.Parse(json));
        return ((int)response.StatusCode, body);
    }

    public static async Task<HttpResponseMessage> SendAsync(
        HttpClient client,
        HttpMethod method,
        string uri,
        string? version = null,
        HttpContent? content = null)
    {
        using var request = new HttpRequestMessage(method, uri);
        if (version is not null)
        {
            request.Headers.Add("X-JA-Version", version);
        }
        if (content is not null)
        {
            request.Content = content;
        }
        return await client.SendAsync(request);
    }

    public static async Task<(int Status, JsonObject Body)> GetAsync(HttpClient client, params (string Key, string Value)[] query)
    {
        using var response = await SendAsync(client, HttpMethod.Get, "/json_adapter" + (query.Length == 0 ? "" : "?" + Query(query)));
        return await ReadSuccessAsync(response);
    }

    public static async Task<(int Status, JsonObject Body)> PostAsync(HttpClient client, JsonObject body)
    {
        using var response = await SendAsync(client, HttpMethod.Post, "/json_adapter", content: JsonContent.Create(body));
        return await ReadSuccessAsync(response);
    }

    public static async Task<(int Status, JsonObject Body)> ReadSuccessAsync(HttpResponseMessage response)
    {
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);
        return await ReadBodyAsync(response);
    }

    /// <summary>
    /// Asserts an RFC 9457 problem response: the problem+json content type
    /// with charset, the type/status/code table and — outside debug — no
    /// detail. Returns the body for further checks.
    /// </summary>
    public static async Task<JsonObject> AssertProblemAsync(HttpResponseMessage response, int status, string code, bool withDetail = false)
    {
        Assert.Equal(status, (int)response.StatusCode);
        Assert.Equal("application/problem+json; charset=utf-8", response.Content.Headers.ContentType?.ToString());
        Assert.True(response.Headers.CacheControl?.NoStore);
        var body = Assert.IsType<JsonObject>(JsonNode.Parse(await response.Content.ReadAsStringAsync()));
        Assert.Equal("about:blank", (string?)body["type"]);
        Assert.Equal(status, (int?)body["status"]);
        Assert.Equal(code, (string?)body["code"]);
        Assert.False(string.IsNullOrEmpty((string?)body["title"]));
        if (withDetail)
        {
            Assert.NotEmpty((string?)body["detail"] ?? "");
        }
        else
        {
            Assert.Null(body["detail"]);
        }
        return body;
    }

    /// <summary>Asserts the safety headers every response carries.</summary>
    public static void AssertSafetyHeaders(HttpResponseMessage response)
    {
        Assert.Equal("nosniff", response.Headers.TryGetValues("X-Content-Type-Options", out var values) ? values.FirstOrDefault() : null);
        Assert.True(response.Headers.CacheControl?.NoStore);
    }

    /// <summary>Builds a JSON string content with an explicit media type.</summary>
    public static StringContent Content(string raw, string mediaType)
    {
        return new StringContent(raw, Encoding.UTF8, mediaType);
    }
}
