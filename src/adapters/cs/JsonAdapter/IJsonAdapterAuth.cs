namespace JsonAdapter;

/// <summary>
/// The auth-hook outcome with server parameters (contract B.4/B.8): Result
/// carries the three-value decision, ServerParams the scalar values the adapter
/// binds to the query's declared server parameters (empty by default). Hooks may
/// return the bare <see cref="JsonAdapterAuthResult"/> enum, which supplies
/// nothing.
/// </summary>
public sealed class JsonAdapterAuthOutcome
{
    /// <summary>Allow runs (binding ServerParams); Deny answers 403; Unauthenticated answers 401.</summary>
    public required JsonAdapterAuthResult Result { get; init; }

    /// <summary>Scalar values keyed by server parameter name; ignored unless the query declares them.</summary>
    public IReadOnlyDictionary<string, object?> ServerParams { get; init; } = new Dictionary<string, object?>();

    public static implicit operator JsonAdapterAuthOutcome(JsonAdapterAuthResult result) =>
        new() { Result = result };
}

/// <summary>
/// The three auth-hook outcomes of contract B.8; the .NET form is this
/// enum. Allow proceeds, Deny answers 403 forbidden, Unauthenticated
/// answers 401 unauthenticated.
/// </summary>
public enum JsonAdapterAuthResult
{
    /// <summary>The request proceeds.</summary>
    Allow,

    /// <summary>The request is refused with 403 forbidden.</summary>
    Deny,

    /// <summary>The request is refused with 401 unauthenticated.</summary>
    Unauthenticated,
}

/// <summary>
/// The authentication hook the integrating site implements (session check,
/// same-origin or token check). It runs for every query request — reads
/// included — and every upload. Allow lets the request proceed, Deny
/// refuses it with 403 forbidden, Unauthenticated refuses it with 401
/// unauthenticated. A throwing hook is a 403. While no implementation is
/// registered the adapter refuses every write and every upload; reads
/// still run, unauthenticated.
/// </summary>
public interface IJsonAdapterAuth
{
    /// <summary>
    /// The hook decision, including server parameter values on Allow
    /// (contract B.4/B.8): return an outcome whose ServerParams holds the
    /// scalars keyed by parameter name, or the bare enum to supply nothing.
    /// </summary>
    Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default);
}

/// <summary>
/// The request context the hook receives. Http carries the request headers
/// (Origin, Referer) and everything else the site's check needs. Neither the
/// x-ja-callfrom header nor any other client claim is trustworthy alone.
/// </summary>
public sealed class JsonAdapterAuthContext
{
    public required string Method { get; init; }

    /// <summary>True for a write query and for every upload.</summary>
    public required bool IsWrite { get; init; }

    public required HttpContext Http { get; init; }

    /// <summary>read, write or upload.</summary>
    public required string Operation { get; init; }

    /// <summary>The query name for read and write; null for uploads.</summary>
    public string? Name { get; init; }

    /// <summary>
    /// The request id of this request (contract B.8): the valid
    /// client-supplied X-Request-Id header value, or the generated one the
    /// response carries.
    /// </summary>
    public string? RequestId { get; init; }
}
