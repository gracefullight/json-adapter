using JsonAdapter;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Options;

var builder = WebApplication.CreateBuilder(args);
builder.Services.Configure<JsonAdapterOptions>(builder.Configuration.GetSection(JsonAdapterOptions.SectionName));
builder.Services.AddSingleton<JaLogger>();

// The auth hook is the integrating site's own service. While nothing is
// registered here the adapter refuses every write and every upload; reads
// still run. Swap in your implementation (or SameOriginAuth below):
//
//   builder.Services.AddSingleton<IJsonAdapterAuth, SameOriginAuth>();

var app = builder.Build();

// The configuration check (docs/backend-contract.md, Part B): every query
// definition is validated at application start and each problem is logged
// at error level, so a broken config is visible in the log before the
// first request. The application keeps running either way: a valid query
// keeps serving, and a broken one still answers its existing 500.
{
    var startupOptions = app.Services.GetRequiredService<IOptionsMonitor<JsonAdapterOptions>>().CurrentValue;
    // Settings this adapter no longer reads (a leftover v3 block, or 2.x
    // settings/query definitions) are collected from the raw section and
    // reported by the same check, with the same logging.
    startupOptions.LegacyConfigProblems = LegacyConfigCheck.Problems(builder.Configuration.GetSection(JsonAdapterOptions.SectionName));
    // The shared query manifest (contract B.3.2) merges into Queries
    // before the check and the request path run; a broken manifest leaves
    // the inline queries serving and is reported by the check below.
    startupOptions.LoadManifest();
    var startupLog = app.Services.GetRequiredService<JaLogger>();
    foreach (var problem in ConfigCheck.Check(startupOptions))
    {
        startupLog.ConfigProblem(startupOptions, problem);
    }
}

app.Map("/json_adapter", async (
    HttpContext http,
    IOptionsMonitor<JsonAdapterOptions> options,
    JaLogger jaLog,
    CancellationToken cancellationToken) =>
{
    var config = options.CurrentValue;
    var auth = http.RequestServices.GetService<IJsonAdapterAuth>();
    var method = http.Request.Method.ToUpperInvariant();
    var ip = http.Connection.RemoteIpAddress?.ToString();

    // Version selection: an absent X-JA-Version header, or "3", selects the
    // one protocol; any other present value is a 400 problem. (An empty
    // header value is dropped by the HTTP stack, so it is indistinguishable
    // from an absent header.)
    var versionHeader = http.Request.Headers["X-JA-Version"];
    var version = versionHeader.Count == 0 ? "" : versionHeader.ToString();
    if (version.Length == 0 || version == "3")
    {
        var engine = new QueryEngine(config, auth, jaLog);
        await (await engine.HandleAsync(http, method, cancellationToken)).WriteAsync(http, cancellationToken);
        return;
    }
    var requestId = JaRequestId.ResolveFor(http);
    jaLog.Event(config, ip, "refused: unsupported X-JA-Version", version, requestId);
    await JaProblem.WriteAsync(http, 400, JaProblem.Body(400, "bad_request", $"X-JA-Version {version}", config.Debug), cancellationToken, requestId);
});

app.Map("/upload", async (
    HttpContext http,
    IOptionsMonitor<JsonAdapterOptions> options,
    JaLogger jaLog,
    CancellationToken cancellationToken) =>
{
    var auth = http.RequestServices.GetService<IJsonAdapterAuth>();
    var config = options.CurrentValue;
    var handler = new UploadHandler(config, auth, jaLog);
    var ip = http.Connection.RemoteIpAddress?.ToString();

    var versionHeader = http.Request.Headers["X-JA-Version"];
    var version = versionHeader.Count == 0 ? "" : versionHeader.ToString();
    if (version.Length == 0 || version == "3")
    {
        await (await handler.HandleAsync(http, cancellationToken)).WriteAsync(http, cancellationToken);
        return;
    }
    var requestId = JaRequestId.ResolveFor(http);
    jaLog.Event(config, ip, "refused: unsupported X-JA-Version", version, requestId);
    await JaProblem.WriteAsync(http, 400, JaProblem.Body(400, "bad_request", $"X-JA-Version {version}", config.Debug), cancellationToken, requestId);
});

app.Run();

/// <summary>Exposes the entry point to WebApplicationFactory in JsonAdapter.Tests.</summary>
public partial class Program
{
}
