using JsonAdapter;

namespace JsonAdapter.Tests;

/// <summary>Auth hook that allows everything and records the context it last saw.</summary>
public sealed class AllowAllAuth : IJsonAdapterAuth
{
    public JsonAdapterAuthContext? LastContext { get; private set; }

    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
    {
        LastContext = context;
        return Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Allow });
    }
}

/// <summary>Auth hook that refuses everything.</summary>
public sealed class DenyAllAuth : IJsonAdapterAuth
{
    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
        => Task.FromResult(new JsonAdapterAuthOutcome { Result = JsonAdapterAuthResult.Deny });
}

/// <summary>
/// Auth hook that denies one named query and allows everything else, so a batch
/// step denial can be exercised against an otherwise-allowed batch.
/// </summary>
public sealed class DenyNamedAuth(string deniedName) : IJsonAdapterAuth
{
    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
        => Task.FromResult(new JsonAdapterAuthOutcome
        {
            Result = context.Name == deniedName ? JsonAdapterAuthResult.Deny : JsonAdapterAuthResult.Allow,
        });
}

/// <summary>Auth hook returning a configured three-value result and recording the last context.</summary>
public sealed class ResultAuth : IJsonAdapterAuth
{
    public JsonAdapterAuthResult Result { get; set; } = JsonAdapterAuthResult.Allow;

    public JsonAdapterAuthContext? LastContext { get; private set; }

    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
    {
        LastContext = context;
        return Task.FromResult(new JsonAdapterAuthOutcome { Result = Result });
    }
}

/// <summary>Auth hook that allows and supplies server parameters.</summary>
public sealed class ServerParamsAuth : IJsonAdapterAuth
{
    public Dictionary<string, object?> Params { get; set; } = [];

    public JsonAdapterAuthContext? LastContext { get; private set; }

    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
    {
        LastContext = context;
        return Task.FromResult(new JsonAdapterAuthOutcome
        {
            Result = JsonAdapterAuthResult.Allow,
            ServerParams = Params,
        });
    }
}

/// <summary>Auth hook whose AuthorizeOutcomeAsync throws; the adapter maps it to 403.</summary>
public sealed class ThrowingAuth : IJsonAdapterAuth
{
    public Task<JsonAdapterAuthOutcome> AuthorizeOutcomeAsync(JsonAdapterAuthContext context, CancellationToken cancellationToken = default)
    {
        throw new InvalidOperationException("hook exploded");
    }
}
