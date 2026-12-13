using System.Text.Json;

namespace JsonAdapter;

/// <summary>
/// An endpoint answer: success JSON written as application/json, or
/// RFC 9457 problem details written as application/problem+json
/// (see <see cref="JaProblem"/>).
/// </summary>
public sealed record JaResponse(int Status, Dictionary<string, object?> Body, bool IsProblem)
{
    /// <summary>
    /// Idempotency replays (contract B.2.4) carry this header: the stored
    /// body is answered without running the write again.
    /// </summary>
    public bool Replayed { get; init; }

    /// <summary>
    /// The request id of this request (contract B.8), answered as the
    /// X-Request-Id response header on success, problem and replay alike.
    /// </summary>
    public string? RequestId { get; init; }

    /// <summary>Writes the response with the safety headers every response carries.</summary>
    public async Task WriteAsync(HttpContext http, CancellationToken cancellationToken)
    {
        if (IsProblem)
        {
            await JaProblem.WriteAsync(http, Status, Body, cancellationToken, RequestId);
            return;
        }
        if (!string.IsNullOrEmpty(RequestId))
        {
            http.Response.Headers["X-Request-Id"] = RequestId;
        }
        if (Replayed)
        {
            http.Response.Headers["Idempotency-Replayed"] = "true";
        }
        http.Response.StatusCode = Status;
        http.Response.Headers["X-Content-Type-Options"] = "nosniff";
        http.Response.Headers.CacheControl = "no-store";
        http.Response.ContentType = "application/json; charset=utf-8";
        await http.Response.WriteAsync(JsonSerializer.Serialize(Body), cancellationToken);
    }
}
