<#
.SYNOPSIS
    Office-side daily summary of every farm, built from the Box folders.

.DESCRIPTION
    For each farm in office-config.json:
      1. Checks the feed file in the farm's Box folder directly (arrived? values sensible? big changes?)
      2. Picks up today's report from the farm PC (written by FarmCheck.ps1 into _FarmCheck\reports\)
         and flags farms where the PC check has not been run yet.
    Writes output\summary.html (open it in a browser) plus .txt/.json, and can email the summary.

.PARAMETER Open
    Open the HTML summary in the browser when done.
.PARAMETER NoEmail
    Don't send the email even if it's enabled in the config.
.PARAMETER Now
    Pretend it is this date/time (for testing).
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'office-config.json'),
    [datetime]$Now = (Get-Date),
    [switch]$Open,
    [switch]$NoEmail
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FarmCheck.Core.ps1')
$ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)

$cfg = Read-JsonConfig $ConfigPath
$cfgDir = Split-Path ([IO.Path]::GetFullPath($ConfigPath)) -Parent
$boxRoot = Resolve-ConfigPath ([string](Get-Opt $cfg 'boxRoot' '')) $cfgDir
if (-not $boxRoot) { throw "Set boxRoot in $ConfigPath to the folder that holds all the farm folders." }
$outDir = Resolve-ConfigPath ([string](Get-Opt $cfg 'outputFolder' 'output')) $cfgDir
$stateRoot = Resolve-ConfigPath ([string](Get-Opt $cfg 'stateFolder' 'state')) $cfgDir
$pcDeadline = Parse-TimeOfDay (Get-Opt $cfg 'pcCheckDueBy' '10:00')
$today = $Now.ToString('yyyy-MM-dd')

$farmReports = @()
foreach ($farm in @(Get-Opt $cfg 'farms' @())) {
    $folderName = [string](Get-Opt $farm 'folder' '')
    $farmFolder = Join-Path $boxRoot $folderName
    $displayName = [string](Get-Opt $farm 'name' $folderName)
    $checks = New-Object System.Collections.ArrayList
    $pcChecks = @()
    $system = [string](Get-Opt $farm 'system' '')

    if (-not (Test-Path -LiteralPath $farmFolder)) {
        [void]$checks.Add((New-CheckResult 'Box folder' 'FAIL' "Folder not found: $farmFolder"))
    }
    else {
        $farmCfgPath = Join-Path $farmFolder '_FarmCheck\farm-config.json'
        $farmCfg = $null
        try { $farmCfg = Read-JsonConfig $farmCfgPath }
        catch { [void]$checks.Add((New-CheckResult 'Farm config' 'FAIL' "$($_.Exception.Message) - run Install-FarmTools.ps1.")) }

        if ($null -ne $farmCfg) {
            $displayName = [string](Get-Opt $farmCfg 'farmName' $displayName)
            $system = [string](Get-Opt $farmCfg 'system' $system)
            $safe = ($folderName -replace '[^\w\- ]', '_')
            $office = Invoke-FarmChecks -Config $farmCfg -FarmFolder $farmFolder -StateDir (Join-Path $stateRoot $safe) -Now $Now -Source 'office'
            foreach ($c in @($office.checks)) { [void]$checks.Add($c) }
        }

        # Report written on the farm PC today (synced back by Box).
        $pcPath = Join-Path $farmFolder "_FarmCheck\reports\${today}_farm-pc.json"
        if (Test-Path -LiteralPath $pcPath) {
            try {
                $pc = Read-JsonConfig $pcPath
                $pcChecks = @($pc.checks)
                $bad = @($pcChecks | Where-Object { $_.status -eq 'FAIL' -or $_.status -eq 'WARN' })
                $msg = "Ran at $(([datetime]$pc.checkedAt).ToString('HH:mm')) on $($pc.computer)."
                if ($bad.Count -gt 0) {
                    $msg += ' ' + (($bad | ForEach-Object { "$($_.name): $($_.message)" }) -join ' | ')
                }
                else { $msg += " All $($pcChecks.Count) checks OK." }
                [void]$checks.Add((New-CheckResult 'Farm PC check' ([string]$pc.overall) $msg))
            }
            catch { [void]$checks.Add((New-CheckResult 'Farm PC check' 'WARN' "Could not read $pcPath : $($_.Exception.Message)")) }
        }
        else {
            $st = 'SKIP'; $when = 'not run yet today'
            if ($Now.TimeOfDay -ge $pcDeadline) { $st = 'WARN'; $when = "NOT run today (due by $($Now.Date.Add($pcDeadline).ToString('HH:mm')))" }
            [void]$checks.Add((New-CheckResult 'Farm PC check' $st "PC check $when - connect with TeamViewer and run _FarmCheck\Run-FarmCheck.bat."))
        }
    }

    $all = @($checks.ToArray())
    $farmReports += [pscustomobject]@{
        farmName = $displayName
        system   = $system
        folder   = $folderName
        overall  = Get-WorstStatus $all
        checks   = $all
        pcChecks = $pcChecks
    }
}

# ---------------------------------------------------------------- write ---

$counts = @{ OK = 0; WARN = 0; FAIL = 0 }
foreach ($f in $farmReports) { if ($counts.ContainsKey($f.overall)) { $counts[$f.overall]++ } else { $counts['OK']++ } }
$headline = "$($counts.FAIL) problem(s), $($counts.WARN) warning(s), $($counts.OK) OK - $($farmReports.Count) farm(s)"

$summary = [pscustomobject]@{
    date      = $today
    builtAt   = $Now.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    headline  = $headline
    overall   = $(if ($counts.FAIL) { 'FAIL' } elseif ($counts.WARN) { 'WARN' } else { 'OK' })
    farms     = @($farmReports)
}

function Enc([string]$s) { [System.Net.WebUtility]::HtmlEncode($s) }

$order = @{ FAIL = 0; WARN = 1; OK = 2; SKIP = 3 }
$sorted = @($farmReports | Sort-Object { $order[$_.overall] }, farmName)
$colors = @{ OK = '#1a7f37'; WARN = '#9a6700'; FAIL = '#cf222e'; SKIP = '#6e7781' }
$bgs = @{ OK = '#dafbe1'; WARN = '#fff8c5'; FAIL = '#ffebe9'; SKIP = '#f6f8fa' }

$sb = New-Object Text.StringBuilder
[void]$sb.Append(@"
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Feed checks $today</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#1f2328;background:#fff;max-width:1100px}
h1{margin:0 0 4px;font-size:22px} .sub{color:#59636e;margin-bottom:20px}
.farm{border:1px solid #d1d9e0;border-radius:8px;margin:0 0 14px;overflow:hidden}
.farm>summary{padding:10px 14px;cursor:pointer;font-weight:600;display:flex;gap:10px;align-items:center;list-style:none}
.badge{font-size:12px;font-weight:700;padding:2px 8px;border-radius:10px;color:#fff;min-width:38px;text-align:center}
.sys{color:#59636e;font-weight:400}
table{border-collapse:collapse;width:100%;font-size:14px} td{padding:6px 14px;border-top:1px solid #eef1f4;vertical-align:top}
td.s{font-weight:700;width:48px} td.n{width:210px;color:#424a53}
</style></head><body>
<h1>Feed checks - $(Enc $Now.ToString('dddd d MMMM yyyy'))</h1>
<div class="sub">$(Enc $headline). Built $(Enc $Now.ToString('HH:mm')).</div>
"@)
foreach ($f in $sorted) {
    $openAttr = ''; if ($f.overall -ne 'OK') { $openAttr = ' open' }
    [void]$sb.Append("<details class=`"farm`"$openAttr style=`"border-left:6px solid $($colors[$f.overall])`"><summary style=`"background:$($bgs[$f.overall])`">")
    [void]$sb.Append("<span class=`"badge`" style=`"background:$($colors[$f.overall])`">$($f.overall)</span>$(Enc $f.farmName) <span class=`"sys`">$(Enc $f.system)</span></summary><table>")
    $rows = @($f.checks)
    foreach ($c in @($f.pcChecks)) {
        $rows += [pscustomobject]@{ name = "PC: $($c.name)"; status = $c.status; message = $c.message }
    }
    foreach ($c in $rows) {
        if ($c.name -eq 'Farm PC check' -and @($f.pcChecks).Count -gt 0) {
            # Details are listed row by row below, so keep just "Ran at HH:mm on PCNAME."
            $c = [pscustomobject]@{ name = $c.name; status = $c.status; message = (($c.message -split '\. ')[0]).TrimEnd('.') + '. Details in the PC rows below.' }
        }
        [void]$sb.Append("<tr><td class=`"s`" style=`"color:$($colors[[string]$c.status])`">$(Enc $c.status)</td><td class=`"n`">$(Enc $c.name)</td><td>$(Enc $c.message)</td></tr>")
    }
    [void]$sb.Append('</table></details>')
}
[void]$sb.Append('</body></html>')
$html = $sb.ToString()

$text = @("FEED CHECKS $today - $headline", '')
foreach ($f in $sorted) {
    $text += "[$($f.overall)] $($f.farmName) ($($f.system))"
    foreach ($c in @($f.checks)) { if ($c.status -ne 'OK') { $text += "    $($c.status): $($c.name) - $($c.message)" } }
}
$text = $text -join [Environment]::NewLine

$dayDir = Join-Path $outDir $today
New-Item -ItemType Directory -Force -Path $dayDir | Out-Null
$utf8 = New-Object Text.UTF8Encoding $false
Write-JsonFile $summary (Join-Path $dayDir 'summary.json')
[IO.File]::WriteAllText((Join-Path $dayDir 'summary.html'), $html, $utf8)
[IO.File]::WriteAllText((Join-Path $dayDir 'summary.txt'), $text, $utf8)
[IO.File]::WriteAllText((Join-Path $outDir 'summary.html'), $html, $utf8)

# --------------------------------------------------------------- screen ---

Write-Host ''
Write-Host "FEED CHECKS $today - $headline" -ForegroundColor Cyan
foreach ($f in $sorted) {
    Write-Host ('[{0,-4}] ' -f $f.overall) -ForegroundColor (Get-StatusColor $f.overall) -NoNewline
    Write-Host "$($f.farmName) ($($f.system))"
    foreach ($c in @($f.checks)) {
        if ($c.status -eq 'FAIL' -or $c.status -eq 'WARN') {
            Write-Host "         $($c.name): $($c.message)" -ForegroundColor (Get-StatusColor $c.status)
        }
    }
}
Write-Host ''
Write-Host "Summary: $(Join-Path $outDir 'summary.html')" -ForegroundColor DarkGray

# ---------------------------------------------------------------- email ---

$email = Get-Opt $cfg 'email' $null
if (-not $NoEmail -and [bool](Get-Opt $email 'enabled' $false)) {
    $when = [string](Get-Opt $email 'send' 'always')
    if ($when -eq 'always' -or $summary.overall -ne 'OK') {
        try {
            $params = @{
                SmtpServer = [string](Get-Opt $email 'smtpServer' '')
                Port       = [int](Get-Opt $email 'port' 587)
                UseSsl     = [bool](Get-Opt $email 'useSsl' $true)
                From       = [string](Get-Opt $email 'from' '')
                To         = @(Get-Opt $email 'to' @())
                Subject    = "[$($summary.overall)] Feed checks $today - $headline"
                Body       = $html
                BodyAsHtml = $true
                Encoding   = [Text.Encoding]::UTF8
            }
            $credFile = Resolve-ConfigPath ([string](Get-Opt $email 'credentialFile' 'email-credential.xml')) $cfgDir
            if (Test-Path -LiteralPath $credFile) { $params.Credential = Import-Clixml -LiteralPath $credFile }
            Send-MailMessage @params -WarningAction SilentlyContinue
            Write-Host "Emailed to $(@($params.To) -join ', ')." -ForegroundColor DarkGray
        }
        catch { Write-Host "Could not send email: $($_.Exception.Message)" -ForegroundColor Red }
    }
}

if ($Open) { Start-Process (Join-Path $outDir 'summary.html') }
switch ($summary.overall) { 'FAIL' { exit 1 } default { exit 0 } }
