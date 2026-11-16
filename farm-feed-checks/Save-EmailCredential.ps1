<#
.SYNOPSIS
    Stores the email login for the daily summary, encrypted so only this Windows user on this PC can read it.
    For Gmail / Microsoft 365 use an "app password", not your normal password.
#>
param([string]$Path = (Join-Path $PSScriptRoot 'email-credential.xml'))
$cred = Get-Credential -Message 'Email account that sends the daily feed summary'
if ($null -eq $cred) { return }
$cred | Export-Clixml -LiteralPath $Path
Write-Host "Saved to $Path"
