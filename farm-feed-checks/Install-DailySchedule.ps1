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
    [string]$Role = '',   # Office or Farm; worked out automatically if left out
    [string]$Time = '',
    [string]$TaskName,
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
# No -Role given: in a farm's _FarmCheck folder it's the farm check, otherwise the office summary.
if (-not $Role) {
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Run-DailySummary.bat')) { $Role = 'Office' } else { $Role = 'Farm' }
}
if ($Role -ne 'Office' -and $Role -ne 'Farm') { throw "-Role must be Office or Farm." }
if (-not $Time) { if ($Role -eq 'Office') { $Time = '07:30' } else { $Time = '07:00' } }
if (-not $TaskName) { $TaskName = "Farm feed check ($Role)" }

if ($Remove) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Removed scheduled task '$TaskName'."
    return
}

$bat = if ($Role -eq 'Office') { 'Run-DailySummary.bat' } else { 'Run-FarmCheck.bat' }
$batPath = Join-Path $PSScriptRoot $bat
if (-not (Test-Path -LiteralPath $batPath)) { throw "Not found: $batPath" }

$at = [datetime]::ParseExact($Time, [string[]]@('H:mm', 'HH:mm'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None)
$action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"`"$batPath`" nopause`"" -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -Daily -At $at
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Description "Runs $bat daily at $Time." -Force | Out-Null
Write-Host "Scheduled '$TaskName' to run $bat every day at $Time (while this user is logged in)." -ForegroundColor Green
