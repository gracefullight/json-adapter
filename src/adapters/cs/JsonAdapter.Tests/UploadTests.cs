using System.Text;
using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// The upload endpoint (contract B.9): 201 Created with the bare data
/// object on success and RFC 9457 problem details for every refusal —
/// 401/403 for auth, 413 too large, 415 unsupported type.
/// </summary>
public sealed class UploadTests
{
    [Fact]
    public async Task AcceptedUploadAnswers201WithTheBareDataObject()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "holiday.png", PngBuilder.Build(1, 1), "3", ("folder", "doc"), ("type", "image"));

        Assert.Equal(201, (int)response.StatusCode);
        TestHttp.AssertSafetyHeaders(response);
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);
        var body = Assert.IsType<JsonObject>(JsonNode.Parse(await response.Content.ReadAsStringAsync()));
        var name = body["file"]!.GetValue<string>();
        Assert.Matches("^[0-9a-f]{16}\\.png$", name);
        Assert.Equal("doc", body["folder"]!.GetValue<string>());
        Assert.True(body["size"]!.GetValue<long>() > 0);
        Assert.Equal("/storage/doc/" + name, body["url"]!.GetValue<string>());
        Assert.True(File.Exists(Path.Combine(harness.UploadDir, name)));
    }

    [Fact]
    public async Task UploadWithoutAnAuthHookIsA403Problem()
    {
        using var harness = new UploadHarness(configureServices: _ => { });
        using var response = await UploadRawAsync(harness, "holiday.png", PngBuilder.Build(1, 1), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 403, "forbidden");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task UploadDenyIsA403ProblemAndUnauthenticatedIsA401Problem()
    {
        using var deny = new UploadHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Deny }));
        using var denyResponse = await UploadRawAsync(deny, "holiday.png", PngBuilder.Build(1, 1), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(denyResponse, 403, "forbidden");

        using var unauth = new UploadHarness(services => services.AddSingleton<IJsonAdapterAuth>(_ => new ResultAuth { Result = JsonAdapterAuthResult.Unauthenticated }));
        using var unauthResponse = await UploadRawAsync(unauth, "holiday.png", PngBuilder.Build(1, 1), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(unauthResponse, 401, "unauthenticated");
    }

    [Fact]
    public async Task OversizeUploadIsA413Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "big.txt", Encoding.UTF8.GetBytes(new string('A', 200)), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 413, "too_large");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task BadExtensionIsA415Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "shell.php", "<?php echo 1;"u8.ToArray(), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 415, "unsupported_type");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task SpoofedContentIsA415Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "notes.png", Encoding.UTF8.GetBytes("hello world"), fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 415, "unsupported_type");
    }

    [Fact]
    public async Task OversizeImageDimensionsAreA413Problem()
    {
        // A real 2x2 PNG against the factory's 2x2 limits is fine; a 3x3 one
        // is over the limit and maps to 413 too_large like an oversize file.
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "wide.png", PngBuilder.Build(3, 3), fields: [("folder", "doc"), ("type", "image")]);
        await TestHttp.AssertProblemAsync(response, 413, "too_large");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task MissingFileFieldIsA400Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, null, null, fields: ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task UnknownUploadTypeIsA415Problem()
    {
        // No configured rule group allows the upload: 415 unsupported_type,
        // like a disallowed extension/MIME (contract B.9). Shared
        // conformance case 75 pins the same mapping in every adapter.
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "notes.txt", "hello\n"u8.ToArray(), fields: [("folder", "doc"), ("type", "bogus")]);
        await TestHttp.AssertProblemAsync(response, 415, "unsupported_type");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task MissingFolderIsA400Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "notes.txt", "hello\n"u8.ToArray());
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task UnknownFolderIsA400Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "holiday.png", PngBuilder.Build(1, 1), fields: ("folder", "../../etc"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task GetMethodIsA405Problem()
    {
        using var harness = new UploadHarness();
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Get, "/upload");
        await TestHttp.AssertProblemAsync(response, 405, "wrong_method");
    }

    [Fact]
    public async Task UnrecognizedVersionOnUploadIsA400Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "notes.txt", "hello\n"u8.ToArray(), version: "9", ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    [Fact]
    public async Task VersionTwoOnUploadIsA400Problem()
    {
        using var harness = new UploadHarness();
        using var response = await UploadRawAsync(harness, "notes.txt", "hello\n"u8.ToArray(), "2", ("folder", "doc"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Empty(Directory.GetFiles(harness.UploadDir));
    }

    private static async Task<HttpResponseMessage> UploadRawAsync(UploadHarness harness, string? fileName, byte[]? content, string version = "3", params (string Key, string Value)[] fields)
    {
        using var form = new MultipartFormDataContent();
        if (content is not null && fileName is not null)
        {
            var fileContent = new ByteArrayContent(content);
            fileContent.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("application/octet-stream");
            form.Add(fileContent, "file", fileName);
        }
        foreach (var (key, value) in fields)
        {
            form.Add(new StringContent(value), key);
        }
        using var request = new HttpRequestMessage(HttpMethod.Post, "/upload") { Content = form };
        request.Headers.Add("X-JA-Version", version);
        return await harness.Client.SendAsync(request);
    }
}
