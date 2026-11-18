[CmdletBinding()]
param(
    [string]$Path = (Split-Path -Parent $PSScriptRoot),
    [string[]]$Extension = @(
        '.md', '.txt', '.json', '.jsonl', '.csv', '.log', '.yml', '.yaml',
        '.ps1', '.psm1', '.psd1', '.xml', '.html', '.css', '.js', '.mjs',
        '.c', '.cpp', '.h', '.hpp', '.cmake', '.in', '.toml'
    ),
    [switch]$IncludeArchived,
    [string]$AcceptList = (Join-Path $PSScriptRoot 'publication-accepted-findings.txt'),
    [switch]$NoAcceptList
)

# Scans publication candidates for content that should not be published without
# an owner decision: credentials, personal identifiers and host identifiers.
#
# Usage:
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1 -Path docs/results
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1 -IncludeArchived
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1 -NoAcceptList
#
# Exit code 0 when every finding is absent or owner-accepted, 1 otherwise -
# including when the acceptlist is malformed, contains duplicates, or holds an
# entry that no longer matches any finding (stale). Matched values are masked
# in the output; the file and line identify what to review.
#
# Owner-accepted findings live in the acceptlist (default:
# tools/publication-accepted-findings.txt), one entry per line:
#
#     relative\path.ext|kind|masked-value
#
# with '#' comment lines. An entry covers every occurrence of that exact key in
# that file, so line numbers may shift without invalidating it. Any new finding
# that is not in the acceptlist fails the scan, and a stale entry fails it too,
# so the acceptlist always describes what actually exists. The acceptlist is
# only applied when scanning the whole repository (the default -Path); a
# subdirectory scan reports raw findings.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path -LiteralPath $Path).Path
$skipDirectories = @('.git', 'build', 'node_modules', '.vs', 'out', 'artifacts')
$selfPath = if ($PSCommandPath) { [System.IO.Path]::GetFullPath($PSCommandPath) } else { '' }
$acceptListPath = [System.IO.Path]::GetFullPath($AcceptList)
# Both the active and the default acceptlist are tooling metadata, never scan
# candidates, whichever one the invocation reads.
$defaultAcceptListPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'publication-accepted-findings.txt'))
$defaultRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
# The acceptlist keys are paths relative to the repository root, so it only
# applies when that is what is being scanned. Any other -Path is an ad-hoc
# audit and reports raw findings.
$acceptListApplies = (-not $NoAcceptList) -and
    [string]::Equals($Root, $defaultRoot, [System.StringComparison]::OrdinalIgnoreCase)

$checks = @(
    @{ Kind = 'private-key'; Regex = '-----BEGIN (?:RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----' }
    @{ Kind = 'github-token'; Regex = '\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b' }
    @{ Kind = 'aws-access-key'; Regex = '\bAKIA[0-9A-Z]{16}\b' }
    @{ Kind = 'email-address'; Regex = '\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b' }
    @{ Kind = 'windows-user-path'; Regex = '\b[A-Za-z]:\\Users\\[^\\\s"'']+' }
    @{ Kind = 'machine-name'; Regex = '\b(?:DESKTOP|LAPTOP|WIN)-[A-Z0-9]{6,}\b' }
    @{ Kind = 'windows-sid'; Regex = '\bS-1-5-21(?:-\d+){3,4}\b' }
    @{ Kind = 'mac-address'; Regex = '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b' }
)

function Get-MaskedValue([string]$Value) {
    if ($Value.Length -le 8) { return '********' }
    return $Value.Substring(0, 4) + '...' + $Value.Substring($Value.Length - 2)
}

function Get-FindingKey([string]$RelativePath, [string]$Kind, [string]$Masked) {
    # Path comparison is case-insensitive like the file system; kind and masked
    # value must match exactly as the scanner produced them.
    return $RelativePath.ToLowerInvariant() + '|' + $Kind + '|' + $Masked
}

$documents = Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object {
    $relative = $_.FullName.Substring($Root.Length).TrimStart('\')
    $parts = $relative -split '\\'
    $_.FullName -ne $selfPath -and
    $_.FullName -ne $acceptListPath -and
    $_.FullName -ne $defaultAcceptListPath -and
    $Extension -contains $_.Extension.ToLowerInvariant() -and
    -not ($parts | Where-Object { $skipDirectories -contains $_ }) -and
    ($IncludeArchived -or $relative -notlike 'docs\archive\*')
}

$findings = [System.Collections.Generic.List[object]]::new()
$scanned = 0
foreach ($document in $documents) {
    $scanned++
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadLines($document.FullName)) {
        $lineNumber++
        foreach ($check in $checks) {
            foreach ($match in [regex]::Matches($line, $check.Regex)) {
                # GitHub noreply addresses are intentionally public attribution,
                # not a personal contact address.
                if ($check.Kind -eq 'email-address' -and
                    ($match.Value -like '*@users.noreply.github.com' -or $match.Value -eq 'noreply@github.com')) {
                    continue
                }
                $relative = $document.FullName.Substring($Root.Length).TrimStart('\')
                $findings.Add([pscustomobject]@{
                    Path = $relative
                    Line = $lineNumber
                    Kind = $check.Kind
                    Masked = (Get-MaskedValue $match.Value)
                    Accepted = $false
                })
            }
        }
    }
}

# Load the owner acceptlist. A malformed or duplicate entry is an error: the
# ledger must be exactly parseable, or silently dropped entries would weaken
# the gate.
$acceptKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$acceptErrors = [System.Collections.Generic.List[string]]::new()
$acceptCount = 0
$acceptListExists = Test-Path -LiteralPath $acceptListPath -PathType Leaf
if ($acceptListApplies -and $acceptListExists) {
    $acceptLine = 0
    foreach ($line in [System.IO.File]::ReadLines($acceptListPath)) {
        $acceptLine++
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) { continue }
        $parts = $trimmed -split '\|', 3
        if ($parts.Count -ne 3 -or
            [string]::IsNullOrWhiteSpace($parts[0]) -or
            [string]::IsNullOrWhiteSpace($parts[1]) -or
            [string]::IsNullOrWhiteSpace($parts[2])) {
            $acceptErrors.Add(('line {0}: expected "relative\path.ext|kind|masked-value"' -f $acceptLine))
            continue
        }
        $key = Get-FindingKey $parts[0].Trim() $parts[1].Trim() $parts[2].Trim()
        $acceptCount++
        if (-not $acceptKeys.Add($key)) {
            $acceptErrors.Add(('line {0}: duplicate entry "{1}"' -f $acceptLine, $trimmed))
        }
    }
}

# Classify findings, then find acceptlist entries that no longer describe any
# finding (the file was deleted or the content was removed).
$seenKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$acceptedCount = 0
foreach ($finding in $findings) {
    $key = Get-FindingKey $finding.Path $finding.Kind $finding.Masked
    if ($acceptListApplies -and $acceptKeys.Contains($key)) {
        $finding.Accepted = $true
        $acceptedCount++
    }
    $null = $seenKeys.Add($key)
}
$staleEntries = @()
if ($acceptListApplies) {
    $staleEntries = @($acceptKeys | Where-Object { -not $seenKeys.Contains($_) } | Sort-Object)
}

foreach ($finding in $findings) {
    $suffix = if ($finding.Accepted) { ' [accepted]' } else { '' }
    Write-Output ('{0}:{1}: {2}: {3}{4}' -f $finding.Path, $finding.Line, $finding.Kind, $finding.Masked, $suffix)
}
foreach ($entry in $staleEntries) { Write-Output ('acceptlist stale (no matching finding): {0}' -f $entry) }
foreach ($acceptError in $acceptErrors) { Write-Output ('acceptlist error: {0}' -f $acceptError) }
Write-Output ''
Write-Output ('Scanned {0} text files; {1} finding(s): {2} accepted, {3} unaccepted.' -f
    $scanned, $findings.Count, $acceptedCount, ($findings.Count - $acceptedCount))
if ($NoAcceptList) {
    Write-Output 'Acceptlist skipped (-NoAcceptList); findings are raw.'
} elseif ($acceptListApplies) {
    $state = if ($acceptListExists) { 'loaded' } else { 'not found' }
    Write-Output ('Acceptlist: {0} ({1}); {2} entr{3}, {4} stale, {5} error(s).' -f
        $AcceptList, $state, $acceptCount, $(if ($acceptCount -eq 1) { 'y' } else { 'ies' }),
        $staleEntries.Count, $acceptErrors.Count)
} else {
    Write-Output 'Acceptlist not applied: -Path is not the repository root; findings are raw.'
}

$unaccepted = $findings.Count - $acceptedCount
if ($unaccepted -gt 0 -or $staleEntries.Count -gt 0 -or $acceptErrors.Count -gt 0) { exit 1 }
exit 0
