using System.Text.Json;
using System.Text.Json.Nodes;

namespace JsonAdapter;

/// <summary>
/// Parses request bodies and the JSON-encoded params/filter values of a GET
/// query string. The tree holds Dictionary (object), List (array), string,
/// long, double, bool or null.
/// </summary>
public static class RequestPayload
{
    /// <summary>
    /// Parses a request body or the JSON-encoded params/filter values of a
    /// GET query string. Returns null when raw is empty or not a JSON
    /// object — the engine answers 400. The tree holds Dictionary (object),
    /// List (array), string, long, double, bool or null.
    /// </summary>
    public static Dictionary<string, object?>? TryParseJsonObject(string raw)
    {
        if (raw.Length == 0)
        {
            return null;
        }
        JsonNode? node;
        try
        {
            node = JsonNode.Parse(raw);
        }
        catch (JsonException)
        {
            return null;
        }
        return node is JsonObject jsonObject ? ToDictionary(jsonObject) : null;
    }

    /// <summary>
    /// Parses a GET filter value: a JSON array of filter objects. Returns
    /// null when raw is empty or not a JSON array — the engine answers 400.
    /// </summary>
    public static List<object?>? TryParseJsonArray(string raw)
    {
        if (raw.Length == 0)
        {
            return null;
        }
        JsonNode? node;
        try
        {
            node = JsonNode.Parse(raw);
        }
        catch (JsonException)
        {
            return null;
        }
        if (node is not JsonArray array)
        {
            return null;
        }
        var list = new List<object?>(array.Count);
        foreach (var item in array)
        {
            list.Add(ConvertNode(item));
        }
        return list;
    }

    private static Dictionary<string, object?> ToDictionary(JsonObject jsonObject)
    {
        var result = new Dictionary<string, object?>(StringComparer.Ordinal);
        foreach (var property in jsonObject)
        {
            result[property.Key] = ConvertNode(property.Value);
        }
        return result;
    }

    private static object? ConvertNode(JsonNode? node)
    {
        if (node is null)
        {
            return null;
        }
        if (node is JsonObject jsonObject)
        {
            return ToDictionary(jsonObject);
        }
        if (node is JsonArray array)
        {
            var list = new List<object?>(array.Count);
            foreach (var item in array)
            {
                list.Add(ConvertNode(item));
            }
            return list;
        }
        var value = (JsonValue)node;
        if (value.TryGetValue<string>(out var text))
        {
            return text;
        }
        if (value.TryGetValue<bool>(out var flag))
        {
            return flag;
        }
        if (value.TryGetValue<long>(out var integer))
        {
            return integer;
        }
        if (value.TryGetValue<double>(out var floating))
        {
            return floating;
        }
        return value.ToJsonString();
    }
}
