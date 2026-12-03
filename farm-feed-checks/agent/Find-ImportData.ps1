<#
.SYNOPSIS
    One-time, READ-ONLY scan that finds where AfiControl / DelPro keep their import results
    (the data behind AfiControl > Reports > Data import and DelPro > ISO Error Monitoring).

.DESCRIPTION
    Changes nothing. It looks at:
      1. SQL Server databases on this PC (Windows login, SELECT queries only): tables whose names
         look like import / data exchange / ISO / event / error tables, and their newest rows.
      2. Log and text files in the Afimilk / DeLaval program folders changed in the last 3 days.
      3. Windows Application event log entries from Afimilk / DelPro in the last 3 days.
    The result is saved next to this script (discovery\) and sent to the farm feed website so the
    automatic Data import / ISO check can be set up for this farm.
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'farm-config.json'),
    [int]$Days = 3,
    [switch]$NoUpload
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'FarmCheck.Core.ps1')

$cfg = $null
if (Test-Path -LiteralPath $ConfigPath) { try { $cfg = Read-JsonConfig $ConfigPath } catch { $cfg = $null } }
$since = (Get-Date).AddDays(-$Days)
$tablePattern = '(?i)import|exchange|afifeed|iso|event|error|log|feed|invoer|ration|menu'
$folderPattern = '(?i)afi|delaval|delpro|alpro|iso|feed'
$maxText = 300

function Short([object]$v) {
    if ($null -eq $v -or $v -is [System.DBNull]) { return $null }
    if ($v -is [datetime]) { return $v.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) }
    if ($v -is [byte[]]) { return "<$($v.Length) bytes>" }
    $s = [string]$v
    if ($s.Length -gt $maxText) { $s = $s.Substring(0, $maxText) + '...' }
    return $s
}

function Invoke-Select([string]$ConnStr, [string]$Sql, [int]$MaxRows = 50) {
    if ($Sql -notmatch '^\s*SELECT\s') { throw 'only SELECT' }
    $conn = New-Object System.Data.SqlClient.SqlConnection $ConnStr
    try {
        $conn.Open()
        $cmd = $conn.CreateCommand(); $cmd.CommandText = $Sql; $cmd.CommandTimeout = 20
        $r = $cmd.ExecuteReader()
        $rows = New-Object System.Collections.ArrayList
        while ($r.Read() -and $rows.Count -lt $MaxRows) {
            $o = [ordered]@{}
            for ($i = 0; $i -lt $r.FieldCount; $i++) { $o[$r.GetName($i)] = Short $r.GetValue($i) }
            [void]$rows.Add([pscustomobject]$o)
        }
        $r.Close()
        return , $rows.ToArray()
    }
    finally { $conn.Dispose() }
}

Write-Host 'Scanning (read-only) - this can take a minute...' -ForegroundColor Cyan
$result = [ordered]@{
    kind       = 'discovery'
    farmName   = [string](Get-Opt $cfg 'farmName' $env:COMPUTERNAME)
    system     = [string](Get-Opt $cfg 'system' '')
    computer   = [string]$env:COMPUTERNAME
    scannedAt  = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    windowsDateFormat = [Globalization.CultureInfo]::CurrentCulture.DateTimeFormat.ShortDatePattern
    sql        = @()
    files      = @()
    events     = @()
    programs   = @()
    errors     = @()
}

# ---- installed programs (names only) ----
foreach ($key in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
    Get-ItemProperty $key -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match $folderPattern -or $_.DisplayName -match '(?i)SQL Server' } |
        ForEach-Object { $result.programs += [pscustomobject]@{ name = $_.DisplayName; version = $_.DisplayVersion; location = $_.InstallLocation } }
}

# ---- SQL Server ----
$instances = @()
foreach ($svc in @(Get-Service -Name 'MSSQL*' -ErrorAction SilentlyContinue)) {
    if ($svc.Name -eq 'MSSQLSERVER') { $instances += '.' }
    elseif ($svc.Name -like 'MSSQL$*') { $instances += '.\' + $svc.Name.Substring(6) }
}
$instances += '(localdb)\MSSQLLocalDB'
foreach ($inst in ($instances | Select-Object -Unique)) {
    Write-Host "  SQL: $inst"
    $base = "Server=$inst;Integrated Security=True;Connect Timeout=5;Application Name=FarmFeedCheck-Discovery"
    try { $dbs = Invoke-Select "$base;Database=master" "SELECT name, create_date FROM sys.databases WHERE database_id > 4" 200 }
    catch { $result.errors += "SQL $inst : $($_.Exception.Message)"; continue }
    foreach ($db in $dbs) {
        $cs = "$base;Database=$($db.name)"
        $entry = [ordered]@{ instance = $inst; database = $db.name; tables = @() }
        try {
            $tables = Invoke-Select $cs @"
SELECT s.name AS schemaName, t.name AS tableName, SUM(p.rows) AS rowCount
FROM sys.tables t JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0,1)
GROUP BY s.name, t.name ORDER BY t.name
"@ 2000
        }
        catch { $result.errors += "SQL $inst/$($db.name) : $($_.Exception.Message)"; continue }
        $entry.tableCount = @($tables).Count
        $entry.allTableNames = @($tables | ForEach-Object { "$($_.schemaName).$($_.tableName) ($($_.rowCount))" })
        foreach ($t in @($tables | Where-Object { $_.tableName -match $tablePattern } | Select-Object -First 40)) {
            $full = "[$($t.schemaName)].[$($t.tableName)]"
            $tInfo = [ordered]@{ table = "$($t.schemaName).$($t.tableName)"; rows = $t.rowCount; columns = @(); newest = @() }
            try {
                $cols = Invoke-Select $cs "SELECT c.name AS col, ty.name AS type FROM sys.columns c JOIN sys.types ty ON ty.user_type_id = c.user_type_id WHERE c.object_id = OBJECT_ID('$($full.Replace("'", "''"))') ORDER BY c.column_id" 200
                $tInfo.columns = @($cols | ForEach-Object { "$($_.col):$($_.type)" })
                $dateCol = @($cols | Where-Object { $_.type -match 'date|time' } | Select-Object -First 1)
                $order = ''
                if ($dateCol.Count -gt 0) { $order = " ORDER BY [$($dateCol[0].col)] DESC" }
                $tInfo.newest = Invoke-Select $cs "SELECT TOP 8 * FROM $full$order" 8
            }
            catch { $tInfo.error = $_.Exception.Message }
            $entry.tables += [pscustomobject]$tInfo
        }
        $result.sql += [pscustomobject]$entry
    }
}

# ---- log / text files in the farm software folders ----
Write-Host '  Files...'
$roots = @($env:ProgramData, $env:ProgramFiles, ${env:ProgramFiles(x86)}, 'C:\') | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
$appDirs = @()
foreach ($r in $roots) {
    $appDirs += @(Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $folderPattern })
}
foreach ($d in ($appDirs | Select-Object -Unique -First 20)) {
    $files = @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -ge $since -and $_.Extension -match '(?i)^\.(log|txt|xml|csv|err)$' } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 30)
    foreach ($f in $files) {
        $tail = @()
        try { $tail = @(Get-Content -LiteralPath $f.FullName -Tail 15 -ErrorAction Stop | ForEach-Object { Short $_ }) } catch { $tail = @("<$($_.Exception.Message)>") }
        $result.files += [pscustomobject]@{ path = $f.FullName; size = $f.Length; modified = Short $f.LastWriteTime; lastLines = $tail }
    }
}

# ---- Windows event log ----
Write-Host '  Event log...'
try {
    $result.events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } -MaxEvents 5000 -ErrorAction Stop |
            Where-Object { $_.ProviderName -match $folderPattern } | Select-Object -First 40 |
            ForEach-Object { [pscustomobject]@{ time = Short $_.TimeCreated; source = $_.ProviderName; level = $_.LevelDisplayName; message = Short $_.Message } })
}
catch { $result.errors += "Event log: $($_.Exception.Message)" }

# ---- save + send ----
$outDir = Join-Path $PSScriptRoot 'discovery'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$outFile = Join-Path $outDir ('discovery-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmm'))
$json = [pscustomobject]$result | ConvertTo-Json -Depth 10
[IO.File]::WriteAllText($outFile, $json, (New-Object Text.UTF8Encoding $false))
Write-Host "Saved to $outFile" -ForegroundColor DarkGray

$url = [string](Get-Opt $cfg 'dashboardUrl' ''); $key = [string](Get-Opt $cfg 'farmKey' '')
if (-not $NoUpload -and $url -and $key) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-RestMethod -Method Post -Uri ($url.TrimEnd('/') + '/api/discovery') -Body ([Text.Encoding]::UTF8.GetBytes($json)) `
            -ContentType 'application/json; charset=utf-8' -Headers @{ 'x-farm-key' = $key } -TimeoutSec 60 -UseBasicParsing
        if ($resp.ok) { Write-Host 'Sent to the website. Thank you - you can close this window.' -ForegroundColor Green }
        else { Write-Host "Website did not accept it: $($resp | ConvertTo-Json -Compress)" -ForegroundColor Yellow }
    }
    catch { Write-Host "Could not send to the website: $($_.Exception.Message). Please send the file above instead." -ForegroundColor Yellow }
}
Write-Host ("Found: {0} database(s), {1} file(s), {2} event(s), {3} problem(s) while scanning." -f @($result.sql).Count, @($result.files).Count, @($result.events).Count, @($result.errors).Count)
