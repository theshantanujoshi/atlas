[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$CandidateArchive,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$CandidateCommit,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$OutputDirectory,
    [string]$Repository = (Split-Path -Parent $PSScriptRoot)
)

<#
.SYNOPSIS
Assembles the host B qualification kit for Devaansh's laptop.

.DESCRIPTION
Host B is a different physical machine, so the qualification has to travel to
it. This assembles a self-contained folder containing:

  source/      the tracked tree at the candidate commit, as a git archive
  candidate/   the verified candidate archive, its sidecar and its manifest
  tools/       the qualification script and the tools it needs
  readme.md    what the operator runs, and what to send back

Everything is hash-recorded. The operator copies the folder to the laptop and
runs one command.

Usage:
  pwsh -NoProfile -File tools/host-b-qualification-kit.ps1 `
    -CandidateArchive build/package-2026-11-12/atlas-eb4e72a3088c-windows-x64.zip `
    -CandidateCommit eb4e72a3088ccae4182fca12183134848bf9032f `
    -OutputDirectory build/host-b-kit
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Repository = (Resolve-Path -LiteralPath $Repository).Path
$candidateArchive = (Resolve-Path -LiteralPath $CandidateArchive).Path
$OutputDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $OutputDirectory) { Remove-Item -Recurse -Force $OutputDirectory }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
foreach ($sub in @('source', 'candidate', 'tools')) {
    New-Item -ItemType Directory -Path (Join-Path $OutputDirectory $sub) -Force | Out-Null
}

Write-Host '--- source archive at the candidate commit ---'
$sourceZip = Join-Path $OutputDirectory "source/atlas-source-$($CandidateCommit.Substring(0, 12)).zip"
Push-Location $Repository
try {
    & git archive --format=zip --prefix=atlas-source/ -o $sourceZip $CandidateCommit
    if ($LASTEXITCODE -ne 0) { throw 'git archive failed.' }
} finally { Pop-Location }
Write-Host "  $sourceZip"

Write-Host '--- candidate archive ---'
Copy-Item -LiteralPath $candidateArchive -Destination (Join-Path $OutputDirectory 'candidate')
$sidecar = "$candidateArchive.sha256"
if (Test-Path -LiteralPath $sidecar) { Copy-Item -LiteralPath $sidecar -Destination (Join-Path $OutputDirectory 'candidate') }
$manifest = Join-Path (Split-Path -Parent $candidateArchive) "atlas-$($CandidateCommit.Substring(0, 12))-windows-x64/manifest.json"
if (Test-Path -LiteralPath $manifest) { Copy-Item -LiteralPath $manifest -Destination (Join-Path $OutputDirectory 'candidate') }

Write-Host '--- qualification tooling ---'
foreach ($tool in @('host-b-qualification.ps1')) {
    Copy-Item -LiteralPath (Join-Path $Repository "tools/$tool") -Destination (Join-Path $OutputDirectory 'tools')
}
$readme = Join-Path $Repository 'tools/host-b-qualification-readme.md'
if (Test-Path -LiteralPath $readme) {
    Copy-Item -LiteralPath $readme -Destination (Join-Path $OutputDirectory 'readme.md')
} else {
    throw 'The operator README (tools/host-b-qualification-readme.md) is missing.'
}

Write-Host '--- kit checksums ---'
$lines = @()
foreach ($file in (Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File | Sort-Object FullName)) {
    $relative = [System.IO.Path]::GetRelativePath($OutputDirectory, $file.FullName).Replace('\', '/')
    if ($relative -eq 'sha256sums.txt') { continue }
    $lines += "$((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLower())  $relative"
}
[System.IO.File]::WriteAllText((Join-Path $OutputDirectory 'sha256sums.txt'),
    (($lines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
Write-Host "  $($lines.Count) files hashed"

$manifest = [ordered]@{
    schema_version = 1
    purpose = 'Atlas host B qualification kit'
    candidate_commit = $CandidateCommit
    candidate_archive = (Split-Path -Leaf $candidateArchive)
    candidate_archive_sha256 = (Get-FileHash -LiteralPath $candidateArchive -Algorithm SHA256).Hash.ToLower()
    source_archive = (Split-Path -Leaf $sourceZip)
    source_archive_sha256 = (Get-FileHash -LiteralPath $sourceZip -Algorithm SHA256).Hash.ToLower()
    created_utc = [DateTimeOffset]::UtcNow.ToString('o')
}
[System.IO.File]::WriteAllText((Join-Path $OutputDirectory 'kit-manifest.json'),
    ($manifest | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
Write-Host ''
Write-Host "Kit ready: $OutputDirectory"
Write-Host 'Copy the folder to host B and run run-qualification.ps1 as described in its README.'
