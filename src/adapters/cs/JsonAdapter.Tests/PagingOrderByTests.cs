using System.Data;
using System.Data.Common;
using Xunit;

namespace JsonAdapter.Tests;

/// <summary>
/// The offset_fetch paging dialect keeps a query's own top-level ORDER BY
/// (contract B.6): SQL Server rejects ORDER BY inside a derived table
/// (error 1033), so the page query is the original statement with
/// OFFSET/FETCH appended, the COUNT wraps the statement with the ORDER BY
/// tail removed, and a keyset read strips the inner tail before wrapping
/// (the keyset columns define the order there). The limit dialect's SQL
/// is unchanged byte for byte. Mirrors the Classic ASP fix (JaTopLevelOrderByPos).
/// </summary>
public sealed class PagingOrderByTests
{
    // ------------------------------------------------------------------
    // The helper: the last top-level ORDER BY, or -1.
    // ------------------------------------------------------------------

    [Theory]
    // A plain top-level ORDER BY.
    [InlineData("SELECT * FROM users ORDER BY id", 20)]
    // Case-insensitive, and tab / newline / CR between the words.
    [InlineData("select * from users order by id", 20)]
    [InlineData("SELECT * FROM users ORDER\tBY id", 20)]
    [InlineData("SELECT * FROM users ORDER\nBY id", 20)]
    [InlineData("SELECT * FROM users ORDER\r\nBY id", 20)]
    [InlineData("SELECT * FROM users ORDER   BY id", 20)]
    // A subquery's own ORDER BY (depth > 0) before the outer one: the
    // outer, last top-level one wins.
    [InlineData("SELECT * FROM (SELECT * FROM users ORDER BY age) AS t ORDER BY id", 54)]
    // ORDER BY inside a string literal is not the statement's ORDER BY.
    [InlineData("SELECT * FROM users WHERE name = 'ORDER BY id' ORDER BY id", 47)]
    [InlineData("SELECT * FROM users WHERE name = 'Pearl ORDER BY x'", -1)]
    // An escaped quote ('') does not end the literal.
    [InlineData("SELECT * FROM users WHERE name = 'it''s ORDER BY trouble' ORDER BY id", 58)]
    [InlineData("SELECT * FROM users WHERE name = 'it''s ORDER BY trouble'", -1)]
    [InlineData("SELECT 'a'' ORDER BY b' ", -1)]
    // Whole words only: reorder_by and ORDER BYs are identifiers.
    [InlineData("SELECT reorder_by FROM users", -1)]
    [InlineData("SELECT * FROM users ORDER BYs id", -1)]
    [InlineData("SELECT * FROM users xORDER BY id", -1)]
    // No closing parenthesis games: depth never goes negative.
    [InlineData("SELECT * FROM users) ORDER BY id", 21)]
    [InlineData("SELECT * FROM (users ORDER BY id", -1)]
    // No ORDER BY at all.
    [InlineData("SELECT * FROM users WHERE {filters}", -1)]
    [InlineData("", -1)]
    // The last one wins when a statement carries two top-level tails
    // (broken SQL, but the scan still reports the last).
    [InlineData("SELECT * FROM users ORDER BY age ORDER BY id", 33)]
    public void TopLevelOrderByPosFindsTheLastTopLevelOrderBy(string sql, int expected)
    {
        Assert.Equal(expected, QueryEngine.TopLevelOrderByPos(sql));
    }

    [Theory]
    [InlineData("SELECT * FROM users WHERE {filters} ORDER BY age DESC, id DESC", "SELECT * FROM users WHERE {filters}")]
    [InlineData("SELECT * FROM users ORDER BY id", "SELECT * FROM users")]
    [InlineData("SELECT * FROM users WHERE name = 'ORDER BY id' ORDER BY id", "SELECT * FROM users WHERE name = 'ORDER BY id'")]
    [InlineData("SELECT * FROM users WHERE id = :id", "SELECT * FROM users WHERE id = :id")]
    [InlineData("SELECT * FROM (SELECT * FROM users ORDER BY age) AS t ORDER BY id", "SELECT * FROM (SELECT * FROM users ORDER BY age) AS t")]
    public void StripOrderByForDerivedRemovesOnlyTheTopLevelTail(string sql, string expected)
    {
        Assert.Equal(expected, QueryEngine.StripOrderByForDerived(sql));
    }

    // ------------------------------------------------------------------
    // The SQL each path builds, per dialect. A capturing provider records
    // the prepared CommandText without executing it, so offset_fetch SQL
    // (which SQLite cannot run) can be asserted exactly.
    // ------------------------------------------------------------------

    private const string OrderedSql = "SELECT id, name, age FROM users WHERE {filters} ORDER BY age DESC, id DESC";
    private const string PlainSql = "SELECT id, name, age FROM users WHERE {filters}";

    private static Dictionary<string, string?> DialectConfig(string dialect, string ordered, string plain, string keysetOrdered)
    {
        return new Dictionary<string, string?>
        {
            ["JsonAdapter:Paging:Dialect"] = dialect,
            ["JsonAdapter:Queries:orderedPage:Kind"] = "read",
            ["JsonAdapter:Queries:orderedPage:Connection"] = "main",
            ["JsonAdapter:Queries:orderedPage:Sql"] = ordered,
            ["JsonAdapter:Queries:orderedPage:Filters:0"] = "id",
            ["JsonAdapter:Queries:orderedPage:Filters:1"] = "age",
            ["JsonAdapter:Queries:plainPage:Kind"] = "read",
            ["JsonAdapter:Queries:plainPage:Connection"] = "main",
            ["JsonAdapter:Queries:plainPage:Sql"] = plain,
            ["JsonAdapter:Queries:plainPage:Filters:0"] = "id",
            ["JsonAdapter:Queries:plainPage:Filters:1"] = "age",
            ["JsonAdapter:Queries:orderedKeyset:Kind"] = "read",
            ["JsonAdapter:Queries:orderedKeyset:Connection"] = "main",
            ["JsonAdapter:Queries:orderedKeyset:Sql"] = keysetOrdered,
            ["JsonAdapter:Queries:orderedKeyset:Filters:0"] = "id",
            ["JsonAdapter:Queries:orderedKeyset:Filters:1"] = "age",
            ["JsonAdapter:Queries:orderedKeyset:Keyset:0:Column"] = "age",
            ["JsonAdapter:Queries:orderedKeyset:Keyset:0:Order"] = "desc",
            ["JsonAdapter:Queries:orderedKeyset:Keyset:1:Column"] = "id",
            ["JsonAdapter:Queries:orderedKeyset:Keyset:1:Order"] = "desc",
        };
    }

    private static async Task<List<string>> CaptureStatementsAsync(string dialect, string ordered, string plain, string keysetOrdered, Func<HttpClient, Task> drive)
    {
        CapturingProvider.Reset();
        using var harness = new CapturingHarness(DialectConfig(dialect, ordered, plain, keysetOrdered));
        await drive(harness.Client);
        return CapturingProvider.Statements.ToList();
    }

    private static async Task PagedAsync(HttpClient client, string name, string total)
    {
        var query = new List<(string, string)> { ("name", name), ("page", "2"), ("size", "2") };
        if (total == "false")
        {
            query.Add(("total", "false"));
        }
        using var response = await TestHttp.SendAsync(client, HttpMethod.Get, "/json_adapter?" + TestHttp.Query(query.ToArray()));
        // The captured provider answers no rows; a 500 here is expected and
        // harmless — the prepared SQL is what these tests assert.
    }

    [Fact]
    public async Task OffsetFetchPagedReadKeepsTheAuthoredOrderBy()
    {
        var statements = await CaptureStatementsAsync("offset_fetch", OrderedSql, PlainSql, PlainSql, client => PagedAsync(client, "orderedPage", "true"));

        // COUNT wraps the statement with the ORDER BY tail removed; the
        // page query is the original statement with OFFSET/FETCH appended,
        // no derived table.
        Assert.Contains("SELECT COUNT(*) FROM (SELECT id, name, age FROM users WHERE 1 = 1) AS ja_count", statements);
        Assert.Contains("SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC OFFSET @ja_offset ROWS FETCH NEXT @ja_limit ROWS ONLY", statements);
    }

    [Fact]
    public async Task OffsetFetchPagedReadWithoutTotalKeepsTheAuthoredOrderBy()
    {
        var statements = await CaptureStatementsAsync("offset_fetch", OrderedSql, PlainSql, PlainSql, client => PagedAsync(client, "orderedPage", "false"));

        Assert.DoesNotContain(statements, sql => sql.Contains("COUNT(*)"));
        Assert.Contains("SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC OFFSET @ja_offset ROWS FETCH NEXT @ja_limit ROWS ONLY", statements);
    }

    [Fact]
    public async Task OffsetFetchPagedReadWithoutOrderByKeepsTheNullWrap()
    {
        var statements = await CaptureStatementsAsync("offset_fetch", OrderedSql, PlainSql, PlainSql, client => PagedAsync(client, "plainPage", "true"));

        Assert.Contains("SELECT COUNT(*) FROM (SELECT id, name, age FROM users WHERE 1 = 1) AS ja_count", statements);
        Assert.Contains("SELECT * FROM (SELECT id, name, age FROM users WHERE 1 = 1) AS ja_page ORDER BY (SELECT NULL) OFFSET @ja_offset ROWS FETCH NEXT @ja_limit ROWS ONLY", statements);
    }

    [Fact]
    public async Task OffsetFetchKeysetStripsTheInnerOrderByBeforeWrapping()
    {
        var statements = await CaptureStatementsAsync("offset_fetch", OrderedSql, PlainSql, OrderedSql, async client =>
        {
            using var response = await TestHttp.SendAsync(client, HttpMethod.Get,
                "/json_adapter?" + TestHttp.Query(("name", "orderedKeyset"), ("after", ""), ("size", "2")));
        });

        Assert.Contains("SELECT * FROM (SELECT id, name, age FROM users WHERE 1 = 1) AS ja_page ORDER BY age DESC, id DESC OFFSET 0 ROWS FETCH NEXT @ja_limit ROWS ONLY", statements);
    }

    [Fact]
    public async Task LimitPagedReadKeepsItsSqlByteForByte()
    {
        var statements = await CaptureStatementsAsync("limit", OrderedSql, PlainSql, OrderedSql, client => PagedAsync(client, "orderedPage", "true"));

        Assert.Contains("SELECT COUNT(*) FROM (SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC) AS ja_count", statements);
        Assert.Contains("SELECT * FROM (SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC) AS ja_page LIMIT @ja_limit OFFSET @ja_offset", statements);
    }

    [Fact]
    public async Task LimitPagedReadWithoutTotalKeepsItsSqlByteForByte()
    {
        var statements = await CaptureStatementsAsync("limit", OrderedSql, PlainSql, OrderedSql, client => PagedAsync(client, "orderedPage", "false"));

        Assert.DoesNotContain(statements, sql => sql.Contains("COUNT(*)"));
        Assert.Contains("SELECT * FROM (SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC) AS ja_page LIMIT @ja_limit OFFSET @ja_offset", statements);
    }

    [Fact]
    public async Task LimitKeysetKeepsItsSqlByteForByte()
    {
        var statements = await CaptureStatementsAsync("limit", OrderedSql, PlainSql, OrderedSql, async client =>
        {
            using var response = await TestHttp.SendAsync(client, HttpMethod.Get,
                "/json_adapter?" + TestHttp.Query(("name", "orderedKeyset"), ("after", ""), ("size", "2")));
        });

        Assert.Contains("SELECT * FROM (SELECT id, name, age FROM users WHERE 1 = 1 ORDER BY age DESC, id DESC) AS ja_page ORDER BY age DESC, id DESC LIMIT @ja_limit", statements);
    }

}

/// <summary>
/// Boots the adapter against a capturing provider (SQLite underneath for
/// the connection lifecycle; statements are recorded at prepare time and
/// never executed), with the queries under test declared by extraConfig.
/// </summary>
internal sealed class CapturingHarness : IDisposable
{
    public JsonAdapterFactory Factory { get; }
    public HttpClient Client { get; }

    public CapturingHarness(Dictionary<string, string?> extraConfig)
    {
        CapturingProvider.Register();
        var config = new Dictionary<string, string?>(extraConfig)
        {
            ["JsonAdapter:Connections:main:Provider"] = CapturingProvider.InvariantName,
        };
        Factory = new JsonAdapterFactory(extraConfig: config);
        Client = Factory.CreateClient();
    }

    public void Dispose()
    {
        Client.Dispose();
        Factory.Dispose();
    }
}

/// <summary>
/// A DbProviderFactory that records each prepared command's SQL and answers
/// with empty results without touching a database: the connection never
/// opens a real store, ExecuteReader returns an empty reader and
/// ExecuteScalar returns 0. Used to assert the exact SQL the paging paths
/// build in both dialects (offset_fetch SQL cannot run on SQLite).
/// </summary>
internal sealed class CapturingProvider : DbProviderFactory
{
    public const string InvariantName = "JaTestCapturingSqlite";

    public static readonly List<string> Statements = [];
    private static readonly object Gate = new();
    private static bool registered;
    private static bool recording = true;

    public static void Register()
    {
        lock (Gate)
        {
            if (!registered)
            {
                DbProviderFactories.RegisterFactory(InvariantName, new CapturingProvider());
                registered = true;
            }
        }
    }

    public static void Reset()
    {
        lock (Gate)
        {
            Statements.Clear();
        }
    }

    public override DbConnection CreateConnection() => new CapturingConnection();

    private sealed class CapturingConnection : DbConnection
    {
        private ConnectionState state = ConnectionState.Closed;

        public override string? ConnectionString { get; set; }
        public override string Database => "";
        public override string DataSource => "";
        public override string ServerVersion => "";
        public override ConnectionState State => state;

        public override void Open() => state = ConnectionState.Open;
        public override void Close() => state = ConnectionState.Closed;
        public override void ChangeDatabase(string databaseName) { }

        protected override DbTransaction BeginDbTransaction(IsolationLevel isolationLevel) => new CapturingTransaction(this);
        protected override DbCommand CreateDbCommand() => new CapturingCommand(this);

        protected override void Dispose(bool disposing)
        {
            state = ConnectionState.Closed;
            base.Dispose(disposing);
        }
    }

    private sealed class CapturingTransaction(DbConnection connection) : DbTransaction
    {
        public override IsolationLevel IsolationLevel => IsolationLevel.ReadCommitted;
        protected override DbConnection? DbConnection => connection;
        public override void Commit() { }
        public override void Rollback() { }
    }

    private sealed class CapturingCommand(CapturingConnection connection) : DbCommand
    {
        private readonly CapturingParameterCollection parameters = new();

        public override string? CommandText { get; set; }
        public override int CommandTimeout { get; set; }
        public override CommandType CommandType { get; set; } = CommandType.Text;
        public override bool DesignTimeVisible { get; set; }
        public override UpdateRowSource UpdatedRowSource { get; set; }
        protected override DbConnection? DbConnection { get => connection; set { } }
        protected override DbParameterCollection DbParameterCollection => parameters;
        protected override DbTransaction? DbTransaction { get; set; }

        public override void Cancel() { }
        public override void Prepare() => Record();

        private void Record()
        {
            lock (Gate)
            {
                if (recording)
                {
                    Statements.Add(CommandText ?? "");
                }
            }
        }

        protected override DbParameter CreateDbParameter() => new CapturingParameter();

        public override int ExecuteNonQuery()
        {
            Record();
            return 0;
        }

        public override object? ExecuteScalar()
        {
            Record();
            return 0L;
        }

        protected override DbDataReader ExecuteDbDataReader(CommandBehavior behavior)
        {
            Record();
            return new CapturingReader();
        }

        protected override Task<DbDataReader> ExecuteDbDataReaderAsync(CommandBehavior behavior, CancellationToken cancellationToken)
        {
            Record();
            return Task.FromResult<DbDataReader>(new CapturingReader());
        }

        public override Task<object?> ExecuteScalarAsync(CancellationToken cancellationToken)
        {
            Record();
            return Task.FromResult<object?>(0L);
        }

        public override Task<int> ExecuteNonQueryAsync(CancellationToken cancellationToken)
        {
            Record();
            return Task.FromResult(0);
        }
    }

    private sealed class CapturingParameter : DbParameter
    {
        public override DbType DbType { get; set; }
        public override ParameterDirection Direction { get; set; }
        public override bool IsNullable { get; set; }
        public override string? ParameterName { get; set; }
        public override int Size { get; set; }
        public override string? SourceColumn { get; set; }
        public override bool SourceColumnNullMapping { get; set; }
        public override object? Value { get; set; }
        public override bool ResetDbType() => false;
    }

    private sealed class CapturingParameterCollection : DbParameterCollection
    {
        private readonly List<object> items = [];

        public override int Count => items.Count;
        public override object SyncRoot => this;
        public override int Add(object value)
        {
            items.Add(value);
            return items.Count - 1;
        }
        public override void AddRange(Array values)
        {
            foreach (var value in values)
            {
                items.Add(value);
            }
        }
        public override void Clear() => items.Clear();
        public override bool Contains(object value) => items.Contains(value);
        public override bool Contains(string value) => items.Any(item => item is DbParameter p && p.ParameterName == value);
        public override void CopyTo(Array array, int index) => items.ToArray().CopyTo(array, index);
        public override System.Collections.IEnumerator GetEnumerator() => items.GetEnumerator();
        protected override DbParameter GetParameter(int index) => (DbParameter)items[index];
        protected override DbParameter GetParameter(string parameterName) => items.OfType<DbParameter>().First(p => p.ParameterName == parameterName);
        public override int IndexOf(object value) => items.IndexOf(value);
        public override int IndexOf(string parameterName) => items.FindIndex(item => item is DbParameter p && p.ParameterName == parameterName);
        public override void Insert(int index, object value) => items.Insert(index, value);
        public override void Remove(object value) => items.Remove(value);
        public override void RemoveAt(int index) => items.RemoveAt(index);
        public override void RemoveAt(string parameterName) => items.RemoveAt(IndexOf(parameterName));
        protected override void SetParameter(int index, DbParameter value) => items[index] = value;
        protected override void SetParameter(string parameterName, DbParameter value) => items[IndexOf(parameterName)] = value;
    }

    /// <summary>An empty result set: no rows, no fields (the paging paths read it as an empty page).</summary>
    private sealed class CapturingReader : DbDataReader
    {
        public override int Depth => 0;
        public override int FieldCount => 0;
        public override bool HasRows => false;
        public override bool IsClosed => false;
        public override int RecordsAffected => 0;
        public override object this[int ordinal] => throw new IndexOutOfRangeException();
        public override object this[string name] => throw new IndexOutOfRangeException();
        public override bool Read() => false;
        public override Task<bool> ReadAsync(CancellationToken cancellationToken) => Task.FromResult(false);
        public override bool NextResult() => false;
        public override string GetName(int ordinal) => throw new IndexOutOfRangeException();
        public override int GetOrdinal(string name) => throw new IndexOutOfRangeException();
        public override Type GetFieldType(int ordinal) => throw new IndexOutOfRangeException();
        public override object GetValue(int ordinal) => throw new IndexOutOfRangeException();
        public override int GetValues(object[] values) => 0;
        public override bool IsDBNull(int ordinal) => throw new IndexOutOfRangeException();
        public override bool GetBoolean(int ordinal) => throw new IndexOutOfRangeException();
        public override byte GetByte(int ordinal) => throw new IndexOutOfRangeException();
        public override long GetBytes(int ordinal, long fieldOffset, byte[]? buffer, int bufferIndex, int bufferLength) => throw new IndexOutOfRangeException();
        public override char GetChar(int ordinal) => throw new IndexOutOfRangeException();
        public override long GetChar(int ordinal, long fieldOffset, char[]? buffer, int bufferIndex, int bufferLength) => throw new IndexOutOfRangeException();
        public override IDataReader GetData(int ordinal) => throw new NotSupportedException();
        public override string GetDataTypeName(int ordinal) => throw new IndexOutOfRangeException();
        public override DateTime GetDateTime(int ordinal) => throw new IndexOutOfRangeException();
        public override decimal GetDecimal(int ordinal) => throw new IndexOutOfRangeException();
        public override double GetDouble(int ordinal) => throw new IndexOutOfRangeException();
        public override float GetFloat(int ordinal) => throw new IndexOutOfRangeException();
        public override Guid GetGuid(int ordinal) => throw new IndexOutOfRangeException();
        public override short GetInt16(int ordinal) => throw new IndexOutOfRangeException();
        public override int GetInt32(int ordinal) => throw new IndexOutOfRangeException();
        public override long GetInt64(int ordinal) => throw new IndexOutOfRangeException();
        public override string GetString(int ordinal) => throw new IndexOutOfRangeException();
        public override IEnumerator GetEnumerator() => throw new NotSupportedException();
    }
}
