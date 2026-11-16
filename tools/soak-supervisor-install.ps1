[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$Executable,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root,
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedSha256,
    [ValidateRange(1, 10080)][int]$TargetMinutes = 1440,
    [string]$TaskName = 'Atlas Soak Supervisor',
    [switch]$Remove
)

<#
.SYNOPSIS
Registers (or removes) the logon hook that drives the 24-hour soak and the
host-restart drill.

.DESCRIPTION
The soak supervisor must survive the machine restart that its own host-restart
drill performs, so it is registered to start at logon.

A per-user logon trigger is installed as a command file in the user's Startup
folder. Registering a scheduled task with an ONLOGON trigger needs an elevated
prompt, and this drill must run without one.

Register it:
  pwsh -NoProfile -File tools/soak-supervisor-install.ps1 -Executable <exe> -Root <dir> -ExpectedSha256 <hash>

Remove it:
  pwsh -NoProfile -File tools/soak-supervisor-install.ps1 -Root <dir> -Remove
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$Root = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Root)
$startupFolder = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'
$hook = Join-Path $startupFolder 'Atlas Soak Supervisor.cmd'

if ($Remove) {
    if (Test-Path -LiteralPath $hook) { Remove-Item -LiteralPath $hook -Force }
    & schtasks.exe /delete /tn $TaskName /f 2>&1 | Out-Null
    Write-Host "Removed the logon hook $hook"
    exit 0
}

if ([string]::IsNullOrWhiteSpace($Executable)) {
    throw 'Executable is required when installing the soak supervisor.'
}
if ([string]::IsNullOrWhiteSpace($ExpectedSha256)) {
    throw 'ExpectedSha256 is required when installing the soak supervisor.'
}
$resolvedExecutable = (Resolve-Path -LiteralPath $Executable).Path

$pwshExe = (Get-Command pwsh -ErrorAction Stop).Source
$script = Join-Path $repo 'tools/soak-supervisor.ps1'
# schtasks caps its action string at 261 characters, so the full command line
# goes into a generated runner and the hook points at that.
$runner = Join-Path $Root 'run-supervisor.cmd'
$runnerBody = @(
    '@echo off',
    "`"$pwshExe`" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`" -Executable `"$resolvedExecutable`" -Root `"$Root`" -ExpectedSha256 $($ExpectedSha256.ToLowerInvariant()) -TargetMinutes $TargetMinutes",
    'exit /b %ERRORLEVEL%'
) -join "`r`n"
[System.IO.File]::WriteAllText($runner, $runnerBody + "`r`n", [System.Text.Encoding]::ASCII)

if (-not (Test-Path -LiteralPath $startupFolder)) {
    New-Item -ItemType Directory -Path $startupFolder -Force | Out-Null
}
$hookBody = @('@echo off', "`"$runner`"", 'exit /b %ERRORLEVEL%') -join "`r`n"
[System.IO.File]::WriteAllText($hook, $hookBody + "`r`n", [System.Text.Encoding]::ASCII)

Write-Host "Installed the logon hook $hook"
Write-Host "  runner: $runner"
Write-Host '  it runs the soak, then the host-restart drill, then the analyzer.'
Write-Host '  remove it with:'
Write-Host "    pwsh -NoProfile -File tools/soak-supervisor-install.ps1 -Root `"$Root`" -Remove"
