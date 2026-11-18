[CmdletBinding()]
param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$JournalPath)

# Offline, reversible compaction. All accepted identities remain in the active
# journal; only superseded transition snapshots move to the archived original.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'integration/github/atlasgithub.jobs.psm1') -Force
$JournalPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($JournalPath)
$lease = Enter-AtlasJournalLease -JournalPath $JournalPath
$staged = $null
try {
    if (-not (Test-Path -LiteralPath $JournalPath -PathType Leaf)) {
        throw 'The job journal does not exist.'
    }
    $jobs = Read-AtlasJournal -JournalPath $JournalPath
    # The legacy ledger is still needed for delivery-only tombstones. Validate
    # it before replacing the journal and leave it untouched.
    $ledger = Get-AtlasDeliveryLedgerPath -JournalPath $JournalPath
    $legacy = Read-AtlasDeliveryLedger -LedgerPath $ledger
    $suffix = [DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmssZ') + '-' + [guid]::NewGuid().ToString('N')
    $archive = $JournalPath + '.archive-' + $suffix + '.jsonl'
    $staged = $JournalPath + '.compact-' + $suffix + '.tmp'
    $stream = [System.IO.File]::Open($staged, [System.IO.FileMode]::CreateNew,
        [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        foreach ($job in $jobs.Values) {
            $entry = [ordered]@{ at = [DateTimeOffset]::UtcNow.ToString('o'); job_id = $job.job_id; job = $job }
            $line = ($entry | ConvertTo-Json -Compress -Depth 8) + "`n"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
            $stream.Write($bytes, 0, $bytes.Length)
        }
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    $replayed = Read-AtlasJournal -JournalPath $staged
    if ($replayed.Count -ne $jobs.Count) { throw 'Compacted journal changed the job count.' }
    foreach ($id in $jobs.Keys) {
        if (-not $replayed.Contains($id) -or
            ($jobs[$id] | ConvertTo-Json -Compress -Depth 8) -cne
            ($replayed[$id] | ConvertTo-Json -Compress -Depth 8)) {
            throw "Compacted journal changed job $id."
        }
    }
    # Atomic same-volume replacement gives restart either the original journal
    # or the validated snapshot, while the original becomes the archive. A
    # staged file left by a crash before replacement is never authoritative.
    [System.IO.File]::Replace($staged, $JournalPath, $archive)
    $staged = $null
    [pscustomobject]@{
        job_count = $jobs.Count
        legacy_delivery_count = $legacy.Count
        journal_path = $JournalPath
        archive_path = $archive
        archive_sha256 = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    } | ConvertTo-Json -Compress
} finally {
    $lease.Dispose()
    if ($null -ne $staged -and (Test-Path -LiteralPath $staged)) {
        # Keep failed staging for inspection; it was never authoritative.
        Write-Warning "Unapplied compacted journal remains at $staged"
    }
}
