<#
.SYNOPSIS
    Installs the Farm Feed Check on a farmer's PC. No admin rights needed.

.DESCRIPTION
    Double-click Setup.cmd (it runs this script). A small window asks for:
      - the farm name and system (DelPro / Afimilk)
      - the farm's Box folder (the one with BCSProcess, Input, Output, Process in it)
      - the farm key from the website
    It then:
      - copies the program to %LOCALAPPDATA%\FarmFeedCheck
      - writes farm-config.json from the DelPro / Afimilk flowchart template
        (an existing config is kept and only these settings are updated)
      - adds a hidden Windows scheduled task that runs the check every hour
      - puts a "Farm Feed Check" shortcut on the desktop to run it by hand
      - runs the first check and sends it to the website

.EXAMPLE
    # Silent install (all values given)
    .\Install-FarmAgent.ps1 -FarmName "Smith Dairy" -System DelPro -BoxFolder "C:\Users\me\Box\Smith Dairy" -FarmKey abc123 -Silent

.EXAMPLE
    .\Install-FarmAgent.ps1 -Uninstall
#>
param(
    [string]$FarmName,
    [string]$System,
    [string]$BoxFolder,
    [string]$DashboardUrl,
    [string]$FarmKey,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'FarmFeedCheck'),
    [string]$TaskName = 'Farm Feed Check',
    [string]$ShortcutDir = [Environment]::GetFolderPath('Desktop'),
    [switch]$NoSchedule,
    [switch]$NoShortcut,
    [switch]$NoFirstRun,
    [switch]$Silent,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here 'FarmCheck.Core.ps1')

function Show-Message([string]$Text, [string]$Icon = 'Information') {
    if ($Silent) { Write-Host $Text; return }
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show($Text, 'Farm Feed Check', 'OK', $Icon)
}

trap {
    Show-Message "Setup could not finish:`n`n$($_.Exception.Message)`n`nTake a screenshot of this and send it to support." 'Error'
    exit 1
}

# ------------------------------------------------------------ uninstall ---
if ($Uninstall) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
    $lnk = Join-Path $ShortcutDir 'Farm Feed Check.lnk'
    if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
    if (Test-Path -LiteralPath $InstallDir) { Remove-Item -LiteralPath $InstallDir -Recurse -Force }
    Show-Message 'Farm Feed Check has been removed from this PC.'
    return
}

# --------------------------------------------------- defaults & existing ---
$settingsPath = Join-Path $here 'settings.json'
$settings = $null
if (Test-Path -LiteralPath $settingsPath) { $settings = Read-JsonConfig $settingsPath }
$existingCfgPath = Join-Path $InstallDir 'farm-config.json'
$existing = $null
if (Test-Path -LiteralPath $existingCfgPath) { try { $existing = Read-JsonConfig $existingCfgPath } catch { $existing = $null } }

if (-not $DashboardUrl) { $DashboardUrl = [string](Get-Opt $existing 'dashboardUrl' (Get-Opt $settings 'dashboardUrl' '')) }
if (-not $FarmName) { $FarmName = [string](Get-Opt $existing 'farmName' '') }
if ($FarmName -eq 'FARM NAME') { $FarmName = '' }
if (-not $System) { $System = [string](Get-Opt $existing 'system' '') }
if (-not $BoxFolder) { $BoxFolder = [string](Get-Opt $existing 'farmFolder' '') }
if (-not $FarmKey) { $FarmKey = [string](Get-Opt $existing 'farmKey' '') }
if (-not $BoxFolder) {
    $boxRoot = Join-Path $env:USERPROFILE 'Box'
    if (Test-Path -LiteralPath $boxRoot) { $BoxFolder = $boxRoot }
}

# ------------------------------------------------------------- the form ---
if (-not $Silent) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Farm Feed Check - setup'
    $form.Size = New-Object System.Drawing.Size(560, 380)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)

    $y = 18
    function Add-Label([string]$Text) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.Location = New-Object System.Drawing.Point(16, ($script:y + 3)); $l.Size = New-Object System.Drawing.Size(130, 24)
        $form.Controls.Add($l)
    }
    function Add-TextBox([string]$Value, [int]$Width = 370) {
        $t = New-Object System.Windows.Forms.TextBox
        $t.Text = $Value; $t.Location = New-Object System.Drawing.Point(150, $script:y); $t.Size = New-Object System.Drawing.Size($Width, 26)
        $form.Controls.Add($t); return $t
    }

    Add-Label 'Farm name'; $tbName = Add-TextBox $FarmName; $y += 40
    Add-Label 'System'
    $cbSystem = New-Object System.Windows.Forms.ComboBox
    $cbSystem.DropDownStyle = 'DropDownList'
    [void]$cbSystem.Items.AddRange(@('DelPro', 'Afimilk'))
    $cbSystem.Location = New-Object System.Drawing.Point(150, $y); $cbSystem.Size = New-Object System.Drawing.Size(160, 26)
    if ($System -eq 'Afimilk') { $cbSystem.SelectedIndex = 1 } elseif ($System -eq 'DelPro') { $cbSystem.SelectedIndex = 0 }
    $form.Controls.Add($cbSystem); $y += 40

    Add-Label 'Box farm folder'; $tbBox = Add-TextBox $BoxFolder 285
    $btnBrowse = New-Object System.Windows.Forms.Button
    $btnBrowse.Text = 'Browse...'; $btnBrowse.Location = New-Object System.Drawing.Point(442, ($y - 1)); $btnBrowse.Size = New-Object System.Drawing.Size(80, 28)
    $btnBrowse.Add_Click({
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            $dlg.Description = "Pick this farm's Box folder (the one that contains BCSProcess, Input, Output and Process)"
            if ($tbBox.Text -and (Test-Path -LiteralPath $tbBox.Text)) { $dlg.SelectedPath = $tbBox.Text }
            if ($dlg.ShowDialog() -eq 'OK') { $tbBox.Text = $dlg.SelectedPath }
        })
    $form.Controls.Add($btnBrowse); $y += 40

    Add-Label 'Website'; $tbUrl = Add-TextBox $DashboardUrl; $y += 40
    Add-Label 'Farm key'; $tbKey = Add-TextBox $FarmKey; $y += 44

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'The farm key is shown on the website under "Add a farm". The check will run by itself every hour; nothing on the farm PC is changed.'
    $hint.Location = New-Object System.Drawing.Point(16, $y); $hint.Size = New-Object System.Drawing.Size(510, 44)
    $hint.ForeColor = [System.Drawing.Color]::DimGray
    $form.Controls.Add($hint); $y += 54

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Install'; $ok.Location = New-Object System.Drawing.Point(330, $y); $ok.Size = New-Object System.Drawing.Size(92, 32)
    $ok.DialogResult = 'OK'; $form.AcceptButton = $ok; $form.Controls.Add($ok)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(430, $y); $cancel.Size = New-Object System.Drawing.Size(92, 32)
    $cancel.DialogResult = 'Cancel'; $form.CancelButton = $cancel; $form.Controls.Add($cancel)

    while ($true) {
        if ($form.ShowDialog() -ne 'OK') { return }
        $FarmName = $tbName.Text.Trim(); $System = [string]$cbSystem.SelectedItem
        $BoxFolder = $tbBox.Text.Trim(); $DashboardUrl = $tbUrl.Text.Trim(); $FarmKey = $tbKey.Text.Trim()
        $problem = ''
        if (-not $FarmName) { $problem = 'Please enter the farm name.' }
        elseif (-not $System) { $problem = 'Please choose DelPro or Afimilk.' }
        elseif (-not $BoxFolder -or -not (Test-Path -LiteralPath $BoxFolder)) { $problem = 'Please pick the farm''s Box folder.' }
        if ($problem) { Show-Message $problem 'Warning'; continue }
        $missing = @('BCSProcess', 'Input', 'Output', 'Process' | Where-Object { -not (Test-Path -LiteralPath (Join-Path $BoxFolder $_)) })
        if ($missing.Count -gt 0) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                "The folder you picked has no $($missing -join ', ') folder(s) in it.`n`n$BoxFolder`n`nIs this really the farm's Box folder? (Yes = use it anyway, No = pick again)",
                'Farm Feed Check', 'YesNo', 'Question')
            if ($answer -ne 'Yes') { continue }
        }
        break
    }
}

# ------------------------------------------------------------- validate ---
if (-not $FarmName) { throw 'FarmName is required.' }
if ($System -ne 'DelPro' -and $System -ne 'Afimilk') { throw 'System must be DelPro or Afimilk.' }
if (-not $BoxFolder -or -not (Test-Path -LiteralPath $BoxFolder)) { throw "Box folder not found: $BoxFolder" }
$BoxFolder = [IO.Path]::GetFullPath($BoxFolder)

# ---------------------------------------------------------------- copy ---
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
foreach ($f in @('FarmCheck.ps1', 'FarmCheck.Core.ps1', 'Run-FarmCheck.bat', 'run-hidden.vbs', 'Install-FarmAgent.ps1', 'Uninstall.cmd', 'Find-ImportData.ps1', 'Find-ImportData.cmd')) {
    $src = Join-Path $here $f
    if ((Test-Path -LiteralPath $src) -and ([IO.Path]::GetFullPath($src) -ne [IO.Path]::GetFullPath((Join-Path $InstallDir $f)))) {
        Copy-Item -LiteralPath $src -Destination (Join-Path $InstallDir $f) -Force
    }
}
$tplSrc = Join-Path $here 'templates'
$tplDest = Join-Path $InstallDir 'templates'
if ([IO.Path]::GetFullPath($tplSrc) -ne [IO.Path]::GetFullPath($tplDest)) {
    New-Item -ItemType Directory -Force -Path $tplDest | Out-Null
    Copy-Item -Path (Join-Path $tplSrc '*.json') -Destination $tplDest -Force
}

# --------------------------------------------------------------- config ---
if ($null -ne $existing -and [string](Get-Opt $existing 'system' '') -eq $System) {
    $cfg = $existing   # keep farm-specific tweaks
}
else {
    $template = Join-Path $here ("templates\farm-config.{0}.json" -f $System.ToLower())
    $cfg = Read-JsonConfig $template
}
foreach ($pair in @(@('farmName', $FarmName), @('system', $System), @('farmFolder', $BoxFolder),
        @('dashboardUrl', $DashboardUrl), @('farmKey', $FarmKey))) {
    $cfg | Add-Member -NotePropertyName $pair[0] -NotePropertyValue $pair[1] -Force
}
[IO.File]::WriteAllText($existingCfgPath, ($cfg | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))

# ------------------------------------------------------------- schedule ---
if (-not $NoSchedule) {
    $vbs = Join-Path $InstallDir 'run-hidden.vbs'
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`"" -WorkingDirectory $InstallDir
    $start = (Get-Date).Date.AddMinutes(5)
    $trigger = New-ScheduledTaskTrigger -Daily -At $start
    $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At $start -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Hours 23 -Minutes 55)).Repetition
    $taskSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $taskSettings `
        -Description 'Checks the farm feed files every hour and sends the result to the farm feed website.' -Force | Out-Null
}

# ------------------------------------------------------------- shortcut ---
if (-not $NoShortcut -and $ShortcutDir) {
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut((Join-Path $ShortcutDir 'Farm Feed Check.lnk'))
    $lnk.TargetPath = Join-Path $InstallDir 'Run-FarmCheck.bat'
    $lnk.WorkingDirectory = $InstallDir
    $lnk.Description = 'Run the farm feed check now'
    $lnk.IconLocation = "$env:SystemRoot\System32\shell32.dll,22"
    $lnk.Save()
}

# ------------------------------------------------------------ first run ---
$summary = "Installed for $FarmName ($System).`nBox folder: $BoxFolder"
if (-not $NoFirstRun) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'FarmCheck.ps1') *> $null
    $reportFile = Get-ChildItem -LiteralPath (Join-Path $InstallDir 'reports') -Filter '*_farm-pc.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($reportFile) {
        $rep = Read-JsonConfig $reportFile.FullName
        $bad = @(@($rep.checks) | Where-Object { $_.status -eq 'FAIL' -or $_.status -eq 'WARN' })
        $summary += "`n`nFirst check: $($rep.overall)"
        foreach ($c in ($bad | Select-Object -First 6)) { $summary += "`n - $($c.name): $($c.message)" }
    }
    $upload = Join-Path $InstallDir 'reports\last-upload.json'
    if (Test-Path -LiteralPath $upload) {
        $u = Read-JsonConfig $upload
        $summary += "`n`nWebsite: $($u.message)"
    }
}
if (-not $NoSchedule) { $summary += "`n`nIt will now check by itself every hour. Use the 'Farm Feed Check' desktop icon to check now." }
Show-Message $summary
