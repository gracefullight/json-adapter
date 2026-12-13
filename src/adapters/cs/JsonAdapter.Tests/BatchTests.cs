using System.Text.Json.Nodes;
using JsonAdapter;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// Batch writes (docs/backend-contract.md B.2.3): 1 to 50 write steps in one
/// transaction on one connection — commit, rollback on database failure,
/// failed expectation (409), $insertId references, and every pre-execution
/// refusal, each carrying the failing step index.
/// </summary>
public sealed class BatchTests
{
    private static JsonObject InsertStep(string name, string userName, int age) => new()
    {
        ["name"] = name,
        ["params"] = new JsonObject { ["name"] = userName, ["age"] = age },
    };

    private static async Task<int> CountUsersAsync(AdapterHarness harness)
    {
        var (_, body) = await TestHttp.GetAsync(harness.Client, ("name", "listUsers"));
        return ((JsonArray)body["data"]!).Count;
    }

    private static async Task<JsonObject?> ReadUserAsync(AdapterHarness harness, int id)
    {
        var (_, body) = await TestHttp.GetAsync(harness.Client, ("name", "getUser"), ("params", $$"""{"id":{{id}}}"""));
        var data = (JsonArray)body["data"]!;
        return data.Count == 0 ? null : (JsonObject)data[0]!;
    }

    [Fact]
    public async Task TwoStepsCommitInOneTransaction()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["batch"] = new JsonArray(
                InsertStep("insertUser", "eve", 22),
                InsertStep("insertUser", "frank", 23)),
        });

        Assert.Equal(200, status);
        var results = (JsonArray)body["results"]!;
        Assert.Equal(2, results.Count);
        Assert.Equal(1, (int?)((JsonObject)results[0]!)["affected"]);
        Assert.Equal(5, (int?)((JsonObject)results[0]!)["insertId"]);
        Assert.Equal(6, (int?)((JsonObject)results[1]!)["insertId"]);
        Assert.Equal("eve", (string?)((JsonObject)(await ReadUserAsync(harness, 5)!)!)["name"]);
    }

    [Fact]
    public async Task RollbackWhenAStepFailsAtTheDatabase()
    {
        // Step 1 (index 1) violates NOT NULL on name; step 0's row must be gone.
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var nullName = InsertStep("insertUser", "frank", 23);
        ((JsonObject)nullName["params"]!)["name"] = null;
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), nullName),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 500, "server_error");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Null(await ReadUserAsync(harness, 5));
    }

    [Fact]
    public async Task FailedExpectationRollsBackWith409BatchFailed()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var update = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject { ["age"] = 41, ["id"] = 2 },
            ["expect"] = new JsonObject { ["affected"] = 9 },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), update),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 409, "batch_failed");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Null(await ReadUserAsync(harness, 5));
        Assert.Equal(40, (int?)(await ReadUserAsync(harness, 2))!["age"]);
    }

    [Fact]
    public async Task InsertIdReferenceBindsTheEarlierId()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var rename = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject
            {
                ["age"] = 23,
                ["id"] = new JsonObject { ["$insertId"] = 0 },
            },
        };
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), rename),
        });

        Assert.Equal(200, status);
        var results = (JsonArray)body["results"]!;
        Assert.Equal(1, (int?)((JsonObject)results[1]!)["affected"]);
        var eve = await ReadUserAsync(harness, 5);
        Assert.Equal(23, (int?)eve!["age"]);
    }

    [Fact]
    public async Task UpdateAfterInsertReportsNoStaleInsertId()
    {
        // last_insert_rowid() is connection-scoped: after step 0's INSERT it
        // still holds step 0's id during step 1's UPDATE. The batch must not
        // report it as step 1's insertId (contract B.2.3).
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var update = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject { ["age"] = 41, ["id"] = 2 },
        };
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), update),
        });

        Assert.Equal(200, status);
        var results = (JsonArray)body["results"]!;
        Assert.Equal(5, (int?)((JsonObject)results[0]!)["insertId"]);
        Assert.Null(((JsonObject)results[1]!)["insertId"]);
    }

    [Fact]
    public async Task ReferenceToUpdateAfterInsertRollsBackWith409()
    {
        // Step 1 (an UPDATE after an INSERT) inserted nothing itself, so a
        // $insertId reference to it must fail and roll the batch back rather
        // than bind step 0's stale id (contract B.2.3).
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var update = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject { ["age"] = 41, ["id"] = 2 },
        };
        var rename = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject
            {
                ["age"] = 99,
                ["id"] = new JsonObject { ["$insertId"] = 1 },
            },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), update, rename),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 409, "batch_failed");
        Assert.Equal(2, (int?)body["step"]);
        Assert.Null(await ReadUserAsync(harness, 5));
        Assert.Equal(40, (int?)(await ReadUserAsync(harness, 2))!["age"]);
    }

    [Fact]
    public async Task MissingReferencedInsertIdRollsBackWith409()
    {
        // Step 0 is an UPDATE: it reports no insert id, so step 1's reference
        // cannot bind and the batch rolls back.
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var update = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject { ["age"] = 41, ["id"] = 2 },
        };
        var rename = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject
            {
                ["age"] = 99,
                ["id"] = new JsonObject { ["$insertId"] = 0 },
            },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(update, rename),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 409, "batch_failed");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Equal(40, (int?)(await ReadUserAsync(harness, 2))!["age"]);
    }

    [Fact]
    public async Task ForwardInsertIdReferenceIs400BeforeAnythingRuns()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var rename = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject
            {
                ["age"] = 23,
                ["id"] = new JsonObject { ["$insertId"] = 1 },
            },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(rename, InsertStep("insertUser", "eve", 22)),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Equal(0, (int?)body["step"]);
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task MixedConnectionsAre400AndNothingRuns()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(
                    InsertStep("insertUser", "eve", 22),
                    InsertStep("insertUserOther", "frank", 23)),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task ReadQueryInABatchIs400AndNothingRuns()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var read = new JsonObject
        {
            ["name"] = "getUser",
            ["params"] = new JsonObject { ["id"] = 1 },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), read),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task StepDeniedByTheHookRefusesTheWholeBatch()
    {
        using var harness = new AdapterHarness(services =>
            services.AddSingleton<IJsonAdapterAuth>(new DenyNamedAuth("updateUser")));
        var update = new JsonObject
        {
            ["name"] = "updateUser",
            ["params"] = new JsonObject { ["age"] = 41, ["id"] = 2 },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), update),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 403, "forbidden");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task OverFiftyStepsIs400()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var steps = new JsonArray();
        for (var i = 0; i < 51; i++)
        {
            steps.Add(InsertStep("insertUser", "eve", 22));
        }
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject { ["batch"] = steps }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Null(body["step"]);
    }

    [Fact]
    public async Task EmptyBatchIs400()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"batch":[]}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task BatchBodyWithTopLevelNameIs400()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["name"] = "insertUser",
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22)),
            }.ToJsonString(), "application/json"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task BatchStepsBindServerAndArrayParameters()
    {
        using var harness = new AdapterHarness(services =>
            services.AddSingleton<IJsonAdapterAuth>(new ServerParamsAuth { Params = new() { ["userId"] = 2 } }));
        var (status, body) = await TestHttp.PostAsync(harness.Client, new JsonObject
        {
            ["batch"] = new JsonArray(
                new JsonObject
                {
                    ["name"] = "deactivateUsers",
                    ["params"] = new JsonObject { ["ids"] = new JsonArray(3) },
                },
                new JsonObject
                {
                    ["name"] = "renameOwnUser",
                    ["params"] = new JsonObject { ["name"] = "robert" },
                }),
        });

        Assert.Equal(200, status);
        var results = (JsonArray)body["results"]!;
        Assert.Equal(1, (int?)((JsonObject)results[0]!)["affected"]);
        Assert.Equal(1, (int?)((JsonObject)results[1]!)["affected"]);
        Assert.Equal("robert", (string?)(await ReadUserAsync(harness, 2))!["name"]);
        Assert.Equal(0, (int?)(await ReadUserAsync(harness, 3))!["age"]);
    }

    [Fact]
    public async Task BatchRefusalsCarryTheStepIndex()
    {
        // A parameter refusal in step 1 names step 1; nothing ran.
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        var incomplete = new JsonObject
        {
            ["name"] = "insertUser",
            ["params"] = new JsonObject { ["name"] = "frank" },
        };
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content(new JsonObject
            {
                ["batch"] = new JsonArray(InsertStep("insertUser", "eve", 22), incomplete),
            }.ToJsonString(), "application/json"));

        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Equal(1, (int?)body["step"]);
        Assert.Equal(4, await CountUsersAsync(harness));
    }

    [Fact]
    public async Task BatchBodyWithAnUnexpectedFieldIs400()
    {
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"batch":[],"filter":[]}""", "application/json"));
        await TestHttp.AssertProblemAsync(response, 400, "bad_request");
    }

    [Fact]
    public async Task SingleWriteWithAnInsertIdObjectIsStill400()
    {
        // The $insertId object is only valid inside a batch.
        using var harness = new AdapterHarness(services => services.AddSingleton<IJsonAdapterAuth, AllowAllAuth>());
        using var response = await TestHttp.SendAsync(harness.Client, HttpMethod.Post, "/json_adapter",
            content: TestHttp.Content("""{"name":"updateUser","params":{"age":41,"id":{"$insertId":0}}}""", "application/json"));
        var body = await TestHttp.AssertProblemAsync(response, 400, "bad_request");
        Assert.Null(body["step"]);
    }
}
