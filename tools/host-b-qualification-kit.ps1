[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$CandidateArchive,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{40}$')][string]$CandidateCommit,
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
$CandidateCommit = $CandidateCommit.ToLowerInvariant()
$expectedArchiveName = "atlas-$($CandidateCommit.Substring(0, 12))-windows-x64.zip"
if ((Split-Path -Leaf $candidateArchive) -cne $expectedArchiveName) {
    throw "The candidate archive name does not match commit $CandidateCommit."
}
$sidecar = "$candidateArchive.sha256"
$packageManifest = Join-Path (Split-Path -Parent $candidateArchive) `
    "atlas-$($CandidateCommit.Substring(0, 12))-windows-x64/manifest.json"
if (-not (Test-Path -LiteralPath $sidecar -PathType Leaf) -or
    -not (Test-Path -LiteralPath $packageManifest -PathType Leaf)) {
    throw 'The candidate checksum sidecar or package manifest is missing.'
}
$OutputDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $OutputDirectory) {
    throw "Kit output already exists; choose a new directory: $OutputDirectory"
}
New-Item -ItemType Directory -Path $OutputDirectory -ErrorAction Stop | Out-Null
foreach ($sub in @('source', 'candidate', 'tools', 'verification')) {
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

# Freeze the expected CTest identities from the same committed CMake file as
# the source archive. Optional tests are required for host qualification too.
$cmakeText = (& git -C $Repository show "${CandidateCommit}:CMakeLists.txt" | Out-String)
if ($LASTEXITCODE -ne 0) { throw 'Cannot read the candidate CMake test registry.' }
$testNames = @([regex]::Matches($cmakeText, 'add_test\(NAME\s+([A-Za-z0-9_]+)') |
    ForEach-Object { $_.Groups[1].Value })
if ($testNames.Count -lt 20 -or @($testNames | Sort-Object -Unique).Count -ne $testNames.Count) {
    throw 'The candidate CMake test registry is missing or ambiguous.'
}
$testRegistry = [ordered]@{
    schema_version = 1
    candidate_commit = $CandidateCommit
    required_count = $testNames.Count
    tests = $testNames
}
[System.IO.File]::WriteAllText((Join-Path $OutputDirectory 'verification/ctest-registry.json'),
    ($testRegistry | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))

Write-Host '--- candidate archive ---'
Copy-Item -LiteralPath $candidateArchive -Destination (Join-Path $OutputDirectory 'candidate')
Copy-Item -LiteralPath $sidecar -Destination (Join-Path $OutputDirectory 'candidate')
Copy-Item -LiteralPath $packageManifest -Destination (Join-Path $OutputDirectory 'candidate')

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

Write-Host '--- kit checksums ---'
$lines = @()
foreach ($file in (Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File | Sort-Object FullName)) {
    $relative = [System.IO.Path]::GetRelativePath($OutputDirectory, $file.FullName).Replace('\', '/')
    if ($relative -eq 'sha256sums.txt') { continue }
    $lines += "$((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $relative"
}
[System.IO.File]::WriteAllText((Join-Path $OutputDirectory 'sha256sums.txt'),
    (($lines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
Write-Host "  $($lines.Count) files hashed"
Write-Host ''
Write-Host "Kit ready: $OutputDirectory"
Write-Host "Trusted candidate commit: $CandidateCommit"
Write-Host "Trusted kit SHA-256: $((Get-FileHash -LiteralPath (Join-Path $OutputDirectory 'sha256sums.txt') -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Host "Trusted verifier SHA-256: $((Get-FileHash -LiteralPath (Join-Path $OutputDirectory 'tools/host-b-qualification.ps1') -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Host 'Give both hashes to the host B operator through a trusted channel independent of the kit.'
Write-Host 'Run tools/host-b-qualification.ps1 as described in readme.md.'
