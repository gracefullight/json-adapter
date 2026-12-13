<#
.SYNOPSIS
  Runs the shared conformance suite (conformance/run-http.mjs) against the
  Classic ASP adapter on IIS Express + SQL Server LocalDB, plus one
  real-time-limit check (a statement stopped by its configured limit must
  answer 504 timeout).

.DESCRIPTION
  The SQL Server counterpart of run-asp-conformance.ps1 (which runs the same
  suite on SQLite through ODBC). It reuses that script's scratch-site build
  by invoking it in its -SqlServer mode: the generated config keeps the
  offset_fetch paging dialect (no "limit" rewrite), the reset page executes
  conformance/test/conformance-schema-sqlserver.sql, and both connections
  point at SQL Server LocalDB through SQLOLEDB.

  SQL Server comes from the runner image, not a download: the GitHub
  windows-2022 image's Visual Studio 2022 install carries the LocalDB
  Runtime component (Microsoft.VisualStudio.Component.SQL.LocalDB.Runtime,
  SqlLocalDB.exe under the versioned SQL Server folder), so this script
  installs nothing — it creates and starts a LocalDB instance
  (ja-conf), lets SQLOLEDB auto-create the ja_conf_main / ja_conf_other
  databases on first connect, and stops the instance afterwards.
  Instance startup is awaited with a bounded poll of real SqlLocalDB.exe
  calls; no waiting command is used anywhere.

  After the suite passes, one extra probe exercises a real time limit
  (contract B.3.1): a slow statement against a query configured with
  timeout: 1 must be stopped by CommandTimeout and answer 504 timeout.
  The probe query is declared inline in the deployed config only (never in
  the shared manifest, so the other adapters and the SQLite run are
  untouched) and is driven through a tiny Node script that asserts status
  504, code timeout and title Query timeout.

.PARAMETER WorkDir
  Scratch directory for the site, logs and (indirectly) the LocalDB files.
  Must be outside the repository.

.PARAMETER Port
  TCP port for the 127.0.0.1 binding.

.PARAMETER InstanceName
  LocalDB instance name (default ja-conf).

.PARAMETER KeepSite
  Leave the built scratch site in place after the run (for debugging).
  Passed through to run-asp-conformance.ps1 -SqlServer.

.EXAMPLE
  pwsh -File conformance/asp-site/run-asp-conformance-sqlserver.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP 'ja-asp-conformance-sqlserver'),
    [int]$Port = 18081,
    [string]$InstanceName = 'ja-conf',
    [switch]$KeepSite
)

$ErrorActionPreference = 'Stop'
# SqlLocalDB.exe writes its diagnostics to stderr and exits non-zero on
# failure; redirecting 2>&1 under Stop + $PSNativeCommandUseErrorActionPreference
# turned every such exit into a terminating error whose message was lost,
# so the create/start outputs never reached the log. Capture natively.
$PSNativeCommandUseErrorActionPreference = $false

function Get-RepoRoot {
    # conformance/asp-site/run-asp-conformance-sqlserver.ps1 -> repo root.
    $here = $PSScriptRoot
    if (-not $here) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Resolve-Path (Join-Path $here '..\..')).Path
}

function Find-SqlLocalDbExe {
    # SqlLocalDB.exe ships with the LocalDB Runtime component of the Visual
    # Studio install on the runner image. The component's layout is not part
    # of its contract (observed: the LocalDB binaries under the versioned
    # SQL Server folder), so search both Program Files roots recursively
    # for the exe and prefer the LocalDB\Binn copies, newest versioned
    # folder first; nothing is downloaded.
    $roots = @(
        (Join-Path $env:ProgramFiles 'Microsoft SQL Server'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft SQL Server')
    )
    $all = @()
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $all += Get-ChildItem $root -Recurse -Filter 'SqlLocalDB.exe' -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty FullName
    }
    if ($all) {
        $preferred = @($all | Where-Object { $_ -match 'LocalDB\\Binn' } | Sort-Object -Descending)
        if ($preferred) { return $preferred[0] }
        return (@($all | Sort-Object -Descending))[0]
    }
    # Visual Studio also ships database tooling under its own tree
    # (Common7); look there before giving up, newest install first.
    $vsRoots = Get-ChildItem (Join-Path $env:ProgramFiles 'Microsoft Visual Studio') -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ChildItem $_.FullName -Directory -ErrorAction SilentlyContinue } |
        Sort-Object FullName -Descending
    foreach ($vsRoot in $vsRoots) {
        $found = Get-ChildItem $vsRoot.FullName -Recurse -Filter 'SqlLocalDB.exe' -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if ($found) { return $found }
    }
    throw 'SqlLocalDB.exe not found. The windows-2022 runner image provides it through the Visual Studio 2022 LocalDB Runtime component (Microsoft.VisualStudio.Component.SQL.LocalDB.Runtime); on a developer machine install SQL Server LocalDB (Express) first.'
}

function Invoke-SqlLocalDb {
    param([string]$Exe, [string[]]$Arguments)
    $out = & $Exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "SqlLocalDB.exe $($Arguments -join ' ') failed (exit $LASTEXITCODE): $out"
    }
    return ($out | Out-String)
}

function Wait-ForLocalDbInstance {
    param([string]$Exe, [string]$Name, [int]$Attempts = 90)
    # Bounded poll of real SqlLocalDB.exe info calls (each call has the
    # process's own bounded runtime); never a waiting command.
    for ($i = 1; $i -le $Attempts; $i++) {
        $out = & $Exe info $Name 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) {
            if ($out -match 'Status:\s+Running') { return $true }
        }
    }
    return $false
}

function Assert-TimeoutProbe {
    param([int]$Port)
    # One real time-limit check (contract B.3.1) against the deployed
    # jaSlowProbe query (timeout: 1, declared inline in the deployed config
    # by the -SqlServer mode): a recursive-CTE statement that runs far
    # longer than 1 second must be stopped by CommandTimeout and answer
    # 504 timeout. Real HTTP requests only, each with its own timeout.
    $base = "http://127.0.0.1:$Port/json_adapter.asp?name=jaSlowProbe&params=%7B%7D"
    $deadlineAttempts = 3
    $lastError = ''
    for ($attempt = 1; $attempt -le $deadlineAttempts; $attempt++) {
        try {
            $res = Invoke-WebRequest -Uri $base -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
            $body = [string]$res.Content
            $status = [int]$res.StatusCode
        } catch {
            $resp = $_.Exception.Response
            if ($resp) {
                $status = [int]$resp.StatusCode
                $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
                $body = $reader.ReadToEnd()
                $reader.Close()
            } else {
                $lastError = $_.Exception.Message
                continue
            }
        }
        if ($status -ne 504) {
            throw "time-limit probe: expected 504 timeout, got $status : $body"
        }
        if ($body -notmatch '"code"\s*:\s*"timeout"' -or $body -notmatch '"title"\s*:\s*"Query timeout"') {
            throw "time-limit probe: 504 body is not the timeout problem: $body"
        }
        Write-Host "time-limit probe: 504 timeout as expected (attempt $attempt)"
        return
    }
    throw "time-limit probe: no HTTP answer after $deadlineAttempts attempts ($lastError)"
}

$repoRoot = Get-RepoRoot
$instanceCreated = $false
$instanceStarted = $false
$exitCode = 1
try {
    Write-Host "repo: $repoRoot"
    $sqlLocalDbExe = Find-SqlLocalDbExe
    Write-Host "SqlLocalDB.exe: $sqlLocalDbExe"

    # --- LocalDB instance: create (idempotent), start, await Running ---
    # The create output follows Microsoft's documented pattern
    # (SqlLocalDB.exe create <name> 15.0, then an explicit start); a bare
    # create defaults the instance version, which can resolve to an
    # engine the image lacks, so pin the major version the runner ships.
    # -ErrorAction/wrapping: SqlLocalDB.exe's non-zero info exit writes a
    # NativeCommandError record under Stop when redirected; run the probes
    # with SilentlyContinue so the output + exit code drive the logic.
    $infoOut = & $sqlLocalDbExe info $InstanceName 2>&1 | Out-String
    $infoCode = $LASTEXITCODE
    if ($infoCode -ne 0) {
        $createOut = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('create', $InstanceName, '15.0')
        $instanceCreated = $true
        Write-Host "created LocalDB instance $InstanceName`: $createOut"
    }
    $infoOut = & $sqlLocalDbExe info $InstanceName 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "SqlLocalDB instance $InstanceName is not usable: $infoOut" }
    Write-Host "LocalDB instance $InstanceName info:`n$($infoOut | Out-String)"
    if ($infoOut -notmatch 'Status:\s+Running') {
        $startOut = & $sqlLocalDbExe start $InstanceName 2>&1 | Out-String
        $startCode = $LASTEXITCODE
        if ($startCode -ne 0) {
            # The recipe some images need before a first start: share the
            # instance (SQLOLEDB then connects through the named pipe and
            # auto-starts it), then start explicitly. Bounded real calls
            # only; a still-failing start keeps the full output in the log.
            Write-Host "start failed ($startCode): $startOut; retrying with an explicit share"
            $shareOut = & $sqlLocalDbExe share $InstanceName '(localdb)\' $InstanceName 2>&1 | Out-String
            $shareCode = $LASTEXITCODE
            Write-Host "share output (exit $shareCode): $shareOut"
            $startOut2 = & $sqlLocalDbExe start $InstanceName 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) {
                throw "LocalDB instance $InstanceName could not be started. First start: $startOut | share: $shareOut | second start: $startOut2"
            }
            Write-Host "started LocalDB instance $InstanceName after share: $startOut2"
        }
        $instanceStarted = $true
    }
    if (-not (Wait-ForLocalDbInstance -Exe $sqlLocalDbExe -Name $InstanceName)) {
        throw "LocalDB instance $InstanceName did not reach Running after polling SqlLocalDB.exe info"
    }
    Write-Host "LocalDB instance $InstanceName running"

    # --- The suite (SQLite script in -SqlServer mode) ---
    $runnerScript = Join-Path $PSScriptRoot 'run-asp-conformance.ps1'
    if (-not $runnerScript) { $runnerScript = Join-Path $repoRoot 'conformance\asp-site\run-asp-conformance.ps1' }
    $innerArgs = @(
        '-ExecutionPolicy', 'Bypass', '-File', $runnerScript,
        '-WorkDir', $WorkDir, '-Port', [string]$Port, '-SqlServer',
        '-LocalDbInstance', $InstanceName
    )
    if ($KeepSite) { $innerArgs += '-KeepSite' }
    Write-Host "running: powershell.exe $($innerArgs -join ' ')"
    & powershell.exe @innerArgs
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        Write-Host "run-asp-conformance.ps1 (-SqlServer) exit code: $exitCode"
        throw "conformance suite failed against SQL Server (exit $exitCode)"
    }

    # --- One real time-limit check ---
    Assert-TimeoutProbe -Port $Port
    $exitCode = 0
} catch {
    Write-Host "run-asp-conformance-sqlserver.ps1 failed: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    # Stop the instance we started/created; LocalDB deletes an instance's
    # files with it, and the scratch databases live under the instance
    # folder, so nothing leaks between runs (a re-run recreates from zero,
    # exactly like the SQLite run's fresh database files).
    try {
        if ($instanceStarted) {
            & $sqlLocalDbExe stop $InstanceName 2>$null | Out-Null
            Write-Host "stopped LocalDB instance $InstanceName"
        }
        if ($instanceCreated) {
            # A shared instance must be unshared before it can be deleted.
            & $sqlLocalDbExe unshare $InstanceName 2>$null | Out-Null
            & $sqlLocalDbExe delete $InstanceName 2>$null | Out-Null
            Write-Host "deleted LocalDB instance $InstanceName"
        }
    } catch { }
}

exit $exitCode
