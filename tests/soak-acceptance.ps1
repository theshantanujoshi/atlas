[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$analyzer = Join-Path $root 'tools\analyze-soak.ps1'

$summary = & $analyzer -EvidenceDirectory $EvidenceDirectory -AllowPartial
if (-not $?) { throw 'Failed to run soak analyzer' }

if (-not $summary.overall_passed) {
    Write-Error "Soak evidence failed acceptance criteria: $($summary.failed_gates -join ', ')"
    foreach ($g in $summary.failed_gates) {
        $detail = $summary.gates.$g
        Write-Error "  - Gate $g : $($detail.required)"
    }
    throw "Soak acceptance failed: $($summary.failed_gates -join ', ')"
}

Write-Host ('PASS soak acceptance: 24-hour soak, zero crashes/orphans, ' +
    'recovery drills, and resource stability verified')
