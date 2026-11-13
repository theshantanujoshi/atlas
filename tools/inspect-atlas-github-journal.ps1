<#
.SYNOPSIS
Validates an offline Atlas GitHub journal before a storage migration.

.DESCRIPTION
Takes the same exclusive lease as the integration service, so the summary is
not computed while that service writes. The journal and legacy delivery ledger
are read but never modified. The output contains counts and SHA-256 digests,
not repository names, delivery IDs or job results.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$JournalPath,
    [string]$IntegrationRoot = (Join-Path $PSScriptRoot '../integration/github')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$journal = [System.IO.Path]::GetFullPath($JournalPath)
if (-not (Test-Path -LiteralPath $journal -PathType Leaf)) {
    throw 'The job journal does not exist.'
}
$root = [System.IO.Path]::GetFullPath($IntegrationRoot)
Import-Module (Join-Path $root 'atlasgithub.jobs.psm1') -ErrorAction Stop

function Get-AtlasPreflightDigest {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Lines)

    $hash = [System.Security.Cryptography.IncrementalHash]::CreateHash(
        [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        foreach ($line in $Lines) {
            $hash.AppendData([System.Text.Encoding]::UTF8.GetBytes($line + "`n"))
        }
        return [System.Convert]::ToHexString($hash.GetHashAndReset()).ToLowerInvariant()
    } finally { $hash.Dispose() }
}

$lease = Enter-AtlasJournalLease -JournalPath $journal
try {
    $jobs = Read-AtlasJournal -JournalPath $journal
    $journalDeliveries = Get-AtlasRecoveredDeliveries -Jobs $jobs
    $ledger = Read-AtlasDeliveryLedger -LedgerPath (Get-AtlasDeliveryLedgerPath -JournalPath $journal)
    $allDeliveries = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($id in $journalDeliveries) { $null = $allDeliveries.Add($id) }
    $legacyOnly = 0
    foreach ($id in $ledger) {
        if ($allDeliveries.Add($id)) { $legacyOnly++ }
    }

    $identityLines = [System.Collections.Generic.List[string]]::new()
    $nonterminal = 0
    $pendingReports = 0
    foreach ($job in @($jobs.Values | Sort-Object -Property job_id)) {
        if ([string]$job.state -eq 'REPORTING_FAILED') { $pendingReports++ }
        elseif (-not (Test-AtlasTerminalState -State ([string]$job.state))) { $nonterminal++ }
        $identityLines.Add(([ordered]@{
            job_id = [string]$job.job_id
            installation_id = [string]$job.installation_id
            repository_id = [string]$job.repository_id
            repository_full_name = [string]$job.repository_full_name
            commit_sha = [string]$job.commit_sha
            workload_id = [string]$job.workload_id
            policy_version = [string]$job.policy_version
            policy_fingerprint = [string]$job.policy_fingerprint
            event_type = [string]$job.event_type
        } | ConvertTo-Json -Compress -Depth 3))
    }
    $deliveryLines = @($allDeliveries | Sort-Object -CaseSensitive)
    [ordered]@{
        journal_sha256 = (Get-FileHash -LiteralPath $journal -Algorithm SHA256).Hash.ToLowerInvariant()
        job_count = $jobs.Count
        nonterminal_job_count = $nonterminal
        pending_report_count = $pendingReports
        journal_delivery_count = $journalDeliveries.Count
        legacy_only_delivery_count = $legacyOnly
        accepted_delivery_count = $allDeliveries.Count
        identity_sha256 = Get-AtlasPreflightDigest -Lines $identityLines.ToArray()
        delivery_sha256 = Get-AtlasPreflightDigest -Lines $deliveryLines
    } | ConvertTo-Json -Compress -Depth 3
} finally {
    $lease.Dispose()
}
