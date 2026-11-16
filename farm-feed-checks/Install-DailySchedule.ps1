<#
.SYNOPSIS
    Makes a check run by itself every day (Windows Task Scheduler). No admin rights needed.

.EXAMPLE
    # In the office: build the summary every morning at 07:30
    .\Install-DailySchedule.ps1 -Role Office -Time 07:30

.EXAMPLE
    # On a farm PC (via TeamViewer), if the farmer is OK with it: run the PC check at 07:00
    .\Install-DailySchedule.ps1 -Role Farm -Time 07:00

.EXAMPLE
    .\Install-DailySchedule.ps1 -Role Office -Remove
#>
param(
    [ValidateSet('Office', 'Farm')][string]$Role = 'Office',
    [string]$Time = '07:30',
    [string]$TaskName,
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
if (-not $TaskName) { $TaskName = "Farm feed check ($Role)" }

if ($Remove) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Removed scheduled task '$TaskName'."
    return
}

$bat = if ($Role -eq 'Office') { 'Run-DailySummary.bat' } else { 'Run-FarmCheck.bat' }
$batPath = Join-Path $PSScriptRoot $bat
if (-not (Test-Path -LiteralPath $batPath)) { throw "Not found: $batPath" }

$at = [datetime]::ParseExact($Time, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"`"$batPath`" nopause`"" -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -Daily -At $at
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Description "Runs $bat daily at $Time." -Force | Out-Null
Write-Host "Scheduled '$TaskName' to run $bat every day at $Time (while this user is logged in)." -ForegroundColor Green
