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
    # Write-Error would terminate on its first call under 'Stop', so report the
    # per-gate detail first and fail once with the summary.
    foreach ($g in $summary.failed_gates) {
        $detail = $summary.gates.$g
        [Console]::Error.WriteLine("  - Gate $g : $($detail.required)")
    }
    throw "Soak acceptance failed: $($summary.failed_gates -join ', ')"
}

Write-Host ('PASS soak acceptance: 24-hour soak, zero crashes/orphans, ' +
    'recovery drills, and resource stability verified')
