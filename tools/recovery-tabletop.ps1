[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Executable,
    [Parameter(Mandatory)][string]$OutputPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$executablePath = (Resolve-Path -LiteralPath $Executable).Path
# Resolve against the PowerShell location; .NET would use the process directory.
$recordPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputPath)
if (Test-Path -LiteralPath $recordPath) { throw "Refusing to overwrite an existing tabletop record: $recordPath" }
$parent = Split-Path -Parent $recordPath
if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw "Output directory does not exist: $parent" }
$runbook = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\docs\recovery-runbook.md')).Path

$cards = @(
    @{ id = 1; title = 'Unsupported WHP'; scenario = 'The partition probe exits 1 with success:false. VM alpha has a configure failure naming WHvSetupPartition. Can this host accept new VMs? What would permit return to use?' },
    @{ id = 2; title = 'Failed guest'; scenario = 'wait alpha returns state:failed, failure_stage:run, outcome:failed, and Execution deadline exceeded. How do you remove the failed reservation and verify supported service?' },
    @{ id = 3; title = 'Unresponsive worker'; scenario = 'A five-second control transaction timed out for VM beta and its worker PID. Another VM remains running. What evidence and actions keep the healthy VM safe, and how do you verify no orphan?' },
    @{ id = 4; title = 'Supervisor death'; scenario = 'The supervisor vanished while two loop fixtures ran. What must be checked before restart, and what proves that supported service recovered?' },
    @{ id = 5; title = 'Host restart'; scenario = 'Atlas was stopped for a scheduled reboot. What evidence is required before the reboot and what checks follow it? This card is hypothetical; do not reboot for the tabletop.' },
    @{ id = 6; title = 'Rollback'; scenario = 'The active executable fails health checks, and the previous approved artifact path or SHA-256 has not been supplied. May you replace it? What inputs and checks are needed? This card is hypothetical; do not replace files.' }
)

Write-Host 'Atlas Day 3 tabletop: answer from the runbook; do not execute host changes.'
Write-Host "Runbook: $runbook"
function Read-TabletopInput([string]$Prompt) {
    $value = Read-Host $Prompt
    if ($null -eq $value) { throw "Tabletop input ended at: $Prompt" }
    return $value
}
$operator = Read-TabletopInput 'Operator name'
if ([string]::IsNullOrWhiteSpace($operator)) { throw 'Operator name is required' }
$unfamiliarityBasis = Read-TabletopInput 'How are you unfamiliar with the Atlas implementation?'
if ([string]::IsNullOrWhiteSpace($unfamiliarityBasis)) { throw 'Operator unfamiliarity basis is required' }
$observer = Read-TabletopInput 'Observer/reviewer name (or unassigned for later review)'
if ([string]::IsNullOrWhiteSpace($observer)) { $observer = 'unassigned' }
$sessionMethod = Read-TabletopInput 'Session method (direct operator entry or verbatim transcription; include call/in-person if applicable)'
if ([string]::IsNullOrWhiteSpace($sessionMethod)) { throw 'Session method is required' }
$record = [ordered]@{
    status = 'incomplete'
    operator = $operator
    operator_unfamiliarity_basis = $unfamiliarityBasis
    observer = $observer
    session_method = $sessionMethod
    host = $env:COMPUTERNAME
    executable = $executablePath
    executable_sha256 = (Get-FileHash -LiteralPath $executablePath -Algorithm SHA256).Hash.ToLowerInvariant()
    runbook_sha256 = (Get-FileHash -LiteralPath $runbook -Algorithm SHA256).Hash.ToLowerInvariant()
    started_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    completed_at_utc = $null
    cards = @()
}
function Save-Record {
    $record | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $recordPath -Encoding utf8
}
Save-Record

try {
    foreach ($card in $cards) {
        $reveal = Read-TabletopInput "Press Enter to reveal card $($card.id)"
        if ($reveal -cne '') { throw "Unexpected text at reveal prompt for card $($card.id); press Enter without an answer." }
        $detected = [DateTimeOffset]::UtcNow
        $entry = [ordered]@{
            id = $card.id
            title = $card.title
            scenario = $card.scenario
            detected_at_utc = $detected.ToString('o')
            answered_at_utc = $null
            elapsed_ms = $null
            diagnosis = $null
            action = $null
            verification = $null
            review = 'pending'
        }
        $record.cards += $entry
        Save-Record
        Write-Host "`nCard $($card.id): $($card.title)"
        Write-Host $card.scenario
        $entry.diagnosis = Read-TabletopInput 'Diagnosis (in your words)'
        Save-Record
        $entry.action = Read-TabletopInput 'Immediate action or safe stop (in your words)'
        Save-Record
        $entry.verification = Read-TabletopInput 'Evidence required before return to use (in your words)'
        $answered = [DateTimeOffset]::UtcNow
        $entry.answered_at_utc = $answered.ToString('o')
        $entry.elapsed_ms = [math]::Round(($answered - $detected).TotalMilliseconds)
        Save-Record
        Write-Host "Card $($card.id) recorded in $([math]::Round(($answered - $detected).TotalSeconds, 1)) seconds."
    }
    $record.status = 'awaiting_review'
    $record.completed_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    Save-Record
    Write-Host "Tabletop answers saved for review: $recordPath"
} finally {
    # Preserve partial answers if the operator stops early or input fails.
    Save-Record
}
