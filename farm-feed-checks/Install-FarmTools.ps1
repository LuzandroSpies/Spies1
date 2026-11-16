<#
.SYNOPSIS
    Puts (or updates) the farm check in every farm's Box folder. Run this in the office.

.DESCRIPTION
    For each farm in office-config.json it creates <farm folder>\_FarmCheck\ containing
    FarmCheck.ps1, FarmCheck.Core.ps1, Run-FarmCheck.bat and Install-DailySchedule.ps1 (always replaced with the latest
    version) and a farm-config.json from the DelPro / Afimilk template (only if there isn't one
    already - your settings are never overwritten). Box then syncs it to the farm PC.
#>
param([string]$ConfigPath = (Join-Path $PSScriptRoot 'office-config.json'))

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FarmCheck.Core.ps1')
$ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)

$cfg = Read-JsonConfig $ConfigPath
$cfgDir = Split-Path ([IO.Path]::GetFullPath($ConfigPath)) -Parent
$boxRoot = Resolve-ConfigPath ([string](Get-Opt $cfg 'boxRoot' '')) $cfgDir
if (-not $boxRoot -or -not (Test-Path -LiteralPath $boxRoot)) { throw "boxRoot not found: $boxRoot" }

foreach ($farm in @(Get-Opt $cfg 'farms' @())) {
    $folder = [string](Get-Opt $farm 'folder' '')
    $farmFolder = Join-Path $boxRoot $folder
    if (-not (Test-Path -LiteralPath $farmFolder)) {
        Write-Host "SKIPPED $folder - folder not found in $boxRoot" -ForegroundColor Yellow
        continue
    }
    $dest = Join-Path $farmFolder '_FarmCheck'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    foreach ($f in @('FarmCheck.ps1', 'FarmCheck.Core.ps1', 'Run-FarmCheck.bat', 'Install-DailySchedule.ps1')) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination (Join-Path $dest $f) -Force
    }
    $farmCfgPath = Join-Path $dest 'farm-config.json'
    if (Test-Path -LiteralPath $farmCfgPath) {
        Write-Host "UPDATED $folder (kept existing farm-config.json)" -ForegroundColor Green
        continue
    }
    $system = [string](Get-Opt $farm 'system' 'DelPro')
    $template = Join-Path $PSScriptRoot ("templates\farm-config.{0}.json" -f $system.ToLower())
    if (-not (Test-Path -LiteralPath $template)) { throw "No template for system '$system' (use DelPro or Afimilk)." }
    $text = Get-Content -LiteralPath $template -Raw
    $nameJson = ([string](Get-Opt $farm 'name' $folder) | ConvertTo-Json)
    $text = $text.Replace('"farmName": "FARM NAME"', '"farmName": ' + $nameJson)
    [IO.File]::WriteAllText($farmCfgPath, $text, (New-Object Text.UTF8Encoding $false))
    Write-Host "INSTALLED $folder ($system) - now edit $farmCfgPath" -ForegroundColor Cyan
}
