[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$IncludeArchived
)

# Validates relative Markdown links and anchors in the repository.
#
# Usage: pwsh -NoProfile -File tools/check-doc-links.ps1 [-Root <repo>] [-IncludeArchived]
# Exit code 0 when every relative link and anchor resolves, 1 otherwise.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path -LiteralPath $Root).Path
$skipDirectories = @('.git', 'build', 'node_modules')

$documents = Get-ChildItem -Path $Root -Recurse -File -Filter '*.md' | Where-Object {
    $relative = $_.FullName.Substring($Root.Length).TrimStart('\')
    $parts = $relative -split '\\'
    -not ($parts | Where-Object { $skipDirectories -contains $_ }) -and
    ($IncludeArchived -or $relative -notlike 'docs\archive\*' -and $relative -notlike 'docs\results\day-5-t5-devaansh-source\*' -and $relative -notlike 'docs\results\day-5-t8-host-b-intake\*')
}

function Get-AnchorSlug([string]$Heading) {
    $text = $Heading.Trim()
    # Strip inline markdown emphasis, code spans and links.
    $text = [regex]::Replace($text, '`([^`]*)`', '$1')
    $text = [regex]::Replace($text, '\*\*([^*]*)\*\*', '$1')
    $text = [regex]::Replace($text, '\*([^*]*)\*', '$1')
    $text = [regex]::Replace($text, '\[([^\]]*)\]\([^)]*\)', '$1')
    $text = $text.ToLowerInvariant()
    # GitHub keeps alphanumerics, hyphens, underscores and spaces (as hyphens).
    $text = [regex]::Replace($text, '[^\p{L}\p{Nd}\s\-_]', '')
    $text = [regex]::Replace($text, '\s', '-')
    return $text
}

$anchorsByFile = @{}
function Get-Anchors([string]$Path) {
    if ($anchorsByFile.ContainsKey($Path)) { return $anchorsByFile[$Path] }
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $inFence = $false
    foreach ($line in [System.IO.File]::ReadLines($Path)) {
        if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        if ($line -match '^#{1,6}\s+(.*)$') { $null = $set.Add((Get-AnchorSlug $Matches[1])) }
    }
    $anchorsByFile[$Path] = $set
    return $set
}

$linkPattern = [regex]'(?<!!)\[(?<text>[^\]]*)\]\((?<target>[^)\s]+)(?:\s+"[^"]*")?\)'
$broken = [System.Collections.Generic.List[string]]::new()
$checked = 0

foreach ($document in $documents) {
    $text = [System.IO.File]::ReadAllText($document.FullName)
    $lines = $text -split "`r?`n"
    $inFence = $false
    for ($index = 0; $index -lt $lines.Count; $index++) {
        $line = $lines[$index]
        if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        foreach ($match in $linkPattern.Matches($line)) {
            $target = $match.Groups['target'].Value.Trim('<', '>')
            if ($target -match '^(https?:|mailto:|tel:|ftp:)') { continue }
            if ($target.StartsWith('#')) {
                $anchor = $target.Substring(1)
                if (-not (Get-Anchors $document.FullName).Contains($anchor)) {
                    $broken.Add("$($document.FullName.Substring($Root.Length + 1)):$($index + 1) -> missing anchor '$anchor'")
                }
                $checked++
                continue
            }
            $pathPart = ($target -split '#')[0]
            $anchorPart = if ($target -like '*#*') { ($target -split '#', 2)[1] } else { '' }
            if ([string]::IsNullOrWhiteSpace($pathPart)) { continue }
            $resolved = Join-Path $document.DirectoryName $pathPart
            if (-not (Test-Path -LiteralPath $resolved)) {
                $broken.Add("$($document.FullName.Substring($Root.Length + 1)):$($index + 1) -> missing file '$target'")
                $checked++
                continue
            }
            if ($anchorPart -and $resolved -like '*.md') {
                if (-not (Get-Anchors $resolved).Contains($anchorPart)) {
                    $broken.Add("$($document.FullName.Substring($Root.Length + 1)):$($index + 1) -> missing anchor '#$anchorPart' in $target")
                }
            }
            $checked++
        }
    }
}

Write-Host ("Scanned {0} Markdown documents, {1} relative links." -f $documents.Count, $checked)
if ($broken.Count -eq 0) {
    Write-Host 'All relative links and anchors resolve.'
    exit 0
}
Write-Host ("{0} broken reference(s):" -f $broken.Count)
foreach ($item in $broken) { Write-Host "  $item" }
exit 1
