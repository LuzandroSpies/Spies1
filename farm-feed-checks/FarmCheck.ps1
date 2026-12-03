<#
.SYNOPSIS
    Daily feed check that runs ON THE FARMER'S PC.

.DESCRIPTION
    Lives in <farm's Box folder>\_FarmCheck\ so Box Drive syncs it to the farm PC - nothing to install.
    During the TeamViewer session, double-click Run-FarmCheck.bat (or let a scheduled task run it).

    It checks: today's feed file arrived on time, the feed values are sensible, nothing changed
    wildly since yesterday, DelPro / AfiFarm picked the file up, the farm software and its
    database service are running, and there's disk space.

    The result is shown on screen AND saved to _FarmCheck\reports\, which Box syncs back to the
    office, where Build-DailySummary.ps1 collects every farm into one report.

.PARAMETER ConfigPath
    Defaults to farm-config.json next to this script.
.PARAMETER Now
    Pretend it is this date/time (for testing).
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'farm-config.json'),
    [datetime]$Now = (Get-Date)
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FarmCheck.Core.ps1')
$ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)

try {
    $config = Read-JsonConfig $ConfigPath
}
catch {
    Write-Host "CANNOT START: $($_.Exception.Message)" -ForegroundColor Red
    exit 2
}

# _FarmCheck sits inside the farm's Box folder; relative paths in the config start from there.
$toolDir = Split-Path ([IO.Path]::GetFullPath($ConfigPath)) -Parent
$farmFolder = Resolve-ConfigPath ([string](Get-Opt $config 'farmFolder' '..')) $toolDir
$reportDir = Join-Path $toolDir 'reports'

$report = Invoke-FarmChecks -Config $config -FarmFolder $farmFolder -StateDir $toolDir -Now $Now -Source 'farm-pc'

$base = Join-Path $reportDir ('{0}_farm-pc' -f $Now.ToString('yyyy-MM-dd'))
Write-JsonFile $report "$base.json"
[IO.File]::WriteAllText("$base.txt", (Format-ReportText $report), (New-Object Text.UTF8Encoding $false))

# Tidy up old reports.
$keep = [int](Get-Opt $config 'keepHistoryDays' 30)
$cutoff = $Now.Date.AddDays(-$keep).ToString('yyyy-MM-dd')
Get-ChildItem -LiteralPath $reportDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(\d{4}-\d{2}-\d{2})_' -and $Matches[1] -lt $cutoff } |
    Remove-Item -Force -ErrorAction SilentlyContinue

$sent = Send-ReportToDashboard $report ([string](Get-Opt $config 'dashboardUrl' '')) ([string](Get-Opt $config 'farmKey' ''))
Write-JsonFile $sent (Join-Path $reportDir 'last-upload.json')

Show-Report $report
Write-Host ('[{0,-4}] ' -f $sent.status) -ForegroundColor (Get-StatusColor $sent.status) -NoNewline
Write-Host "$($sent.name): $($sent.message)"
Write-Host "Saved to $base.txt" -ForegroundColor DarkGray

switch ($report.overall) { 'FAIL' { exit 1 } default { exit 0 } }
