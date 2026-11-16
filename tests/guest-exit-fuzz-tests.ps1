<#
.SYNOPSIS
Runs the negative guest-exit fuzz campaign as a CTest entry.

.DESCRIPTION
The campaign refuses to overwrite an existing evidence directory, which is
correct for a manual run but wrong for a repeatable test. This wrapper clears
the directory first and then runs the campaign unchanged.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$Fuzzer,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$PowerShellExecutable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (Test-Path -LiteralPath $OutputDirectory) {
    Remove-Item -LiteralPath $OutputDirectory -Recurse -Force
}
$output = @(& $PowerShellExecutable -NoProfile -File $Fuzzer -Executable $Executable -OutputDirectory $OutputDirectory 2>&1)
if ($LASTEXITCODE -ne 0) { throw "The guest-exit fuzz campaign failed: $($output -join ' ')" }
$output | Where-Object { $_ -like '*passed=*' } | ForEach-Object { Write-Host $_ }
Write-Host 'PASS negative guest-exit campaign'
