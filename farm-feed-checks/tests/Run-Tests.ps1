# Run-Tests.ps1 - end-to-end tests for the farm feed checks.
# Builds fake Box folders in %TEMP%, runs the real scripts against them, and checks the results.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:passes = 0
$script:failures = New-Object System.Collections.ArrayList

function Assert {
    param([bool]$Condition, [string]$Message, $Detail = $null)
    if ($Condition) { $script:passes++; Write-Host "  PASS  $Message" -ForegroundColor Green }
    else {
        [void]$script:failures.Add($Message)
        Write-Host "  FAIL  $Message" -ForegroundColor Red
        if ($null -ne $Detail) { Write-Host ("        " + ($Detail | ConvertTo-Json -Depth 6 -Compress)) -ForegroundColor DarkYellow }
    }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('farmcheck-tests-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$box = Join-Path $tmp 'Box'
New-Item -ItemType Directory -Force -Path $box | Out-Null
$day1 = [datetime]'2026-11-15T09:00:00'
$day2 = $day1.AddDays(1)
$utf8 = New-Object Text.UTF8Encoding $false

function New-Farm {
    param([string]$Name, [scriptblock]$Modify = {})
    $folder = Join-Path $box $Name
    $tool = Join-Path $folder '_FarmCheck'
    New-Item -ItemType Directory -Force -Path $tool | Out-Null
    foreach ($f in 'FarmCheck.ps1', 'FarmCheck.Core.ps1', 'Run-FarmCheck.bat') { Copy-Item (Join-Path $root $f) $tool }
    $cfg = Get-Content (Join-Path $root 'templates\farm-config.delpro.json') -Raw | ConvertFrom-Json
    $cfg.farmName = $Name
    # These farms test the feed-file checks on their own (no Box folder layout, no Box Drive).
    $cfg.boxFolders = @()
    $cfg.checkFeedFile = $true
    $cfg.importFolder = '.'
    $cfg.requiredPrograms = @()
    $cfg.filePattern = @('feed*.csv')
    $cfg.file.keyColumn = 'Cow'
    $cfg.file.requiredColumns = @('Cow', 'FeedKg')
    $cfg.file.numericColumns = [pscustomobject]@{ FeedKg = [pscustomobject]@{ min = 0; max = 30 } }
    $cfg.minFreeDiskGB = 1
    & $Modify $cfg
    $cfgPath = Join-Path $tool 'farm-config.json'
    [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), $utf8)
    [pscustomobject]@{ Name = $Name; Folder = $folder; Tool = $tool; ConfigPath = $cfgPath }
}

function Write-Feed {
    # 20 cows, 10-14 kg each. $Changes = @{ 1003 = ''; 1004 = '-2' } overrides FeedKg for given cows.
    param([string]$Path, [datetime]$Time, [hashtable]$Changes = @{}, [string]$Delim = ',', [switch]$CommaDecimal, [int]$Cows = 20)
    $lines = @("Cow${Delim}Group${Delim}Ration${Delim}FeedKg")
    for ($i = 0; $i -lt $Cows; $i++) {
        $cow = 1001 + $i
        $kg = (10 + ($i % 5) + 0.5).ToString([Globalization.CultureInfo]::InvariantCulture)
        if ($Changes.ContainsKey($cow)) { $kg = $Changes[$cow] }
        if ($CommaDecimal) { $kg = $kg -replace '\.', ',' }
        $lines += "$cow$Delim$(1 + ($i % 3))${Delim}Lact High$Delim$kg"
    }
    $dir = Split-Path $Path -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    [IO.File]::WriteAllText($Path, ($lines -join "`r`n") + "`r`n", $utf8)
    (Get-Item -LiteralPath $Path).LastWriteTime = $Time
}

function Invoke-Farm {
    param($Farm, [datetime]$Now)
    & (Join-Path $Farm.Tool 'FarmCheck.ps1') -ConfigPath $Farm.ConfigPath -Now $Now *> $null
    $p = Join-Path $Farm.Tool ("reports\{0}_farm-pc.json" -f $Now.ToString('yyyy-MM-dd'))
    return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json)
}

function Get-Check {
    param($Report, [string]$Name)
    return (@($Report.checks) | Where-Object { $_.name -like $Name } | Select-Object -First 1)
}

$morning = { param([datetime]$d) $d.Date.AddHours(5).AddMinutes(30) }

try {
    Write-Host "`n== A. Normal day, then a normal next day" -ForegroundColor Cyan
    $f = New-Farm 'Good Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day1)
    $r1 = Invoke-Farm $f $day1
    Assert ($r1.overall -eq 'OK') 'day 1 overall OK' $r1
    Assert ((Get-Check $r1 'Change vs previous file').status -eq 'SKIP') 'day 1 has nothing to compare with yet'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) @{ 1001 = '11' }
    $r2 = Invoke-Farm $f $day2
    Assert ($r2.overall -eq 'OK') 'day 2 overall OK' $r2
    Assert ((Get-Check $r2 'Change: FeedKg').status -eq 'OK') 'day 2 small change is OK'
    Assert ((Get-Check $r2 'Row count vs previous').status -eq 'OK') 'day 2 row count OK'
    Assert ((Get-Check $r2 'Disk space').status -eq 'OK') 'disk space checked'
    Assert (@(Get-ChildItem (Join-Path $f.Tool 'history')).Count -eq 2) 'history keeps one copy per day'
    Assert (Test-Path (Join-Path $f.Tool 'reports\2026-11-16_farm-pc.txt')) 'text report written'
    Assert ($r2.checkedAt -eq '2026-11-16T09:00:00') 'report has check time'

    Write-Host "`n== B. Today's file never arrived" -ForegroundColor Cyan
    $f = New-Farm 'Missing Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day1)
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Feed file arrived'
    Assert ($c.status -eq 'FAIL' -and $c.message -like '*NOT arrived*') 'missing file after 06:00 is FAIL' $c
    Assert ($r.overall -eq 'FAIL') 'overall FAIL'
    $r = Invoke-Farm $f $day2.Date.AddHours(5)
    Assert ((Get-Check $r 'Feed file arrived').status -eq 'OK') 'before 06:00 yesterday''s file is still fine'
    $c = Get-Check $r 'File is new'
    Assert ($null -eq $c) 'early check does not call yesterday''s file a repeat' $c
    Assert ((Get-Check $r 'Feed values').status -eq 'SKIP') 'early check skips content of yesterday''s file'
    Assert (@(Get-ChildItem (Join-Path $f.Tool 'history') -Filter '2026-11-16*' -ErrorAction SilentlyContinue).Count -eq 0) 'early check does not save yesterday''s file as today''s'
    $f2 = New-Farm 'Empty Folder Farm'
    $r = Invoke-Farm $f2 $day2
    Assert ((Get-Check $r 'Feed file arrived').status -eq 'FAIL') 'no file at all is FAIL'

    Write-Host "`n== B2. Late and empty files" -ForegroundColor Cyan
    $f = New-Farm 'Late Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') $day2.Date.AddHours(7)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Feed file arrived').status -eq 'WARN') 'file after deadline is WARN (late)'
    $f = New-Farm 'Empty File Farm'
    $p = Join-Path $f.Folder 'feed.csv'; [IO.File]::WriteAllText($p, ''); (Get-Item $p).LastWriteTime = (& $morning $day2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Feed file arrived').status -eq 'FAIL') '0-byte file is FAIL'

    Write-Host "`n== C. Bad feed values" -ForegroundColor Cyan
    $f = New-Farm 'Bad Values Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) @{ 1003 = ''; 1004 = '-2'; 1005 = '45'; 1006 = 'abc' }
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Values: FeedKg'
    Assert ($c.status -eq 'FAIL') 'bad values are FAIL' $c
    Assert ($c.message -like '*4 bad value*') 'all 4 bad values counted' $c
    Assert ($c.message -like '*1003 is blank*' -and $c.message -like '*1004 = -2*' -and $c.message -like '*1005 = 45 (above max 30)*' -and $c.message -like "*1006 = 'abc'*") 'message names each cow' $c

    Write-Host "`n== D. Big jump vs yesterday" -ForegroundColor Cyan
    $f = New-Farm 'Jump Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day1)
    Invoke-Farm $f $day1 | Out-Null
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) @{ 1001 = '25'; 1002 = '25'; 1003 = '2' }
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Change: FeedKg'
    Assert ($c.status -eq 'WARN' -and $c.message -like '*3 Cow value(s) changed*') 'big per-cow changes are WARN' $c
    Assert ($c.message -like '*1001: 10.5 -> 25*') 'shows before and after' $c
    Assert ($r.overall -eq 'WARN') 'overall WARN'

    Write-Host "`n== D2. Cows disappeared from the file" -ForegroundColor Cyan
    $f = New-Farm 'Shrink Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day1)
    Invoke-Farm $f $day1 | Out-Null
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) -Cows 15
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Row count vs previous'
    Assert ($c.status -eq 'WARN' -and $c.message -like '*5 gone*') 'missing cows are WARN' $c

    Write-Host "`n== E. Same file as yesterday" -ForegroundColor Cyan
    $f = New-Farm 'Stale Farm'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day1)
    Invoke-Farm $f $day1 | Out-Null
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'File is new').status -eq 'WARN') 'identical file is WARN'

    Write-Host "`n== F. File not picked up by the farm software (fileMoved)" -ForegroundColor Cyan
    $f = New-Farm 'Pickup Farm' {
        param($c) $c.importConfirmation.type = 'fileMoved'; $c.importConfirmation.processedFolder = 'processed'; $c.importConfirmation.pickupWithinMinutes = 60
    }
    New-Item -ItemType Directory -Force (Join-Path $f.Folder 'processed') | Out-Null
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Imported into farm software'
    Assert ($c.status -eq 'FAIL' -and $c.message -like '*NOT been imported*') 'file still waiting after 60 min is FAIL' $c
    $r = Invoke-Farm $f $day2.Date.AddHours(6)
    Assert ((Get-Check $r 'Imported into farm software').status -eq 'OK') 'within the pickup window is OK'
    Move-Item (Join-Path $f.Folder 'feed.csv') (Join-Path $f.Folder 'processed\feed.csv')
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Imported into farm software').status -eq 'OK') 'file moved to processed is OK'
    Assert ((Get-Check $r 'Feed file arrived').status -eq 'OK') 'file is still found in processed folder'

    Write-Host "`n== G. Import log" -ForegroundColor Cyan
    $f = New-Farm 'Log Farm' { param($c) $c.importConfirmation.type = 'logFile'; $c.importConfirmation.logFile = 'logs\import*.log' }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $log = Join-Path $f.Folder 'logs\import_20261116.log'
    New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
    [IO.File]::WriteAllText($log, "05:31 Import started`r`n05:31 Import completed: 20 records`r`n05:32 ERROR: ration 'Lact High' not found`r`n")
    (Get-Item $log).LastWriteTime = (& $morning $day2).AddMinutes(2)
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Imported into farm software'
    Assert ($c.status -eq 'FAIL' -and $c.message -like "*ration 'Lact High' not found*") 'error in log is FAIL' $c
    [IO.File]::WriteAllText($log, "05:31 Import started`r`n05:31 Import completed: 20 records`r`n")
    (Get-Item $log).LastWriteTime = (& $morning $day2).AddMinutes(2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Imported into farm software').status -eq 'OK') 'success in log is OK'
    (Get-Item $log).LastWriteTime = (& $morning $day1)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Imported into farm software').status -eq 'FAIL') 'log not written since file arrived is FAIL'

    Write-Host "`n== H. Farm software and services running" -ForegroundColor Cyan
    $me = (Get-Process -Id $PID).ProcessName
    $f = New-Farm 'Software Farm' {
        param($c) $c.requiredPrograms = @("$me.exe", 'definitely_not_running_xyz.exe'); $c.requiredServices = @('EventLog', 'NoSuchService123')
    }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r "Program: $me").status -eq 'OK') 'running program is OK'
    Assert ((Get-Check $r 'Program: definitely_not_running_xyz').status -eq 'FAIL') 'closed program is FAIL'
    Assert ((Get-Check $r 'Service: EventLog').status -eq 'OK') 'running service is OK'
    Assert ((Get-Check $r 'Service: NoSuchService123').status -eq 'FAIL') 'missing service is FAIL'

    Write-Host "`n== I. Database checks" -ForegroundColor Cyan
    $f = New-Farm 'Db Farm' {
        param($c) $c.databaseChecks = @(
            [pscustomobject]@{ name = 'unsafe'; connectionString = 'Server=127.0.0.1,1;Connect Timeout=2'; query = 'DELETE FROM Cows' },
            [pscustomobject]@{ name = 'unreachable'; connectionString = 'Server=127.0.0.1,1;Database=x;Integrated Security=True;Connect Timeout=2'; query = 'SELECT 1'; expect = 'notEmpty' }
        )
    }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Database: unsafe').message -like '*Only a single read-only SELECT*') 'non-SELECT query is refused'
    $c = Get-Check $r 'Database: unreachable'
    Assert ($c.status -eq 'FAIL' -and $c.message -like 'Could not run the query*') 'unreachable database is FAIL' $c

    Write-Host "`n== L. File layout changed" -ForegroundColor Cyan
    $f = New-Farm 'Columns Farm' { param($c) $c.file.requiredColumns = @('Cow', 'FeedKg', 'DryMatter') }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Required columns'
    Assert ($c.status -eq 'FAIL' -and $c.message -like '*DryMatter*') 'missing column is FAIL' $c
    $f = New-Farm 'Wrong Column Farm' { param($c) $c.file.numericColumns = [pscustomobject]@{ FeedKgAsFed = [pscustomobject]@{ min = 0 } } }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2)
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Values: FeedKgAsFed').status -eq 'FAIL') 'configured feed column missing from file is FAIL'

    Write-Host "`n== M. Semicolon file with comma decimals, auto-detected columns" -ForegroundColor Cyan
    $f = New-Farm 'Euro Farm' { param($c) $c.file.numericColumns = $null }
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) -Delim ';' -CommaDecimal
    $r = Invoke-Farm $f $day2
    $c = Get-Check $r 'Values: FeedKg'
    Assert ($c.status -eq 'OK' -and $c.message -like '*20 values OK*') 'semicolon / comma-decimal file parsed' $c
    Assert ($null -ne (Get-Check $r 'Values: Group')) 'number columns auto-detected'
    Write-Feed (Join-Path $f.Folder 'feed.csv') (& $morning $day2) @{ 1002 = '-1.5' } -Delim ';' -CommaDecimal
    $r = Invoke-Farm $f $day2
    Assert ((Get-Check $r 'Values: FeedKg').status -eq 'FAIL') 'auto-detected column flags negatives'

    Write-Host "`n== Q. IDEAL FEEDING Box folders - DelPro template" -ForegroundColor Cyan
    function New-TemplateFarm {
        # A farm using the real template as installed, with a Box folder laid out like the flowchart.
        param([string]$Name, [string]$System, [datetime]$Time, [switch]$NoReports)
        $folder = Join-Path $box $Name
        $tool = Join-Path $folder '_FarmCheck'
        New-Item -ItemType Directory -Force -Path $tool | Out-Null
        foreach ($f in 'FarmCheck.ps1', 'FarmCheck.Core.ps1') { Copy-Item (Join-Path $root $f) $tool }
        $cfg = Get-Content (Join-Path $root "templates\farm-config.$($System.ToLower()).json") -Raw | ConvertFrom-Json
        $cfg.farmName = $Name
        $cfg.requiredPrograms = @()      # no Box Drive on the test machine
        $cfg.minFreeDiskGB = 1
        $cfg.PSObject.Properties.Remove('dateFormat')
        $cfgPath = Join-Path $tool 'farm-config.json'
        [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 8), $utf8)
        $files = @('BCSProcess\COWS BCS.xls', 'Input\BCS.xls', "Input\IDEAL WEIGHT $System.xls", 'Input\IMPORT.xls',
            'Input\INVOER A.xls', 'Input\INVOER B.xls', 'Input\MENU A.xls', 'Input\MENU B.xls')
        foreach ($d in 'BCSProcess', 'Input', 'Output', 'Process') { New-Item -ItemType Directory -Force (Join-Path $folder $d) | Out-Null }
        if ($System -eq 'Afimilk' -and -not $NoReports) { New-Item -ItemType Directory -Force (Join-Path $folder 'Reports') | Out-Null }
        foreach ($rel in $files) { Set-BoxFile (Join-Path $folder $rel) $Time }
        [pscustomobject]@{ Name = $Name; Folder = $folder; Tool = $tool; ConfigPath = $cfgPath }
    }
    function Set-BoxFile {
        param([string]$Path, [datetime]$Time)
        [IO.File]::WriteAllText($Path, 'x', $utf8)
        (Get-Item -LiteralPath $Path).LastWriteTime = $Time
    }

    $d = New-TemplateFarm 'DelPro Box Farm' 'DelPro' (& $morning $day2)
    $r = Invoke-Farm $d $day2
    foreach ($n in 'BCSProcess', 'Input', 'Output', 'Process') {
        Assert ((Get-Check $r "Box: $n").status -eq 'OK') "delpro: $n OK on a normal day" (Get-Check $r "Box: $n")
    }
    Assert ($r.overall -eq 'OK') 'delpro: normal day overall OK (feed-file checks off by default)' $r.checks
    Assert ($null -eq (Get-Check $r 'Feed file arrived')) 'delpro: old feed-file check is off in the template'

    $early = $day2.Date.AddHours(5)
    $d2 = New-TemplateFarm 'DelPro Early Farm' 'DelPro' (& $morning $day1)
    $r = Invoke-Farm $d2 $early
    Assert ((Get-Check $r 'Box: Input').status -eq 'OK' -and (Get-Check $r 'Box: Input').message -like '*not due until 06:00*') 'delpro: yesterday''s Invoere OK before 06:00' (Get-Check $r 'Box: Input')

    Set-BoxFile (Join-Path $d.Folder 'Input\INVOER B.xls') (& $morning $day1)
    Remove-Item (Join-Path $d.Folder 'Input\MENU A.xls')
    Set-BoxFile (Join-Path $d.Folder 'Output\INVOER A.xls') $day2.AddHours(-3)
    Set-BoxFile (Join-Path $d.Folder 'Process\IMPORT1.xls') $day2.AddMinutes(-10)
    Remove-Item (Join-Path $d.Folder 'BCSProcess\COWS BCS.xls')
    $r = Invoke-Farm $d $day2
    $in = Get-Check $r 'Box: Input'
    Assert ($in.status -eq 'FAIL' -and $in.message -like '*INVOER B.xls*' -and $in.message -like '*Annexure D1*') 'delpro: old Invoer flagged with Annexure D1 fix' $in
    Assert ($in.message -like '*2 ''INVOER'' file(s) but 1 ''MENU''*') 'delpro: Invoer / Menu count mismatch flagged' $in
    Assert ((Get-Check $r 'Box: Output').status -eq 'FAIL' -and (Get-Check $r 'Box: Output').message -like '*FinFarm DelPro server*') 'delpro: files left in Output -> run server' (Get-Check $r 'Box: Output')
    Assert ((Get-Check $r 'Box: Process').status -eq 'OK' -and (Get-Check $r 'Box: Process').message -like '*still being processed*') 'delpro: fresh IMPORT in Process is OK' (Get-Check $r 'Box: Process')
    Assert ((Get-Check $r 'Box: BCSProcess').status -eq 'FAIL' -and (Get-Check $r 'Box: BCSProcess').message -like '*COWS BCS*') 'delpro: missing COWS BCS flagged' (Get-Check $r 'Box: BCSProcess')

    (Get-Item (Join-Path $d.Folder 'Process\IMPORT1.xls')).LastWriteTime = $day2.AddHours(-2)
    Remove-Item -Recurse (Join-Path $d.Folder 'Output')
    $r = Invoke-Farm $d $day2
    $pr = Get-Check $r 'Box: Process'
    Assert ($pr.status -eq 'FAIL' -and $pr.message -like '*IMPORT1.xls*' -and $pr.message -like '*rename ONE to IMPORT*') 'delpro: stuck IMPORT1 flagged with rename fix' $pr
    Assert ((Get-Check $r 'Box: Output').status -eq 'FAIL' -and (Get-Check $r 'Box: Output').message -like '*missing*') 'delpro: missing folder flagged'

    Write-Host "`n== R. IDEAL FEEDING Box folders - Afimilk template" -ForegroundColor Cyan
    $a = New-TemplateFarm 'Afimilk Box Farm' 'Afimilk' (& $morning $day2)
    $r = Invoke-Farm $a $day2
    Assert ($r.overall -eq 'OK') 'afimilk: normal day overall OK' $r.checks
    Assert ((Get-Check $r 'Box: Reports').status -eq 'OK') 'afimilk: Reports folder checked'
    Set-BoxFile (Join-Path $a.Folder 'Input\MENU A.xls') $day2.Date.AddHours(8)
    $r = Invoke-Farm $a $day2
    $in = Get-Check $r 'Box: Input'
    Assert ($in.status -eq 'WARN' -and $in.message -like '*MENU A.xls (08:00)*' -and $in.message -like '*run the FinFarm server again*') 'afimilk: Menu changed after Invoere -> run server again' $in
    Set-BoxFile (Join-Path $a.Folder 'Process\IMPORT.txt') $day2.AddHours(-2)
    $r = Invoke-Farm $a $day2
    Assert ((Get-Check $r 'Box: Process').status -eq 'FAIL' -and (Get-Check $r 'Box: Process').message -like '*Annexure C1*') 'afimilk: import stuck in Process -> Annexure C1' (Get-Check $r 'Box: Process')
    $a2 = New-TemplateFarm 'Afimilk No Reports Farm' 'Afimilk' (& $morning $day2) -NoReports
    $r = Invoke-Farm $a2 $day2
    Assert ((Get-Check $r 'Box: Reports').status -eq 'FAIL') 'afimilk: missing Reports folder flagged'

    . (Join-Path $root 'FarmCheck.Core.ps1')
    Assert ((Test-DateFormat 'dayFirst' 'dd/MM/yyyy').status -eq 'OK') 'date format: dd/MM/yyyy OK'
    Assert ((Test-DateFormat 'dayFirst' 'M/d/yyyy').status -eq 'FAIL') 'date format: M/d/yyyy FAIL'
    Assert ((Test-DateFormat 'dayFirst' 'yyyy/MM/dd').status -eq 'FAIL') 'date format: yyyy/MM/dd FAIL'
    $tpl = Get-Content (Join-Path $root 'templates\farm-config.afimilk.json') -Raw | ConvertFrom-Json
    Assert ($tpl.dateFormat -eq 'dayFirst') 'afimilk template checks the date format'

    Write-Host "`n== N. Office summary" -ForegroundColor Cyan
    New-Item -ItemType Directory -Force (Join-Path $box 'New Farm') | Out-Null
    $office = Join-Path $tmp 'Office'
    New-Item -ItemType Directory -Force $office | Out-Null
    $officeCfg = Get-Content (Join-Path $root 'office-config.example.json') -Raw | ConvertFrom-Json
    $officeCfg.boxRoot = $box
    $officeCfg.farms = @(
        [pscustomobject]@{ folder = 'Good Farm'; system = 'DelPro' },
        [pscustomobject]@{ folder = 'Bad Values Farm'; system = 'DelPro' },
        [pscustomobject]@{ folder = 'New Farm'; system = 'Afimilk' },
        [pscustomobject]@{ folder = 'Not There Farm'; system = 'DelPro' }
    )
    $officeCfgPath = Join-Path $office 'office-config.json'
    [IO.File]::WriteAllText($officeCfgPath, ($officeCfg | ConvertTo-Json -Depth 6), $utf8)

    & (Join-Path $root 'Install-FarmTools.ps1') -ConfigPath $officeCfgPath *> $null
    $newCfgPath = Join-Path $box 'New Farm\_FarmCheck\farm-config.json'
    Assert (Test-Path (Join-Path $box 'New Farm\_FarmCheck\Run-FarmCheck.bat')) 'installer copies scripts to new farm'
    $newCfg = Get-Content $newCfgPath -Raw | ConvertFrom-Json
    Assert ($newCfg.farmName -eq 'New Farm' -and $newCfg.system -eq 'Afimilk') 'installer creates Afimilk config with farm name' $newCfg
    $goodCfg = Get-Content (Join-Path $box 'Good Farm\_FarmCheck\farm-config.json') -Raw | ConvertFrom-Json
    Assert ($goodCfg.file.keyColumn -eq 'Cow') 'installer keeps existing farm settings'

    # Late morning on day 2: Good Farm & Bad Values Farm have PC reports; New Farm has nothing yet.
    & (Join-Path $root 'Build-DailySummary.ps1') -ConfigPath $officeCfgPath -Now $day2.Date.AddHours(11) -NoEmail *> $null
    $sum = Get-Content (Join-Path $office 'output\2026-11-16\summary.json') -Raw | ConvertFrom-Json
    $byName = @{}; foreach ($x in @($sum.farms)) { $byName[$x.folder] = $x }
    Assert ($byName['Good Farm'].overall -eq 'OK') 'office: good farm OK' $byName['Good Farm']
    Assert ($byName['Bad Values Farm'].overall -eq 'FAIL') 'office: bad values farm FAIL'
    $pcc = @($byName['New Farm'].checks) | Where-Object { $_.name -eq 'Farm PC check' }
    Assert ($pcc.status -eq 'WARN' -and $pcc.message -like '*NOT run today*') 'office: flags farm whose PC check has not run' $pcc
    $nfIn = @($byName['New Farm'].checks) | Where-Object { $_.name -eq 'Box: Input' }
    Assert ($nfIn.status -eq 'FAIL' -and $nfIn.message -like '*missing*') 'office: checks the flowchart Box folders through Box' $nfIn
    Assert ($byName['Not There Farm'].overall -eq 'FAIL') 'office: missing Box folder is FAIL'
    Assert ($sum.headline -like '3 problem(s), 0 warning(s), 1 OK*') 'office: headline counts' $sum.headline
    Assert ($sum.overall -eq 'FAIL') 'office: overall is FAIL when any farm fails' $sum.overall
    Assert ($LASTEXITCODE -eq 1) 'office: exit code 1 when a farm fails' $LASTEXITCODE
    $html = Get-Content (Join-Path $office 'output\summary.html') -Raw
    Assert ($html -like '*Bad Values Farm*' -and $html -like '*1004 = -2*') 'office: HTML summary has the details'

    if ($env:OS -eq 'Windows_NT') {
        Write-Host "`n== O. Double-click launcher (real date)" -ForegroundColor Cyan
        $f = New-Farm 'Bat Farm'
        Write-Feed (Join-Path $f.Folder 'feed.csv') (Get-Date).Date.AddHours(5)
        # When the tests run in PowerShell 7, don't let Windows PowerShell 5.1 inherit PS7's module path.
        $savedModulePath = $env:PSModulePath
        $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
        try { & cmd.exe /c "`"$(Join-Path $f.Tool 'Run-FarmCheck.bat')`" nopause" *> $null }
        finally { $env:PSModulePath = $savedModulePath }
        Assert ($LASTEXITCODE -eq 0) 'Run-FarmCheck.bat exits OK' $LASTEXITCODE
        Assert (Test-Path (Join-Path $f.Tool ("reports\{0}_farm-pc.json" -f (Get-Date).ToString('yyyy-MM-dd')))) 'Run-FarmCheck.bat writes today''s report'

        if (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue) {
            Write-Host "`n== P. Scheduled task" -ForegroundColor Cyan
            $task = 'FarmCheck test ' + [guid]::NewGuid().ToString('N').Substring(0, 6)
            & (Join-Path $root 'Install-DailySchedule.ps1') -Role Farm -Time '07:15' -TaskName $task *> $null
            $t = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
            Assert ($null -ne $t -and $t.Actions[0].Arguments -like '*Run-FarmCheck.bat*nopause*') 'scheduled task created' $t.Actions[0].Arguments
            & (Join-Path $root 'Install-DailySchedule.ps1') -Role Farm -TaskName $task -Remove *> $null
            Assert ($null -eq (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)) 'scheduled task removed'
        }
    }
    if ($env:OS -eq 'Windows_NT' -and $env:FFC_SITE_URL -and $env:FFC_INSTALLER_DIR) {
        Write-Host "`n== S. Installer + website (end to end)" -ForegroundColor Cyan
        $farmBox = Join-Path $box 'Installer Farm'
        foreach ($d in 'BCSProcess', 'Input', 'Output', 'Process') { New-Item -ItemType Directory -Force (Join-Path $farmBox $d) | Out-Null }
        'x' | Set-Content (Join-Path $farmBox 'BCSProcess\COWS BCS.csv')
        foreach ($n in 'BCS.csv', 'IDEAL WEIGHT.csv', 'IMPORT.csv', 'INVOER A.csv', 'MENU A.csv') { 'x' | Set-Content (Join-Path $farmBox "Input\$n") }
        $inst = Join-Path $tmp 'Installed'
        $desk = Join-Path $tmp 'Desktop'
        New-Item -ItemType Directory -Force $desk | Out-Null
        $task = 'FarmFeedCheck test ' + [guid]::NewGuid().ToString('N').Substring(0, 6)
        $installer = Join-Path $env:FFC_INSTALLER_DIR 'Install-FarmAgent.ps1'
        $savedModulePath = $env:PSModulePath
        $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
        try {
            & $installer -FarmName 'Installer Farm' -System DelPro -BoxFolder $farmBox -FarmKey $env:FFC_FARM_KEY `
                -InstallDir $inst -TaskName $task -ShortcutDir $desk -Silent *> $null
        }
        finally { $env:PSModulePath = $savedModulePath }

        $cfg = Get-Content (Join-Path $inst 'farm-config.json') -Raw | ConvertFrom-Json
        Assert ($cfg.farmName -eq 'Installer Farm' -and $cfg.system -eq 'DelPro') 'installer writes the farm config' $cfg.farmName
        Assert ($cfg.farmFolder -eq [IO.Path]::GetFullPath($farmBox)) 'installer points the check at the Box folder' $cfg.farmFolder
        Assert ($cfg.dashboardUrl -eq $env:FFC_SITE_URL) 'installer takes the website from settings.json' $cfg.dashboardUrl
        Assert (@($cfg.boxFolders).Count -ge 4) 'installer uses the DelPro flowchart template'
        Assert (Test-Path (Join-Path $desk 'Farm Feed Check.lnk')) 'installer adds the desktop shortcut'
        $t = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
        Assert ($null -ne $t -and $t.Actions[0].Execute -eq 'wscript.exe') 'installer adds the hourly hidden task' $t.Actions[0].Execute
        Assert ($t.Triggers[0].Repetition.Interval -eq 'PT1H') 'task repeats every hour' $t.Triggers[0].Repetition.Interval
        $up = Get-Content (Join-Path $inst 'reports\last-upload.json') -Raw | ConvertFrom-Json
        Assert ($up.status -eq 'OK') 'first check is sent to the website' $up

        $site = $env:FFC_SITE_URL.TrimEnd('/')
        $data = Invoke-RestMethod -Uri "$site/api/farms" -Headers @{ authorization = "Bearer $env:FFC_DASH_PW" } -UseBasicParsing
        $farm = @($data.farms) | Where-Object { $_.farmId -eq 'installer-farm' }
        Assert ($null -ne $farm) 'website lists the new farm' $data
        Assert ((@($farm.checks) | Where-Object { $_.name -like 'Program: Box*' }).status -eq 'FAIL') 'website shows the farm''s problems (Box not running on the test PC)' $farm.checks
        Assert ($farm.manualChecks -like '*ISO Error Monitoring*') 'website gets the still-check-by-hand note'

        # One-time read-only scan for where the farm software keeps its import results.
        $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
        try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $inst 'Find-ImportData.ps1') *> $null }
        finally { $env:PSModulePath = $savedModulePath }
        $scanFile = Get-ChildItem (Join-Path $inst 'discovery') -Filter 'discovery-*.json' -ErrorAction SilentlyContinue | Select-Object -First 1
        Assert ($null -ne $scanFile) 'import-data scan saves its result'
        if ($scanFile) {
            $scan = Get-Content $scanFile.FullName -Raw | ConvertFrom-Json
            Assert ($scan.farmName -eq 'Installer Farm' -and $null -ne $scan.windowsDateFormat) 'import-data scan records the farm and Windows date format' $scan.farmName
        }
        $scans = Invoke-RestMethod -Uri "$site/api/discovery" -Headers @{ authorization = "Bearer $env:FFC_DASH_PW" } -UseBasicParsing
        Assert (@($scans.scans | Where-Object { $_ -like 'discovery/installer-farm/*' }).Count -ge 1) 'import-data scan reaches the website' $scans

        # The hourly task runs hidden and sends again.
        $before = (Get-Item (Join-Path $inst 'reports\last-upload.json')).LastWriteTime
        Start-ScheduledTask -TaskName $task
        $deadline = (Get-Date).AddSeconds(90)
        do { Start-Sleep -Seconds 3; $after = (Get-Item (Join-Path $inst 'reports\last-upload.json')).LastWriteTime }
        while ($after -le $before -and (Get-Date) -lt $deadline)
        Assert ($after -gt $before) 'scheduled task runs the check in the background' "$before / $after"


        & $installer -Uninstall -InstallDir $inst -TaskName $task -ShortcutDir $desk -Silent *> $null
        Assert (-not (Test-Path $inst) -and -not (Test-Path (Join-Path $desk 'Farm Feed Check.lnk'))) 'uninstall removes the program and shortcut'
        Assert ($null -eq (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)) 'uninstall removes the scheduled task'

        # Afimilk farm: Afimilk flowchart rules (Reports folder, menus changed after the Invoere, date format).
        $afiBox = Join-Path $box 'Afimilk Install Farm'
        foreach ($d in 'BCSProcess', 'Input', 'Output', 'Process', 'Reports') { New-Item -ItemType Directory -Force (Join-Path $afiBox $d) | Out-Null }
        'x' | Set-Content (Join-Path $afiBox 'BCSProcess\COWS BCS.csv')
        foreach ($n in 'BCS.csv', 'IDEAL WEIGHT.csv', 'IMPORT.csv', 'INVOER A.csv', 'MENU A.csv') { 'x' | Set-Content (Join-Path $afiBox "Input\$n") }
        (Get-Item (Join-Path $afiBox 'Input\INVOER A.csv')).LastWriteTime = (Get-Date).AddMinutes(-2)
        (Get-Item (Join-Path $afiBox 'Input\MENU A.csv')).LastWriteTime = (Get-Date).AddMinutes(-1)
        $afiInst = Join-Path $tmp 'InstalledAfimilk'
        $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine')
        try {
            & $installer -FarmName 'Afimilk Install Farm' -System Afimilk -BoxFolder $afiBox -FarmKey $env:FFC_FARM_KEY `
                -InstallDir $afiInst -NoSchedule -NoShortcut -Silent *> $null
        }
        finally { $env:PSModulePath = $savedModulePath }
        $afiCfg = Get-Content (Join-Path $afiInst 'farm-config.json') -Raw | ConvertFrom-Json
        Assert ($afiCfg.system -eq 'Afimilk' -and $afiCfg.dateFormat -eq 'dayFirst') 'Afimilk install uses the Afimilk flowchart template' $afiCfg.system
        $data = Invoke-RestMethod -Uri "$site/api/farms" -Headers @{ authorization = "Bearer $env:FFC_DASH_PW" } -UseBasicParsing
        $afi = @($data.farms) | Where-Object { $_.farmId -eq 'afimilk-install-farm' }
        Assert ($null -ne $afi -and $afi.system -eq 'Afimilk') 'website lists the Afimilk farm' $afi
        $afiInput = @($afi.checks) | Where-Object { $_.name -eq 'Box: Input' }
        Assert ($afiInput.status -eq 'WARN' -and $afiInput.message -like '*Changed after*') 'Afimilk: menus changed after the Invoere are flagged' $afiInput
        Assert ((@($afi.checks) | Where-Object { $_.name -eq 'Box: Reports' }).status -eq 'OK') 'Afimilk: Reports folder checked'
        Assert ($null -ne (@($afi.checks) | Where-Object { $_.name -eq 'Windows date format' })) 'Afimilk: Windows date format checked'
        Assert ($afi.manualChecks -like '*Data import*') 'Afimilk: still-check-by-hand note is the AfiControl one'
        & $installer -Uninstall -InstallDir $afiInst -TaskName 'not-installed' -ShortcutDir $desk -Silent *> $null
        Assert (-not (Test-Path $afiInst)) 'Afimilk uninstall removes the program'
    }
}
catch {
    [void]$script:failures.Add("Test run crashed: $($_.Exception.Message)")
    Write-Host "CRASH: $($_.Exception.Message)`n$($_.ScriptStackTrace)" -ForegroundColor Red
}
finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "PowerShell $($PSVersionTable.PSVersion): $($script:passes) passed, $($script:failures.Count) failed" -ForegroundColor $(if ($script:failures.Count) { 'Red' } else { 'Green' })
if ($script:failures.Count) { $script:failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }; exit 1 }
exit 0
