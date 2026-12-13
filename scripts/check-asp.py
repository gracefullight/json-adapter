"""Static checks for the Classic ASP adapter.

Extends the inline CI job in .github/workflows/ci.yml with insert_id
guards: on SQL Server both write engines must run SCOPE_IDENTITY() in the
same batch as the INSERT (never as a separate statement, which is another
scope and returns NULL), and the legacy @@IDENTITY follow-up must only run
outside that SQL Server branch. It also guards the VBScript short-circuit
trap: And/Or never short-circuit, so a condition must not combine
JaIsDict(<name>) with a member call on the same name (<name>.) on one line --
use nested Ifs instead.

Run: python3 scripts/check-asp.py
"""
import os
import re
import sys

ROOT = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "src", "adapters", "asp"
)
BAD = []


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read().replace("\r\n", "\n")


def check(path, needle, why):
    if needle not in read_text(path):
        BAD.append(path + ": missing " + why + ": " + needle)


exec_path = os.path.join(ROOT, "inc", "ja_db_exec.asp")
engine_path = os.path.join(ROOT, "inc", "ja_db_engine.asp")

# The SQL Server detection helper exists and is used by both engines.
for path in (exec_path, engine_path):
    check(path, "JaIsSqlServerConnection", "SQL Server detection helper")
    check(path, "JaFindInsertId", "same-batch insert_id reader")
    check(path, "JaAffectedValue", "affected-count fallback")

for path in (exec_path, engine_path):
    text = read_text(path)
    # SCOPE_IDENTITY() must be appended to the write batch in the engine
    # that runs writes (ja_db_exec keeps the shared helpers); the old
    # exec engine is gone, so only the engine file appends it.
    if path == engine_path and '; SELECT SCOPE_IDENTITY() AS insert_id' not in text:
        BAD.append(path + ": SCOPE_IDENTITY() must be appended to the write batch")
    # ...never executed as a standalone follow-up statement (another scope).
    if re.search(r'Execute\("[^"]*SCOPE_IDENTITY', text):
        BAD.append(path + ": SCOPE_IDENTITY() must not run as a separate statement")

# The legacy @@IDENTITY lookup stays only in the non-SQL-Server branch.
# Since the first real IIS run it lives in one helper (JaInsertIdSql in
# ja_db_exec.asp), which also returns SQLite's last_insert_rowid() when
# the DBMS Name names SQLite (@@IDENTITY is a syntax error there, so
# every non-SQL-Server write silently lost its insert id). Both write
# engines must call the helper from their non-SQL-Server branch, and
# neither may spell the follow-up statements inline any more.
exec_text_for_helper = read_text(exec_path)
if "Function JaInsertIdSql" not in exec_text_for_helper:
    BAD.append(exec_path + ": JaInsertIdSql helper missing (the non-SQL-Server insert-id reader)")
if "SELECT @@IDENTITY AS insert_id" not in exec_text_for_helper:
    BAD.append(exec_path + ": JaInsertIdSql must keep the legacy @@IDENTITY follow-up for non-SQLite drivers")
if "SELECT last_insert_rowid() AS insert_id" not in exec_text_for_helper:
    BAD.append(exec_path + ": JaInsertIdSql must read last_insert_rowid() on SQLite (@@IDENTITY errors there)")
helper_match = re.search(r"Function JaInsertIdSql\(conn\).*?End Function", exec_text_for_helper, re.S)
if not helper_match:
    BAD.append(exec_path + ": JaInsertIdSql not found")
elif "DBMS Name" not in helper_match.group(0):
    BAD.append(exec_path + ": JaInsertIdSql must detect SQLite from the DBMS Name property (no new setting)")
for path in (exec_path, engine_path):
    text = read_text(path)
    if "JaInsertIdSql(conn)" not in text:
        BAD.append(path + ": the write engine must read the legacy insert id through JaInsertIdSql")
    if 'conn.Execute("SELECT @@IDENTITY' in text or 'conn.Execute("SELECT last_insert_rowid' in text:
        BAD.append(path + ": the insert-id follow-up must go through JaInsertIdSql, not an inline statement")

# JaFindInsertId must skip closed recordsets: ADO returns the INSERT's
# row-count result first as a CLOSED recordset (State 0) and the SELECT as
# the next recordset. Exiting the loop on a closed recordset loses the id.
exec_text = read_text(exec_path)
loop_match = re.search(r"Function JaFindInsertId.*?End Function", exec_text, re.S)
if not loop_match:
    BAD.append(exec_path + ": JaFindInsertId not found")
else:
    loop = loop_match.group(0)
    if re.search(r"State\s*=\s*0\s+Then\s+Exit", loop):
        BAD.append(exec_path + ": JaFindInsertId must not exit on a closed (State 0) recordset; skip it and advance")
    if "State <> 0" not in loop and "State = 1" not in loop:
        BAD.append(exec_path + ": JaFindInsertId must only read fields on an open recordset")
    if "NextRecordset" not in loop:
        BAD.append(exec_path + ": JaFindInsertId must advance with NextRecordset")

# SQL Server detection must stay narrow: DBMS name first, then only the
# Provider value and the Driver= value -- no paging.dialect fallback and no
# substring search over the whole connection string.
if "DBMS Name" not in exec_text:
    BAD.append(exec_path + ": SQL Server detection must read conn.Properties(\"DBMS Name\") first")
if "offset_fetch" in exec_text:
    BAD.append(exec_path + ": paging.dialect offset_fetch must not be used for SQL Server detection")
if re.search(r'InStr\([^)]*ConnectionString[^)]*\)\s*>\s*0', exec_text):
    BAD.append(exec_path + ": SQL Server detection must not substring-search the whole connection string")
if "JaConnStringValue" not in exec_text:
    BAD.append(exec_path + ": Driver= fallback must read only the Driver= value")

# VBScript does not short-circuit And/Or: a line such as
#   If Err.Number = 0 And JaIsDict(v) And v.Exists("allow") Then
# evaluates v.Exists even when JaIsDict(v) is False (a plain True/False hook
# result), raising "Object required" and refusing every v2 request. A
# condition must never combine JaIsDict(<name>) with a member call on the
# same name (<name>.) through And/Or on one line; use nested Ifs.
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            code = re.sub(r'"(?:[^"]|"")*"', '""', line)
            code = code.split("'", 1)[0]
            if not re.search(r"\b(And|Or)\b", code, re.I):
                continue
            for var in re.findall(r"JaIsDict\(\s*([A-Za-z_][A-Za-z0-9_]*)", code, re.I):
                if re.search(r"\b" + re.escape(var) + r"\s*\.", code, re.I):
                    BAD.append(
                        path + ":" + str(lineno) + ": JaIsDict(" + var + ") combined with "
                        + var + ". member call through And/Or on one line; VBScript does "
                        "not short-circuit, use nested Ifs"
                    )

# Array parameters (contract B.4): the v3 engine must validate them in
# JaBindParams (bounded by filters.max_in_values, elements collected with
# JaCollectScalarArray) and expand each :name occurrence in JaBuildCommand
# into one ? per element -- never a single ? for an array value, and never
# concatenated values.
engine_text = read_text(engine_path)
check(engine_path, "array_params", "array parameter declaration read from the query definition")
check(engine_path, "__array_", "array elements dictionary keyed by __array_<name>")
check(engine_path, "JaArrayPlaceholders", "per-occurrence placeholder expansion helper")
for fn in ("JaBindParams2", "JaBuildCommand"):
    match = re.search(r"(?:Function|Sub) " + fn + r".*?End (?:Function|Sub)", engine_text, re.S)
    if not match:
        BAD.append(engine_path + ": " + fn + " not found")
    elif fn == "JaBindParams2" and "JaCollectScalarArray" not in match.group(0):
        BAD.append(engine_path + ": JaBindParams2 must collect array elements with JaCollectScalarArray (scalar check)")
    elif fn == "JaBuildCommand" and "JaArrayPlaceholders(paramBindings" not in match.group(0):
        BAD.append(engine_path + ": JaBuildCommand must expand :name through JaArrayPlaceholders (one ? per element)")

# The config helper exists and the example declares at least one array query.
config_path = os.path.join(ROOT, "config.example.asp")
check(config_path, "Function JaArrayParams", "JaArrayParams config helper")
check(config_path, "getUsersByIds", "example array-parameter query")

# Idempotency keys (contract B.2.4): the key insert must run INSIDE the
# write/batch transaction (BeginTrans before JaInsertIdempotencyKey, the
# success store before CommitTrans), every BeginTrans path must commit or
# roll back, and a failed insert must roll back and resolve by lookup
# (JaResolveIdempotency / idempotency_mismatch / idempotency_in_progress)
# rather than trusting a driver duplicate-key code. The fingerprint covers
# the client params as sent; counts read with CLng, never CInt.
for fn in ("JaRunWrite", "JaRunBatch"):
    match = re.search(r"(?:Function|Sub) " + fn + r"\(.*?End (?:Function|Sub)", engine_text, re.S)
    if not match:
        BAD.append(engine_path + ": " + fn + " not found")
    else:
        body = match.group(0)
        for needle, why in (
            ("JaInsertIdempotencyKey", "the key row must be inserted inside the write transaction"),
            ("JaStoreIdempotencyBody", "the success body must be stored in the key row before commit"),
            ("JaResolveIdempotency", "a failed key insert must resolve by lookup (replay/mismatch/in-progress)"),
            ("idempotency_mismatch", "a different fingerprint must answer 409 idempotency_mismatch"),
            ("idempotency_in_progress", "a still-running key must answer 409 idempotency_in_progress"),
            ("JaIdempotencyKeyPresent", "the keyed path must gate on the header being present"),
            ("JaIdempotencyTableOrProblem", "a keyed request with no configured table must be refused (400) or 500 on a bad identifier"),
        ):
            if needle not in body:
                BAD.append(engine_path + ": " + fn + ": " + why + ": " + needle)
        if "JaCanonicalText" not in body:
            BAD.append(engine_path + ": " + fn + ": the fingerprint must be the canonical text (JaCanonicalText)")
        if fn == "JaRunWrite":
            begin_at = body.find("BeginTrans")
            insert_at = body.find("JaInsertIdempotencyKey(", begin_at + 1) if begin_at >= 0 else -1
            store_at = body.find("JaStoreIdempotencyBody(conn", begin_at + 1) if begin_at >= 0 else -1
            commit_at = body.find("CommitTrans", begin_at + 1) if begin_at >= 0 else -1
            if begin_at < 0 or insert_at < begin_at:
                BAD.append(engine_path + ": JaRunWrite inserts the key outside its transaction")
            # The claiming branch (contract B.9) begins its own transaction
            # before the keyed one, so BeginTrans appears twice: the keyed
            # transaction is the one around the insert/store pair. The
            # store must still sit after the insert and before a commit that
            # follows it (the keyed commit), never before the insert.
            keyed_begin = body.rfind("BeginTrans", 0, insert_at) if insert_at >= 0 else -1
            keyed_commit = body.find("CommitTrans", insert_at + 1) if insert_at >= 0 else -1
            if store_at < 0 or insert_at < 0 or store_at <= insert_at:
                BAD.append(engine_path + ": JaRunWrite must store the body after the write and before CommitTrans")
            if keyed_begin < 0 or insert_at < keyed_begin:
                BAD.append(engine_path + ": JaRunWrite inserts the key outside its transaction (keyed BeginTrans)")
            if keyed_commit < 0 or store_at > keyed_commit:
                BAD.append(engine_path + ": JaRunWrite must store the body before its keyed CommitTrans")

# The idempotency helpers exist, validate the key/table shapes, and never
# create the table; the config example documents JaConnectionDef.
for needle, why in (
    ("Function JaIdempotencyKeyValid", "the key shape helper (1-128 visible ASCII)"),
    ("Function JaIdempotencyKeyPresent", "the header-presence helper"),
    ("Function JaIdempotencyTableValid", "the identifier-pattern table check"),
    ("Function JaCanonicalText", "the canonical fingerprint text"),
    ("Function JaInsertIdempotencyKey", "the key-row insert"),
    ("Function JaStoreIdempotencyBody", "the success-body store"),
    ("Function JaLookupIdempotency", "the post-rollback key lookup"),
    ("Function JaResolveIdempotency", "the replay/mismatch/in-progress resolution"),
):
    if needle not in engine_text and needle not in read_text(os.path.join(ROOT, "inc", "ja_http.asp")):
        BAD.append(engine_path + ": missing " + why + ": " + needle)
if re.search(r"(?:Execute|CommandText)\s*=\s*\"CREATE TABLE", engine_text):
    BAD.append(engine_path + ": the adapter must never create the idempotency table")
http_text = read_text(os.path.join(ROOT, "inc", "ja_http.asp"))
if "HTTP_IDEMPOTENCY_KEY" not in http_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": the Idempotency-Key header must be read from HTTP_IDEMPOTENCY_KEY")
if "Idempotency-Replayed" not in http_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": replays must carry the Idempotency-Replayed header (JaSendReplay)")
dispatch_text = read_text(os.path.join(ROOT, "inc", "ja_query.asp"))
if "JaIdempotencyKeyValid" not in dispatch_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_query.asp") + ": a malformed key must be refused 400 in JaHandleQuery")
upload_engine_text = read_text(os.path.join(ROOT, "inc", "ja_upload.asp"))
if "JaIdempotencyKeyPresent" not in upload_engine_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_upload.asp") + ": an upload carrying the header must be refused 400")
check(config_path, "Function JaConnectionDef", "JaConnectionDef config helper")
check(config_path, "ja_idempotency_keys", "example idempotency table")

# JaAssign takes its target ByRef, so passing a Dictionary item
# (dict("key")) through it assigns into a temporary copy and the write is
# lost (the read only auto-creates the key with Empty): a JaAssign into a
# Dictionary silently drops the value. Array-element writes (arr(i)) are
# fine -- an array variable IS the collection, so items(i) is a true
# reference -- but they are allowlisted explicitly below so a new one is a
# deliberate act. Writing into a Dictionary must use JaDictSet (or a direct
# Set d(k) = obj / d(k) = value), which assigns into the Dictionary itself.
JAASSIGN_ARRAY_ALLOWLIST = {
    ("inc/ja_json.asp", "JaAssign items(count), val"),
    # The manifest keyset builder (contract B.3.2) collects column
    # Dictionaries into a plain array the same deliberate way.
    ("inc/ja_db_engine.asp", "JaAssign items(count), col"),
}
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            code = re.sub(r'"(?:[^"]|"")*"', '""', line)
            code = code.split("'", 1)[0]
            match = re.search(r"\bJaAssign\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", code, re.I)
            if not match:
                continue
            if (rel, line.strip()) in JAASSIGN_ARRAY_ALLOWLIST:
                continue
            BAD.append(
                path + ":" + str(lineno) + ": JaAssign into " + match.group(1)
                + "(...) passes a snapshot, not a reference; assign into the "
                "Dictionary directly (JaDictSet), or allowlist an array-element write"
            )

http_path = os.path.join(ROOT, "inc", "ja_http.asp")
check(http_path, "Sub JaDictSet", "JaDictSet helper for Dictionary writes")
for fn in ("JaFingerprintStep",):
    fp_match = re.search(r"(?:Function|Sub) " + fn + r".*?End (?:Function|Sub)", engine_text, re.S)
    if not fp_match:
        BAD.append(engine_path + ": " + fn + " not found")
    else:
        fp_body = fp_match.group(0)
        for needle, why in (
            ('JaDictSet step, "params"', "the fingerprint must store the client parameters (ByRef Dictionary writes are lost)"),
            ('JaDictSet step, "expect"', "the fingerprint must store the expectation"),
            ("JaDictSet serverNames, serverName", "the fingerprint must store the bound server values"),
        ):
            if needle not in fp_body:
                BAD.append(engine_path + ": " + fn + ": " + why + ": " + needle)
# The canonical encoding must keep params, expect and server values visible:
# two steps differing only in those fields must produce different text. This
# is expressed statically: the scalar branches tag and length-prefix values,
# the string branch embeds the value, and the object branch recurses into
# every entry -- so a params/expect/server difference cannot collapse.
for needle, why in (
    ('outText = outText & "s:" & CStr(Len(text)) & ":" & text & ";"', "string values must be length-prefixed with their content (a params difference must change the text)"),
    ('outText = outText & "d:"', "numbers must be tagged (a params difference must change the text)"),
    ("JaCanonicalAppend entryVal, outText", "object entries must recurse into the canonical text"),
    ('step.Add "expect", Null', "an absent expect must still be encoded"),
):
    if needle not in engine_text:
        BAD.append(engine_path + ": canonical fingerprint: " + why + ": " + needle)
# created_at is written as "YYYY-MM-DD HH:MM:SS" local time (no reliable UTC
# clock in Classic ASP) -- never the log line's ISO "T" shape.
created_match = re.search(r"Function JaIdempotencyCreatedAt.*?End Function", engine_text, re.S)
if not created_match:
    BAD.append(engine_path + ": JaIdempotencyCreatedAt not found")
else:
    created_body = created_match.group(0)
    if "JaIsoNowUtc" in created_body or '"T"' in created_body:
        BAD.append(engine_path + ": JaIdempotencyCreatedAt must write \"YYYY-MM-DD HH:MM:SS\", not the ISO \"T\" shape")
    if '" "' not in created_body and "' '" not in created_body:
        BAD.append(engine_path + ": JaIdempotencyCreatedAt must separate date and time with a space")

# Batch writes (contract B.2.3): every BeginTrans must have a matching
# CommitTrans and RollbackTrans in the SAME function, and the batch engine
# must refuse pre-execution (auth/validation), roll back on a step failure,
# and never leave the transaction open. VBScript has no short-circuit, so the
# batch code must also keep the JaIsDict/member-call trap out of And/Or lines
# (checked above for the whole tree).
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        text = read_text(path)
        for match in re.finditer(r"(?:Function|Sub)\s+(\w+).*?End (?:Function|Sub)", text, re.S):
            body = match.group(0)
            if "BeginTrans" in body:
                if "CommitTrans" not in body:
                    BAD.append(path + ": " + match.group(1) + " calls BeginTrans without CommitTrans in the same function")
                if "RollbackTrans" not in body:
                    BAD.append(path + ": " + match.group(1) + " calls BeginTrans without RollbackTrans in the same function")

# The "(" pins the exact name (JaRunBatchReads must not shadow it) and the
# full signature is the claiming one from B.9.
batch_match = re.search(r"Function JaRunBatch\(config, batchValue, uploadsPresent, uploadsPaths, uploadsCount\).*?End Function", engine_text, re.S)
if not batch_match:
    BAD.append(engine_path + ": JaRunBatch not found")
else:
    batch_body = batch_match.group(0)
    for needle, why in (
        ("BeginTrans", "the batch transaction must begin with BeginTrans"),
        ("CommitTrans", "the batch transaction must commit with CommitTrans"),
        ("RollbackTrans", "the batch transaction must roll back with RollbackTrans"),
        ("JaAuthCheck", "the auth hook must run for every batch step in phase 1"),
        ("JaBindParamsBatch", "every batch step's parameters must validate before the transaction starts"),
        ("JaExecuteBatchStep", "steps must execute through the batch step executor"),
    ):
        if needle not in batch_body:
            BAD.append(engine_path + ": " + why + ": " + needle)
    if "JaProblemBodyWithStep" not in batch_body:
        BAD.append(engine_path + ": batch refusals must carry the failing step index (JaProblemBodyWithStep)")
    # An omitted "params" key arrives as Nothing and must pass through to the
    # binder (IsEmpty(Nothing) is False, so the old IsEmpty guard refused it).
    if "Not paramsObj Is Nothing" not in batch_body:
        BAD.append(engine_path + ": an omitted batch params key (Nothing) must be accepted like a single write")
    if "If Not IsEmpty(paramsObj)" in batch_body:
        BAD.append(engine_path + ": the IsEmpty(paramsObj) guard refuses an omitted params key (Nothing is not Empty)")
    # expect.affected is client-controlled: CLng everywhere (CInt overflows
    # above 32767, inside the open transaction).
    if "CLng(prepared(\"expect_" not in batch_body:
        BAD.append(engine_path + ": batch expect values must be read with CLng, not CInt")
    if "CInt(prepared(\"expect_" in batch_body:
        BAD.append(engine_path + ": CInt on a client-controlled expect value overflows above 32767")

step_match = re.search(r"Function JaExecuteBatchStep.*?End Function", engine_text, re.S)
if not step_match:
    BAD.append(engine_path + ": JaExecuteBatchStep not found")
else:
    step_body = step_match.group(0)
    for needle, why in (
        ("batch_failed", "failed expectations and missing insert ids must answer 409 batch_failed"),
        ("JaExecuteWrite", "batch steps must reuse the single-write executor (SCOPE_IDENTITY handling)"),
        ("expectAffected", "expect.affected must be checked inside the transaction"),
    ):
        if needle not in step_body:
            BAD.append(engine_path + ": " + why + ": " + needle)
    # $insertId indexes are client-controlled: CLng, never CInt.
    if "CInt(bindings(bk))" in step_body:
        BAD.append(engine_path + ": CInt on a client-controlled $insertId index overflows; use CLng")

check(engine_path, "Function JaSqlFirstKeyword", "first-keyword helper for the insert-id rule")

# Single writes report insertId only for INSERT/REPLACE (contract B.2.2):
# JaExecuteWrite gates the connection-scoped @@IDENTITY /
# last_insert_rowid() follow-up (and the insertId report itself) on the first
# SQL keyword, for single writes and batch steps alike. The gate must be
# visible as separate "insert" and "replace" keyword checks (VBScript And/Or
# do not short-circuit and the keyword helper is cheap, but the explicit
# If/ElseIf form keeps a stale id out of every path), and no batch-step code
# may keep its own drop-a-stale-id filter (the old resultBody.Remove guard).
write_match = re.search(r"Function JaExecuteWrite.*?End Function", engine_text, re.S)
if not write_match:
    BAD.append(engine_path + ": JaExecuteWrite not found")
else:
    write_body = write_match.group(0)
    for needle, why in (
        ("JaSqlFirstKeyword", "JaExecuteWrite must judge the statement keyword before reading any insert id (B.2.2)"),
        ('firstKeyword = "insert"', "JaExecuteWrite must set the insert gate from the insert keyword"),
        ('firstKeyword = "replace"', "JaExecuteWrite must set the insert gate from the replace keyword"),
        ("isInsert", "JaExecuteWrite must drive the insert-id gate from one isInsert boolean"),
        ("JaInsertIdSql", "JaExecuteWrite must keep the SQLite/@@IDENTITY follow-up for INSERT/REPLACE"),
        ("JaFindInsertId", "JaExecuteWrite must keep reading SCOPE_IDENTITY() for SQL Server inserts"),
    ):
        if needle not in write_body:
            BAD.append(engine_path + ": " + why + ": " + needle)
    if "Or firstKeyword" in write_body:
        BAD.append(engine_path + ": the insert-id gate must not use Or on the keyword checks (VBScript And/Or do not short-circuit; use separate If/ElseIf branches)")
    if 'resultBody.Remove "insertId"' in engine_text:
        BAD.append(engine_path + ": JaExecuteBatchStep must not keep its own stale-id filter (JaExecuteWrite owns the B.2.2 gate)")

# Consistent paging totals and the optional total (contract B.6): the v3
# paged read parses total ("true" default / "false", anything else 400;
# ignored without page like size), runs no COUNT under total=false (size + 1
# fetched, hasMore instead of total), and otherwise runs COUNT + page inside
# one BeginTrans ended on every path (the generic BeginTrans rule above
# already requires CommitTrans and RollbackTrans in JaExecutePaged).
# Snapshot isolation is requested only where the DBMS Name property names
# MySQL/MariaDB, PostgreSQL or SQLite -- never raised on SQL Server, never
# by substring-searching the connection string, never from paging.dialect.
paged_match = re.search(r"Function JaExecutePaged.*?End Function", engine_text, re.S)
if not paged_match:
    BAD.append(engine_path + ": JaExecutePaged not found")
else:
    paged_body = paged_match.group(0)
    for needle, why in (
        ("BeginTrans", "the COUNT and page query must run inside one transaction (BeginTrans)"),
        ("CommitTrans", "the paged-read transaction must commit (CommitTrans)"),
        ("RollbackTrans", "the paged-read transaction must roll back on failure (RollbackTrans)"),
        ("SELECT COUNT(*) FROM", "the default paged read must still count the filtered set"),
        ("hasMore", "total=false must answer page.hasMore"),
        ("JaDbmsNameIsSnapshotDb", "snapshot isolation must gate on the DBMS Name detection"),
        ("JA_ADACT_REPEATABLE_READ", "the snapshot databases must use the REPEATABLE READ level constant"),
        ("conn.IsolationLevel", "the isolation level must be set on the open connection"),
    ):
        if needle not in paged_body:
            BAD.append(engine_path + ": JaExecutePaged: " + why + ": " + needle)
    if "DBMS Name" not in paged_body:
        BAD.append(engine_path + ": JaExecutePaged snapshot detection must read conn.Properties(\"DBMS Name\")")
    # The IsolationLevelEnum value must be the real adXactRepeatableRead:
    # a small integer (such as the old 6) raises when assigned.
    const_match = re.search(r"Const JA_ADACT_REPEATABLE_READ = (\d+)", engine_text)
    if not const_match or const_match.group(1) != "65536":
        BAD.append(engine_path + ": JA_ADACT_REPEATABLE_READ must be 65536 (adXactRepeatableRead)")
    # Under On Error Resume Next the Err check must be the NEXT statement
    # after each error-prone call: a statement in between (the old code set
    # IsolationLevel, then called BeginTrans, then checked Err) lets the
    # first error poison the second check and fails every read while a
    # transaction is actually open. The level-set gets its own immediate
    # check (clear and continue at the default level); only BeginTrans
    # failure fails the read.
    paged_lines = [line.split("'", 1)[0].strip() for line in paged_body.splitlines()]
    for i, line in enumerate(paged_lines):
        if "conn.IsolationLevel =" in line:
            following = [l for l in paged_lines[i + 1:] if l][:2]
            if not following or "Err.Number" not in following[0]:
                BAD.append(engine_path + ": JaExecutePaged must check Err immediately after setting IsolationLevel (nothing may sit between the call and its check)")
            if "Err.Clear" not in line and following and "Err.Clear" not in following[0]:
                BAD.append(engine_path + ": JaExecutePaged must clear a failed IsolationLevel assignment and continue at the default level")
        if "conn.BeginTrans" in line:
            following = [l for l in paged_lines[i + 1:] if l][:2]
            if not following or "Err.Number" not in following[0]:
                BAD.append(engine_path + ": JaExecutePaged must check Err immediately after BeginTrans")
    # total=false fetches one extra row (fetchSize = pageSize + 1) and the
    # COUNT template runs only under wantTotal.
    if "fetchSize = pageSize + 1" not in paged_body:
        BAD.append(engine_path + ": JaExecutePaged must fetch size + 1 rows under total=false")
    if paged_body.count("If wantTotal Then") < 2:
        BAD.append(engine_path + ": JaExecutePaged must gate the COUNT and the total field on wantTotal")
    # The hasMore trim reads counts with CLng (rowCount is an array bound).
    if "CLng(rowCount) > CLng(pageSize)" not in paged_body:
        BAD.append(engine_path + ": JaExecutePaged must compare fetched counts with CLng, not CInt")
    if "CInt(total)" in paged_body or "CInt(pageSize)" in paged_body:
        BAD.append(engine_path + ": JaExecutePaged must read counts with CLng, never CInt")
    # offset_fetch never throws the author's ORDER BY away (error 1033
    # fix): with a top-level ORDER BY the page query is the original
    # statement with OFFSET/FETCH appended, the COUNT's copy is stripped,
    # and only the no-ORDER-BY path wraps with ORDER BY (SELECT NULL).
    for needle, why in (
        ("JaTopLevelOrderByPos", "the offset_fetch page query must keep a top-level ORDER BY (JaTopLevelOrderByPos)"),
        ('" OFFSET ? ROWS FETCH NEXT ? ROWS ONLY"', "the offset_fetch page query with an ORDER BY must append OFFSET/FETCH to the original statement"),
    ):
        if needle not in paged_body:
            BAD.append(engine_path + ": JaExecutePaged: " + why + ": " + needle)
    if paged_body.count("AS ja_count") != 1:
        BAD.append(engine_path + ": JaExecutePaged must build exactly one COUNT wrap (the stripped copy)")
    if '''InStr(1, CStr(sqlText), " ORDER BY ", vbTextCompare)''' in engine_text:
        BAD.append(engine_path + ": the first-match ORDER BY substring search must not come back (it cuts inside subqueries and misses newline/tab separators)")

snapshot_match = re.search(r"Function JaDbmsNameIsSnapshotDb.*?End Function", engine_text, re.S)
if not snapshot_match:
    BAD.append(engine_path + ": JaDbmsNameIsSnapshotDb not found")
else:
    snapshot_body = snapshot_match.group(0)
    for needle in ("mysql", "maria", "postgres", "sqlite"):
        if needle not in snapshot_body:
            BAD.append(engine_path + ": JaDbmsNameIsSnapshotDb must name " + needle + " as a snapshot database")
    if "ConnectionString" in snapshot_body:
        BAD.append(engine_path + ": JaDbmsNameIsSnapshotDb must not substring-search the connection string")
    if "offset_fetch" in snapshot_body:
        BAD.append(engine_path + ": paging.dialect must not be used for snapshot detection")

# Since the body read (B.2.5) the GET wrapper JaRunRead delegates to
# JaRunReadCore, which carries the method the read arrived over and the
# deferred shape error; the paging/total guards below pin the core body.
runread_match = re.search(r"Function JaRunReadCore\(config, name, paramsObj, filterObj, pageText, sizeText, totalText, httpMethod, shapeError, hasAfter, afterText\).*?End Function", engine_text, re.S)
if not runread_match:
    BAD.append(engine_path + ": JaRunReadCore must take the total field (totalText), the HTTP method, the deferred shape error and the keyset after-presence")
else:
    wrapper_match = re.search(r"Function JaRunRead\(config, name, paramsObj, filterObj, pageText, sizeText, totalText, hasAfter, afterText\).*?End Function", engine_text, re.S)
    if not wrapper_match or '"GET"' not in wrapper_match.group(0):
        BAD.append(engine_path + ": JaRunRead (GET) must delegate to JaRunReadCore with method GET")
    runread_body = runread_match.group(0)
    for needle, why in (
        ('JaAuthCheck(config, httpMethod, "read", name)', "the read core must authorize with the arriving HTTP method (POST for a body read, B.2.5)"),
        ('If shapeError <> "" Then', "a body read's deferred shape refusal must land right after the auth decision"),
    ):
        if needle not in runread_body:
            BAD.append(engine_path + ": JaRunReadCore: " + why + ": " + needle)
    # The deferred shape refusal must sit between the auth decision and the
    # binding work (JaBindParams), exactly like the GET read's order.
    if "shapeError" in runread_body and "JaBindParams" in runread_body:
        if runread_body.index("shapeError") > runread_body.index("JaBindParams"):
            BAD.append(engine_path + ": the deferred shape refusal must precede parameter binding in JaRunReadCore")
    for needle, why in (
        ('total must be true or false', "a bogus total with page present must be refused 400"),
        ("wantTotal = False", "total=false must clear wantTotal"),
        ("JaExecutePaged(conn, sql, filterRes(\"fragment\"), bindRes(\"bindings\"), filterRes(\"values\"), pageApplied, sizeApplied, wantTotal, config, JaEffectiveTimeout(config, queryDef))", "JaRunRead must pass wantTotal and the query time limit to the paged executor"),
    ):
        if needle not in runread_body:
            BAD.append(engine_path + ": JaRunRead: " + why + ": " + needle)
    # total is validated only inside the paging block (ignored without page,
    # like size): the refusal must not sit at function top level.
    if runread_body.index("total must be true or false") < runread_body.index("If wantsPaging Then"):
        BAD.append(engine_path + ": the total refusal must live inside the paging block (ignored without page)")

dispatch_path = os.path.join(ROOT, "inc", "ja_query.asp")
dispatch_text = read_text(dispatch_path)
if 'CStr(Request.QueryString("total"))' not in dispatch_text:
    BAD.append(dispatch_path + ": the v3 dispatcher must pass the total query-string field to JaRunRead")

# The v3 configuration check (contract Part B, "configuration check"): the
# routine exists, reuses the request path's placeholder/column/table helpers,
# runs once per application start from the v3 dispatcher (Application flag,
# JaLog per problem, no diagnostic page), never short-circuits through
# And/Or, never passes a Dictionary item as a ByRef target, and keeps each
# Err check directly after its call.
for fn in ("JaCheckConfig", "JaCheckConfigOnce", "JaParamNameReserved"):
    if ("Function " + fn) not in engine_text and ("Sub " + fn) not in engine_text:
        BAD.append(engine_path + ": " + fn + " not found (the v3 configuration check)")
check_match = re.search(r"Function JaCheckConfig\(config\).*?End Function", engine_text, re.S)
if not check_match:
    BAD.append(engine_path + ": JaCheckConfig not found")
else:
    check_body = check_match.group(0)
    for needle, why in (
        ("JaSqlPlaceholders", "the check must reuse the request path's placeholder scanner (JaSqlPlaceholders, :: casts ignored)"),
        ("JaColumnNameValid", "the check must reuse the engine's filter column identifier (JaColumnNameValid)"),
        ("JaIdempotencyTableValid", "the check must reuse the idempotency table identifier rule"),
        ("JaParamNameReserved", "the check must report collisions with the engine-generated ja_* names"),
        ("JaCountSubstring", "the check must count {filters} markers with JaCountSubstring"),
        ('JaDictGet(queryDef, "kind"', "the check must validate kind"),
        ('JaNameInList', "the check must reuse the declaration membership helper"),
        ("CLng(", "problem counts must be read with CLng, never CInt"),
    ):
        if needle not in check_body:
            BAD.append(engine_path + ": JaCheckConfig: " + why + ": " + needle)
    if "CInt(" in check_body:
        BAD.append(engine_path + ": JaCheckConfig must not read counts with CInt; use CLng")
    if "JaAssign " in check_body and "JaAssign problems" not in check_body:
        # JaAssign into a Dictionary item passes a snapshot, not a reference.
        for line in check_body.splitlines():
            if re.search(r"JaAssign\s+\w+\s*\(", re.sub(r'"(?:[^"]|"")*"', '""', line)):
                BAD.append(engine_path + ": JaCheckConfig must not JaAssign into a Dictionary item; use JaDictSet: " + line.strip())
once_match = re.search(r"Sub JaCheckConfigOnce\(config\).*?End Sub", engine_text, re.S)
if not once_match:
    BAD.append(engine_path + ": JaCheckConfigOnce not found")
else:
    once_body = once_match.group(0)
    for needle, why in (
        ('Application("ja_config_checked")', "the check must run once per application start under an Application-scoped flag"),
        ("Application.Lock", "the flag read/set must hold Application.Lock so racing first requests do not duplicate the log"),
        ("JaLog config,", "each problem must be written with JaLog"),
        ("configuration problem", "problems must be logged as v3 configuration problems"),
        ("JaCheckConfig(config)", "the once-wrapper must run JaCheckConfig"),
        ("Fast path:", "the flag must be read without the lock first (later requests must not take Application.Lock every time)"),
    ):
        if needle not in once_body:
            BAD.append(engine_path + ": JaCheckConfigOnce: " + why + ": " + needle)
    # The unlocked fast path must read the flag before Application.Lock
    # appears, and return at once when it is already set.
    lock_at = once_body.find("Application.Lock")
    read_at = once_body.find('flagValue = Application("ja_config_checked")')
    if read_at < 0 or lock_at < 0 or read_at > lock_at:
        BAD.append(engine_path + ": JaCheckConfigOnce must read the flag without the lock before taking Application.Lock")
    if "If flagValue = True Then Exit Sub" not in once_body:
        BAD.append(engine_path + ": JaCheckConfigOnce must return at once when the flag is already set (no lock on later requests)")
    # Each error-prone Application call keeps its Err check directly after
    # it (nothing may sit between the call and its check).
    once_lines = [line.split("'", 1)[0].strip() for line in once_body.splitlines()]
    for i, line in enumerate(once_lines):
        if "Application.Lock" in line or 'Application("ja_config_checked")' in line or "Application.Unlock" in line:
            following = [l for l in once_lines[i + 1:] if l][:2]
            # The established paged-read pattern counts a one-line
            # "If Err.Number <> 0 Then Err.Clear" directly below the call.
            if not following or ("Err.Number" not in following[0] and not (len(following) > 1 and "Err.Number" in following[1])):
                BAD.append(engine_path + ": JaCheckConfigOnce must check Err immediately after: " + line)
    # The check itself likewise: Set problems = JaCheckConfig(config) is
    # followed immediately by capturing Err.Number/Err.Description.
    for i, line in enumerate(once_lines):
        if "Set problems = JaCheckConfig(config)" in line:
            following = [l for l in once_lines[i + 1:] if l][:2]
            if not following or "Err.Number" not in following[0]:
                BAD.append(engine_path + ": JaCheckConfigOnce must capture Err immediately after JaCheckConfig")
reserved_match = re.search(r"Function JaParamNameReserved\(nameValue\).*?End Function", engine_text, re.S)
if not reserved_match:
    BAD.append(engine_path + ": JaParamNameReserved not found")
else:
    reserved_body = reserved_match.group(0)
    for needle in ("ja_limit", "ja_offset", "ja_f", "ja_a"):
        if needle not in reserved_body:
            BAD.append(engine_path + ": JaParamNameReserved must name the " + needle + " family")

if "JaCheckConfigOnce config" not in dispatch_text:
    BAD.append(dispatch_path + ": JaHandleQuery must run the configuration check once (JaCheckConfigOnce config)")
# No diagnostic page: the check logs through JaLog only.
if 'Response.Write' in (check_match.group(0) if check_match else ""):
    BAD.append(engine_path + ": the configuration check must not write a diagnostic page (JaLog only)")

# ---------------------------------------------------------------------
# First real IIS run (2026-12-12, Windows 11 + IIS Express + SQLite
# through MSDASQL): bug classes only a live ADO/IIS stack exposes. Each
# guard below pins one of them so it cannot silently return.
# ---------------------------------------------------------------------

# (1) Dictionary reads auto-create missing keys: reading a missing key
# creates it with Empty, so a key must never be read purely as a probe.
# The loader and the configuration check Exists-guard every optional
# read; the guards below pin those reads directly.

# (2) Through MSDASQL a long field's Value can be read only ONCE per
# row; a second read raises the multi-step OLE DB error (-2147217887).
# JaLookupIdempotency tested IsNull(field) and then re-read
# CStr(field), so every idempotency replay/mismatch resolution 500-ed.
# Each field must be read exactly once (into a local).
lookup_match = re.search(r"Function JaLookupIdempotency\(conn, tableValue, keyValue\).*?End Function", engine_text, re.S)
if not lookup_match:
    BAD.append(engine_path + ": JaLookupIdempotency not found")
else:
    lookup_body = lookup_match.group(0)
    for idx in (0, 1):
        reads = len(re.findall(r"rs\.Fields\(" + str(idx) + r"\)\.Value", lookup_body))
        if reads != 1:
            BAD.append(engine_path + ": JaLookupIdempotency must read rs.Fields(" + str(idx) + ").Value exactly once (MSDASQL long fields raise on a second read; got " + str(reads) + ")")
    if "JaAssign fpVal, rs.Fields(0).Value" not in lookup_body:
        BAD.append(engine_path + ": JaLookupIdempotency must capture the fingerprint field once with JaAssign")

# (3) The internal "__replayed" transport flag must never reach the
# wire: JaSendReplay strips it before stringifying the stored body.
if 'Remove "__replayed"' not in http_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": JaSendReplay must strip the internal __replayed flag before sending the stored body")

# (4) Response headers: setting Response.Charset alongside a
# charset-bearing ContentType makes IIS append a second
# "; Charset=utf-8"; setting Cache-Control through AddHeader makes IIS
# append ",private". The send subs must use the CacheControl property,
# and nothing may set Response.Charset.
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        # Code only (comments cut): the comments explaining these guards
        # name the banned calls themselves and must not trip them.
        code_only = "\n".join(
            re.sub(r'"(?:[^"]|"")*"', '""', line).split("'", 1)[0]
            for line in read_text(path).splitlines()
        )
        text = read_text(path)
        if "Response.Charset" in code_only:
            BAD.append(path + ": Response.Charset must not be set (IIS appends a duplicate charset when ContentType already carries one)")
        # The header-name literal is blanked in code_only, so look for the
        # call in comment-free lines of the raw text instead.
        for raw_line in text.splitlines():
            code_line = raw_line.split("'", 1)[0]
            if 'AddHeader "Cache-Control"' in code_line:
                BAD.append(path + ": Cache-Control must use the Response.CacheControl property (IIS appends ',private' to an AddHeader value)")
                break
for fn in ("JaSendJson", "JaSendProblem", "JaSendReplay"):
    send_match = re.search(r"Sub " + fn + r"\(.*?\).*?End Sub", http_text, re.S)
    if not send_match:
        BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": " + fn + " not found")
    elif 'Response.CacheControl = "no-store"' not in send_match.group(0):
        BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": " + fn + " must send Cache-Control through the Response.CacheControl property")

# (5) The auth hook receives the request headers. JaRequestHeaders
# copied only seven fixed headers, so any custom header a site hook
# keys on (CSRF tokens, the conformance selector) never arrived and
# every such decision silently read as absent. All HTTP_* server
# variables must be enumerated.
headers_match = re.search(r"Function JaRequestHeaders\(\).*?End Function", http_text, re.S)
if not headers_match:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": JaRequestHeaders not found")
else:
    headers_body = headers_match.group(0)
    for needle, why in (
        ("For Each key In Request.ServerVariables", "all HTTP_* headers must be enumerated into the hook context"),
        ("JaHeaderNameFromServerVar", "server-variable names must map back to header names (HTTP_X_FOO -> X-Foo)"),
    ):
        if needle not in headers_body:
            BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": JaRequestHeaders: " + why + ": " + needle)
if "Function JaHeaderNameFromServerVar" not in http_text:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": JaHeaderNameFromServerVar not found")

# (6) VBScript RegExp has no POSIX classes: the multipart boundary
# pattern [^;[:space:]] never matched a real boundary, so every upload
# was refused before parsing. No [:class:] pattern may appear anywhere.
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            code = re.sub(r'"(?:[^"]|"")*"', '""', line).split("'", 1)[0]
            if re.search(r"\[:[a-z]+:\]", code):
                BAD.append(path + ":" + str(lineno) + ": POSIX character class in a VBScript RegExp pattern (unsupported; the pattern never matches as intended)")

# (8) VBScript has no GoTo to a label and no line labels (a compile error
# that fails the whole page, every include of the file included): the only
# GoTo forms are "On Error GoTo 0" and "On Error Resume Next". A line that
# is only an identifier followed by a colon is a label. Exit Do / Exit For
# must sit inside a matching loop. All three guards run per file with a
# small loop-depth scan over the code-only lines (strings blanked, comments
# cut, so a colon or keyword inside a literal or a comment never trips it).
for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        path = os.path.join(base, name)
        do_depth = 0
        for_depth = 0
        for lineno, line in enumerate(read_text(path).splitlines(), 1):
            code = re.sub(r'"(?:[^"]|"")*"', '""', line).split("'", 1)[0]
            stripped = code.strip()
            if not stripped:
                continue
            for m in re.finditer(r"\bGoTo\b", code, re.I):
                tail = code[m.end():].strip()
                if not re.match(r"0\b", tail):
                    BAD.append(path + ":" + str(lineno) + ": GoTo to a label does not exist in VBScript (only On Error GoTo 0 / On Error Resume Next): " + stripped)
            if re.match(r"^[A-Za-z_][A-Za-z0-9_]*\s*:\s*$", stripped):
                BAD.append(path + ":" + str(lineno) + ": a line that is only an identifier and a colon is a label (VBScript has no line labels): " + stripped)
            for token in re.finditer(r"\b(Do|Loop|For|Next|Exit\s+Do|Exit\s+For)\b", code, re.I):
                word = re.sub(r"\s+", " ", token.group(1)).lower()
                if word == "do":
                    do_depth += 1
                elif word == "loop":
                    if do_depth > 0:
                        do_depth -= 1
                elif word == "for":
                    for_depth += 1
                elif word == "next":
                    if for_depth > 0:
                        for_depth -= 1
                elif word == "exit do":
                    if do_depth == 0:
                        BAD.append(path + ":" + str(lineno) + ": Exit Do outside a Do loop (a compile error): " + stripped)
                elif word == "exit for":
                    if for_depth == 0:
                        BAD.append(path + ":" + str(lineno) + ": Exit For outside a For loop (a compile error): " + stripped)
        if do_depth != 0 or for_depth != 0:
            BAD.append(path + ": unbalanced Do/Loop or For/Next depth at end of file (do=" + str(do_depth) + ", for=" + str(for_depth) + ")")

# (9) Shared v3 upload conformance (contract B.9): the generated ASP
# conformance config carries the fixture's upload policy (folders, types,
# size and dimension limits) from conformance/fixture.json -- the generator
# used to emit only one hard-coded document folder, so the IIS run could
# not exercise the upload cases -- and the v3 upload handler refuses an
# unknown upload type with 415 unsupported_type, the same mapping as a
# disallowed extension or MIME type.
generator_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "conformance", "generate-asp-config.mjs")
generator_text = read_text(generator_path)
for needle, why in (
    ("fixture.uploads", "the generated config must carry the fixture's upload policy (uploads)"),
    ("default_type", "the generated config must emit uploads.default_type"),
):
    if needle not in generator_text:
        BAD.append(generator_path + ": " + why + ": " + needle)
upload_engine_path_gen = os.path.join(ROOT, "inc", "ja_upload.asp")
upload_text2 = read_text(upload_engine_path_gen)
type_match = re.search(r"Dim typeName, typesDict, typeDef.*?Set typeDef = typesDict\(typeName\)", upload_text2, re.S)
if not type_match:
    BAD.append(upload_engine_path_gen + ": type resolution not found in JaHandleUpload")
else:
    type_body = type_match.group(0)
    if 'JaResult config, result, 415, "unsupported_type"' not in type_body:
        BAD.append(upload_engine_path_gen + ": an unknown upload type must be refused 415 unsupported_type (contract B.9)")
    if '"bad_request"' in type_body:
        BAD.append(upload_engine_path_gen + ": an unknown upload type must not be refused 400 bad_request (the .NET mapping this guards against)")

# (7) The 415 title is fixed per problem code (contract B.7): the write
# refusal and the upload refusals all say "Unsupported type". A third title
# ("Unsupported media type") or the old upload title on the write path
# drifted from the contract.
if '"Unsupported media type"' in dispatch_text:
    BAD.append(dispatch_path + ": the 415 write title must be \"Unsupported type\" (the fixed B.7 title for unsupported_type)")
if '"Unsupported upload type"' in dispatch_text:
    BAD.append(dispatch_path + ": the 415 write title must be \"Unsupported type\" (the fixed B.7 title for unsupported_type)")
upload_engine_path = os.path.join(ROOT, "inc", "ja_upload.asp")
if os.path.exists(upload_engine_path):
    upload_text = read_text(upload_engine_path)
    if '"Unsupported upload type"' in upload_text:
        BAD.append(upload_engine_path + ": the 415 upload title must be \"Unsupported type\" (the fixed B.7 title for unsupported_type)")
    if '"Unsupported media type"' in upload_text:
        BAD.append(upload_engine_path + ": the 415 upload title must be \"Unsupported type\" (the fixed B.7 title for unsupported_type)")

# Body reads and batch reads (contract B.2.5/B.2.6): the dispatcher
# classifies a read/read shapes before the idempotency-key gate (reads
# ignore the header), refuses mixed shapes and uploads beside a read, and
# the body runner types page/size as JSON integers and total as a JSON
# boolean (never the GET strings) before converting to the GET texts. The
# batch runner validates the envelope (array, 1 to 20, object entries) and
# runs each entry through JaRunBodyRead with no transaction across
# entries. Covers on IIS: conformance cases 98-109 (the batch-read middle
# failure among them) via conformance/README.md's HTTP runner.
bodyread_match = re.search(r"Function JaRunBodyRead\(config, readObj\).*?End Function", engine_text, re.S)
if not bodyread_match:
    BAD.append(engine_path + ": JaRunBodyRead not found (contract B.2.5)")
else:
    bodyread_body = bodyread_match.group(0)
    for needle, why in (
        ('JaRunReadCore(config, nameValue, paramsObj, filterObj, pageText, sizeText, totalText, "POST", shapeError, hasAfter, afterText)', "a body read must run through the shared read core with method POST"),
        ("JaIsJsonInteger", "body-read page/size must be JSON integer tokens, never the GET strings"),
        ('"page must be an integer"', "a non-integer body-read page must be refused 400"),
        ('"total must be a JSON boolean"', "a body-read total must be a JSON boolean, never the GET string"),
        ("VarType(v) <> vbString", "a body-read name must be a JSON string"),
        ("unknown read field", "unknown fields inside a read entry must be refused 400"),
    ):
        if needle not in bodyread_body:
            BAD.append(engine_path + ": JaRunBodyRead: " + why + ": " + needle)
    # The file must classify read shapes before the key gate; JaIdempotencyKeyPresent
    # must not appear before the read dispatch in JaHandleQuery.
batchreads_match = re.search(r"Function JaRunBatchReads\(config, readsValue\).*?End Function", engine_text, re.S)
if not batchreads_match:
    BAD.append(engine_path + ": JaRunBatchReads not found (contract B.2.6)")
else:
    batchreads_body = batchreads_match.group(0)
    for needle, why in (
        ('"reads must hold 1 to 20 entries"', "a batch read must hold 1 to 20 entries (fixed contract bound)"),
        ("each reads entry must be a JSON object", "a non-object batch-read entry is a whole-request 400"),
        ("JaRunBodyRead(config, entry)", "each entry must run through the single body-read runner"),
        ('one.Add "status"', "each entry result must carry its own status"),
        ('JaDictSet one, "body"', "each entry result must carry its body (written with JaDictSet, never JaAssign)"),
    ):
        if needle not in batchreads_body:
            BAD.append(engine_path + ": JaRunBatchReads: " + why + ": " + needle)
    if "BeginTrans" in batchreads_body:
        BAD.append(engine_path + ": JaRunBatchReads must not open a transaction (no transaction across entries, B.2.6)")
    # Entry counts and indexes are client-controlled: CLng, never CInt
    # (the per-entry status is a small problem status, read with CInt as before).
    if "CLng(count)" not in batchreads_body and "count > 20" not in batchreads_body:
        BAD.append(engine_path + ": JaRunBatchReads must bound the entry count")
dispatch_body_match = re.search(r"Function JaHandleQuery\(config, method\).*?End Function", dispatch_text, re.S)
if not dispatch_body_match:
    BAD.append(dispatch_path + ": JaHandleQuery not found")
else:
    dispatch_body = dispatch_body_match.group(0)
    for needle, why in (
        ('payload.Exists("read")', "the dispatcher must classify a read body shape"),
        ('payload.Exists("reads")', "the dispatcher must classify a reads body shape"),
        ('JaRunBodyRead(config, payload("read"))', "a read body must dispatch to JaRunBodyRead"),
        ('JaRunBatchReads(config, payload("reads"))', "a reads body must dispatch to JaRunBatchReads"),
        ("a body must carry exactly one of read, reads, batch, or name", "mixed body shapes must be refused 400"),
        ("uploads applies to writes only", "uploads beside a read body must be refused 400"),
    ):
        if needle not in dispatch_body:
            BAD.append(dispatch_path + ": JaHandleQuery: " + why + ": " + needle)
    # Classification precedes the key gate: the first JaIdempotencyKeyPresent
    # in the dispatcher must sit after the read-shape dispatch.
    key_at = dispatch_body.find("JaIdempotencyKeyPresent")
    read_at = dispatch_body.find('JaRunBodyRead(config, payload("read"))')
    if key_at < 0 or read_at < 0 or read_at > key_at:
        BAD.append(dispatch_path + ": read shapes must dispatch before the Idempotency-Key gate (reads ignore the header entirely)")

# Upload tracking and claiming (contract B.9): the claim UPDATE runs inside
# the write/batch transaction (verified by affected count), the upload
# records its row before answering 201, and the sweep resolves every path
# inside the configured folders before deleting. Each guard pins one rule
# so it cannot silently return.
for fn in ("JaRunWrite", "JaRunBatch"):
    # The "(" pins the exact name: JaRunBatchReads (B.2.6) must not shadow
    # JaRunBatch here.
    match = re.search(r"(?:Function|Sub) " + fn + r"\s*\(.*?End (?:Function|Sub)", engine_text, re.S)
    if not match:
        BAD.append(engine_path + ": " + fn + " not found")
    else:
        body = match.group(0)
        for needle, why in (
            ("JaClaimUploads", "the claim must run inside the write/batch transaction"),
            ("upload_unclaimed", "an unknown or already-claimed path must answer 409 upload_unclaimed"),
            ("Upload not claimable", "the 409 title must be the fixed B.7 title"),
            ("JaUploadsTable", "the tracking table must be resolved for the write's connection before anything runs"),
            ("JaFingerprintAddUploads", "the fingerprint must cover uploads (replays never claim twice)"),
        ):
            if needle not in body:
                BAD.append(engine_path + ": " + fn + ": " + why + ": " + needle)
        if fn == "JaRunWrite":
            begin_at = body.find("BeginTrans")
            claim_at = body.find("JaClaimUploads(", begin_at + 1) if begin_at >= 0 else -1
            commit_at = body.find("CommitTrans", begin_at + 1) if begin_at >= 0 else -1
            if begin_at < 0 or claim_at < begin_at or (commit_at >= 0 and claim_at > commit_at and "RollbackTrans" not in body[:claim_at]):
                BAD.append(engine_path + ": JaRunWrite must claim inside its transaction (after BeginTrans, before commit)")
        # The dispatcher validates the single-write body fields (including
        # the claiming field) before JaRunWrite runs; pin that here so a
        # write that silently drops "uploads" upstream cannot return.
        if fn == "JaRunWrite" and "JaSingleUnexpectedField" not in dispatch_text:
            BAD.append(dispatch_path + ": JaHandleQuery must validate single-write body fields (JaSingleUnexpectedField)")
for needle, why in (
    ("Function JaParseUploadsClaim", "the uploads claim shape validation (1-50 non-empty strings, duplicates collapsed)"),
    ("Function JaClaimUploads", "the verified claim UPDATE inside the caller's transaction"),
    ("Function JaUploadTrackingConfigured", "the tracking configuration read (uploads dictionary)"),
    ("Sub JaFingerprintAddUploads", "the fingerprint uploads element (JaDictSet)"),
    ("Function JaSingleUnexpectedField", "the single-write unexpected-field guard (accepts uploads)"),
):
    if needle not in engine_text:
        BAD.append(engine_path + ": missing " + why + ": " + needle)
# The claim must verify by affected count with CLng, never by trusting the
# driver, and must never create the tracking table.
claim_match = re.search(r"Function JaClaimUploads.*?End Function", engine_text, re.S)
if not claim_match:
    BAD.append(engine_path + ": JaClaimUploads not found")
else:
    claim_body = claim_match.group(0)
    if "CLng(affected)" not in claim_body:
        BAD.append(engine_path + ": JaClaimUploads must compare affected counts with CLng")
    if "CInt(" in claim_body:
        BAD.append(engine_path + ": JaClaimUploads must not read counts with CInt; use CLng")
    if "claimed = 0" not in claim_body:
        BAD.append(engine_path + ": JaClaimUploads must only claim still-unclaimed rows (claimed = 0)")
if re.search(r"(?:Execute|CommandText)\s*=\s*\"CREATE TABLE", engine_text):
    BAD.append(engine_path + ": the adapter must never create the tracking table")
# JaRunBatch must claim inside its phase-2 transaction (after BeginTrans).
batch_match2 = re.search(r"Function JaRunBatch\(config, batchValue, uploadsPresent, uploadsPaths, uploadsCount\).*?End Function", engine_text, re.S)
if not batch_match2:
    BAD.append(engine_path + ": JaRunBatch must take the claiming arguments (uploadsPresent, uploadsPaths, uploadsCount)")
else:
    bbody = batch_match2.group(0)
    begin_at = bbody.find("BeginTrans")
    claim_at = bbody.find("JaClaimUploads(", begin_at + 1) if begin_at >= 0 else -1
    if begin_at < 0 or claim_at < begin_at:
        BAD.append(engine_path + ": JaRunBatch must claim inside its transaction (after BeginTrans)")
    if "JaUploadsTableForKey" not in bbody:
        BAD.append(engine_path + ": JaRunBatch must resolve the tracking table for its shared connection key")
# The dispatcher parses uploads before auth and refuses a bad shape 400.
if "JaParseUploadsClaim" not in dispatch_text:
    BAD.append(dispatch_path + ": the v3 dispatcher must parse the uploads claim (JaParseUploadsClaim)")
if "uploads must hold 1 to 50" not in dispatch_text:
    BAD.append(dispatch_path + ": a malformed uploads claim must be refused 400 in JaHandleQuery")
if "JaRunWrite(config," not in dispatch_text or "uploadsPresent" not in dispatch_text:
    BAD.append(dispatch_path + ": JaHandleQuery must pass the parsed uploads claim to the write/batch runners")

# The v3 upload records before answering and the sweep stays inside the
# folders (JaResolveUploadPath), gated by Application state, failing
# open (a sweep failure never fails the upload).
for needle, why in (
    ("JaRecordUpload", "the tracked upload must insert its row before answering 201"),
    ("JaDeleteStoredUpload", "a failed recording must delete the file just stored"),
    ("JaSweepUploads", "the sweep must run opportunistically on v3 uploads"),
    ("JaResolveUploadPath", "sweep deletions must resolve inside the configured folders first"),
    ("ja_uploads_last_sweep", "the sweep interval gate must live in Application state"),
    ('body.Add "path"', "the tracked upload response must carry the path field"),
):
    if needle not in upload_text2:
        BAD.append(upload_engine_path_gen + ": missing " + why + ": " + needle)
if "JaUploadTrackingConfigured" not in upload_text2:
    BAD.append(upload_engine_path_gen + ": recording and sweeping must gate on tracking being configured")
resolve_match = re.search(r"Function JaResolveUploadPath.*?End Function", upload_text2, re.S)
if not resolve_match:
    BAD.append(upload_engine_path_gen + ": JaResolveUploadPath not found")
else:
    resolve_body = resolve_match.group(0)
    for needle, why in (
        ("GetAbsolutePathName", "the resolved path must be normalized absolute before comparing parents"),
        ("GetParentFolderName", "the resolved parent must be compared against the folder directory"),
        ('InStr(1, fileName, "/", vbBinaryCompare)', "a separator in the file name must refuse the path"),
        ('InStr(1, fileName, "\\", vbBinaryCompare)', "a backslash in the file name must refuse the path"),
    ):
        if needle not in resolve_body:
            BAD.append(upload_engine_path_gen + ": JaResolveUploadPath: " + why + ": " + needle)

# The configuration check reports the tracking table/connection/ttl problems
# through the shared helpers.
if not check_match:
    BAD.append(engine_path + ": JaCheckConfig not found (tracking guard)")
else:
    check_body2 = check_match.group(0)
    for needle, why in (
        ("JaUploadTrackingConfigured", "the check must read tracking through the shared helper"),
        ("JaIdempotencyTableValid", "the check must reuse the identifier rule for the tracking table"),
        ("JaUploadTrackingConnectionString", "the check must verify the tracking connection exists"),
        ("the configured uploads tracking ttl_hours must be a positive number", "the check must report a bad ttl"),
    ):
        if needle not in check_body2:
            BAD.append(engine_path + ": JaCheckConfig: " + why + ": " + needle)

# The example documents the tracking entries.
check(config_path, "tracking_connection", "example tracking connection entry")
check(config_path, "ja_uploads", "example tracking table")

# The ASP conformance generator emits the fixture's tracking block.
for needle, why in (
    ("tracking_connection", "the generated config must carry the tracking connection"),
    ("tracking_table", "the generated config must carry the tracking table"),
):
    if needle not in generator_text:
        BAD.append(generator_path + ": " + why + ": " + needle)

# Portability across every adapter (contract B.9): the tracking statements
# must stay portable — no LIMIT anywhere in a tracking SELECT (a syntax
# error on SQL Server and Oracle, where the sweep would fail and delete
# nothing; the 100-row bound is applied in client code), and `claimed` is
# compared and written only with the integer literals 0 and 1 (TRUE/FALSE
# fail against an integer or BIT column on PostgreSQL and SQL Server, and
# 0/1 fail against a PostgreSQL BOOLEAN column). Paging LIMITs elsewhere in
# the engines are dialect-gated and out of scope here.
REPO_ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
tracking_sources = (
    os.path.join(REPO_ROOT, "src", "adapters", "php", "src", "upload_handler.php"),
    os.path.join(REPO_ROOT, "src", "adapters", "php", "src", "query.php"),
    os.path.join(REPO_ROOT, "src", "adapters", "cs", "JsonAdapter", "UploadHandler.cs"),
    os.path.join(REPO_ROOT, "src", "adapters", "cs", "JsonAdapter", "QueryEngine.cs"),
    os.path.join(REPO_ROOT, "src", "adapters", "jsp", "src", "main", "java", "com", "jsonadapter", "UploadHandler.java"),
    os.path.join(REPO_ROOT, "src", "adapters", "jsp", "src", "main", "java", "com", "jsonadapter", "UploadTracking.java"),
    os.path.join(REPO_ROOT, "src", "adapters", "asp", "inc", "ja_upload.asp"),
    os.path.join(REPO_ROOT, "src", "adapters", "asp", "inc", "ja_db_engine.asp"),
)
for tracking_path in tracking_sources:
    tracking_text = read_text(tracking_path)
    if re.search(r"claimed\s*=\s*(?:TRUE|FALSE)", tracking_text, re.I):
        BAD.append(tracking_path + ": tracking statements must use the integer literals 0/1 for claimed, never TRUE/FALSE")
    # Each tracking statement sits on one source line in these files; a
    # LIMIT on a line that names claimed or ja_uploads is a tracking LIMIT.
    for line in tracking_text.splitlines():
        if re.search(r"claimed|ja_uploads", line) and re.search(r"\bLIMIT\b", line, re.I):
            BAD.append(tracking_path + ": tracking statements must not carry a SQL LIMIT (unsupported on SQL Server/Oracle; the sweep bound is applied in client code)")

# Keyset (cursor) paging (contract B.6): the read core selects it by the# presence of `after`, refuses page/total beside it and a missing keyset# declaration, validates the declaration (JaKeysetColumnsOrError) and the# cursor (JaCursorValues: base64url decode, v=1 shape, arity, scalars only)# before running JaExecuteKeyset, which wraps the filtered SQL with the# portable row-value condition, the keyset ORDER BY and a size + 1 limit in# the paging dialect -- cursor values bound through the extra-values channel,# never concatenated, and no COUNT. JaMintCursor refuses a missing/NULL# keyset column in a row (500). The configuration check validates the# declaration (JaKeysetProblems) with the same rules. Covers on IIS:# conformance cases 115-130 (first/middle/last pages, asc and desc, the# insert-between-pages walk, filter/body/batch forms, the refusals and the# size clamp) via conformance/README.md's HTTP runner.for fn in ("JaExecuteKeyset", "JaCursorValues", "JaMintCursor", "JaKeysetColumnsOrError", "JaKeysetProblems", "JaBase64UrlEncode", "JaBase64UrlDecode"):    if ("Function " + fn) not in engine_text:        BAD.append(engine_path + ": " + fn + " not found (contract B.6 keyset paging)")runread_match = re.search(r"Function JaRunReadCore\(.*?End Function", engine_text, re.S)if not runread_match:    BAD.append(engine_path + ": JaRunReadCore not found")else:    runread_body = runread_match.group(0)    for needle, why in (        ("after cannot be combined with page", "after beside page must be refused 400"),        ("after cannot be combined with total", "after beside total must be refused 400"),        ("does not declare a keyset", "after without a keyset declaration must be refused 400"),        ("JaKeysetColumnsOrError(queryDef)", "a keyset read must validate the declaration before running"),        ("JaCursorValues(CStr(afterText)", "a received cursor must be validated before it binds"),        ("JaExecuteKeyset(conn,", "a keyset read must run through JaExecuteKeyset"),        ('"after is not a valid cursor"', "a malformed cursor must be refused 400"),    ):        if needle not in runread_body:            BAD.append(engine_path + ": JaRunReadCore: " + why + ": " + needle)ks_match = re.search(r"Function JaExecuteKeyset\(conn, sql, fragment, paramBindings, filterValues, columns, cursorValues, pageSize, config\).*?End Function", engine_text, re.S)if not ks_match:    BAD.append(engine_path + ": JaExecuteKeyset not found")else:    ks_body = ks_match.group(0)    for needle, why in (        ("SELECT * FROM (", "the keyset page must wrap the filtered SQL"),        ("ORDER BY ", "the keyset page must order by the declared columns"),        ("LIMIT ?", "the limit dialect must fetch size + 1 rows"),        ("OFFSET 0 ROWS FETCH NEXT ? ROWS ONLY", "the offset_fetch dialect must fetch size + 1 rows at offset 0"),        (" OR ", "each keyset level must join with OR (the portable row-value condition)"),        ("JaMintCursor(columns,", "the next cursor must be minted from the last returned row"),        ('pageObj.Add "next"', "the envelope must carry page.next"),        ("hasMore", "the envelope must carry page.hasMore"),    ):        if needle not in ks_body:            BAD.append(engine_path + ": JaExecuteKeyset: " + why + ": " + needle)    if "SELECT COUNT(*)" in ks_body:        BAD.append(engine_path + ": JaExecuteKeyset must never run a COUNT (contract B.6)")    if "OFFSET ?" in ks_body:        BAD.append(engine_path + ": JaExecuteKeyset must not grow an OFFSET with depth")    if "CInt(" in ks_body:        BAD.append(engine_path + ": JaExecuteKeyset must read counts with CLng, never CInt")mint_match = re.search(r"Function JaMintCursor\(.*?End Function", engine_text, re.S)if not mint_match:    BAD.append(engine_path + ": JaMintCursor not found")else:    mint_body = mint_match.group(0)    for needle, why in (        ("is missing from the result row", "a keyset column missing from a row must be refused (500)"),        ("is NULL in a result row", "a NULL keyset column in a row must be refused (500)"),        ("JaBase64UrlEncode(jsonText)", "the cursor must be base64url of the {v, values} JSON"),        ("row.Exists(columnName)", "the row membership must be tested with Exists (a Dictionary read auto-creates the key)"),    ):        if needle not in mint_body:            BAD.append(engine_path + ": JaMintCursor: " + why + ": " + needle)cursor_match = re.search(r"Function JaCursorValues\(cursorText, arity\).*?End Function", engine_text, re.S)if not cursor_match:    BAD.append(engine_path + ": JaCursorValues not found")else:    cursor_body = cursor_match.group(0)    for needle, why in (        ("JaBase64UrlDecode(cursorText)", "the cursor must be base64url-decoded before validation"),        ("JaIsScalar(item)", "cursor values must be scalars only"),        ("IsNull(item)", "a null cursor value must be refused"),        ('parsed.Exists("v")', "the version marker must be required"),        ('parsed.Exists("values")', "the values array must be required"),        ("count <> CLng(arity)", "the arity must be checked with CLng (client-controlled)"),    ):        if needle not in cursor_body:            BAD.append(engine_path + ": JaCursorValues: " + why + ": " + needle)    if "CInt(arity)" in cursor_body:        BAD.append(engine_path + ": JaCursorValues must read the arity with CLng, never CInt")kp_match = re.search(r"Function JaKeysetProblems\(.*?End Function", engine_text, re.S)if not kp_match:    BAD.append(engine_path + ": JaKeysetProblems not found")else:    kp_body = kp_match.group(0)    for needle, why in (        ("JaColumnNameValid(columnName)", "keyset columns must reuse the filter column identifier"),        ('"a write query must not declare a keyset."', "a write keyset must be reported"),        ('"the keyset must declare 1 to 3 columns."', "the keyset count must be bounded 1 to 3"),        ('"asc"', "the order direction must be validated"),    ):        if needle not in kp_body:            BAD.append(engine_path + ": JaKeysetProblems: " + why + ": " + needle)check_body_match = re.search(r"Function JaCheckConfig\(config\).*?End Function", engine_text, re.S)if check_body_match and "JaKeysetProblems(queryDef, kind)" not in check_body_match.group(0):    BAD.append(engine_path + ": JaCheckConfig must include the keyset problems")bodyread_match = re.search(r"Function JaRunBodyRead\(config, readObj\).*?End Function", engine_text, re.S)if not bodyread_match:    BAD.append(engine_path + ": JaRunBodyRead not found")else:    br_body = bodyread_match.group(0)    for needle, why in (        ('readObj.Exists("after")', "a body read must read the after field"),        ('"after must be a string or null"', "a body-read after must be a string or null, never another JSON type"),        ("hasAfter, afterText)", "a body read must pass after into the shared read core"),    ):        if needle not in br_body:            BAD.append(engine_path + ": JaRunBodyRead: " + why + ": " + needle)gen_match = re.search(r"Function JaKeyset\(queryDef, keysetColumns\)", read_text(generator_path))if not gen_match:    BAD.append(generator_path + ": the generated config must carry the JaKeyset/JaKeysetColumn helpers")if "query.keyset" not in read_text(generator_path):    BAD.append(generator_path + ": the generator must emit the fixture's keyset declarations")check(config_path, "Function JaKeyset", "JaKeyset config helper")check(config_path, "Function JaKeysetColumn", "JaKeysetColumn config helper")check(config_path, "listUsersKeysetV3", "example keyset query")if 'Request.QueryString("after").Count > 0' not in dispatch_text:    BAD.append(dispatch_path + ": the v3 dispatcher must pass after-presence (QueryString Count) to JaRunRead")

# SQL Server error 105 ("Unclosed quotation mark after the character
# string") is a syntax error, never a timeout: no timeout classifier may
# match it (the -2 / wording signals in JaIsTimeoutError are the only
# ones contract B.3.1 recognises for ADO).
engine_text = read_text(engine_path)
if re.search(r"nativeNum\s*=\s*105|errNumber\s*=\s*105|NativeError\).*105", engine_text):
    BAD.append(engine_path + ": SQL Server error 105 must never be classified as a timeout (it is a syntax error)")
if "JaIsTimeoutError" not in engine_text or "timeout expired" not in engine_text:
    BAD.append(engine_path + ": JaIsTimeoutError must recognise ADO error -2 and the timeout wording")

# Application state holds plain values only (strings, numbers, booleans,
# dates, arrays of those) — never objects: IIS refuses apartment-threaded
# objects such as Scripting.Dictionary (ASP 0197), and a plain assignment
# without Set evaluates the object's default property. Every write to an
# Application("...") item in the adapter must therefore be provably plain:
# a literal, a CStr/CLng/CBool/CDate conversion, Now(), Empty, or a plain
# variable whose assignment in the same function is itself plain. A Set
# into Application is refused outright, as is any bare variable that is a
# known Dictionary name (loaded/dups/merged/root/queriesObj/...) or that
# no plain assignment in its function explains. The existing plain uses
# pass: ja_config_checked (True, Boolean), ja_uploads_last_sweep
# (nowValue, assigned from Now()).
PLAIN_CONVERSIONS = ("CStr(", "CLng(", "CInt(", "CBool(", "CDate(", "CSng(", "CDbl(")
DICT_VAR_NAMES = {
    "loaded", "dups", "manifestdups", "merged", "root", "queriesobj",
    "manifestqueries", "inlinequeries", "queries", "qdef", "entry",
    "q", "col", "problems", "cfg", "config",
}


def _plain_rhs(rhs):
    rhs = rhs.strip()
    if rhs.startswith('"') or rhs.startswith("'"):
        return True
    low = rhs.lower()
    if low in ("true", "false", "empty", "null", "nothing"):
        return True
    if low.startswith("now()"):
        return True
    if re.fullmatch(r"-?\d+(\.\d+)?", rhs):
        return True
    for conv in PLAIN_CONVERSIONS:
        if low.startswith(conv.lower()):
            return True
    if low.startswith("array("):
        return True
    return False


def _plain_vars_in_function(body):
    plain = set()
    for line in body.splitlines():
        code = re.sub(r'"(?:[^"]|"")*"', '""', line)
        code = code.split("'", 1)[0]
        m = re.search(r"^\s*(?:Dim\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$", code)
        if m and _plain_rhs(m.group(2)):
            plain.add(m.group(1).lower())
    return plain


for base, _, names in os.walk(ROOT):
    for name in sorted(names):
        if not name.endswith(".asp"):
            continue
        apath = os.path.join(base, name)
        atext = read_text(apath)
        # Split into functions/subs (with line ranges) so a plain
        # assignment only explains writes in the same function.
        spans = []
        for fm in re.finditer(r"(?:Function|Sub)\s+([A-Za-z_][A-Za-z0-9_]*)\b(.*?)(?=\n(?:Function|Sub)\s|\Z)", atext, re.S):
            start_line = atext.count("\n", 0, fm.start()) + 1
            spans.append((start_line, start_line + fm.group(2).count("\n"), fm.group(2)))
        for lineno, line in enumerate(atext.splitlines(), 1):
            code = re.sub(r'"(?:[^"]|"")*"', '""', line)
            code = code.split("'", 1)[0]
            if not re.search(r"Application\s*\(", code):
                continue
            if re.search(r"\bSet\s+Application\s*\(", code, re.I):
                BAD.append(apath + ":" + str(lineno) + ": Set into Application is refused — Application state holds plain values only, never objects")
                continue
            wm = re.search(r"Application\s*\([^)]*\)\s*=\s*(.+)$", code, re.I)
            if not wm:
                continue
            rhs = wm.group(1).strip()
            # The plain-variable evidence: assignments in this function.
            plain_vars = set()
            for fstart, fend, fbody in spans:
                if fstart <= lineno <= fend:
                    plain_vars.update(_plain_vars_in_function(fbody))
                    break
            var_match = re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)", rhs)
            if _plain_rhs(rhs):
                continue
            if var_match and var_match.group(1).lower() in DICT_VAR_NAMES:
                BAD.append(apath + ":" + str(lineno) + ": Application write of Dictionary variable '" + rhs + "' — Application state holds plain values only")
                continue
            if var_match and var_match.group(1).lower() in plain_vars:
                continue
            BAD.append(apath + ":" + str(lineno) + ": Application write is not provably a plain value: " + rhs)

# The shared query manifest (contract B.3.2): the loader (JaLoadManifest)
# caches only plain values in Application (the raw text, resolved path and
# DateLastModified), stats the file per request and re-reads only when it
# changed (Application.Lock only to replace the cache), parses the cached
# text into this request's own Dictionaries, merges manifest queries into
# config("queries") in the JaQueryDef shape (JaManifestQueryDef),
# keeps inline definitions in their slot and records duplicates on the
# request's config (JaManifestDuplicate -> 500 at the three lookup
# points, step-indexed in the batch); a broken manifest only sets the
# broken flag on the config (404 for its names, inline queries serving).
# The configuration check reports a broken manifest and each duplicate with
# the same sentences as the other adapters and skips duplicates in its loop.
for needle, why in (
    ("Sub JaLoadManifest", "the manifest loader must exist"),
    ("Function JaManifestDuplicate", "the duplicate predicate must exist"),
    ("Function JaManifestBroken", "the broken-manifest predicate must exist"),
    ("Function JaManifestQueryDef", "a manifest query must become a JaQueryDef-shaped Dictionary"),
    ("Function JaReadManifestText", "the manifest file reader must exist"),
    ("Function JaManifestFileMtime", "the manifest stat (DateLastModified) must exist"),
    ("ja_manifest_text", "the raw manifest text must cache in Application state"),
    ("ja_manifest_path", "the resolved manifest path must cache in Application state"),
    ("ja_manifest_mtime", "the manifest mtime must cache in Application state"),
    ("DateLastModified", "the loader must compare the file's DateLastModified"),
    ("__manifest_duplicates", "duplicate names must live on the request config"),
    ("__manifest_broken", "the broken flag must live on the request config"),
    ('JaDictGet(config, "query_manifest"', "the loader must read the query_manifest config entry"),
    ("Application.Lock", "replacing the cached text must take the Application lock"),
    ("JaJsonParse(CStr(textValue))", "the manifest must parse through the adapter JSON reader"),
    ("connection_string is never read from the manifest", "the manifest must never carry a connection string"),
):
    if needle not in engine_text:
        BAD.append(engine_path + ": " + why + ": " + needle)
for banned, why in (
    ("ja_manifest_cache", "the parsed merge must never cache in Application state (objects cannot be stored there)"),
    ('Application("ja_v3_manifest_duplicates")', "duplicate names must never cache in Application state"),
    ('Application("ja_v3_manifest_broken")', "the broken flag must never cache in Application state"),
    ("JaReplayManifest", "the cached-merge replay must be gone (no object is cached any more)"),
):
    if banned in engine_text:
        BAD.append(engine_path + ": " + why + ": " + banned)
if 'JaManifestDuplicate(config, name)' not in engine_text or 'JaManifestDuplicate(config, nameValue)' not in engine_text:
    BAD.append(engine_path + ": read, write and batch must all refuse a duplicate name with 500")
if "declared both inline and in the query manifest" not in engine_text:
    BAD.append(engine_path + ": a duplicate name must be reported/answered as declared both inline and in the manifest")
# The loader must never assign through a Dictionary item as a ByRef target
# and must guard every Exists read of the caches (reading a missing key
# creates it): JaDictSet for writes, Exists before reads.
loader_match = re.search(r"Sub JaLoadManifest\(config\).*?End Sub", engine_text, re.S)
if not loader_match:
    BAD.append(engine_path + ": JaLoadManifest not found")
else:
    loader_body = loader_match.group(0)
    if "JaAssign merged(" in loader_body or "JaAssign queries(" in loader_body:
        BAD.append(engine_path + ": JaLoadManifest must not JaAssign into a Dictionary item (ByRef); use JaDictSet")
    if "JaManifestFileMtime(fullPath, fileMtime)" not in loader_body:
        BAD.append(engine_path + ": JaLoadManifest must stat the manifest file per request (DateLastModified)")
    if "JaReadManifestText(fullPath)" not in loader_body:
        BAD.append(engine_path + ": JaLoadManifest must re-read the manifest file when its mtime changed")
    if "JaSetManifestDuplicates config, dups" not in loader_body:
        BAD.append(engine_path + ": JaLoadManifest must keep the duplicate set on the request config")
    if "CLng(" not in loader_body:
        BAD.append(engine_path + ": JaLoadManifest must read counts with CLng")
# The example documents the setting and the generator can emit a
# manifest-only config.
check(config_path, "query_manifest", "example manifest path entry")
generator_text_manifest = read_text(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs"))
for needle, why in (
    ("query_manifest", "the generated config must carry the query_manifest entry in manifest-only mode"),
    ("manifest-only", "the generator must support the manifest-only deployment"),
    ("manifest-duplicate", "the generator must support the manifest-duplicate deployment (case 140 on IIS)"),
    ("manifestFixture", "the generator must read the shared manifest file"),
):
    if needle not in generator_text_manifest:
        BAD.append(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs") + ": " + why + ": " + needle)

# Second real IIS run (140 conformance cases through IIS Express + SQLite
# ODBC). Each guard below pins one bug class that run found; the comments
# name the failure it caused.
second_run_text = read_text(engine_path)
# 1. JaQueryTimeout is the config builder helper's name (in config.asp,
#    included AFTER the inc files): VBScript keeps the last definition, so
#    an adapter function of the same name is shadowed and every timed
#    execution failed (Err 450). The reader is JaEffectiveTimeout.
if re.search(r"Function JaQueryTimeout\s*\(", second_run_text):
    BAD.append(engine_path + ": JaQueryTimeout must not be defined in the adapter (the config builder helper owns the name; the effective-timeout reader is JaEffectiveTimeout)")
check(engine_path, "Function JaEffectiveTimeout(config, queryDef)", "effective timeout reader under its non-colliding name")
check(config_path, "Function JaQueryTimeout(queryDef, timeoutSeconds)", "config builder helper keeps the JaQueryTimeout name")
# 2. Empty dynamic arrays: ReDim-inside-loop builders return an
#    un-dimensioned array for [] and UBound on it throws Err 9 (this killed
#    the configuration check on every "params": [] query). Each builder
#    must return Array() when its count is zero.
for fn_name in ("JaManifestStringList", "JaManifestKeyset"):
    m = re.search(r"Function " + fn_name + r"\(value\).*?End Function", second_run_text, re.S)
    if not m or "Array()" not in m.group(0):
        BAD.append(engine_path + ": " + fn_name + " must return a dimensioned Array() for an empty list (un-dimensioned arrays throw on UBound)")
# 3. The keyset terms dictionary's __count must track the terms;
#    JaJoinParts joins 0..__count-1, so a stale 0 produced an empty WHERE.
if 'terms("__count") = termCount' not in second_run_text:
    BAD.append(engine_path + ": the keyset condition terms __count must be maintained (JaJoinParts reads it; a stale 0 empties the WHERE clause)")
# 4. Set cannot assign an array (Err 424): columns must go through JaAssign.
if 'Set keysetColumns = keysetRes("columns")' in second_run_text:
    BAD.append(engine_path + ": keyset columns (an array) must be assigned with JaAssign, never Set")
# 5. A Nothing object passed ByRef raises 91 on entry paths that never
#    touch uploads; absent uploads travel as Empty.
dispatch_path = os.path.join(ROOT, "inc", "ja_query.asp")
if "uploadsPaths = Nothing" in read_text(dispatch_path):
    BAD.append(dispatch_path + ": absent uploadsPaths must be Empty, never Nothing (a Nothing ByRef object raises 91 in JaRunBatch)")
# 6. adExecuteNoRecords (option 128) fails through MSDASQL/ODBC with
#    "invalid length reference" on UPDATE/DELETE; plain Execute is the form.
for rel in ("inc/ja_db_engine.asp", "inc/ja_upload.asp"):
    if re.search(r"Execute\s*,.*128", read_text(os.path.join(ROOT, rel))):
        BAD.append(os.path.join(ROOT, rel) + ": Execute with the adExecuteNoRecords (128) option fails through MSDASQL; use plain Execute")
# 7. JaParseUploadsClaim seeded res("paths") = Nothing, then Add()ed it:
#    Add on an existing key raises under GoTo 0 and failed every claim.
claim_match = re.search(r"Function JaParseUploadsClaim\(value\).*?End Function", second_run_text, re.S)
if not claim_match or 'res.Add "paths"' in claim_match.group(0):
    BAD.append(engine_path + ": JaParseUploadsClaim must assign res(\"paths\") (the key is pre-seeded; Add raises already-exists)")
# 8. Endpoint include completeness: JaResolveRequestId calls JaRandomHex
#    (ja_upload_helpers) on the query endpoint; the upload endpoint's
#    tracking code needs JaCreateParam (ja_db_exec) and the tracking
#    helpers (ja_db_engine).
query_endpoint = read_text(os.path.join(ROOT, "json_adapter.asp"))
if "ja_upload_helpers.asp" not in query_endpoint:
    BAD.append(os.path.join(ROOT, "json_adapter.asp") + ": must include ja_upload_helpers.asp (JaResolveRequestId calls JaRandomHex)")
upload_endpoint = read_text(os.path.join(ROOT, "upload.asp"))
for needed in ("ja_db_exec.asp", "ja_db_engine.asp"):
    if needed not in upload_endpoint:
        BAD.append(os.path.join(ROOT, "upload.asp") + ": must include " + needed + " (upload tracking depends on it)")
# 9. File content must never pass through a text conversion: the
#    windows-1252 string-form round trip surfaced the charset's
#    undefined bytes (0x81/8D/8F/90/9D) however the local decoder maps
#    them, which corrupts uploads on stacks that map them to the
#    replacement character. The multipart parser finds boundary and
#    header positions with InStrB over byte needles built by
#    JaTextToBytes, converts only each part's small header block to
#    text (JaStreamSliceHeaderText, windows-1252), and slices part
#    content out of one binary ADODB.Stream by byte offset: files via
#    CopyTo into a second binary stream, text fields decoded utf-8
#    from their slice. JaLooksLikeCsv likewise searches bytes with
#    InStrB instead of converting the whole upload to text. Converting
#    the whole body to find positions cost seconds on a few-MB upload
#    (measured on IIS: 16 MiB took ~57 s end to end before, ~1.3 s
#    after). Byte inspection (MIME sniffing) reads single bytes with
#    AscB(MidB(head, i, 1)) / LenB over a prefix sliced ONCE before the
#    loop — MidB(bytes, i, 1) inside the loop re-converts the whole
#    upload on every iteration (up to 16 and 512 full copies per
#    request). Array element reads still throw Err 13, MidB/AscB do
#    not.
helpers_path = os.path.join(ROOT, "inc", "ja_upload_helpers.asp")
helpers_text = read_text(helpers_path)
if "JaByteValueFrom1252Char" in helpers_text:
    BAD.append(helpers_path + ": the windows-1252 reverse map is gone; byte inspection uses AscB(MidB(head, i, 1))")
check(helpers_path, "AscB(MidB(head, i, 1))", "MidB/AscB byte inspection for MIME detection over the once-sliced prefix")
check(helpers_path, "LenB(bytes)", "LenB byte length for MIME detection")
check(helpers_path, "head = MidB(bytes, 1, limit)", "the inspection prefix must be sliced once before the loop")
# The whole-upload form must never return inside a loop: MidB(bytes, i, 1)
# converts the entire byte array on every call. Comments naming the banned
# form (the rationale above) are excluded; both helpers must slice once.
code_only_helpers = "\n".join(
    re.sub(r'"(?:[^"]|"")*"', '""', line).split("'", 1)[0]
    for line in helpers_text.splitlines()
)
if "MidB(bytes, i, 1)" in code_only_helpers:
    BAD.append(helpers_path + ": MidB(bytes, i, 1) inside the inspection loop re-converts the whole upload per byte; slice the prefix once (head = MidB(bytes, 1, limit)) and read AscB(MidB(head, i, 1))")
if helpers_text.count("head = MidB(bytes, 1, limit)") != 2:
    BAD.append(helpers_path + ": JaBytesToHexPrefix and JaLooksLikeText must each slice the prefix once (head = MidB(bytes, 1, limit))")
multipart_path = os.path.join(ROOT, "inc", "ja_upload_multipart.asp")
multipart_text = read_text(multipart_path)
for banned in ("JaIso8859ToBytes", "JaIso8859ToUtf8String"):
    if banned in multipart_text:
        BAD.append(multipart_path + ": " + banned + " is gone; file and text content come from a binary CopyTo slice, never a text round trip")
check(multipart_path, "Function JaStreamSliceBytes", "binary slicing of file content by byte offset")
check(multipart_path, "Function JaStreamSliceText", "binary slicing of text-field content by byte offset")
check(multipart_path, "Function JaStreamSliceHeaderText", "header-only text conversion (small windows, never the whole body)")
check(multipart_path, "Function JaTextToBytes", "byte-needle builder for InStrB searches")
check(multipart_path, "InStrB(1, bodyBytes, delimBytes, vbBinaryCompare)", "boundary search in bytes, not through a whole-body string")
check(multipart_path, "bodyStream.CopyTo", "CopyTo slices from the one binary body stream")
if 'Charset = "iso-8859-1"' in multipart_text:
    BAD.append(multipart_path + ": the header conversion must stay the single-byte windows-1252 read (iso-8859-1 resurrects the round-trip assumption)")
# The whole-body conversion must never return: no JaBytesToIso8859, and
# the parser body must not ReadText the requested body variable.
if "JaBytesToIso8859" in multipart_text:
    BAD.append(multipart_path + ": JaBytesToIso8859 is gone; positions come from InStrB over the byte array and only headers are converted to text")
parse_match = re.search(r"Function JaParseMultipart\(bodyBytes, boundary\).*?End Function", multipart_text, re.S)
if not parse_match:
    BAD.append(multipart_path + ": JaParseMultipart not found")
elif "ReadText" in parse_match.group(0):
    BAD.append(multipart_path + ": JaParseMultipart must not ReadText the body (convert only the small header windows)")
# JaLooksLikeCsv must search bytes, never convert the whole upload.
csv_match = re.search(r"Function JaLooksLikeCsv\(bytes\).*?End Function", helpers_text, re.S)
if not csv_match:
    BAD.append(helpers_path + ": JaLooksLikeCsv not found")
elif "ReadText" in csv_match.group(0):
    BAD.append(helpers_path + ": JaLooksLikeCsv must search bytes with InStrB, never ReadText the whole upload")
# 10. Manifest mtime equality must never live in an If condition under
#     Resume Next (an error there runs the Then branch and a manifest
#     that appeared later is never picked up). JaManifestMtimesEqual
#     converts in its own block and compares plain Dates.
if re.search(r"If CDate\(fileMtime\) = CDate\(cachedMtime\)", second_run_text):
    BAD.append(engine_path + ": manifest mtime comparison must go through JaManifestMtimesEqual, never an If CDate comparison under Resume Next")
check(engine_path, "Function JaManifestMtimesEqual", "safe manifest mtime equality helper")
# 11. The manifest loader mutates config("queries") in place, so a second
#     load on the same config reads its own merged entries as inline and
#     reports every manifest query a duplicate. The merged names are
#     recorded on the config (__manifest_merged) and excluded.
if "__manifest_merged" not in second_run_text:
    BAD.append(engine_path + ": JaLoadManifest must record merged names (__manifest_merged) so re-entry on one config stays idempotent")
# 12. Base64url cursor bytes are built by hand (JaUtf8Bytes/Utf8Text);
#     ADODB.Stream binary reads cannot be element-read (see 9).
check(engine_path, "Function JaUtf8Bytes", "hand-rolled UTF-8 encoder for cursor minting")
check(engine_path, "Function JaUtf8Text", "hand-rolled UTF-8 decoder for cursor decoding")
if "JaBase64UrlEncode" in second_run_text and 'CreateObject("ADODB.Stream")' in second_run_text.split("Function JaBase64UrlEncode")[1].split("End Function")[0]:
    BAD.append(engine_path + ": JaBase64UrlEncode must not use ADODB.Stream (its byte elements are unreadable)")
# 13. Generator: per-folder/per-type variables must be Dim'd (Option
#     Explicit in the endpoint made every generated config fail at
#     runtime), and the manifest path resolves repo-relative.
generator_second = read_text(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs"))
if "Dim ${varName}" not in generator_second:
    BAD.append(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs") + ": generated per-folder/per-type variables must be Dim'd (Option Explicit)")
if "dirname(here)" not in generator_second:
    BAD.append(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs") + ": the fixture manifest name is repo-relative and must resolve from the repo root, not this directory")

# Duplicate Function/Sub names across the files one endpoint includes:
# VBScript silently keeps the LAST definition when two procedures share a
# name, which already broke this adapter once. Each endpoint's include
# set (its inc files plus config.example.asp, which stands in for the
# deployed config.asp) must define every name at most once.
def _endpoint_includes(endpoint_name):
    endpoint_text = read_text(os.path.join(ROOT, endpoint_name))
    included = []
    for inc_name in re.findall(r'<!--#include file="([^"]+)"-->', endpoint_text):
        if inc_name == "config.asp":
            included.append(os.path.join(ROOT, "config.example.asp"))
        else:
            included.append(os.path.join(ROOT, inc_name))
    return included


for endpoint_name in ("json_adapter.asp", "upload.asp"):
    seen_names = {}
    for inc_path in _endpoint_includes(endpoint_name):
        for proc_match in re.finditer(r"(?im)^\s*(?:Function|Sub)\s+([A-Za-z_][A-Za-z0-9_]*)", read_text(inc_path)):
            proc_name = proc_match.group(1)
            key = proc_name.lower()
            if key in seen_names:
                BAD.append(
                    endpoint_name + ": duplicate " + seen_names[key][1] + " definition (in "
                    + seen_names[key][0] + " and " + inc_path + "); VBScript keeps the last "
                    "definition, so one of them is silently shadowed"
                )
            else:
                seen_names[key] = (inc_path, proc_name)

# One protocol, top-level configuration (the v2 removal): the surviving
# handler names carry no version mark, a present X-JA-Version other than
# 3 is refused like any unknown version, the example config declares no
# old-shape settings, and the renamed-helper stubs exist so an old
# config.asp is reported instead of dying with a runtime error.
for stale_path, stale_needle, stale_why in (
    ("inc/ja_db_engine.asp", "JaV3", "no JaV3-marked identifier may remain in the engine"),
    ("inc/ja_query.asp", "JaV3", "no JaV3-marked identifier may remain in the dispatcher"),
    ("inc/ja_upload.asp", "JaV3", "no JaV3-marked identifier may remain in the upload handler"),
    ("inc/ja_http.asp", "JaV3", "no JaV3-marked identifier may remain in the HTTP helpers"),
    ("json_adapter.asp", "ja_v3", "the query endpoint must not include a JaV3-marked file"),
    ("upload.asp", "ja_v3", "the upload endpoint must not include a JaV3-marked file"),
):
    stale_text = read_text(os.path.join(ROOT, stale_path))
    if stale_needle in stale_text:
        BAD.append(os.path.join(ROOT, stale_path) + ": " + stale_why + ": " + stale_needle)
for gone_path in ("inc/ja_db.asp", "inc/ja_request.asp", "inc/ja_db_helpers.asp", "inc/ja_db_paging.asp"):
    if os.path.exists(os.path.join(ROOT, gone_path)):
        BAD.append(os.path.join(ROOT, gone_path) + ": the v2 include file must be deleted")
http_text_all = read_text(os.path.join(ROOT, "inc", "ja_http.asp"))
if 'If CStr(versionValue) = "2" Then Exit Function' in http_text_all:
    BAD.append(os.path.join(ROOT, "inc", "ja_http.asp") + ": X-JA-Version 2 must be refused like any other present value (no special case)")
# Every Ja* call in the surviving includes must resolve to a definition
# in the same include set (JaAuthAllow is the site hook in config.asp):
# deleting the v2 includes once removed JaRTrimSemicolon, which the
# engine still calls, and every request 500-ed with "variable not
# defined" under Option Explicit.
_defined_procs = set()
for _base, _, _names in os.walk(ROOT):
    for _name in sorted(_names):
        if _name.endswith(".asp"):
            for _m in re.finditer(r"(?im)^\s*(?:Function|Sub)\s+([A-Za-z_][A-Za-z0-9_]*)", read_text(os.path.join(_base, _name))):
                _defined_procs.add(_m.group(1).lower())
_defined_procs.add("jaauthallow")
for _base, _, _names in os.walk(ROOT):
    for _name in sorted(_names):
        if not _name.endswith(".asp"):
            continue
        _path = os.path.join(_base, _name)
        for _lineno, _line in enumerate(read_text(_path).splitlines(), 1):
            _code = re.sub(r'"(?:[^"]|"")*"', '""', _line).split("'", 1)[0]
            for _call in re.finditer(r"\b(Ja[A-Za-z0-9_]*)\s*\(", _code):
                if _call.group(1).lower() not in _defined_procs:
                    BAD.append(_path + ":" + str(_lineno) + ": call to undefined " + _call.group(1) + " (deleted with the v2 includes? relocate the helper, do not leave the call)")

check_body_legacy = check_match.group(0) if check_match else ""
for needle, why in (
    ("the v3 block is no longer read: move its contents to the top level", "a leftover nested block must be reported in plain words"),
    ("2.x settings are no longer supported: queries3", "the old separate queries dictionary must be reported as a 2.x setting"),
    ("2.x settings are no longer supported: hosts", "the old hosts setting must be reported as a 2.x setting"),
    ("2.x settings are no longer supported: default_host", "the old default_host setting must be reported as a 2.x setting"),
    ('config.Exists("__legacy_helper_problems")', "renamed-helper uses must be reported by the configuration check"),
):
    if needle not in check_body_legacy:
        BAD.append(engine_path + ": JaCheckConfig: " + why + ": " + needle)
config_example_text = read_text(config_path)
for needle, why in (
    # (absence pins for the removed settings are below)
    # (absence pins for the removed settings are below)
    ("queries3", "the example must not declare the old separate queries dictionary"),
    ("Function JaQueryDef(kind, connection, sql, params, filterColumns)", "the example must define the unmarked JaQueryDef"),
    ("Function JaConnectionDef(connectionString, idempotencyTable)", "the example must define the unmarked JaConnectionDef"),
    ("Function JaV3QueryDef(kind, connection, sql, params, filterColumns)", "the example must keep a JaV3QueryDef stub so an old config is reported"),
    ("JaV3QueryDef was renamed to JaQueryDef: update config.asp", "each stub must name its replacement"),
    ("JaV3ConnectionDef was renamed to JaConnectionDef: update config.asp", "each stub must name its replacement"),
    ("JaV3ServerParams was renamed to JaServerParams: update config.asp", "each stub must name its replacement"),
    ("JaV3ArrayParams was renamed to JaArrayParams: update config.asp", "each stub must name its replacement"),
    ("JaV3Keyset was renamed to JaKeyset: update config.asp", "each stub must name its replacement"),
    ("JaV3KeysetColumn was renamed to JaKeysetColumn: update config.asp", "each stub must name its replacement"),
    ("JaV3QueryTimeout was renamed to JaQueryTimeout: update config.asp", "each stub must name its replacement"),
    ('"getUser"', "example query names lose their marker"),
    ('"getUsersByIds"', "example query names lose their marker"),
):
    if needle == "queries3":
        # The word may appear in explanatory comments about the old shape;
        # pin the declaration instead.
        if 'Set queries3' in config_example_text or 'cfg.Add "queries", queries3' in config_example_text:
            BAD.append(config_path + ": " + why + ": " + needle)
        continue
    if needle not in config_example_text:
        BAD.append(config_path + ": " + why + ": " + needle)
for banned_example in ('cfg.Add "hosts"', 'cfg.Add "default_host"'):
    if banned_example in config_example_text:
        BAD.append(config_path + ": the example must not declare the removed setting: " + banned_example)
if "getUserV3" in config_example_text or "listUsersV3" in config_example_text:
    BAD.append(config_path + ": example query names must lose their marker (no getUserV3/listUsersV3)")

# Unpaged read row cap (contract B.3/B.6): JaEffectiveMaxRows is the
# request-path reader and JaQueryMaxRows the config builder helper --
# VBScript keeps the last definition of a name across the include set
# (config.asp is included after the inc files), so the adapter must
# never define JaQueryMaxRows (the JaEffectiveTimeout lesson). The cap
# reads rows until cap + 1 through JaRecordsetToArrayCapped (never
# past the extra row, the abandoned recordset always Closed), an
# over-cap read answers 400 too_many_rows (title "Too many rows"), the
# manifest carries max_rows, and the configuration check reports a
# non-positive default or per-query value through JaMaxRowsValue.
engine_for_cap = read_text(engine_path)
if re.search(r"Function JaQueryMaxRows\s*\(", engine_for_cap):
    BAD.append(engine_path + ": JaQueryMaxRows must not be defined in the adapter (the config builder helper owns the name; the effective-cap reader is JaEffectiveMaxRows)")
check(engine_path, "Function JaEffectiveMaxRows(config, queryDef)", "effective max_rows reader under its non-colliding name")
check(engine_path, "Function JaMaxRowsValue(value)", "whole-number max_rows reading (0 = unset/invalid)")
check(engine_path, "Function JaDefaultMaxRows(config)", "adapter-wide paging.max_rows default reader")
check(engine_path, "JaEffectiveMaxRows(config, queryDef)", "an unpaged read must pass its effective cap to JaExecuteRead")
exec_for_cap = read_text(exec_path)
capped_match = re.search(r"Function JaRecordsetToArrayCapped.*?End Function", exec_for_cap, re.S)
if not capped_match:
    BAD.append(exec_path + ": JaRecordsetToArrayCapped not found (the capped unpaged-read row reader)")
else:
    capped_body = capped_match.group(0)
    for needle, why in (
        ("rowCount >= capValue", "the capped reader must stop at the (cap + 1)-th row"),
        ("Exit Do", "the capped reader must abandon the recordset at the extra row, never reading past it"),
        ('dict.Add CStr(fld.Name)', "the capped reader must keep JaRecordsetToArray's single-read field shape"),
    ):
        if needle not in capped_body:
            BAD.append(exec_path + ": JaRecordsetToArrayCapped: " + why + ": " + needle)
    if "JaAssign val, fld.Value" not in capped_body:
        BAD.append(exec_path + ": JaRecordsetToArrayCapped must read each field once into a local (MSDASQL long fields raise on a second read)")
execute_read_match = re.search(r"Function JaExecuteRead\(.*?End Function", engine_for_cap, re.S)
if not execute_read_match:
    BAD.append(engine_path + ": JaExecuteRead not found")
else:
    execute_read_body = execute_read_match.group(0)
    for needle, why in (
        ("JaRecordsetToArrayCapped(rs, CLng(maxRows))", "a capped unpaged read must read through JaRecordsetToArrayCapped with a CLng cap"),
        ('res("code") = "too_many_rows"', "an over-cap read must carry the too_many_rows code"),
        ('res("title") = "Too many rows"', "an over-cap read must carry the fixed Too many rows title"),
        ('res("status") = 400', "an over-cap read must carry status 400"),
        ("rs.Close", "the recordset abandoned early on an over-cap read must be Closed"),
    ):
        if needle not in execute_read_body:
            BAD.append(engine_path + ": JaExecuteRead: " + why + ": " + needle)
    if "CInt(maxRows)" in execute_read_body:
        BAD.append(engine_path + ": JaExecuteRead must read the cap with CLng, never CInt (a client/config-controlled count overflows above 32767)")
if 'JaProblemBody(config, 400, "too_many_rows", "Too many rows", execRes("error"))' not in engine_for_cap:
    BAD.append(engine_path + ": JaRunReadCore must map an over-cap read to 400 too_many_rows (title Too many rows)")
if 'JaDictSet q, "max_rows", JaDictGet(entry, "max_rows", Empty)' not in engine_for_cap:
    BAD.append(engine_path + ": JaManifestQueryDef must carry a manifest max_rows into the query definition")
if "JaMaxRowsValue(queryDef(" not in engine_for_cap or "JaDefaultMaxRows(config)" not in engine_for_cap:
    BAD.append(engine_path + ": JaCheckConfig must report a non-positive default and per-query max_rows through JaMaxRowsValue")
check(config_path, "Function JaQueryMaxRows(queryDef, maxRows)", "JaQueryMaxRows config builder helper")
check(config_path, '"max_rows"', "example paging.max_rows entry (commented, unset by default)")
generator_for_cap = read_text(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs"))
for needle, why in (
    ("fixture.paging.max_rows", "the generated config must carry the fixture's adapter-wide max_rows"),
    ("JaQueryMaxRows", "the generated config must declare a per-query max_rows through JaQueryMaxRows"),
    ("query.max_rows", "the generated config must read each query's max_rows from the shared manifest"),
):
    if needle not in generator_for_cap:
        BAD.append(os.path.join(REPO_ROOT, "conformance", "generate-asp-config.mjs") + ": " + why + ": " + needle)

if BAD:
    print("\n".join(BAD))
    sys.exit(1)
print("ASP checks passed: SCOPE_IDENTITY() runs in the write batch; @@IDENTITY stays legacy-only (last_insert_rowid() on SQLite); closed recordsets are skipped; SQL Server detection is DBMS-name first; no JaIsDict/member-call And-Or conditions; array parameters validate and expand per element; idempotency keys insert/store inside the write transaction and resolve by lookup; no JaAssign into Dictionary items (fingerprint params/expect/server values are really stored); paged reads parse total, skip COUNT under total=false, run COUNT+page in one committed/rolled-back transaction, and request snapshot isolation only on MySQL/MariaDB/PostgreSQL/SQLite by DBMS Name; body reads run through the shared read core with method POST and JSON-typed paging (page/size integers, total boolean), batch reads hold 1 to 20 independent entries with no transaction across them, and read shapes classify before the Idempotency-Key gate; tracking statements in every adapter stay portable (integer 0/1 claimed, no SQL LIMIT); keyset paging selects by after-presence, refuses page/total beside it and a missing declaration, validates the cursor (base64url, v=1, arity, scalars) and mints next from the last row (missing/NULL is 500), wraps the filtered SQL with the portable condition and ORDER BY and a size+1 limit with no COUNT, and the configuration check validates the declaration; query time limits apply per statement as CommandTimeout with a 504 timeout where ADO reports it, and the request id resolves once per v3 request and rides responses, logs and the hook context; upload cases: the ASP config generator carries the fixture upload policy and an unknown upload type is 415 unsupported_type; first-run guards: Exists-guarded __count reads, single-read recordset fields, __replayed stripped before sending, no Response.Charset/AddHeader Cache-Control, all HTTP_* headers enumerated for the hook, no POSIX RegExp classes, no GoTo/labels (On Error GoTo 0 only), Exit Do/For inside their loops; the shared query manifest caches only plain values in Application (raw text, path, DateLastModified), stats the file per request and re-reads only on change (lock only to replace the cache), parses the cached text per request and merges into the request config with JaDictSet, duplicates answer 500 and report in the check from the request config, a broken manifest only sets the broken flag there, every Application write in the adapter is provably a plain value, and the generator can emit a manifest-only config")
