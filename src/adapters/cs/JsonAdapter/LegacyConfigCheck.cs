using Microsoft.Extensions.Configuration;

namespace JsonAdapter;

/// <summary>
/// Reports settings of the old configuration shapes that this adapter no
/// longer reads, from the raw <c>JsonAdapter</c> section: a leftover v3
/// block (<c>V3</c>) and recognisable 2.x settings or 2.x query
/// definitions. The configuration check (<see cref="ConfigCheck"/>) carries
/// these problems through its usual reporting, so a leftover old shape is
/// visible in the log at start like any other configuration problem. The
/// old shapes themselves are never read: no alias, no fallback, no merge.
/// </summary>
internal static class LegacyConfigCheck
{
    /// <summary>The plain-word problems of one raw <c>JsonAdapter</c> section.</summary>
    public static List<string> Problems(IConfigurationSection section)
    {
        var problems = new List<string>();
        if (section.Value is not null || section.GetChildren().Any())
        {
            // A leftover v3 block: its contents moved to the top level now.
            if (section.GetSection("V3").Exists())
            {
                problems.Add("the v3 block is no longer read: move its contents to the top level");
            }
            // 2.x settings that no longer exist: DefaultHost, and the
            // Hosts definitions (2.x queries used ? placeholders with
            // Write/Custom keys, selected by ja_host).
            foreach (var key in new[] { "DefaultHost", "Hosts" })
            {
                if (section.GetSection(key).Exists())
                {
                    problems.Add($"2.x settings are no longer supported: {key}");
                }
            }
        }
        return problems;
    }
}
