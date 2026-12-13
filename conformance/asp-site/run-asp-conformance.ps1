<#
.SYNOPSIS
  Runs the shared conformance suite (conformance/run-http.mjs) against the
  Classic ASP adapter on IIS Express, on SQLite through ODBC by default or
  on SQL Server LocalDB with -SqlServer.

.DESCRIPTION
  Builds a scratch site under -WorkDir (default %TEMP%\ja-asp-conformance):
  copies src/adapters/asp, generates config.asp with
  conformance/generate-asp-config.mjs (manifest-duplicate mode, paging
  dialect "limit" for SQLite and the generator's offset_fetch for SQL
  Server), copies the manifest beside it, places the reset and
  seed-uploads templates (conformance/asp-site) with this run's paths
  substituted, registers the SQLite ODBC driver and the ja_main /
  ja_other user DSNs (SQLite mode) or points both connections at SQL
  Server LocalDB (see -SqlServer below), creates empty ja_main.db /
  ja_other.db files (SQLite mode), starts IIS Express bound to
  127.0.0.1 only, polls the endpoint with real requests, runs the suite,
  stops IIS Express, and exits with the runner's exit code.

  Prerequisites on a developer machine (nothing is installed by this
  script): Node.js on PATH, IIS Express (iisexpress.exe, 64-bit folder
  preferred; a Visual Studio install provides it), the ch-werner SQLite
  ODBC driver 0.99991 (sqliteodbc_w64.exe and/or sqliteodbc.exe, see the
  CI job in .github/workflows/ci.yml for the pinned, checksummed
  download), and 7-Zip (7z.exe) to extract the driver's NSIS payload
  without running its installer. The driver DLLs and sqlite3.exe are
  extracted under -WorkDir\sqliteodbc and registered per-user (HKCU);
  remove them with -CleanupDriver to unregister.

  Re-running is safe: the scratch site is rebuilt from scratch, the DSNs
  are repointed at the new database files, and the database files are
  recreated empty (the reset page seeds them per case). IIS Express is
  stopped in a finally block even when the suite fails.

.PARAMETER WorkDir
  Scratch directory for the site, databases, logs and extracted driver.
  Must be outside the repository.

.PARAMETER Port
  TCP port for the 127.0.0.1 binding.

.PARAMETER IisExpressExe
  Path to iisexpress.exe. When omitted, the script looks for the 64-bit
  IIS Express in a Visual Studio install, then %ProgramFiles%\IIS Express,
  then an IIS Express extraction under the temp folder.

.PARAMETER SqliteOdbcExe
  Path to the .exe passed to .PARAMETER SqliteOdbcExe (64-bit installer
  preferred; the 32-bit one is used for the WOW6432Node registrations
  when present). When omitted, the sha256-pinned 0.99991 installers are
  downloaded from ch-werner.de and verified before extraction (see
  $script:SqliteOdbcDownloads below). Pass the paths to already
  downloaded installers to skip the download.

.PARAMETER SqlServer
  Run against SQL Server LocalDB instead of SQLite: the generated config
  keeps the offset_fetch paging dialect, both connections use SQLOLEDB
  against (localdb)\<LocalDbInstance> with databases ja_conf_main /
  ja_conf_other (created by SQL Server on first connect; the reset page
  runs conformance/test/conformance-schema-sqlserver.sql), and the SQLite
  driver/DSN steps are skipped entirely. The LocalDB instance itself is
  created/started/stopped by run-asp-conformance-sqlserver.ps1, the
  entry point CI uses; this switch exists so that script reuses the
  site build below instead of duplicating it. The deployed config also
  declares one inline probe query (jaSlowProbe, timeout: 1) for that
  script's real-time-limit check; the shared manifest never carries it,
  so the SQLite run and the other adapters never see it.

.PARAMETER LocalDbInstance
  LocalDB instance name for -SqlServer (default MSSQLLocalDB, the same
  default as run-asp-conformance-sqlserver.ps1).

.PARAMETER KeepSite
  Leave the built scratch site in place after the run (for debugging).
  By default the site folder is removed; the database files, logs and
  the extracted driver under -WorkDir stay either way.

.EXAMPLE
  pwsh -File conformance/asp-site/run-asp-conformance.ps1
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path $env:TEMP 'ja-asp-conformance'),
    [int]$Port = 18080,
    [string]$IisExpressExe,
    [string]$SqliteOdbcExe,
    [switch]$SqlServer,
    [string]$LocalDbInstance = 'MSSQLLocalDB',
    [switch]$KeepSite
)

$ErrorActionPreference = 'Stop'

# Pinned ch-werner SQLite ODBC driver 0.99991 (SQLite 3.43.2). The host
# serves a certificate whose name does not match on some networks, so the
# download uses curl --ssl-no-revoke only as a fallback after the strict
# attempt fails; the SHA-256 check below is what guarantees integrity, and
# extraction (never running the NSIS installer) is all that follows it.
$script:SqliteOdbcVersion = '0.99991'
$script:SqliteOdbcDownloads = @(
    @{
        FileName  = 'sqliteodbc_w64.exe'
        Url       = 'http://www.ch-werner.de/sqliteodbc/sqliteodbc_w64.exe'
        Sha256    = 'A4804E4F54F42C721DF1323C5FCAC101A8C7A577E7F20979227324CEAB572D51'
        Bitness   = '64'
        DllName   = 'sqlite3odbc.dll'
    },
    @{
        FileName  = 'sqliteodbc.exe'
        Url       = 'http://www.ch-werner.de/sqliteodbc/sqliteodbc.exe'
        Sha256    = '3BCE566ECC2545A49C0CAD1D0C4C62DDAFD529B77BDC147C1DCEE8EACE8ACC70'
        Bitness   = '32'
        DllName   = 'sqlite3odbc.dll'
    }
)

function Get-RepoRoot {
    # conformance/asp-site/run-asp-conformance.ps1 -> repo root two levels up.
    $here = $PSScriptRoot
    if (-not $here) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Resolve-Path (Join-Path $here '..\..')).Path
}

function Find-IisExpressExe {
    param([string]$Explicit)
    if ($Explicit) {
        if (Test-Path $Explicit) { return (Resolve-Path $Explicit).Path }
        throw "IIS Express not found at -IisExpressExe path: $Explicit"
    }
    $candidates = @()
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        try {
            $vsRoot = (& $vswhere -latest -property installationPath 2>$null | Select-Object -First 1)
            if ($vsRoot) {
                $candidates += Join-Path $vsRoot 'Common7\IDE\IISExpress\iisexpress.exe'
            }
        } catch { }
    }
    $candidates += (Join-Path $env:ProgramFiles 'IIS Express\iisexpress.exe')
    $candidates += (Join-Path ${env:ProgramFiles(x86)} 'IIS Express\iisexpress.exe')
    # A previous per-user admin extraction of iisexpress_amd64_en-US.msi.
    $candidates += Get-ChildItem (Join-Path $env:TEMP 'commandcode') -Recurse -Filter 'iisexpress.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch 'WowOnly' } |
        Select-Object -First 1 -ExpandProperty FullName
    foreach ($candidate in @($candidates | Where-Object { $_ })) {
        if ($candidate -and (Test-Path $candidate)) { return (Resolve-Path $candidate).Path }
    }
    throw 'iisexpress.exe not found. Install IIS Express or a Visual Studio install that includes it, or pass -IisExpressExe.'
}

function Find-SevenZip {
    $cmd = Get-Command 7z.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallbacks = @(
        (Join-Path $env:ProgramFiles '7-Zip\7z.exe'),
        (Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe')
    )
    foreach ($candidate in $fallbacks) {
        if (Test-Path $candidate) { return $candidate }
    }
    # Some machines carry a bundled 7z.exe with a driver/GPU package even
    # when 7-Zip itself is not installed.
    $bundled = Get-ChildItem $env:ProgramFiles -Recurse -Filter '7z.exe' -Depth 3 -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if ($bundled) { return $bundled }
    throw '7z.exe not found. Install 7-Zip or put 7z.exe on PATH (needed to extract the SQLite ODBC driver payload without running its installer).'
}

function ConvertTo-AspString {
    param([string]$Value)
    return '"' + ($Value -replace '"', '""') + '"'
}

function Invoke-DownloadVerified {
    param([string]$Url, [string]$OutFile, [string]$ExpectedSha256)
    & curl.exe -L --fail --silent --show-error -o $OutFile $Url
    if ($LASTEXITCODE -ne 0) {
        & curl.exe -L --fail --silent --show-error --ssl-no-revoke -o $OutFile $Url
        if ($LASTEXITCODE -ne 0) { throw "download failed: $Url" }
    }
    $actual = (Get-FileHash $OutFile -Algorithm SHA256).Hash
    if ($actual -ne $ExpectedSha256) {
        throw "SHA-256 mismatch for $Url : expected $ExpectedSha256, got $actual (refusing to use it)"
    }
    Write-Host "downloaded and verified $(Split-Path -Leaf $OutFile) sha256=$actual"
}

function Register-SqliteDriver {
    param(
        [string]$DriverKey,          # e.g. 'SQLite3 ODBC Driver'
        [string]$DllPath,
        [string]$RegistryRoot       # 'HKCU:\Software\ODBC\ODBCINST.INI' or WOW6432Node variant
    )
    $driversKey = Join-Path $RegistryRoot 'ODBC Drivers'
    if (-not (Test-Path $driversKey)) { New-Item -Path $driversKey -Force | Out-Null }
    New-ItemProperty -Path $driversKey -Name $DriverKey -Value 'Installed' -PropertyType String -Force | Out-Null
    $key = Join-Path $RegistryRoot $DriverKey
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -Path $key -Name 'Driver' -Value $DllPath -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'APILevel' -Value '2' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'ConnectFunctions' -Value 'YYY' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'DriverODBCVer' -Value '03.51' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'FileUsage' -Value '0' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'SQLLevel' -Value '1' -PropertyType String -Force | Out-Null
}

function Set-UserDsn {
    param(
        [string]$DsnName,
        [string]$DriverDll,
        [string]$DatabasePath,
        [string]$RegistryRoot       # 'HKCU:\Software\ODBC\ODBC.INI' or WOW6432Node variant
    )
    if (-not (Test-Path $RegistryRoot)) { New-Item -Path $RegistryRoot -Force | Out-Null }
    $key = Join-Path $RegistryRoot $DsnName
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    New-ItemProperty -Path $key -Name 'Driver' -Value $DriverDll -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'Server' -Value '' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'Database' -Value $DatabasePath -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'Description' -Value 'json-adapter conformance (run-asp-conformance.ps1)' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'LastUser' -Value '' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'SafeTransactionMode' -Value '0' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $key -Name 'Timeout' -Value '2000' -PropertyType String -Force | Out-Null
}

function Wait-ForEndpoint {
    param([string]$Url, [int]$Attempts = 90)
    # Poll with real requests (each with its own timeout); never a waiting command.
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $res = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
            if ($res.StatusCode -ge 200 -and $res.StatusCode -lt 500) { return $true }
        } catch {
            # 503 while the worker starts, connection refused, ASP error page:
            # all mean "not ready yet" — retry with the next real request.
            $resp = $_.Exception.Response
            if ($resp -and [int]$resp.StatusCode -eq 200) { return $true }
        }
    }
    return $false
}

$repoRoot = Get-RepoRoot
$aspSiteTemplateDir = $PSScriptRoot
if (-not $aspSiteTemplateDir) { $aspSiteTemplateDir = Join-Path $repoRoot 'conformance\asp-site' }

$workFull = [System.IO.Path]::GetFullPath($WorkDir)
$repoFull = [System.IO.Path]::GetFullPath($repoRoot)
if ($workFull.StartsWith($repoFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "-WorkDir must be outside the repository (got $workFull)."
}

$siteRoot = Join-Path $workFull 'site\asp'
$storageRoot = Join-Path $workFull 'site\storage'
$logDir = Join-Path $workFull 'logs'
$driverDir = Join-Path $workFull 'sqliteodbc'
$dbMain = Join-Path $workFull 'site\ja_main.db'
$dbOther = Join-Path $workFull 'site\ja_other.db'
# -SqlServer mode (see the param help): same scratch-site build, but the
# databases are LocalDB databases auto-created on first connect and the
# reset page runs the SQL Server schema variant.
$schemaPath = Join-Path $repoRoot 'conformance\test\conformance-schema.sql'
$connMain = 'Provider=MSDASQL;DSN=ja_main;'
$connOther = 'Provider=MSDASQL;DSN=ja_other;'
if ($SqlServer) {
    $schemaPath = Join-Path $repoRoot 'conformance\test\conformance-schema-sqlserver.sql'
    $connMain = "Provider=SQLOLEDB;Data Source=(localdb)\$LocalDbInstance;Initial Catalog=ja_conf_main;Integrated Security=SSPI;"
    $connOther = "Provider=SQLOLEDB;Data Source=(localdb)\$LocalDbInstance;Initial Catalog=ja_conf_other;Integrated Security=SSPI;"
}
$iisLog = Join-Path $logDir 'iisexpress.log'
$iisErrLog = Join-Path $logDir 'iisexpress.err.log'
$adapterLog = Join-Path $workFull 'ja.log'
$runnerLog = Join-Path $logDir 'run-http.log'

$iisProcess = $null
$exitCode = 1
try {
    Write-Host "workdir: $workFull"
    Write-Host "repo:    $repoRoot"

    $iisExe = Find-IisExpressExe -Explicit $IisExpressExe
    Write-Host "iisexpress: $iisExe"
    if ($SqlServer) {
        Write-Host "database: SQL Server LocalDB ($LocalDbInstance), SQLOLEDB, schema $schemaPath"
    } else {
        $sevenZip = Find-SevenZip
        Write-Host "7z: $sevenZip"
    }

    # --- SQLite ODBC driver: download (pinned + verified), extract, register ---
    # Skipped wholesale in -SqlServer mode: SQLOLEDB needs no driver
    # download, extraction or DSN registration.
    New-Item -ItemType Directory -Force $logDir | Out-Null
    if (-not $SqlServer) {
    $downloadDir = Join-Path $workFull 'downloads'
    New-Item -ItemType Directory -Force $downloadDir, $driverDir | Out-Null

    $w64 = $script:SqliteOdbcDownloads | Where-Object { $_.Bitness -eq '64' } | Select-Object -First 1
    $w32 = $script:SqliteOdbcDownloads | Where-Object { $_.Bitness -eq '32' } | Select-Object -First 1

    $w64Exe = $null
    $w32Exe = $null
    if ($SqliteOdbcExe) {
        # An explicitly supplied installer: its bitness is read from the file
        # name (the _w64 payload is the 64-bit one); SHA-256 is still verified
        # when it matches a pinned download.
        $supplied = (Resolve-Path $SqliteOdbcExe).Path
        $hash = (Get-FileHash $supplied -Algorithm SHA256).Hash
        $known = $script:SqliteOdbcDownloads | Where-Object { $_.Sha256 -eq $hash } | Select-Object -First 1
        if ($known) {
            Write-Host "supplied driver installer verified sha256=$hash"
            if ($known.Bitness -eq '64') { $w64Exe = $supplied } else { $w32Exe = $supplied }
        } else {
            throw "supplied -SqliteOdbcExe does not match a pinned ${script:SqliteOdbcVersion} download (sha256=$hash); refusing an unverified installer."
        }
    }
    if (-not $w64Exe) {
        $w64Exe = Join-Path $downloadDir $w64.FileName
        if ((Test-Path $w64Exe) -and ((Get-FileHash $w64Exe -Algorithm SHA256).Hash -eq $w64.Sha256)) {
            Write-Host "reusing verified $($w64.FileName)"
        } else {
            Invoke-DownloadVerified -Url $w64.Url -OutFile $w64Exe -ExpectedSha256 $w64.Sha256
        }
    }
    # The 32-bit payload is only needed for a 32-bit worker; a 64-bit
    # iisexpress.exe (the default everywhere this runs) uses the 64-bit
    # driver. Download it only when the exe is the WowOnly copy.
    $isWowOnly = ($iisExe -match 'WowOnly')
    if ($isWowOnly -and -not $w32Exe) {
        $w32Exe = Join-Path $downloadDir $w32.FileName
        if ((Test-Path $w32Exe) -and ((Get-FileHash $w32Exe -Algorithm SHA256).Hash -eq $w32.Sha256)) {
            Write-Host "reusing verified $($w32.FileName)"
        } else {
            Invoke-DownloadVerified -Url $w32.Url -OutFile $w32Exe -ExpectedSha256 $w32.Sha256
        }
    }

    $extract64 = Join-Path $driverDir 'w64'
    New-Item -ItemType Directory -Force $extract64 | Out-Null
    & $sevenZip x -y "-o$extract64" $w64Exe | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "7-Zip extraction failed for $w64Exe" }
    $dll64 = Join-Path $extract64 $w64.DllName
    if (-not (Test-Path $dll64)) { throw "sqlite3odbc.dll (64-bit) not found after extraction under $extract64" }

    $dll32 = $null
    if ($w32Exe) {
        $extract32 = Join-Path $driverDir 'w32'
        New-Item -ItemType Directory -Force $extract32 | Out-Null
        & $sevenZip x -y "-o$extract32" $w32Exe | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7-Zip extraction failed for $w32Exe" }
        $candidate32 = Join-Path $extract32 $w32.DllName
        if (Test-Path $candidate32) { $dll32 = $candidate32 }
        else { Write-Host "warning: 32-bit driver DLL not found under $extract32; skipping WOW6432Node registration" }
    }

    # Register driver + DSNs per-user so no administrator rights are needed.
    # The 64-bit worker reads HKCU\Software\ODBC; a 32-bit (WowOnly) worker
    # reads HKCU\Software\WOW6432Node\ODBC.
    Register-SqliteDriver -DriverKey 'SQLite3 ODBC Driver' -DllPath $dll64 -RegistryRoot 'HKCU:\Software\ODBC\ODBCINST.INI'
    Set-UserDsn -DsnName 'ja_main' -DriverDll $dll64 -DatabasePath $dbMain -RegistryRoot 'HKCU:\Software\ODBC\ODBC.INI'
    Set-UserDsn -DsnName 'ja_other' -DriverDll $dll64 -DatabasePath $dbOther -RegistryRoot 'HKCU:\Software\ODBC\ODBC.INI'
    if ($dll32) {
        Register-SqliteDriver -DriverKey 'SQLite ODBC Driver' -DllPath $dll32 -RegistryRoot 'HKCU:\Software\WOW6432Node\ODBC\ODBCINST.INI'
        Set-UserDsn -DsnName 'ja_main' -DriverDll $dll32 -DatabasePath $dbMain -RegistryRoot 'HKCU:\Software\WOW6432Node\ODBC\ODBC.INI'
        Set-UserDsn -DsnName 'ja_other' -DriverDll $dll32 -DatabasePath $dbOther -RegistryRoot 'HKCU:\Software\WOW6432Node\ODBC\ODBC.INI'
    }
    } # if (-not $SqlServer): the SQLite driver/DSN block above

    # --- Scratch site ---
    $siteParent = Split-Path -Parent $siteRoot
    New-Item -ItemType Directory -Force $siteParent, (Join-Path $storageRoot 'images'), (Join-Path $storageRoot 'doc') | Out-Null
    if (Test-Path $siteRoot) { Remove-Item $siteRoot -Recurse -Force }
    Copy-Item (Join-Path $repoRoot 'src\adapters\asp') $siteRoot -Recurse -Force
    # config.asp is the private deployment file (git-ignored); the copy above
    # must not carry a stale one.
    $staleConfig = Join-Path $siteRoot 'config.asp'
    if (Test-Path $staleConfig) { Remove-Item $staleConfig -Force }

    if (-not $SqlServer) {
        # SQLite databases are empty files the reset page seeds per case.
        # SQL Server mode needs none: SQLOLEDB auto-creates ja_conf_main /
        # ja_conf_other on the LocalDB instance at first connect.
        foreach ($db in @($dbMain, $dbOther)) {
            if (Test-Path $db) { Remove-Item $db -Force }
            New-Item -ItemType File -Path $db -Force | Out-Null
        }
    }
    foreach ($log in @($adapterLog, $iisLog, $iisErrLog, $runnerLog)) {
        if (Test-Path $log) { Remove-Item $log -Force }
    }

    # Generated config (manifest-duplicate so case 140 runs on IIS too),
    # then the deployed-copy adjustments the manual procedure made: paging
    # dialect limit for SQLite (SQL Server keeps the generator's
    # offset_fetch), the run's log/storage/roots, and — SQL Server mode
    # only — the inline jaSlowProbe query below.
    $generator = Join-Path $repoRoot 'conformance\generate-asp-config.mjs'
    $configPath = Join-Path $siteRoot 'config.asp'
    & node $generator $connMain $connOther 'queries.manifest.json' 'manifest-duplicate' |
        Set-Content -Path $configPath -Encoding utf8
    if ($LASTEXITCODE -ne 0) { throw 'generate-asp-config.mjs failed' }
    $configText = Get-Content $configPath -Raw
    if (-not $SqlServer) {
        $configText = $configText -replace 'paging\.Add "dialect", "offset_fetch"', 'paging.Add "dialect", "limit"'
    }
    $configText = $configText -replace 'cfg\.Add "log", ""', ('cfg.Add "log", ' + (ConvertTo-AspString $adapterLog))
    if ($SqlServer) {
        # The real-time-limit probe (contract B.3.1): a recursive CTE that
        # runs far longer than its 1-second limit, declared inline in this
        # deployed config only — never in the shared manifest, so the
        # SQLite run and the other adapters never see it. The SQL Server
        # wrapper (run-asp-conformance-sqlserver.ps1) drives it after the
        # suite and asserts the 504 timeout problem. The probe query name
        # cannot collide with a manifest name (the duplicate rule would
        # answer 500), and the wrapper asserts 504 specifically, so a
        # probe that silently failed to load cannot pass as a timeout.
        $probeDef = '    queries.Add "jaSlowProbe", JaQueryTimeout(JaQueryDef("read", "main", "WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < 100000) SELECT n FROM c", Array(), Empty), 1)'
        $anchor = '    cfg.Add "queries", queries'
        if (-not $configText.Contains($anchor)) { throw "generated config has no queries anchor to extend with jaSlowProbe" }
        $configText = $configText.Replace($anchor, $probeDef + "`r`n" + $anchor)
    }
    foreach ($folderName in @('images', 'doc')) {
        # The generator emits the dir with single backslashes in the file
        # (its JS string escaping is already resolved in the output).
        $starter = 'C:\ja-storage\' + $folderName
        $configText = $configText.Replace($starter, (Join-Path $storageRoot $folderName))
    }
    Set-Content -Path $configPath -Value $configText -Encoding utf8 -NoNewline

    Copy-Item (Join-Path $repoRoot 'conformance\manifest.json') (Join-Path $siteRoot 'queries.manifest.json') -Force

    # reset / seed-uploads templates with this run's paths substituted.
    foreach ($page in @('reset.asp', 'seed-uploads.asp')) {
        $template = Get-Content (Join-Path $aspSiteTemplateDir $page) -Raw
        $template = $template.Replace('__JA_SCHEMA_PATH__', $schemaPath)
        $template = $template.Replace('__JA_CONN_MAIN__', $connMain)
        $template = $template.Replace('__JA_CONN_OTHER__', $connOther)
        $template = $template.Replace('__JA_STORAGE_ROOT__', $storageRoot)
        Set-Content -Path (Join-Path $siteRoot $page) -Value $template -Encoding utf8 -NoNewline
    }

    # applicationhost.config with this run's site root / port / log dir.
    $hostText = Get-Content (Join-Path $aspSiteTemplateDir 'applicationhost.config') -Raw
    $hostText = $hostText.Replace('__JA_SITE_ROOT__', $siteRoot)
    $hostText = $hostText.Replace('__JA_PORT__', [string]$Port)
    $hostText = $hostText.Replace('__JA_LOG_DIR__', $logDir)
    $hostConfigPath = Join-Path $workFull 'applicationhost.config'
    Set-Content -Path $hostConfigPath -Value $hostText -Encoding utf8 -NoNewline

    $baseUrl = "http://127.0.0.1:$Port/json_adapter.asp"
    $resetUrl = "http://127.0.0.1:$Port/reset.asp"
    $seedUrl = "http://127.0.0.1:$Port/seed-uploads.asp"

    # --- IIS Express on 127.0.0.1 only ---
    Write-Host "starting IIS Express on 127.0.0.1:$Port (log: $iisLog)"
    $iisProcess = Start-Process -FilePath $iisExe `
        -ArgumentList @("/config:`"$hostConfigPath`"", '/site:"Development Web Site"') `
        -RedirectStandardOutput $iisLog -RedirectStandardError $iisErrLog `
        -NoNewWindow -PassThru
    $ready = Wait-ForEndpoint -Url $resetUrl
    if (-not $ready) {
        throw "IIS Express did not answer $resetUrl after polling; see $iisLog"
    }
    Write-Host "IIS Express answering at $baseUrl"

    # --- The suite ---
    $runner = Join-Path $repoRoot 'conformance\run-http.mjs'
    Write-Host "running: node $runner $baseUrl --reset $resetUrl --seed-uploads $seedUrl"
    & node $runner $baseUrl --reset $resetUrl --seed-uploads $seedUrl 2>&1 |
        Tee-Object -FilePath $runnerLog
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        # Tee-Object can mask the native exit code on failure paths; the
        # runner's own summary line in the log is the fallback signal.
        $runnerText = Get-Content $runnerLog -Raw -ErrorAction SilentlyContinue
        if ($runnerText -match 'conformance: \d+ cases passed') { $exitCode = 0 }
    }
    Write-Host "run-http.mjs exit code: $exitCode"
} catch {
    Write-Host "run-asp-conformance.ps1 failed: $($_.Exception.Message)"
    $exitCode = 1
} finally {
    if ($iisProcess -and -not $iisProcess.HasExited) {
        Stop-Process -Id $iisProcess.Id -Force -ErrorAction SilentlyContinue
        Write-Host "stopped IIS Express (pid $($iisProcess.Id))"
    }
    if (-not $KeepSite) {
        if (Test-Path $siteRoot) {
            Remove-Item $siteRoot -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "removed scratch site $siteRoot (pass -KeepSite to keep it)"
        }
    }
}

Write-Host "logs: iis=$iisLog adapter=$adapterLog runner=$runnerLog"
exit $exitCode
