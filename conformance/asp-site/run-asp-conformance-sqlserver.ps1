<#
.SYNOPSIS
  Runs the shared conformance suite (conformance/run-http.mjs) against the
  Classic ASP adapter on IIS Express + SQL Server Express (SQLEXPRESS),
  plus one real-time-limit check (a statement stopped by its configured
  limit must answer 504 timeout).

.DESCRIPTION
  The SQL Server counterpart of run-asp-conformance.ps1 (which runs the same
  suite on SQLite through ODBC). It reuses that script's scratch-site build
  by invoking it in its -SqlServer mode: the generated config keeps the
  offset_fetch paging dialect (no "limit" rewrite), the reset page executes
  conformance/test/conformance-schema-sqlserver.sql, and both connections
  point at localhost\SQLEXPRESS through SQLOLEDB.

  The windows-2022 runner image ships no usable SQL Server engine: its
  Visual Studio 2022 LocalDB Runtime carries SqlLocalDB.exe and LocalDB
  engine binaries but no LocalDB registry keys, so (localdb)\ connections
  are refused and instance starts spawn nothing (established by runs
  2-15). This script therefore installs SQL Server 2022 Express as a
  named instance (SQLEXPRESS) from a pinned, checksummed source when
  SQLEXPRESS does not already answer: SQLEXPR_x64_ENU.exe 16.0.1000.6
  (direct media URL and SHA-256 from the SSEI bootstrapper's embedded
  manifest, verified before it runs), extracted with /q /x, then a silent
  setup.exe install (/IACCEPTSQLSERVERLICENSETERMS). A runner whose
  SQLEXPRESS already answers skips the install.

  With the engine answering, the wrapper creates the ja_conf_main /
  ja_conf_other databases, then delegates the suite build to
  run-asp-conformance.ps1 -SqlServer. The reset page drops and recreates
  every table before each case, so the databases need no cleanup. The
  SQLEXPRESS service is stopped at the end only when this script's install
  started it. Startup is awaited with bounded polls of real connections;
  no waiting command is used anywhere.

  After the suite passes, one extra probe exercises a real time limit
  (contract B.3.1): a slow statement against a query configured with
  timeout: 1 must be stopped by CommandTimeout and answer 504 timeout.
  The probe query is declared inline in the deployed config only (never
  in the shared manifest, so the other adapters and the SQLite run are
  untouched) and is driven through a tiny Node script that asserts status
  504, code timeout and title Query timeout.

.PARAMETER WorkDir
  Scratch directory for the site, logs and downloads.
  Must be outside the repository.

.PARAMETER Port
  TCP port for the 127.0.0.1 binding.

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
    [switch]$KeepSite
)

$ErrorActionPreference = 'Stop'
# The instance name is fixed: SQLEXPRESS, the standard Express named
# instance. The data source every connection below (and the deployed
# config) uses is localhost\SQLEXPRESS.
$script:InstanceName = 'SQLEXPRESS'
$script:DataSource = 'localhost\SQLEXPRESS'

function Get-RepoRoot {
    # conformance/asp-site/run-asp-conformance-sqlserver.ps1 -> repo root.
    $here = $PSScriptRoot
    if (-not $here) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Resolve-Path (Join-Path $here '..\..')).Path
}

function Test-SqlServerConnection {
    param(
        [string]$Database = 'master',
        [int]$Attempts = 6,
        [switch]$CreateDatabases
    )
    # Bounded retry of real SQLOLEDB connections (each with its own
    # connect timeout), never a waiting command. With -CreateDatabases
    # the probe runs CREATE DATABASE for ja_conf_main / ja_conf_other
    # (idempotent) before answering, so the suite's databases exist
    # before IIS starts.
    $connStr = "Provider=SQLOLEDB;Data Source=$script:DataSource;Initial Catalog=$Database;Integrated Security=SSPI;Connect Timeout=10;"
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            $conn = New-Object System.Data.OleDb.OleDbConnection($connStr)
            $conn.Open()
            if ($CreateDatabases) {
                foreach ($dbName in @('ja_conf_main', 'ja_conf_other')) {
                    $cmd = $conn.CreateCommand()
                    $cmd.CommandText = "IF DB_ID(N'$dbName') IS NULL CREATE DATABASE [$dbName];"
                    $cmd.ExecuteNonQuery() | Out-Null
                }
                Write-Host "databases ja_conf_main/ja_conf_other ensured"
            }
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = 'SELECT @@VERSION'
            $versionText = [string]$cmd.ExecuteScalar()
            $conn.Close()
            Write-Host "SQLOLEDB probe ok (attempt $attempt): $($versionText.Split([Environment]::NewLine)[0])"
            return $true
        } catch {
            Write-Host "SQLOLEDB probe attempt $attempt failed: $($_.Exception.Message)"
        }
    }
    return $false
}

function Write-SqlServerDiagnostics {
    param([string]$Since)
    # Recent SQL Server / setup event-log entries: where a failed engine
    # start or install explains itself. Read-only and bounded.
    try {
        $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since; Level = 1, 2, 3 } -MaxEvents 40 -ErrorAction Stop
        foreach ($ev in $events) {
            $msg = ($ev.Message -replace '\s+', ' ').Trim()
            if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
            Write-Host "event [$($ev.TimeCreated)] provider=$($ev.ProviderName) id=$($ev.Id): $msg"
        }
    } catch {
        Write-Host "diagnostics: no Application events readable ($($_.Exception.Message))"
    }
    try {
        $sqlLog = Join-Path $env:ProgramData 'Microsoft\Microsoft SQL Server\MSSQL16.SQLEXPRESS\MSSQL\Log\ERRORLOG'
        if (-not (Test-Path $sqlLog)) {
            $sqlLog = Join-Path $env:ProgramFiles 'Microsoft SQL Server\MSSQL16.SQLEXPRESS\MSSQL\Log\ERRORLOG'
        }
        if (Test-Path $sqlLog) {
            Write-Host "--- tail of $sqlLog ---"
            Get-Content $sqlLog -Tail 60 | ForEach-Object { Write-Host $_ }
        } else {
            Write-Host "diagnostics: no SQLEXPRESS ERRORLOG found"
        }
    } catch {
        Write-Host "diagnostics: ERRORLOG unreadable ($($_.Exception.Message))"
    }
    try {
        Get-Service -Name 'MSSQL$SQLEXPRESS' -ErrorAction Stop |
            ForEach-Object { Write-Host "service $($_.Name): $($_.Status) (start type $($_.StartType))" }
    } catch {
        Write-Host "diagnostics: MSSQL`$SQLEXPRESS service not found ($($_.Exception.Message))"
    }
}

function Invoke-ExpressInstall {
    param([string]$WorkDir)
    # The pinned, checksummed full SQL Server 2022 Express installer
    # (SQLEXPR_x64_ENU.exe 16.0.1000.6, the media the SSEI bootstrapper
    # downloads; direct URL and SHA-256 from its embedded manifest,
    # verified before it runs): download once, extract with /q /x, then
    # a silent SQLEXPRESS installation via the extracted setup.exe,
    # which accepts the full switch set the SSEI bootstrapper rejected
    # (run 27).
    $bootUrl = 'https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLEXPR_x64_ENU.exe'
    $bootSha = '2E61C8BBDE6021F9026C54AD9DB4BBB1227E68761D4C00A6A50A2C70FE7AFE05'
    $downloadDir = Join-Path $WorkDir 'downloads'
    New-Item -ItemType Directory -Force $downloadDir | Out-Null
    $bootExe = Join-Path $downloadDir 'SQLEXPR_x64_ENU.exe'
    if ((Test-Path $bootExe) -and ((Get-FileHash $bootExe -Algorithm SHA256).Hash -eq $bootSha)) {
        Write-Host "reusing verified SQLEXPR_x64_ENU.exe"
    } else {
        & curl.exe -L --fail --silent --show-error -o $bootExe $bootUrl
        if ($LASTEXITCODE -ne 0) { throw "SQLEXPR download failed: $bootUrl" }
        $actual = (Get-FileHash $bootExe -Algorithm SHA256).Hash
        if ($actual -ne $bootSha) {
            throw "SHA-256 mismatch for $bootUrl : expected $bootSha, got $actual (refusing to run it)"
        }
        Write-Host "downloaded and verified SQLEXPR_x64_ENU.exe sha256=$actual"
    }

    # /q /x:<dir> extracts the self-extracting installer without any
    # dialog (a bare /x hung run 29 headless).
    $extractDir = Join-Path $downloadDir 'SQLEXPR-extracted'
    New-Item -ItemType Directory -Force $extractDir | Out-Null
    $setupExe = Join-Path $extractDir 'setup.exe'
    if (-not (Test-Path $setupExe)) {
        Write-Host "extracting SQLEXPR_x64_ENU.exe to $extractDir (/q /x)..."
        $extractProc = Start-Process -FilePath $bootExe -ArgumentList ('/q /x:"' + $extractDir + '"') -NoNewWindow -PassThru -Wait
        Write-Host "extract exit: $($extractProc.ExitCode)"
        if (-not (Test-Path $setupExe)) {
            $foundSetup = Get-ChildItem $extractDir -Recurse -Filter 'setup.exe' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
            if ($foundSetup) { $setupExe = $foundSetup }
        }
        if (-not (Test-Path $setupExe)) { throw "extraction produced no setup.exe under $extractDir (exit $($extractProc.ExitCode))" }
    }
    Write-Host "setup.exe: $setupExe sha256=$((Get-FileHash $setupExe -Algorithm SHA256).Hash)"

    # A named-instance Express engine. /IACCEPTSQLSERVERLICENSETERMS is
    # required for a silent install; /UPDATEENABLED=0 keeps it offline
    # (no update download); TCP is enabled so localhost\SQLEXPRESS
    # resolves by name as well as by pipe.
    $installLogDir = Join-Path $downloadDir 'install-logs'
    New-Item -ItemType Directory -Force $installLogDir | Out-Null
    $setupArgs = '/Q /IACCEPTSQLSERVERLICENSETERMS /ACTION=Install /FEATURES=SQLEngine /INSTANCENAME=SQLEXPRESS ' +
        '/SQLSVCACCOUNT="NT AUTHORITY\SYSTEM" /SQLSYSADMINACCOUNTS="BUILTIN\Administrators" ' +
        '/TCPENABLED=1 /UPDATEENABLED=0'
    Write-Host "installing SQL Server Express SQLEXPRESS (silent): $setupExe $setupArgs"
    $installOutFile = Join-Path $downloadDir 'express-install.out.txt'
    $installErrFile = Join-Path $downloadDir 'express-install.err.txt'
    $installProc = Start-Process -FilePath $setupExe -ArgumentList $setupArgs `
        -RedirectStandardOutput $installOutFile -RedirectStandardError $installErrFile `
        -NoNewWindow -PassThru -Wait
    Write-Host "express install exit: $($installProc.ExitCode)"
    foreach ($capFile in @($installOutFile, $installErrFile)) {
        if (Test-Path $capFile) {
            $capText = Get-Content $capFile -Raw -ErrorAction SilentlyContinue
            if ($capText) { Write-Host "--- $capFile ---`n$capText" }
        }
    }
    Get-ChildItem $installLogDir -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  install log: $($_.FullName) ($($_.Length) bytes)" }
    if ($installProc.ExitCode -ne 0) {
        foreach ($logName in @('Summary.txt', 'Detail.txt')) {
            $logPath = Join-Path $installLogDir $logName
            if (Test-Path $logPath) {
                Write-Host "--- tail of $logPath ---
"
                Get-Content $logPath -Tail 60 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
            }
        }
        $svcNow = Get-Service -Name 'MSSQL$SQLEXPRESS' -ErrorAction SilentlyContinue
        if ($svcNow) { Write-Host "service MSSQL`$SQLEXPRESS after failed install: $($svcNow.Status)" }
        throw "Express SQLEXPRESS install failed (exit $($installProc.ExitCode)); logs under $installLogDir and the setup output above"
    }
    Write-Host "Express SQLEXPRESS installed."
}

$repoRoot = Get-RepoRoot
$instanceStarted = $false
$exitCode = 1
try {
    Write-Host "repo: $repoRoot"
    Write-Host "data source: $script:DataSource"
    $runStart = (Get-Date).AddMinutes(-2)
    Write-Host "whoami: $((& whoami 2>&1 | Out-String).Trim()) USERPROFILE=$env:USERPROFILE"

    # --- Engine: SQLEXPRESS must answer connections ---
    # Probe first; only when nothing answers do we install. A runner
    # whose SQLEXPRESS already responds skips the install entirely.
    if (-not (Test-SqlServerConnection -Database master -Attempts 3)) {
        Write-Host "SQLEXPRESS not answering; installing pinned SQL Server 2022 Express (SQLEXPRESS)"
        try {
            Invoke-ExpressInstall -WorkDir $WorkDir
        } catch {
            # A setup timeout can still leave a working engine behind;
            # probe before declaring the install failed.
            Write-Host "install reported failure ($($_.Exception.Message)); probing for a usable SQLEXPRESS anyway"
            if (-not (Test-SqlServerConnection -Database master -Attempts 30)) {
                Write-SqlServerDiagnostics -Since $runStart
                throw
            }
            Write-Host "SQLEXPRESS answers despite the install report; continuing"
        }
        if (-not (Test-SqlServerConnection -Database master -Attempts 30)) {
            Write-SqlServerDiagnostics -Since $runStart
            throw "SQLEXPRESS installed but does not answer connections after bounded retries; see diagnostics above."
        }
        $instanceStarted = $true
    }
    Write-Host "SQLEXPRESS answering connections"

    # --- Databases: create ja_conf_main / ja_conf_other if absent ---
    if (-not (Test-SqlServerConnection -Database master -Attempts 6 -CreateDatabases)) {
        Write-SqlServerDiagnostics -Since $runStart
        throw "SQLEXPRESS answers but ja_conf_main/ja_conf_other could not be ensured; see diagnostics above."
    }

    # --- The suite (SQLite script in -SqlServer mode) ---
    $runnerScript = Join-Path $PSScriptRoot 'run-asp-conformance.ps1'
    if (-not $runnerScript) { $runnerScript = Join-Path $repoRoot 'conformance\asp-site\run-asp-conformance.ps1' }
    $innerArgs = @(
        '-ExecutionPolicy', 'Bypass', '-File', $runnerScript,
        '-WorkDir', $WorkDir, '-Port', [string]$Port, '-SqlServer'
    )
    if ($KeepSite) { $innerArgs += '-KeepSite' }
    Write-Host "running: powershell.exe $($innerArgs -join ' ')"
    # The suite script owns the IIS lifecycle (start, run, stop in its
    # finally block), so the time-limit probe must run while that script
    # has IIS up: launch it without waiting, poll the endpoint with real
    # requests until it answers, issue the probe, then wait for the
    # suite's exit code. The probe query (jaSlowProbe) is declared
    # inline in the deployed config, so it answers from the first
    # request the site serves, before or after the cases run.
    $suiteProc = Start-Process -FilePath 'powershell.exe' -ArgumentList ($innerArgs -join ' ') -NoNewWindow -PassThru
    $probeUrl = "http://127.0.0.1:$Port/json_adapter.asp?name=jaSlowProbe&params=%7B%7D"
    $probeDone = $false
    $lastProbe = 'no answer yet'
    for ($poll = 1; $poll -le 120 -and -not $probeDone; $poll++) {
        if ($suiteProc.HasExited) { break }
        try {
            $res = Invoke-WebRequest -Uri $probeUrl -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
            $body = [string]$res.Content
            $status = [int]$res.StatusCode
        } catch {
            $resp = $_.Exception.Response
            if ($resp) {
                $status = [int]$resp.StatusCode
                # PS 5.1's HttpWebResponse error stream: read via the
                # response's GetResponseStream only when it yields bytes;
                # a 504 problem body arrives on the error stream.
                try {
                    $stream = $resp.GetResponseStream()
                    $reader = New-Object System.IO.StreamReader($stream)
                    $body = $reader.ReadToEnd()
                    $reader.Close()
                } catch { $body = '' }
                if (-not $body) {
                    try { $body = [string]$_.ErrorDetails.Message } catch { $body = '' }
                }
            } else {
                $lastProbe = "poll ${poll}: no HTTP answer ($($_.Exception.Message))"
                continue
            }
        }
        $lastProbe = "poll ${poll}: status $status body $body"
        if ($status -eq 504 -and $body -match '"code"\s*:\s*"timeout"' -and $body -match '"title"\s*:\s*"Query timeout"') {
            Write-Host "time-limit probe: 504 timeout as expected (poll $poll)"
            $probeDone = $true
            break
        }
        if ($status -eq 200) {
            throw "time-limit probe: jaSlowProbe answered 200 (not stopped by its 1s limit): $body"
        }
        Write-Host "time-limit probe $lastProbe"
    }
    $suiteProc.WaitForExit()
    # Start-Process without -Wait leaves ExitCode empty in this host
    # (run 35 read -1 for a passing suite); fall back to the runner's
    # own summary line in its log when the code is unreadable.
    $suiteProc.Refresh()
    $exitCode = $suiteProc.ExitCode
    if ($null -eq $exitCode -or $exitCode -eq -1) {
        $runnerLog = Join-Path $WorkDir 'logs\run-http.log'
        $runnerText = ''
        if (Test-Path $runnerLog) { $runnerText = Get-Content $runnerLog -Raw -ErrorAction SilentlyContinue }
        if ($runnerText -match 'conformance: \d+ cases passed') {
            Write-Host "suite exit code unreadable; runner log reports all cases passed"
            $exitCode = 0
        } else {
            $exitCode = 1
        }
    }
    if (-not $probeDone) {
        throw "time-limit probe: no 504 timeout answer while the suite ran (suite exit $exitCode; last: $lastProbe)"
    }
    if ($exitCode -ne 0) {
        Write-Host "run-asp-conformance.ps1 (-SqlServer) exit code: $exitCode"
        throw "conformance suite failed against SQL Server (exit $exitCode)"
    }
    $exitCode = 0
} catch {
    Write-Host "run-asp-conformance-sqlserver.ps1 failed: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    # Stop the SQLEXPRESS service only when this script's install
    # started it; a pre-existing service is left as found. The suite's
    # databases persist in the instance by design: the reset page drops
    # and recreates every table before each case, exactly as the SQLite
    # run recreates its database files.
    try {
        if ($instanceStarted) {
            $svc = Get-Service -Name 'MSSQL$SQLEXPRESS' -ErrorAction SilentlyContinue
            if ($svc -and $svc.Status -eq 'Running') {
                Stop-Service -Name 'MSSQL$SQLEXPRESS' -Force -ErrorAction SilentlyContinue
                Write-Host "stopped service MSSQL`$SQLEXPRESS"
            }
        }
    } catch { }
}

exit $exitCode
