[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$EvidenceDirectory,
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedCandidateSha256 = '3356fa30e4e65993ef3b658fb71b93af7867eb7c36c37df59544306d854ef861'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$analyzer = Join-Path $root 'tools\analyze-soak.ps1'

$summary = & $analyzer -EvidenceDirectory $EvidenceDirectory -ExpectedCandidateSha256 $ExpectedCandidateSha256 -AllowPartial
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
