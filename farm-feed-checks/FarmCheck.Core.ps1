# FarmCheck.Core.ps1
# Shared check logic used by FarmCheck.ps1 (runs on the farmer's PC) and
# Build-DailySummary.ps1 (runs in the office). Works on Windows PowerShell 5.1+.
#
# Every check returns a result object: name, status (OK / WARN / FAIL / SKIP), message.

$script:StatusRank = @{ 'OK' = 0; 'SKIP' = 0; 'WARN' = 1; 'FAIL' = 2 }

# ---------------------------------------------------------------- helpers ---

function Get-Opt {
    # Read an optional setting from a config object, with a default.
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    if ($p.Value -is [string] -and $p.Value -eq '') { return $Default }
    return $p.Value
}

function New-CheckResult {
    param([string]$Name, [ValidateSet('OK', 'WARN', 'FAIL', 'SKIP')][string]$Status, [string]$Message)
    [pscustomobject]@{ name = $Name; status = $Status; message = $Message }
}

function Get-WorstStatus {
    param($Results)
    $worst = 'OK'
    foreach ($r in @($Results)) {
        if ($null -eq $r) { continue }
        if ($script:StatusRank[[string]$r.status] -gt $script:StatusRank[$worst]) { $worst = [string]$r.status }
    }
    return $worst
}

function Read-JsonConfig {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config file not found: $Path" }
    $text = Get-Content -LiteralPath $Path -Raw
    try { return ($text | ConvertFrom-Json) }
    catch { throw "Config file '$Path' is not valid JSON (check for a missing comma or quote): $($_.Exception.Message)" }
}

function Resolve-ConfigPath {
    # Relative paths in a config are relative to $BaseDir. Environment variables like %USERPROFILE% are expanded.
    param([string]$Path, [string]$BaseDir)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $p = [Environment]::ExpandEnvironmentVariables($Path)
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $BaseDir $p }
    if ($p -match '[\*\?]') { return $p }   # wildcard pattern, e.g. logs\import*.log
    return [IO.Path]::GetFullPath($p)
}

function Test-IsRelativePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $true }
    return -not [IO.Path]::IsPathRooted([Environment]::ExpandEnvironmentVariables($Path))
}

function ConvertTo-Number {
    # Returns a [double] or $null. Accepts "12.5" and European "12,5".
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $t = $Text.Trim().Trim('"')
    if ($t -eq '') { return $null }
    if ($t -notmatch '\.' -and $t -match '^-?\d+,\d+$') { $t = $t -replace ',', '.' }
    $d = 0.0
    if ([double]::TryParse($t, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return $null
}

function Format-Num {
    param($Value)
    if ($null -eq $Value) { return '(blank)' }
    return ([math]::Round([double]$Value, 2)).ToString([Globalization.CultureInfo]::InvariantCulture)
}

function Get-Percent {
    param([double]$Old, [double]$New)
    if ($Old -eq 0) { if ($New -eq 0) { return 0 } else { return 100 } }
    return [math]::Round((($New - $Old) / [math]::Abs($Old)) * 100, 1)
}

function Format-Pct {
    param([double]$Pct)
    $s = ([math]::Round($Pct, 1)).ToString([Globalization.CultureInfo]::InvariantCulture)
    if ($Pct -gt 0) { return "+$s%" }
    return "$s%"
}

function Parse-TimeOfDay {
    param([string]$Text, [string]$Default = '06:00')
    if ([string]::IsNullOrWhiteSpace($Text)) { $Text = $Default }
    return [TimeSpan]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture)
}

# ------------------------------------------------------------ file finding ---

function Find-LatestImportFile {
    # Newest file matching any of the patterns across the given folders. Returns a FileInfo or $null.
    param([string[]]$Folders, $Patterns)
    $all = @()
    foreach ($folder in @($Folders)) {
        if ([string]::IsNullOrWhiteSpace($folder) -or -not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($pat in @($Patterns)) {
            if ([string]::IsNullOrWhiteSpace($pat)) { continue }
            $all += @(Get-ChildItem -LiteralPath $folder -File -Filter $pat -ErrorAction SilentlyContinue)
        }
    }
    if ($all.Count -eq 0) { return $null }
    return ($all | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
}

function Test-ImportFileArrived {
    # Has today's feed file arrived, on time, and is it non-empty?
    param($File, $Config, [string]$SearchedIn, [datetime]$Now)
    $name = 'Feed file arrived'
    $patterns = (@(Get-Opt $Config 'filePattern' '*.csv') -join ', ')
    $deadline = Parse-TimeOfDay (Get-Opt $Config 'fileMustArriveBy' '06:00')
    $pastDeadline = $Now.TimeOfDay -ge $deadline
    $due = $Now.Date.Add($deadline).ToString('HH:mm')

    if ($null -eq $File) {
        $status = 'WARN'; if ($pastDeadline) { $status = 'FAIL' }
        return New-CheckResult $name $status "No file matching '$patterns' found in $SearchedIn (due by $due)."
    }
    $when = $File.LastWriteTime
    $whenText = $when.ToString('ddd dd MMM HH:mm')
    if ($File.Length -eq 0) {
        return New-CheckResult $name 'FAIL' "$($File.Name) ($whenText) is EMPTY (0 bytes)."
    }
    if ($when.Date -eq $Now.Date) {
        $arrival = $when.TimeOfDay
        if ($arrival -gt $deadline) {
            return New-CheckResult $name 'WARN' "$($File.Name) arrived LATE today at $($when.ToString('HH:mm')) (due by $due)."
        }
        return New-CheckResult $name 'OK' "$($File.Name) arrived today at $($when.ToString('HH:mm')) ($([math]::Round($File.Length / 1KB, 1)) KB)."
    }
    if ($when.Date -gt $Now.Date) {
        return New-CheckResult $name 'WARN' "$($File.Name) has a date in the future ($whenText) - check the PC's clock."
    }
    if (-not $pastDeadline -and $when.Date -eq $Now.Date.AddDays(-1)) {
        return New-CheckResult $name 'OK' "Today's file is not due until $due yet. Newest is yesterday's $($File.Name) ($whenText)."
    }
    return New-CheckResult $name 'FAIL' "Today's file has NOT arrived. Newest is $($File.Name) from $whenText."
}

# ----------------------------------------------------------- file reading ---

function Find-Delimiter {
    param([string]$Line)
    $best = ','; $bestCount = 0
    foreach ($d in @(',', ';', "`t", '|')) {
        $c = ($Line.ToCharArray() | Where-Object { $_ -eq [char]$d }).Count
        if ($c -gt $bestCount) { $best = $d; $bestCount = $c }
    }
    return $best
}

function Read-FeedFile {
    # Returns @{ Rows; Columns; Delimiter }. Throws if the file can't be read.
    param([string]$Path, $FileCfg)
    $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop | Where-Object { $_.Trim() -ne '' })
    $skip = [int](Get-Opt $FileCfg 'skipLines' 0)
    if ($skip -gt 0) { $lines = @($lines | Select-Object -Skip $skip) }
    if ($lines.Count -eq 0) { return [pscustomobject]@{ Rows = @(); Columns = @(); Delimiter = ',' } }

    $delim = [string](Get-Opt $FileCfg 'delimiter' 'auto')
    if ($delim -eq 'auto') { $delim = Find-Delimiter $lines[0] }
    elseif ($delim -eq '\t' -or $delim -eq 'tab') { $delim = "`t" }

    $hasHeader = [bool](Get-Opt $FileCfg 'hasHeader' $true)
    if ($hasHeader) {
        $cols = @($lines[0].Split([char]$delim) | ForEach-Object { $_.Trim().Trim('"').Trim() })
        $data = @($lines | Select-Object -Skip 1)
    }
    else {
        $cols = @(Get-Opt $FileCfg 'columnNames' @())
        $fieldCount = $lines[0].Split([char]$delim).Count
        for ($i = $cols.Count; $i -lt $fieldCount; $i++) { $cols += "Column$($i + 1)" }
        $data = $lines
    }
    $empty = @($cols | Where-Object { $_ -eq '' })
    if ($empty.Count -gt 0) { throw "The header row has $($empty.Count) empty column name(s)." }
    $dupes = @($cols | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($dupes.Count -gt 0) { throw "The header row has duplicate column names: $($dupes -join ', ')." }

    $rows = @()
    if ($data.Count -gt 0) { $rows = @($data | ConvertFrom-Csv -Delimiter ([char]$delim) -Header $cols) }
    return [pscustomobject]@{ Rows = $rows; Columns = $cols; Delimiter = $delim }
}

function Get-Cell {
    param($Row, [string]$Column)
    $p = $Row.PSObject.Properties[$Column]
    if ($null -eq $p -or $null -eq $p.Value) { return '' }
    return [string]$p.Value
}

# ------------------------------------------------------- content checks ---

function Get-NumericColumnRules {
    # Which columns hold feed numbers, and what range is allowed for each.
    param($Data, $FileCfg, [hashtable]$ColMap, [string]$KeyCol)
    $rules = [ordered]@{}
    $numCfg = Get-Opt $FileCfg 'numericColumns' $null
    if ($null -ne $numCfg) {
        foreach ($p in $numCfg.PSObject.Properties) {
            if ($p.Name.StartsWith('_')) { continue }
            $actual = $ColMap[$p.Name.Trim().ToLower()]
            if ($actual) { $rules[$actual] = $p.Value } else { $rules[$p.Name] = $null }
        }
        return $rules
    }
    if (-not [bool](Get-Opt $FileCfg 'autoDetectNumericColumns' $true)) { return $rules }
    # Auto-detect: any column (other than the key) where 90%+ of filled values are numbers.
    foreach ($c in $Data.Columns) {
        if ($c -eq $KeyCol) { continue }
        $filled = 0; $numeric = 0
        foreach ($r in $Data.Rows) {
            $v = Get-Cell $r $c
            if ($v.Trim() -eq '') { continue }
            $filled++
            if ($null -ne (ConvertTo-Number $v)) { $numeric++ }
        }
        if ($filled -gt 0 -and ($numeric / $filled) -ge 0.9) { $rules[$c] = [pscustomobject]@{ min = 0 } }
    }
    return $rules
}

function Test-FeedFileContent {
    # Checks the feed numbers in today's file, and compares them with the previous file if there is one.
    param($Data, $FileCfg, $PreviousData, [string]$PreviousLabel)
    $results = New-Object System.Collections.ArrayList
    $rows = @($Data.Rows)
    $cols = @($Data.Columns)
    $maxExamples = [int](Get-Opt $FileCfg 'maxExamples' 5)

    $minRows = [int](Get-Opt $FileCfg 'minRows' 1)
    if ($rows.Count -lt $minRows) {
        [void]$results.Add((New-CheckResult 'File has data' 'FAIL' "File has $($rows.Count) data row(s); expected at least $minRows."))
        return $results
    }
    [void]$results.Add((New-CheckResult 'File has data' 'OK' "$($rows.Count) rows, $($cols.Count) columns."))

    $colMap = @{}
    foreach ($c in $cols) { $colMap[$c.Trim().ToLower()] = $c }

    $required = @(Get-Opt $FileCfg 'requiredColumns' @())
    if ($required.Count -gt 0) {
        $missing = @($required | Where-Object { -not $colMap.ContainsKey(([string]$_).Trim().ToLower()) })
        if ($missing.Count -gt 0) {
            [void]$results.Add((New-CheckResult 'Required columns' 'FAIL' "Missing column(s): $($missing -join ', '). Columns in file: $($cols -join ', ')."))
        }
        else {
            [void]$results.Add((New-CheckResult 'Required columns' 'OK' "All $($required.Count) required columns present."))
        }
    }

    $keyName = [string](Get-Opt $FileCfg 'keyColumn' '')
    $keyCol = $cols[0]
    if ($keyName) {
        if ($colMap.ContainsKey($keyName.Trim().ToLower())) { $keyCol = $colMap[$keyName.Trim().ToLower()] }
        else {
            [void]$results.Add((New-CheckResult 'ID column' 'FAIL' "ID column '$keyName' (keyColumn) is not in the file."))
            return $results
        }
    }

    # Duplicate IDs
    $dupes = @($rows | Group-Object { (Get-Cell $_ $keyCol).Trim() } | Where-Object { $_.Count -gt 1 -and $_.Name -ne '' })
    if ($dupes.Count -gt 0) {
        $ex = ($dupes | Select-Object -First $maxExamples | ForEach-Object { "$($_.Name) (x$($_.Count))" }) -join ', '
        [void]$results.Add((New-CheckResult "Duplicate $keyCol" 'WARN' "$($dupes.Count) $keyCol value(s) appear more than once: $ex"))
    }
    $blankKeys = @($rows | Where-Object { (Get-Cell $_ $keyCol).Trim() -eq '' }).Count
    if ($blankKeys -gt 0) {
        [void]$results.Add((New-CheckResult "Blank $keyCol" 'FAIL' "$blankKeys row(s) have no $keyCol."))
    }

    # Feed values: blanks, non-numbers, out of range
    $rules = Get-NumericColumnRules $Data $FileCfg $colMap $keyCol
    if ($rules.Count -eq 0) {
        [void]$results.Add((New-CheckResult 'Feed values' 'SKIP' 'No numeric feed columns configured or detected.'))
    }
    foreach ($col in @($rules.Keys)) {
        $rule = $rules[$col]
        if ($null -eq $rule) {
            [void]$results.Add((New-CheckResult "Values: $col" 'FAIL' "Feed column '$col' (in numericColumns) is not in the file. Columns in file: $($cols -join ', ')."))
            $rules.Remove($col)
            continue
        }
        $min = Get-Opt $rule 'min' $null
        $max = Get-Opt $rule 'max' $null
        $allowBlank = [bool](Get-Opt $rule 'allowBlank' $false)
        $problems = New-Object System.Collections.ArrayList
        $sum = 0.0; $count = 0; $lo = $null; $hi = $null
        foreach ($r in $rows) {
            $raw = Get-Cell $r $col
            $id = (Get-Cell $r $keyCol).Trim()
            if ($raw.Trim() -eq '') {
                if (-not $allowBlank) { [void]$problems.Add("$keyCol $id is blank") }
                continue
            }
            $n = ConvertTo-Number $raw
            if ($null -eq $n) { [void]$problems.Add("$keyCol $id = '$raw' (not a number)"); continue }
            if ($null -ne $min -and $n -lt [double]$min) { [void]$problems.Add("$keyCol $id = $(Format-Num $n) (below min $min)") }
            elseif ($null -ne $max -and $n -gt [double]$max) { [void]$problems.Add("$keyCol $id = $(Format-Num $n) (above max $max)") }
            $sum += $n; $count++
            if ($null -eq $lo -or $n -lt $lo) { $lo = $n }
            if ($null -eq $hi -or $n -gt $hi) { $hi = $n }
        }
        if ($problems.Count -gt 0) {
            $ex = ($problems | Select-Object -First $maxExamples) -join '; '
            $more = ''; if ($problems.Count -gt $maxExamples) { $more = " (+$($problems.Count - $maxExamples) more)" }
            [void]$results.Add((New-CheckResult "Values: $col" 'FAIL' "$($problems.Count) bad value(s): $ex$more"))
        }
        else {
            [void]$results.Add((New-CheckResult "Values: $col" 'OK' "$count values OK (min $(Format-Num $lo), max $(Format-Num $hi), total $(Format-Num $sum))."))
        }
    }

    # Compare with the previous file
    if ($null -eq $PreviousData) {
        [void]$results.Add((New-CheckResult 'Change vs previous file' 'SKIP' 'No earlier file saved yet - day-to-day comparisons start from the next run.'))
        return $results
    }
    $prevRows = @($PreviousData.Rows)
    $prevKeyCol = $null
    foreach ($c in $PreviousData.Columns) { if ($c.Trim().ToLower() -eq $keyCol.Trim().ToLower()) { $prevKeyCol = $c } }
    if ($null -eq $prevKeyCol) {
        [void]$results.Add((New-CheckResult 'Change vs previous file' 'WARN' "Previous file ($PreviousLabel) has no '$keyCol' column - the file layout has changed."))
        return $results
    }

    $maxRowPct = [double](Get-Opt $FileCfg 'maxRowCountChangePercent' 10)
    $rowPct = Get-Percent $prevRows.Count $rows.Count
    $curKeys = @{}; foreach ($r in $rows) { $curKeys[(Get-Cell $r $keyCol).Trim()] = $r }
    $prevKeys = @{}; foreach ($r in $prevRows) { $prevKeys[(Get-Cell $r $prevKeyCol).Trim()] = $r }
    $gone = @($prevKeys.Keys | Where-Object { -not $curKeys.ContainsKey($_) })
    $new = @($curKeys.Keys | Where-Object { -not $prevKeys.ContainsKey($_) })
    $detail = "$($prevRows.Count) -> $($rows.Count) rows ($(Format-Pct $rowPct)); $($new.Count) new, $($gone.Count) gone vs $PreviousLabel."
    if ($gone.Count -gt 0) { $detail += " Gone: $((@($gone) | Sort-Object | Select-Object -First $maxExamples) -join ', ')." }
    if ([math]::Abs($rowPct) -gt $maxRowPct) {
        [void]$results.Add((New-CheckResult 'Row count vs previous' 'WARN' "Big change in number of rows: $detail"))
    }
    else {
        [void]$results.Add((New-CheckResult 'Row count vs previous' 'OK' $detail))
    }

    $maxPct = [double](Get-Opt $FileCfg 'maxChangePercent' 30)
    $maxTotalPct = [double](Get-Opt $FileCfg 'maxTotalChangePercent' 15)
    foreach ($col in $rules.Keys) {
        $prevCol = $null
        foreach ($c in $PreviousData.Columns) { if ($c.Trim().ToLower() -eq $col.Trim().ToLower()) { $prevCol = $c } }
        if ($null -eq $prevCol) { continue }
        $changed = New-Object System.Collections.ArrayList
        $curTotal = 0.0; $prevTotal = 0.0
        foreach ($k in $curKeys.Keys) {
            $cur = ConvertTo-Number (Get-Cell $curKeys[$k] $col)
            if ($null -ne $cur) { $curTotal += $cur }
            if (-not $prevKeys.ContainsKey($k)) { continue }
            $prev = ConvertTo-Number (Get-Cell $prevKeys[$k] $prevCol)
            if ($null -eq $cur -or $null -eq $prev) { continue }
            $pct = Get-Percent $prev $cur
            if ([math]::Abs($pct) -gt $maxPct) {
                [void]$changed.Add([pscustomobject]@{ Key = $k; Prev = $prev; Cur = $cur; Pct = $pct })
            }
        }
        foreach ($k in $prevKeys.Keys) {
            $prev = ConvertTo-Number (Get-Cell $prevKeys[$k] $prevCol)
            if ($null -ne $prev) { $prevTotal += $prev }
        }
        $totalPct = Get-Percent $prevTotal $curTotal
        $totalText = "total $(Format-Num $prevTotal) -> $(Format-Num $curTotal) ($(Format-Pct $totalPct))"
        if ($changed.Count -gt 0) {
            $ex = ($changed | Sort-Object { [math]::Abs($_.Pct) } -Descending | Select-Object -First $maxExamples |
                ForEach-Object { "$($_.Key): $(Format-Num $_.Prev) -> $(Format-Num $_.Cur) ($(Format-Pct $_.Pct))" }) -join '; '
            [void]$results.Add((New-CheckResult "Change: $col" 'WARN' "$($changed.Count) $keyCol value(s) changed more than $maxPct% vs ${PreviousLabel}: $ex. ($totalText)"))
        }
        elseif ([math]::Abs($totalPct) -gt $maxTotalPct) {
            [void]$results.Add((New-CheckResult "Change: $col" 'WARN' "Overall amount changed more than $maxTotalPct%: $totalText vs $PreviousLabel."))
        }
        else {
            [void]$results.Add((New-CheckResult "Change: $col" 'OK' "No big changes vs $PreviousLabel ($totalText)."))
        }
    }
    return $results
}

# ------------------------------------------------------------- history ---

function Save-FileToHistory {
    param($File, [string]$HistoryDir, [datetime]$Now, [int]$KeepDays = 30)
    New-Item -ItemType Directory -Force -Path $HistoryDir | Out-Null
    $dest = Join-Path $HistoryDir ('{0}__{1}' -f $Now.ToString('yyyy-MM-dd'), $File.Name)
    Copy-Item -LiteralPath $File.FullName -Destination $dest -Force
    $cutoff = $Now.Date.AddDays(-$KeepDays).ToString('yyyy-MM-dd')
    Get-ChildItem -LiteralPath $HistoryDir -File | Where-Object {
        $_.Name -match '^(\d{4}-\d{2}-\d{2})__' -and $Matches[1] -lt $cutoff
    } | Remove-Item -Force -ErrorAction SilentlyContinue
}

function Get-PreviousHistoryFile {
    # Most recent saved file from a day BEFORE today.
    param([string]$HistoryDir, [datetime]$Now)
    if (-not (Test-Path -LiteralPath $HistoryDir)) { return $null }
    $today = $Now.ToString('yyyy-MM-dd')
    return (Get-ChildItem -LiteralPath $HistoryDir -File | Where-Object {
            $_.Name -match '^(\d{4}-\d{2}-\d{2})__' -and $Matches[1] -lt $today
        } | Sort-Object Name -Descending | Select-Object -First 1)
}

# ----------------------------------------------- import confirmation (PC) ---

function Test-ImportConfirmation {
    # Did DelPro / AfiFarm actually pick up the file? Configured per farm.
    param($Config, $File, [string]$FarmFolder, [string]$ImportFolder, [datetime]$Now)
    $name = 'Imported into farm software'
    $ic = Get-Opt $Config 'importConfirmation' $null
    $type = [string](Get-Opt $ic 'type' 'none')
    $pickup = [int](Get-Opt $ic 'pickupWithinMinutes' 60)
    if ($type -eq 'none') { return New-CheckResult $name 'SKIP' 'Not configured (importConfirmation.type = none).' }
    if ($null -eq $File) { return New-CheckResult $name 'SKIP' 'No feed file to check.' }

    $minutesSince = [math]::Round(($Now - $File.LastWriteTime).TotalMinutes)
    $withinWindow = $minutesSince -le $pickup

    switch ($type) {
        'fileMoved' {
            $inImport = [IO.Path]::GetFullPath($File.DirectoryName).TrimEnd('\', '/') -eq [IO.Path]::GetFullPath($ImportFolder).TrimEnd('\', '/')
            if (-not $inImport) {
                return New-CheckResult $name 'OK' "$($File.Name) has been picked up (now in $($File.DirectoryName))."
            }
            if ($withinWindow) {
                return New-CheckResult $name 'OK' "$($File.Name) is waiting to be imported (arrived $minutesSince min ago; allowed $pickup min)."
            }
            return New-CheckResult $name 'FAIL' "$($File.Name) is still waiting in the import folder after $minutesSince min - it has NOT been imported."
        }
        'logFile' {
            $logPath = Resolve-ConfigPath (Get-Opt $ic 'logFile' '') $FarmFolder
            if (-not $logPath) { return New-CheckResult $name 'FAIL' 'importConfirmation.logFile is not set.' }
            $log = Get-ChildItem -Path $logPath -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($null -eq $log) { return New-CheckResult $name 'FAIL' "Import log not found: $logPath" }
            if ($log.LastWriteTime -lt $File.LastWriteTime) {
                $st = 'FAIL'; if ($withinWindow) { $st = 'OK' }
                return New-CheckResult $name $st "Import log ($($log.Name)) has not been written since the file arrived ($minutesSince min ago)."
            }
            $tail = @(Get-Content -LiteralPath $log.FullName -Tail ([int](Get-Opt $ic 'linesToRead' 300)))
            $okPat = [string](Get-Opt $ic 'successPattern' '(?i)success|completed')
            $errPat = [string](Get-Opt $ic 'errorPattern' '(?i)error|fail|exception')
            $lastOk = -1; $lastErr = -1
            for ($i = 0; $i -lt $tail.Count; $i++) {
                if ($tail[$i] -match $errPat) { $lastErr = $i }
                elseif ($tail[$i] -match $okPat) { $lastOk = $i }
            }
            if ($lastErr -gt $lastOk) { return New-CheckResult $name 'FAIL' "Import log shows an error: $($tail[$lastErr].Trim())" }
            if ($lastOk -ge 0) { return New-CheckResult $name 'OK' "Import log: $($tail[$lastOk].Trim())" }
            return New-CheckResult $name 'WARN' "No success or error message found in $($log.Name)."
        }
        default { return New-CheckResult $name 'FAIL' "Unknown importConfirmation.type '$type' (use none, fileMoved or logFile)." }
    }
}

# ------------------------------------------------------ PC health checks ---

function Test-RequiredProcesses {
    param($Names)
    foreach ($n in @($Names)) {
        if ([string]::IsNullOrWhiteSpace($n)) { continue }
        $pn = $n -replace '(?i)\.exe$', ''
        if (Get-Process -Name $pn -ErrorAction SilentlyContinue) { New-CheckResult "Program: $pn" 'OK' "$pn is running." }
        else { New-CheckResult "Program: $pn" 'FAIL' "$pn is NOT running - the farm software may be closed or crashed." }
    }
}

function Test-RequiredServices {
    param($Names)
    foreach ($n in @($Names)) {
        if ([string]::IsNullOrWhiteSpace($n)) { continue }
        $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
        if ($null -eq $svc) { New-CheckResult "Service: $n" 'FAIL' "Windows service '$n' was not found on this PC." }
        elseif ([string]$svc.Status -ne 'Running') { New-CheckResult "Service: $n" 'FAIL' "Windows service '$($svc.DisplayName)' is $($svc.Status)." }
        else { New-CheckResult "Service: $n" 'OK' "$($svc.DisplayName) is running." }
    }
}

function Test-DiskSpace {
    param([string]$Path, [double]$MinFreeGB)
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Path))
        $drive = New-Object IO.DriveInfo($root)
        $free = [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
        if ($free -lt $MinFreeGB) { return New-CheckResult 'Disk space' 'WARN' "Only $free GB free on $root (want at least $MinFreeGB GB)." }
        return New-CheckResult 'Disk space' 'OK' "$free GB free on $root."
    }
    catch { return New-CheckResult 'Disk space' 'SKIP' "Could not read disk space: $($_.Exception.Message)" }
}

function Test-SqlChecks {
    # Optional read-only queries against the farm software's local SQL Server database.
    param($Checks, [datetime]$Now)
    foreach ($c in @($Checks)) {
        if ($null -eq $c) { continue }
        $name = "Database: $(Get-Opt $c 'name' 'query')"
        $q = [string](Get-Opt $c 'query' '')
        if ($q -notmatch '^\s*SELECT\s' -or $q -match ';\s*\S' -or
            $q -match '(?i)\b(insert|update|delete|drop|alter|exec|execute|into|merge|truncate|create|grant)\b') {
            New-CheckResult $name 'FAIL' 'Only a single read-only SELECT query is allowed here.'
            continue
        }
        $conn = $null
        try {
            $conn = New-Object System.Data.SqlClient.SqlConnection ([string](Get-Opt $c 'connectionString' ''))
            $conn.Open()
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = $q
            $cmd.CommandTimeout = 30
            $v = $cmd.ExecuteScalar()
        }
        catch {
            New-CheckResult $name 'FAIL' "Could not run the query: $($_.Exception.Message)"
            continue
        }
        finally { if ($conn) { $conn.Dispose() } }

        $expect = [string](Get-Opt $c 'expect' 'notEmpty')
        if ($null -eq $v -or $v -is [System.DBNull]) { New-CheckResult $name 'FAIL' 'Query returned nothing.'; continue }
        switch ($expect) {
            'dateIsToday' {
                $d = [datetime]$v
                if ($d.Date -eq $Now.Date) { New-CheckResult $name 'OK' "Latest is today ($($d.ToString('HH:mm')))." }
                else { New-CheckResult $name 'FAIL' "Latest is $($d.ToString('ddd dd MMM HH:mm')), not today." }
            }
            'dateWithinHours' {
                $d = [datetime]$v; $h = [double](Get-Opt $c 'hours' 24)
                $age = [math]::Round(($Now - $d).TotalHours, 1)
                if ($age -le $h) { New-CheckResult $name 'OK' "Latest is $age h old ($($d.ToString('ddd HH:mm')))." }
                else { New-CheckResult $name 'FAIL' "Latest is $age h old ($($d.ToString('ddd dd MMM HH:mm'))); expected within $h h." }
            }
            'range' {
                $n = ConvertTo-Number ([string]$v); $min = Get-Opt $c 'min' $null; $max = Get-Opt $c 'max' $null
                if ($null -eq $n) { New-CheckResult $name 'FAIL' "Expected a number, got '$v'." }
                elseif (($null -ne $min -and $n -lt [double]$min) -or ($null -ne $max -and $n -gt [double]$max)) {
                    New-CheckResult $name 'FAIL' "Value $(Format-Num $n) is outside $min..$max."
                }
                else { New-CheckResult $name 'OK' "Value $(Format-Num $n) is within $min..$max." }
            }
            default { New-CheckResult $name 'OK' "Returned: $v" }
        }
    }
}

# ------------------------------------------------- Box folder layout checks ---
# The IDEAL FEEDING flowcharts: the farm's Box folder holds BCSProcess, Input, Output and Process
# (and Reports on Afimilk). Each entry in boxFolders describes what one of those folders must hold.

function Get-FolderFiles {
    param([string]$Folder, [string]$Pattern)
    return @(Get-ChildItem -LiteralPath $Folder -File -Filter $Pattern -ErrorAction SilentlyContinue |
            Where-Object { -not $_.Name.StartsWith('~$') -and $_.Name -ne 'desktop.ini' -and $_.Name -ne 'Thumbs.db' })
}

function Add-Fix {
    param([string]$Message, $Rule)
    $fix = [string](Get-Opt $Rule 'fix' '')
    if ($fix) { return "$Message -> $fix" }
    return $Message
}

function Test-BoxFolder {
    # Checks one folder rule. Returns one result: worst status, with every problem in the message.
    param($Rule, [string]$FarmFolder, $Config, [datetime]$Now)
    $folderName = [string](Get-Opt $Rule 'folder' '')
    $name = "Box: $folderName"
    $path = Resolve-ConfigPath $folderName $FarmFolder
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        return New-CheckResult $name 'FAIL' "Folder '$folderName' is missing from the farm's Box folder ($FarmFolder)."
    }
    $deadline = Parse-TimeOfDay (Get-Opt $Config 'fileMustArriveBy' '06:00')
    $beforeDeadline = $Now.TimeOfDay -lt $deadline
    $issues = New-Object System.Collections.ArrayList   # @(status, message)
    $notes = New-Object System.Collections.ArrayList

    if ([bool](Get-Opt $Rule 'mustBeEmpty' $false)) {
        $grace = [int](Get-Opt $Rule 'graceMinutes' 0)
        $files = @(Get-FolderFiles $path '*')
        $stuck = @($files | Where-Object { ($Now - $_.LastWriteTime).TotalMinutes -gt $grace })
        $fresh = @($files | Where-Object { ($Now - $_.LastWriteTime).TotalMinutes -le $grace })
        if ($stuck.Count -gt 0) {
            $list = ($stuck | Sort-Object Name | Select-Object -First 8 | ForEach-Object { "$($_.Name) ($($_.LastWriteTime.ToString('ddd HH:mm')))" }) -join ', '
            [void]$issues.Add(@('FAIL', (Add-Fix "Must be empty but has $($stuck.Count) file(s): $list" $Rule)))
        }
        elseif ($fresh.Count -gt 0) {
            [void]$notes.Add("$($fresh.Count) file(s) arrived in the last $grace min and are still being processed: $(($fresh | ForEach-Object { $_.Name }) -join ', ')")
        }
        else { [void]$notes.Add('empty') }
    }

    foreach ($fr in @(Get-Opt $Rule 'files' @())) {
        $pat = [string](Get-Opt $fr 'pattern' '*')
        $label = [string](Get-Opt $fr 'name' ($pat.TrimEnd('*').Trim()))
        $files = @(Get-FolderFiles $path $pat)
        $min = [int](Get-Opt $fr 'minCount' 1)
        $exact = Get-Opt $fr 'count' $null
        if ($files.Count -lt $min) {
            [void]$issues.Add(@('FAIL', (Add-Fix "No '$label' file (looked for $pat)." $fr)))
            continue
        }
        if ($null -ne $exact -and $files.Count -ne [int]$exact) {
            [void]$issues.Add(@('WARN', "Expected $exact '$label' file(s), found $($files.Count): $(($files | ForEach-Object { $_.Name }) -join ', ')."))
        }
        if ((Get-Opt $fr 'dated' '') -eq 'today') {
            $old = @($files | Where-Object { $_.LastWriteTime.Date -ne $Now.Date })
            if ($old.Count -gt 0) {
                $list = ($old | Sort-Object Name | ForEach-Object { "$($_.Name) ($($_.LastWriteTime.ToString('ddd dd MMM HH:mm')))" }) -join ', '
                $yesterdayOnly = @($old | Where-Object { $_.LastWriteTime.Date -ne $Now.Date.AddDays(-1) }).Count -eq 0
                if ($beforeDeadline -and $yesterdayOnly) {
                    [void]$notes.Add("$($old.Count) '$label' file(s) still yesterday's - not due until $($Now.Date.Add($deadline).ToString('HH:mm'))")
                }
                else {
                    [void]$issues.Add(@('FAIL', (Add-Fix "$($old.Count) of $($files.Count) '$label' file(s) do NOT have today's date: $list." $fr)))
                }
            }
        }
        [void]$notes.Add("$($files.Count) x $label")
    }

    foreach ($pair in @(Get-Opt $Rule 'sameCount' @())) {
        $a = [string](Get-Opt $pair 'files' ''); $b = [string](Get-Opt $pair 'as' '')
        if (-not $a -or -not $b) { continue }
        $na = @(Get-FolderFiles $path $a).Count; $nb = @(Get-FolderFiles $path $b).Count
        if ($na -ne $nb) {
            [void]$issues.Add(@('FAIL', "There are $na '$($a.TrimEnd('*').Trim())' file(s) but $nb '$($b.TrimEnd('*').Trim())' file(s) - there must be the same number."))
        }
    }

    foreach ($nt in @(Get-Opt $Rule 'notNewerThan' @())) {
        # e.g. MENU files changed today AFTER the INVOER files were last updated -> run the server again.
        $newerPat = [string](Get-Opt $nt 'files' ''); $thanPat = [string](Get-Opt $nt 'than' '')
        $than = @(Get-FolderFiles $path $thanPat | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
        if ($than.Count -eq 0) { continue }
        $cut = $than[0].LastWriteTime
        $newer = @(Get-FolderFiles $path $newerPat | Where-Object { $_.LastWriteTime -gt $cut -and $_.LastWriteTime.Date -eq $Now.Date })
        if ($newer.Count -gt 0) {
            $list = ($newer | ForEach-Object { "$($_.Name) ($($_.LastWriteTime.ToString('HH:mm')))" }) -join ', '
            [void]$issues.Add(@('WARN', (Add-Fix "Changed after the last $($thanPat.TrimEnd('*').Trim()) update at $($cut.ToString('HH:mm')): $list." $nt)))
        }
    }

    if ($issues.Count -eq 0) {
        $msg = 'OK'; if ($notes.Count -gt 0) { $msg = (@($notes) -join '; ') + '.' }
        return New-CheckResult $name 'OK' $msg
    }
    $status = 'WARN'
    foreach ($i in $issues) { if ($i[0] -eq 'FAIL') { $status = 'FAIL' } }
    return New-CheckResult $name $status ((@($issues | ForEach-Object { $_[1] })) -join ' | ')
}

function Test-BoxFolders {
    param($Config, [string]$FarmFolder, [datetime]$Now)
    foreach ($rule in @(Get-Opt $Config 'boxFolders' @())) {
        if ($null -eq $rule -or -not (Get-Opt $rule 'folder' '')) { continue }
        Test-BoxFolder $rule $FarmFolder $Config $Now
    }
}

function Test-DateFormat {
    # Afimilk validation errors happen when Windows' short date isn't day/month/year (Annexure D3).
    param([string]$Expected, [string]$ShortDatePattern = [Globalization.CultureInfo]::CurrentCulture.DateTimeFormat.ShortDatePattern)
    $name = 'Windows date format'
    if ($Expected -ne 'dayFirst') { return New-CheckResult $name 'FAIL' "Unknown dateFormat '$Expected' (use dayFirst)." }
    if ($ShortDatePattern -match '^\s*d') { return New-CheckResult $name 'OK' "Short date is $ShortDatePattern (day first)." }
    return New-CheckResult $name 'FAIL' "Short date is $ShortDatePattern - must be day/month/year or the import gives a validation error -> Control Panel > Clock and Region > Region > set short and long date to day/month/year > Apply, then run the server again."
}

# ------------------------------------------------------------ run checks ---

function Invoke-FarmChecks {
    # Runs every check for one farm. Source 'farm-pc' = on the farmer's PC (all checks);
    # 'office' = from the office through Box (file checks only).
    param($Config, [string]$FarmFolder, [string]$StateDir, [datetime]$Now,
        [ValidateSet('farm-pc', 'office')][string]$Source)

    $results = New-Object System.Collections.ArrayList
    $importSetting = [string](Get-Opt $Config 'importFolder' '.')
    $processedSetting = [string](Get-Opt (Get-Opt $Config 'importConfirmation' $null) 'processedFolder' '')
    $canSeeFiles = ($Source -eq 'farm-pc') -or (Test-IsRelativePath $importSetting)
    $file = $null
    $checkFeedFile = [bool](Get-Opt $Config 'checkFeedFile' $true)

    foreach ($r in @(Test-BoxFolders $Config $FarmFolder $Now)) { [void]$results.Add($r) }

    if (-not $checkFeedFile) {
        # Feed-value checks are off (e.g. the Invoer files are not plain CSV/text).
    }
    elseif (-not $canSeeFiles) {
        [void]$results.Add((New-CheckResult 'Feed file arrived' 'SKIP' "Import folder is a local path on the farm PC ($importSetting) - checked by the PC check only."))
    }
    else {
        $importFolder = Resolve-ConfigPath $importSetting $FarmFolder
        $folders = @($importFolder)
        if ($processedSetting -and (($Source -eq 'farm-pc') -or (Test-IsRelativePath $processedSetting))) {
            $folders += Resolve-ConfigPath $processedSetting $FarmFolder
        }
        if (-not (Test-Path -LiteralPath $importFolder)) {
            [void]$results.Add((New-CheckResult 'Feed file arrived' 'FAIL' "Import folder not found: $importFolder"))
        }
        else {
            $file = Find-LatestImportFile $folders (Get-Opt $Config 'filePattern' '*.csv')
            [void]$results.Add((Test-ImportFileArrived $file $Config ($folders -join ' / ') $Now))
        }
    }

    if ($null -ne $file -and $file.Length -gt 0 -and $file.LastWriteTime.Date -ne $Now.Date) {
        [void]$results.Add((New-CheckResult 'Feed values' 'SKIP' "Not checked - $($file.Name) is not today's file."))
    }
    elseif ($null -ne $file -and $file.Length -gt 0) {
        $fileCfg = Get-Opt $Config 'file' $null
        $historyDir = Join-Path $StateDir 'history'
        $prevFile = Get-PreviousHistoryFile $historyDir $Now
        $data = $null
        try { $data = Read-FeedFile $file.FullName $fileCfg }
        catch { [void]$results.Add((New-CheckResult 'File readable' 'FAIL' "Could not read $($file.Name): $($_.Exception.Message)")) }

        if ($null -ne $data) {
            $prevData = $null; $prevLabel = ''
            if ($null -ne $prevFile) {
                $prevLabel = "the $($prevFile.Name.Substring(0, 10)) file"
                try { $prevData = Read-FeedFile $prevFile.FullName $fileCfg } catch { $prevData = $null }
                $sameHash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $prevFile.FullName -Algorithm SHA256).Hash
                if ($sameHash) {
                    [void]$results.Add((New-CheckResult 'File is new' 'WARN' "Today's file is IDENTICAL to $prevLabel - the feed may not have been updated."))
                }
            }
            foreach ($r in @(Test-FeedFileContent $data $fileCfg $prevData $prevLabel)) { [void]$results.Add($r) }
            try { Save-FileToHistory $file $historyDir $Now ([int](Get-Opt $Config 'keepHistoryDays' 30)) }
            catch { [void]$results.Add((New-CheckResult 'Save history' 'WARN' "Could not save a copy for tomorrow's comparison: $($_.Exception.Message)")) }
        }
    }

    if ($Source -eq 'farm-pc') {
        $importFolder = Resolve-ConfigPath $importSetting $FarmFolder
        if ($checkFeedFile) { [void]$results.Add((Test-ImportConfirmation $Config $file $FarmFolder $importFolder $Now)) }
        $df = [string](Get-Opt $Config 'dateFormat' '')
        if ($df) { [void]$results.Add((Test-DateFormat $df)) }
        foreach ($r in @(Test-RequiredProcesses (Get-Opt $Config 'requiredPrograms' @()))) { [void]$results.Add($r) }
        foreach ($r in @(Test-RequiredServices (Get-Opt $Config 'requiredServices' @()))) { [void]$results.Add($r) }
        foreach ($r in @(Test-SqlChecks (Get-Opt $Config 'databaseChecks' @()) $Now)) { [void]$results.Add($r) }
        $minGB = Get-Opt $Config 'minFreeDiskGB' 5
        if ($null -ne $minGB -and [double]$minGB -gt 0) { [void]$results.Add((Test-DiskSpace $FarmFolder ([double]$minGB))) }
    }

    $checks = @($results.ToArray())
    return [pscustomobject]@{
        farmName   = [string](Get-Opt $Config 'farmName' (Split-Path $FarmFolder -Leaf))
        system     = [string](Get-Opt $Config 'system' '')
        source     = $Source
        computer   = [string]$env:COMPUTERNAME
        checkedAt  = $Now.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        overall    = Get-WorstStatus $checks
        checks     = $checks
        manualChecks = [string](Get-Opt $Config '_stillManualHelp' '')
        agentVersion = $script:AgentVersion
    }
}

# ------------------------------------------------------------ dashboard ---

$script:AgentVersion = '1.0.0'

function Send-ReportToDashboard {
    # POSTs the report to the farm feed website. Returns a check result describing what happened.
    param($Report, [string]$DashboardUrl, [string]$FarmKey)
    $name = 'Sent to website'
    if ([string]::IsNullOrWhiteSpace($DashboardUrl) -or [string]::IsNullOrWhiteSpace($FarmKey)) {
        return New-CheckResult $name 'SKIP' 'No website set up (dashboardUrl / farmKey in farm-config.json).'
    }
    try {
        # Windows PowerShell 5.1 does not use TLS 1.2 by default.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $uri = $DashboardUrl.TrimEnd('/') + '/api/report'
        $body = [Text.Encoding]::UTF8.GetBytes(($Report | ConvertTo-Json -Depth 8 -Compress))
        $resp = Invoke-RestMethod -Method Post -Uri $uri -Body $body -ContentType 'application/json; charset=utf-8' `
            -Headers @{ 'x-farm-key' = $FarmKey } -TimeoutSec 30 -UseBasicParsing
        if ($resp.ok) { return New-CheckResult $name 'OK' "Sent to $DashboardUrl." }
        return New-CheckResult $name 'WARN' "Website did not accept the report: $($resp | ConvertTo-Json -Compress)"
    }
    catch {
        $msg = $_.Exception.Message
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 401) { $msg = 'the farm key is wrong (401).' }
        return New-CheckResult $name 'WARN' "Could not send to the website: $msg"
    }
}

# ---------------------------------------------------------------- output ---

function Write-JsonFile {
    param($Object, [string]$Path)
    $dir = Split-Path $Path -Parent
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = $Object | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding $false))
}

function Format-ReportText {
    param($Report)
    $lines = @()
    $lines += "$($Report.farmName) [$($Report.system)] - $($Report.overall)  (checked $($Report.checkedAt) on $($Report.computer), $($Report.source))"
    foreach ($c in @($Report.checks)) { $lines += ('  [{0,-4}] {1}: {2}' -f $c.status, $c.name, $c.message) }
    return ($lines -join [Environment]::NewLine)
}

function Get-StatusColor {
    param([string]$Status)
    switch ($Status) { 'OK' { 'Green' } 'WARN' { 'Yellow' } 'FAIL' { 'Red' } default { 'DarkGray' } }
}

function Show-Report {
    param($Report)
    Write-Host ''
    Write-Host ("=== {0} [{1}] - {2} ===" -f $Report.farmName, $Report.system, $Report.checkedAt) -ForegroundColor Cyan
    foreach ($c in @($Report.checks)) {
        Write-Host ('[{0,-4}] ' -f $c.status) -ForegroundColor (Get-StatusColor $c.status) -NoNewline
        Write-Host "$($c.name): " -NoNewline
        Write-Host $c.message
    }
    Write-Host ''
    $banner = @{ 'OK' = 'ALL GOOD'; 'WARN' = 'CHECK THE WARNINGS ABOVE'; 'FAIL' = 'PROBLEM FOUND - SEE RED LINES ABOVE' }[$Report.overall]
    Write-Host "  RESULT: $banner  " -ForegroundColor Black -BackgroundColor (Get-StatusColor $Report.overall)
    Write-Host ''
}
