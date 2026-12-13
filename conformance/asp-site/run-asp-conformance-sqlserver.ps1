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

  SQL Server comes from the runner image where it can: the GitHub
  windows-2022 image's Visual Studio 2022 carries the LocalDB Runtime
  component's SqlLocalDB.exe (Microsoft SQL Server\150\Tools\Binn,
  15.0.4382.1) — but, verified by the inventory dump below, that copy
  ships WITHOUT its engine binaries (no sqlservr.exe beside it, no
  LocalDB registry keys), so its start spawns nothing and connections
  are refused. When no engine is present this script therefore installs
  one from a pinned, checksummed source: the SQL Server 2022 Express
  bootstrapper (SQL2022-SSEI-Expr.exe 16.2607.0.1, SHA-256 pinned in
  Invoke-ExpressInstall), a silent per-user LocalDB installation that
  needs no administrator rights. With an engine present the install is
  skipped. The script then creates/starts the MSSQLLocalDB instance,
  probes a real SQLOLEDB connection, lets SQLOLEDB auto-create the
  ja_conf_main / ja_conf_other databases on first connect, and stops
  the instance afterwards. Instance startup is awaited with bounded
  polls of real SqlLocalDB.exe and connection calls; no waiting
  command is used anywhere.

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
  LocalDB instance name (default MSSQLLocalDB, the instance LocalDB
  creates automatically on first connect; the pre-created instance the
  runner image already carries, so no create is needed there).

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
    [string]$InstanceName = 'MSSQLLocalDB',
    [switch]$KeepSite
)

$ErrorActionPreference = 'Stop'
# SqlLocalDB.exe writes its diagnostics to stderr and exits non-zero on
# failure. Every SqlLocalDB.exe call below goes through Invoke-SqlLocalDb,
# which runs it via Start-Process with stdout/stderr redirected to files:
# PowerShell's own native-command error handling (Error records for stderr
# lines under Stop, even piped through Out-String) otherwise aborts the
# flow at the first non-zero probe and swallows the create/start output.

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
    param(
        [string]$Exe,
        [string[]]$Arguments,
        [switch]$AllowFailure
    )
    # One SqlLocalDB.exe run with its output captured to files (see the
    # header note). Returns @{ ExitCode; Output } with stdout+stderr
    # combined; throws on a non-zero exit unless -AllowFailure.
    $tmpDir = $script:SqlLocalDbOutDir
    if (-not $tmpDir) {
        $tmpDir = Join-Path $env:TEMP ('ja-sqllocaldb-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Force $tmpDir | Out-Null
        $script:SqlLocalDbOutDir = $tmpDir
    }
    $outFile = Join-Path $tmpDir 'out.txt'
    $errFile = Join-Path $tmpDir 'err.txt'
    $quoted = @()
    foreach ($arg in $Arguments) {
        if ($arg -match '[\s"]') { $quoted += '"' + ($arg -replace '"', '\"') + '"' }
        else { $quoted += $arg }
    }
    $proc = Start-Process -FilePath $Exe -ArgumentList ($quoted -join ' ') `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile `
        -NoNewWindow -PassThru -Wait
    $output = ''
    if (Test-Path $outFile) { $output += (Get-Content $outFile -Raw) }
    if (Test-Path $errFile) { $output += (Get-Content $errFile -Raw) }
    $result = @{ ExitCode = $proc.ExitCode; Output = $output.Trim() }
    if ($result.ExitCode -ne 0 -and -not $AllowFailure) {
        throw "SqlLocalDB.exe $($Arguments -join ' ') failed (exit $($result.ExitCode)): $output"
    }
    return $result
}

function Wait-ForLocalDbInstance {
    param([string]$Exe, [string]$Name, [int]$Attempts = 30)
    # Bounded poll of real SqlLocalDB.exe info calls (each call has the
    # process's own bounded runtime); never a waiting command.
    for ($i = 1; $i -le $Attempts; $i++) {
        $res = Invoke-SqlLocalDb -Exe $Exe -Arguments @('info', $Name) -AllowFailure
        if ($res.ExitCode -eq 0 -and $res.Output -match '(?m)^State:\s+Running') { return $true }
    }
    return $false
}

function Test-LocalDbConnection {
    param([string]$InstanceName, [int]$Attempts = 6)
    # Bounded retry of real SQLOLEDB connections (each with its own
    # connect timeout), never a waiting command. A successful connect
    # also auto-creates the instance (MSSQLLocalDB) and the ja_conf_main
    # database, and holds the engine up for the probe's duration.
    $connStr = "Provider=SQLOLEDB;Data Source=(localdb)\$InstanceName;Initial Catalog=ja_conf_main;Integrated Security=SSPI;Connect Timeout=10;"
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            $conn = New-Object System.Data.OleDb.OleDbConnection($connStr)
            $conn.Open()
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

function Write-LocalDbDiagnostics {
    param([string]$Since)
    # Recent SQL Server / LocalDB event-log entries: the only place a
    # LocalDB engine that starts and dies explains itself (startup errors,
    # service failures). Read-only and bounded.
    try {
        $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $Since; Level = 1, 2, 3 } -MaxEvents 40 -ErrorAction Stop
        foreach ($ev in $events) {
            $msg = ($ev.Message -replace '\s+', ' ').Trim()
            if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
            Write-Host "event [$($ev.TimeCreated)] provider=$($ev.ProviderName) id=$($ev.Id): $msg"
        }
    } catch {
        Write-Host "LocalDB diagnostics: no Application events readable ($($_.Exception.Message))"
    }
    try {
        $sqlLog = Join-Path $env:LOCALAPPDATA 'Microsoft\Microsoft SQL Server Local DB\Instances\MSSQLLocalDB\error.log'
        if (Test-Path $sqlLog) {
            Write-Host "--- tail of $sqlLog ---"
            Get-Content $sqlLog -Tail 60 | ForEach-Object { Write-Host $_ }
        } else {
            Write-Host "LocalDB diagnostics: no error.log at $sqlLog"
        }
    } catch {
        Write-Host "LocalDB diagnostics: error.log unreadable ($($_.Exception.Message))"
    }
}

function Test-EnginePresent {
    # True only when a LocalDB engine binary (sqlservr.exe) exists under
    # the SQL Server roots at all. The runner image ships SqlLocalDB.exe
    # alone (Tools\Binn, 2 files, no registry keys): its start spawns
    # nothing and every connection is refused, which runs 2-11 proved.
    # The engine-presence signal must NOT be narrowed to LocalDB paths:
    # a named-instance Express engine (MSSQLSERVER\Binn\sqlservr.exe)
    # also proves an engine exists, and such an engine makes an install
    # unnecessary only after a connection probe against it — so this
    # gate reports every sqlservr.exe found, and the caller decides.
    $roots = @(
        (Join-Path $env:ProgramFiles 'Microsoft SQL Server'),
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft SQL Server')
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $engines = @(Get-ChildItem $root -Recurse -Filter 'sqlservr.exe' -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty FullName)
        foreach ($enginePath in $engines) {
            $engineItem = Get-Item $enginePath -ErrorAction SilentlyContinue
            $engineVer = if ($engineItem) { $engineItem.VersionInfo.FileVersion } else { '?' }
            Write-Host "engine binary present: $enginePath version=$engineVer"
        }
        if ($engines) { return $true }
    }
    return $false
}

function Invoke-ExpressInstall {
    param([string]$WorkDir)
    # The pinned, checksummed SQL Server 2022 Express bootstrapper
    # (SQL2022-SSEI-Expr.exe 16.2607.0.1, Microsoft Download Center id
    # 108838, SHA-256 below, verified before it runs): download media,
    # then a silent per-user LocalDB-only install. This is the fallback
    # for runners whose image carries SqlLocalDB.exe without an engine;
    # the install is per-user (no administrator rights), registers the
    # engine keys, and needs no reboot.
    $bootUrl = 'https://download.microsoft.com/download/29654887-7cde-4397-bba3-d7f087970845/SQL2022-SSEI-Expr.exe'
    $bootSha = 'E2B8E8AAD30D8B1A1922C6C0976C806F0A2E08D04B2DE100A9D70B9F94750BB1'
    $downloadDir = Join-Path $WorkDir 'downloads'
    $mediaDir = Join-Path $downloadDir 'SQLEXPR'
    New-Item -ItemType Directory -Force $downloadDir, $mediaDir | Out-Null
    $bootExe = Join-Path $downloadDir 'SQL2022-SSEI-Expr.exe'
    if ((Test-Path $bootExe) -and ((Get-FileHash $bootExe -Algorithm SHA256).Hash -eq $bootSha)) {
        Write-Host "reusing verified SQL2022-SSEI-Expr.exe"
    } else {
        & curl.exe -L --fail --silent --show-error -o $bootExe $bootUrl
        if ($LASTEXITCODE -ne 0) { throw "bootstrapper download failed: $bootUrl" }
        $actual = (Get-FileHash $bootExe -Algorithm SHA256).Hash
        if ($actual -ne $bootSha) {
            throw "SHA-256 mismatch for $bootUrl : expected $bootSha, got $actual (refusing to run it)"
        }
        Write-Host "downloaded and verified SQL2022-SSEI-Expr.exe sha256=$actual"
    }

    $setupLog = Join-Path $downloadDir 'express-download-media.log'
    $mediaSetup = Join-Path $mediaDir 'setup.exe'
    if (-not (Test-Path $mediaSetup)) {
        Write-Host "downloading Express media (bootstrapper /ACTION=Download)..."
        # The bootstrapper is a GUI-subsystem stub that forks and returns
        # 0 immediately in headless runs; capture its stdout/stderr via
        # Start-Process (a direct & call loses both) and keep its exits.
        $bootOutFile = Join-Path $downloadDir 'bootstrapper-download.out.txt'
        $bootErrFile = Join-Path $downloadDir 'bootstrapper-download.err.txt'
        $bootArgs = '/quiet /ACTION=Download /MEDIAPATH="' + $mediaDir + '" /MEDIATYPE=Core /Language=en-US'
        Write-Host "bootstrapper args: $bootArgs"
        $bootProc = Start-Process -FilePath $bootExe -ArgumentList $bootArgs `
            -RedirectStandardOutput $bootOutFile -RedirectStandardError $bootErrFile `
            -NoNewWindow -PassThru -Wait
        Write-Host "media download exit: $($bootProc.ExitCode)"
        foreach ($capFile in @($bootOutFile, $bootErrFile)) {
            if (Test-Path $capFile) {
                $capText = Get-Content $capFile -Raw -ErrorAction SilentlyContinue
                if ($capText) { Write-Host "--- $capFile ---`n$capText" }
            }
        }
        # The bootstrapper forks its real work (the stub prints
        # "Downloading media..." and the parent exits while a child
        # downloads ~1.2 GB at a throttled rate): poll the media
        # directory with real file checks until setup.exe lands or the
        # bound runs out. Each pass paces itself with one real 30-second
        # range download from the bootstrapper URL — HEAD requests and
        # refused connections return in milliseconds and cannot pace
        # anything (360 HEADs took 12s in run 23).
        if (-not (Test-Path $mediaSetup)) {
            Write-Host "bootstrapper returned; polling for setup.exe under $mediaDir (bounded real file checks + paced downloads)"
            $paceFile = Join-Path $downloadDir 'media-download-pacing.bin'
            for ($poll = 1; $poll -le 120; $poll++) {
                if (Test-Path $mediaSetup) { break }
                $foundSetup = Get-ChildItem $mediaDir -Recurse -Filter 'setup.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($foundSetup) { $mediaSetup = $foundSetup.FullName; break }
                $curlOut = & curl.exe -L --fail --silent --show-error --max-time 30 -r 0-1048575 -o $paceFile $bootUrl 2>&1
                Remove-Item $paceFile -ErrorAction SilentlyContinue
                if ($LASTEXITCODE -ne 0) { Write-Host "media poll ${poll}: pacing download exit $LASTEXITCODE ($curlOut)" }
                if ($poll % 10 -eq 0) { Write-Host "media poll ${poll}: still downloading (setup.exe absent)" }
            }
            Write-Host "media poll done: setup at $mediaSetup exists=$(Test-Path $mediaSetup)"
        }
        if (-not (Test-Path $mediaSetup)) {
            $bootLogs = @()
            foreach ($searchRoot in @($env:TEMP, $env:RUNNER_TEMP, (Join-Path $env:ProgramData 'Microsoft\SqlServer'))) {
                if (-not $searchRoot) { continue }
                $bootLogs += Get-ChildItem $searchRoot -Recurse -Filter '*.log' -ErrorAction SilentlyContinue |
                    Where-Object { $_.FullName -match 'SQLServer|SqlLocalDB|SQLEXPR|setup|wmsetup' } |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 3
            }
            $bootLogs = @($bootLogs | Sort-Object LastWriteTime -Descending | Select-Object -First 3)
            foreach ($blog in $bootLogs) {
                Write-Host "--- tail of $($blog.FullName) ---"
                Get-Content $blog.FullName -Tail 60 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
            }
            Write-Host "media dir contents:"
            Get-ChildItem $mediaDir -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  $($_.FullName) ($($_.Length) bytes)" }
            Write-Host "searching for setup.exe under TEMP/RUNNER_TEMP/downloads parents:"
            foreach ($searchRoot in @($env:TEMP, $env:RUNNER_TEMP, (Split-Path -Parent $WorkDir))) {
                if (-not $searchRoot) { continue }
                Get-ChildItem $searchRoot -Recurse -Filter 'setup.exe' -ErrorAction SilentlyContinue | Select-Object -First 5 | ForEach-Object { Write-Host "  found: $($_.FullName) ($($_.Length) bytes)" }
            }
            foreach ($searchRoot in @($env:TEMP, $env:RUNNER_TEMP)) {
                if (-not $searchRoot) { continue }
                Get-ChildItem $searchRoot -Recurse -Filter '*.cab' -ErrorAction SilentlyContinue | Select-Object -First 5 | ForEach-Object { Write-Host "  cab: $($_.FullName) ($($_.Length) bytes)" }
            }
            Write-Host "processes matching SQL/setup/SSEI:"
            Get-Process -ErrorAction SilentlyContinue |
                Where-Object { $_.ProcessName -match 'SQL|setup|SSEI' } |
                ForEach-Object { Write-Host "  $($_.ProcessName) pid=$($_.Id) started=$($_.StartTime)" }
            $fullOut = Get-Content $bootOutFile -Raw -ErrorAction SilentlyContinue
            Write-Host "full bootstrapper stdout:`n$fullOut"
            Write-Host "newest files under TEMP (last 15):"
            Get-ChildItem $env:TEMP -Recurse -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 15 |
                ForEach-Object { Write-Host "  $($_.LastWriteTime) $($_.FullName) ($($_.Length) bytes)" }
            throw "Express media download produced no setup.exe under $mediaDir; see the bootstrapper output above"
        }
    }
    $setupExe = Get-ChildItem $mediaDir -Recurse -Filter 'setup.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $setupExe) { throw "setup.exe not found under $mediaDir after media download" }
    $setupSha = (Get-FileHash $setupExe -Algorithm SHA256).Hash
    Write-Host "media setup.exe: $setupExe sha256=$setupSha"

    $installLogDir = Join-Path $downloadDir 'install-logs'
    New-Item -ItemType Directory -Force $installLogDir | Out-Null
    $installArgs = @(
        '/Q', '/ACTION=Install', '/FEATURES=SQLEngine', '/INSTANCENAME=MSSQLLocalDB',
        '/SQLSVCACCOUNT="NT AUTHORITY\NETWORK SERVICE"', '/SQLSYSADMINACCOUNTS="BUILTIN\Administrators"',
        '/TCPENABLED=0', "/LOGPATH=`"$installLogDir`"", '/SUPPRESSREBOOT'
    )
    Write-Host "installing SQL Server Express LocalDB (silent): $setupExe $($installArgs -join ' ')"
    $installOutFile = Join-Path $downloadDir 'express-install.out.txt'
    $installErrFile = Join-Path $downloadDir 'express-install.err.txt'
    $installProc = Start-Process -FilePath $setupExe -ArgumentList ($installArgs -join ' ') `
        -RedirectStandardOutput $installOutFile -RedirectStandardError $installErrFile `
        -NoNewWindow -PassThru -Wait
    Write-Host "express install exit: $($installProc.ExitCode)"
    if ($installProc.ExitCode -ne 0) {
        throw "Express install failed (exit $($installProc.ExitCode)); logs under $installLogDir"
    }
    Write-Host "Express installed:"
    Get-ChildItem $installLogDir -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  install log: $($_.FullName) ($($_.Length) bytes)" }
}

function Write-LocalDbInventory {
    # What this runner actually has: every SqlLocalDB.exe copy with its
    # file version, the LocalDB registry keys, and whether the instance
    # folder exists. A SqlLocalDB.exe without its engine binaries (the
    # Tools-only layout) starts nothing, and this dump says so in one run.
    $copies = Get-ChildItem (Join-Path $env:ProgramFiles 'Microsoft SQL Server') -Recurse -Filter 'SqlLocalDB.exe' -ErrorAction SilentlyContinue
    foreach ($copy in $copies) {
        $ver = $copy.VersionInfo.FileVersion
        Write-Host "SqlLocalDB.exe copy: $($copy.FullName) version=$ver"
        $siblings = (Get-ChildItem $copy.DirectoryName -ErrorAction SilentlyContinue | Measure-Object).Count
        $engine = Join-Path $copy.DirectoryName 'sqlservr.exe'
        Write-Host "  files in dir: $siblings; sqlservr.exe alongside: $(Test-Path $engine)"
        Get-ChildItem $copy.DirectoryName -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "    dir file: $($_.Name) ($($_.Length) bytes)" }
    }
    foreach ($keyPath in @(
        'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Local DB\v15.0',
        'HKCU:\Software\Microsoft\Microsoft SQL Server\Local DB\v15.0\Instances\MSSQLLocalDB'
    )) {
        if (Test-Path $keyPath) {
            Write-Host "registry key exists: $keyPath"
            Get-ItemProperty $keyPath -ErrorAction SilentlyContinue | Out-String | Write-Host
        } else {
            Write-Host "registry key missing: $keyPath"
        }
    }
    $instanceDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Microsoft SQL Server Local DB\Instances\MSSQLLocalDB'
    Write-Host "instance dir $instanceDir exists: $(Test-Path $instanceDir)"
    if (Test-Path $instanceDir) {
        Get-ChildItem $instanceDir -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  instance file: $($_.Name) ($($_.Length) bytes)" }
    }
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
    # Diagnostics up front (cheap real calls): which user/context the
    # instance registry answers to, since LocalDB instances are per-user
    # and a mismatch would strand the IIS worker on another registry.
    $runStart = (Get-Date).AddMinutes(-2)
    $versionsRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('versions') -AllowFailure
    Write-Host "SqlLocalDB versions (exit $($versionsRes.ExitCode)):`n$($versionsRes.Output)"
    $instancesRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('info') -AllowFailure
    Write-Host "SqlLocalDB instances (exit $($instancesRes.ExitCode)):`n$($instancesRes.Output)"
    Write-Host "whoami: $((& whoami 2>&1 | Out-String).Trim()) USERPROFILE=$env:USERPROFILE"
    Write-LocalDbInventory

    # Probe the engine before anything else. The image's LocalDB binaries
    # exist but its registry keys do not (inventory above), so SQLOLEDB
    # cannot resolve the instance and every connection is refused. The
    # pinned Express install registers the keys (and lays down the 16.x
    # tools); run it before the first probe whenever no connection has
    # succeeded yet. A runner whose LocalDB already answers skips it:
    # the early probe below is the test, so try it first and install
    # only on failure.
    if (-not (Test-LocalDbConnection -InstanceName $InstanceName -Attempts 3)) {
        Write-Host "LocalDB not answering; installing pinned SQL Server 2022 Express (LocalDB) to register it"
        Invoke-ExpressInstall -WorkDir $WorkDir
        if (-not (Test-EnginePresent)) {
            throw "Express install completed but no sqlservr.exe appeared beside any SqlLocalDB.exe; see the install logs under $WorkDir\downloads"
        }
        # The install lays down its own SqlLocalDB.exe (160\Tools\Binn);
        # use the newest copy from here on so info/start/delete talk to
        # the installed engine's registry view.
        $sqlLocalDbExe = Find-SqlLocalDbExe
        Write-Host "LocalDB engine now present; SqlLocalDB.exe: $sqlLocalDbExe"
    }

    # Probe first, before any explicit start: connecting to an
    # auto-create instance (MSSQLLocalDB) creates and starts it, and the
    # engine stays up while clients are connected. On the runner image a
    # bare SqlLocalDB.exe start was observed to spawn the engine and
    # report Stopped seconds later (empty pipe name), so the connection
    # is the reliable start signal; the info poll below only confirms.
    if (Test-LocalDbConnection -InstanceName $InstanceName) {
        $instanceStarted = $true
        Write-Host "LocalDB instance $InstanceName answering connections"
    } else {
        Write-Host "SQLOLEDB probe failed before explicit start; falling through to create/start"
        Write-LocalDbDiagnostics -Since $runStart
    }

    # Existence must be judged by the printed text, never the exit code:
    # SqlLocalDB.exe info <name> exits 0 even for a missing instance
    # (printing "doesn't exist!"), which is what stranded the earlier
    # create branch. Instances are also per-user; the IIS Express worker
    # runs as this same runner user by default (anonymous authentication
    # with an empty userName inherits the process token), so the instance
    # created here is the one the adapter connects to.
    $infoRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('info', $InstanceName) -AllowFailure
    if ($infoRes.Output -match "doesn't exist") {
        $createRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('create', $InstanceName, '15.0') -AllowFailure
        Write-Host "create LocalDB instance $InstanceName (exit $($createRes.ExitCode)):`n$($createRes.Output)"
        if ($createRes.ExitCode -ne 0) {
            throw "SqlLocalDB create failed (exit $($createRes.ExitCode)): $($createRes.Output)"
        }
        $instanceCreated = $true
        $infoRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('info', $InstanceName) -AllowFailure
        if ($infoRes.Output -match "doesn't exist") {
            $listRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('info') -AllowFailure
            throw "SqlLocalDB instance $InstanceName still invisible after create. Instance list (exit $($listRes.ExitCode)):`n$($listRes.Output)"
        }
    }
    Write-Host "LocalDB instance $InstanceName info:`n$($infoRes.Output)"
    if ($infoRes.Output -notmatch '(?m)^State:\s+Running') {
        $startRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('start', $InstanceName) -AllowFailure
        if ($startRes.ExitCode -ne 0) {
            # The recipe some images need before a first start: share the
            # instance (SQLOLEDB then connects through the named pipe and
            # auto-starts it), then start explicitly. Bounded real calls
            # only; a still-failing start keeps the full output in the log.
            Write-Host "start failed ($($startRes.ExitCode)): $($startRes.Output); retrying with an explicit share"
            $shareRes = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('share', $InstanceName, '(localdb)\', $InstanceName) -AllowFailure
            Write-Host "share output (exit $($shareRes.ExitCode)): $($shareRes.Output)"
            $startRes2 = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('start', $InstanceName) -AllowFailure
            if ($startRes2.ExitCode -ne 0) {
                throw "LocalDB instance $InstanceName could not be started. First start: $($startRes.Output) | share: $($shareRes.Output) | second start: $($startRes2.Output)"
            }
            Write-Host "started LocalDB instance $InstanceName after share: $($startRes2.Output)"
        }
        $instanceStarted = $true
    }
    if (-not (Wait-ForLocalDbInstance -Exe $sqlLocalDbExe -Name $InstanceName)) {
        $lastInfo = Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('info', $InstanceName) -AllowFailure
        throw "LocalDB instance $InstanceName did not reach Running after polling SqlLocalDB.exe info. Last info (exit $($lastInfo.ExitCode)):`n$($lastInfo.Output)"
    }
    Write-Host "LocalDB instance $InstanceName running"

    # --- Final confirmation: the instance must actually answer ---
    # (The early probe above may already have succeeded; this re-check
    # covers the create/start path and keeps one gate before the suite.)
    if (-not (Test-LocalDbConnection -InstanceName $InstanceName)) {
        Write-LocalDbDiagnostics -Since $runStart
        throw "LocalDB instance $InstanceName reports Running but SQLOLEDB cannot connect after bounded retries."
    }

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
    # Stop the instance we started; delete one only when we created it
    # (the default MSSQLLocalDB instance is the image's own and stays).
    # The suite's databases (ja_conf_main / ja_conf_other) persist in the
    # instance across runs by design: the reset page drops and recreates
    # every table before each case, exactly as the SQLite run recreates
    # its database files, so no per-run database cleanup is needed.
    try {
        if ($instanceStarted) {
            Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('stop', $InstanceName) -AllowFailure | Out-Null
            Write-Host "stopped LocalDB instance $InstanceName"
        }
        if ($instanceCreated) {
            # A shared instance must be unshared before it can be deleted.
            Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('unshare', $InstanceName) -AllowFailure | Out-Null
            Invoke-SqlLocalDb -Exe $sqlLocalDbExe -Arguments @('delete', $InstanceName) -AllowFailure | Out-Null
            Write-Host "deleted LocalDB instance $InstanceName"
        }
    } catch { }
}

exit $exitCode
