[CmdletBinding()]
param(
    [string]$Path = (Split-Path -Parent $PSScriptRoot),
    [string[]]$Extension = @(
        '.md', '.txt', '.json', '.jsonl', '.csv', '.log', '.yml', '.yaml',
        '.ps1', '.psm1', '.psd1', '.xml', '.html', '.css', '.js', '.mjs',
        '.c', '.cpp', '.h', '.hpp', '.cmake', '.in', '.toml'
    ),
    [switch]$IncludeArchived
)

# Scans publication candidates for content that should not be published without
# an owner decision: credentials, personal identifiers and host identifiers.
#
# Usage:
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1 -Path docs/results
#   pwsh -NoProfile -File tools/Test-PublicationContent.ps1 -IncludeArchived
#
# Exit code 0 when no finding is present, 1 otherwise. Matched values are
# masked in the output; the file and line identify what to review.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path -LiteralPath $Path).Path
$skipDirectories = @('.git', 'build', 'node_modules', '.vs', 'out', 'artifacts')
$selfPath = if ($PSCommandPath) { [System.IO.Path]::GetFullPath($PSCommandPath) } else { '' }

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

$documents = Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object {
    $relative = $_.FullName.Substring($Root.Length).TrimStart('\')
    $parts = $relative -split '\\'
    $_.FullName -ne $selfPath -and
    $Extension -contains $_.Extension.ToLowerInvariant() -and
    -not ($parts | Where-Object { $skipDirectories -contains $_ }) -and
    ($IncludeArchived -or $relative -notlike 'docs\archive\*')
}

$findings = [System.Collections.Generic.List[string]]::new()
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
                $findings.Add(('{0}:{1}: {2}: {3}' -f $relative, $lineNumber, $check.Kind, (Get-MaskedValue $match.Value)))
            }
        }
    }
}

foreach ($finding in $findings) { Write-Output $finding }
Write-Output ''
Write-Output ('Scanned {0} text files; {1} finding(s).' -f $scanned, $findings.Count)
if ($findings.Count -gt 0) { exit 1 }
