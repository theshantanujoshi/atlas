[CmdletBinding()]
param([Parameter(Mandatory)][string]$Installer)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../build'))
$fixture = Join-Path $root ('soak-installer-' + [guid]::NewGuid().ToString('N'))
$appData = Join-Path $fixture 'appdata'
$startup = Join-Path $appData 'Microsoft/Windows/Start Menu/Programs/Startup'
$hook = Join-Path $startup 'Atlas Soak Supervisor.cmd'
$savedAppData = $env:APPDATA
$taskName = 'Atlas Soak Installer Test ' + [guid]::NewGuid().ToString('N')
try {
    $null = New-Item -ItemType Directory -Path $startup -Force
    Set-Content -LiteralPath $hook -Value '@echo off' -Encoding ascii
    $env:APPDATA = $appData

    $output = @(& pwsh -NoProfile -File $Installer -Root $fixture -TaskName $taskName -Remove 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Removal without -Executable failed: $($output -join ' ')" }
    if (Test-Path -LiteralPath $hook) { throw 'Removal left the logon hook installed.' }

    $output = @(& pwsh -NoProfile -File $Installer -Root $fixture -TaskName $taskName 2>&1)
    if ($LASTEXITCODE -eq 0 -or ($output -join ' ') -notmatch 'Executable is required') {
        throw 'Installation without -Executable was accepted or misdiagnosed.'
    }
    $output = @(& pwsh -NoProfile -File $Installer -Root $fixture -TaskName $taskName -Executable $Installer 2>&1)
    if ($LASTEXITCODE -eq 0 -or ($output -join ' ') -notmatch 'ExpectedSha256 is required') {
        throw 'Installation without -ExpectedSha256 was accepted or misdiagnosed.'
    }
    if (Test-Path -LiteralPath $hook) { throw 'Rejected installation created a logon hook.' }
    Write-Host 'PASS soak supervisor removal needs no executable; installation still requires one.'
} finally {
    $env:APPDATA = $savedAppData
    $resolved = [System.IO.Path]::GetFullPath($fixture)
    if ($resolved.StartsWith($root.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase) -and
        (Test-Path -LiteralPath $resolved)) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
