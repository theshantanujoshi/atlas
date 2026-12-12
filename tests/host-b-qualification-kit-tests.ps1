[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('atlas-kit-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    # Reuse a committed fixture tree, with deliberately different working-tree
    # content. Neither a new commit nor a candidate binary is needed.
    $repo = Join-Path $scratch 'repo'
    & git clone --quiet --shared --no-checkout $root $repo
    if ($LASTEXITCODE -ne 0) { throw 'Cannot clone the local fixture repository' }
    $commit = (& git -C $repo rev-parse HEAD).Trim()
    New-Item -ItemType Directory -Path (Join-Path $repo 'tools') | Out-Null
    foreach ($name in @('host-b-qualification.ps1', 'host-b-qualification-readme.md')) {
        Copy-Item -LiteralPath (Join-Path $root "tools/$name") -Destination (Join-Path $repo 'tools')
    }
    Set-Content -LiteralPath (Join-Path $repo 'cmakelists.txt') -Value 'add_test(NAME dirty_worktree_only COMMAND false)'
    $stem = "atlas-$($commit.Substring(0, 12))-windows-x64"
    $archive = Join-Path $scratch "$stem.zip"
    [IO.File]::WriteAllText($archive, 'Synthetic kit assembly input; not release evidence')
    [IO.File]::WriteAllText("$archive.sha256", (Get-FileHash $archive).Hash.ToLowerInvariant())
    New-Item -ItemType Directory -Path (Join-Path $scratch $stem) | Out-Null
    [IO.File]::WriteAllText((Join-Path $scratch "$stem/manifest.json"), '{}')
    $kit = Join-Path $scratch 'kit'
    & (Join-Path $root 'tools/host-b-qualification-kit.ps1') -Repository $repo `
        -CandidateCommit $commit -CandidateArchive $archive -OutputDirectory $kit
    $registry = Get-Content (Join-Path $kit 'verification/ctest-registry.json') -Raw | ConvertFrom-Json
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $kit "source/atlas-source-$($commit.Substring(0, 12)).zip"))
    try {
        $entry = $zip.GetEntry('atlas-source/cmakelists.txt')
        if ($null -eq $entry) { throw 'Source archive lost the exact tracked CMake path' }
        $reader = [IO.StreamReader]::new($entry.Open())
        try { $cmake = $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $zip.Dispose() }
    $expected = @([regex]::Matches($cmake, 'add_test\(NAME\s+([A-Za-z0-9_]+)') | ForEach-Object { $_.Groups[1].Value })
    if ($registry.candidate_commit -cne $commit -or $registry.required_count -ne $expected.Count -or
        (@($registry.tests) -join '|') -cne ($expected -join '|') -or
        $registry.tests -contains 'dirty_worktree_only') {
        throw 'Kit registry does not match the archived candidate source'
    }
    Write-Output "PASS host B kit: $($expected.Count) committed tests match archived lowercase cmakelists.txt"
} finally {
    # Only the newly created temporary fixture directory is removed.
    if (-not ([IO.Path]::GetFullPath($scratch)).StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Fixture cleanup escaped the temporary directory'
    }
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
