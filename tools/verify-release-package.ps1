[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$ChecksumFile,
    [string]$ExpectedCommit,
    [string]$ReferenceManifest
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$archivePath = (Resolve-Path -LiteralPath $Archive).Path
$checksumPath = (Resolve-Path -LiteralPath $ChecksumFile).Path
$line = (Get-Content -LiteralPath $checksumPath -Raw).Trim()
if ($line -notmatch '^([0-9a-f]{64})  ([^\\/]+\.zip)$') { throw 'Checksum sidecar format is invalid.' }
$expectedHash = $Matches[1]
$expectedName = $Matches[2]
if ([System.IO.Path]::GetFileName($archivePath) -ne $expectedName) { throw 'Archive filename differs from checksum sidecar.' }
$actualHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne $expectedHash) { throw 'Archive SHA-256 differs from checksum sidecar.' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
try {
    $seenArchivePaths = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $zip.Entries) {
        $path = $entry.FullName
        $logicalPath = $path.TrimEnd('/')
        if ($path.StartsWith('/') -or $path.Contains('\') -or $path.Contains(':') -or
            [string]::IsNullOrEmpty($logicalPath) -or
            @($logicalPath.Split('/') | Where-Object { $_ -eq '..' -or $_ -eq '.' -or $_ -eq '' }).Count -ne 0) {
            throw "Unsafe archive entry: $path"
        }
        if (-not $seenArchivePaths.Add($logicalPath)) { throw "Duplicate archive entry: $path" }
    }
} finally { $zip.Dispose() }

$tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\')
$extract = [System.IO.Path]::GetFullPath((Join-Path $tempRoot "atlas-verify-$([guid]::NewGuid().ToString('N'))"))
if (-not $extract.StartsWith($tempRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'Temporary extraction path escaped the temporary directory.'
}
try {
    Expand-Archive -LiteralPath $archivePath -DestinationPath $extract
    $manifestPath = Join-Path $extract 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'Package manifest is missing.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($manifest.schema_version -ne 1 -or $manifest.commit -notmatch '^[0-9a-f]{40}$' -or
        $manifest.ctest.tests -lt 1 -or $manifest.ctest.failures -ne 0 -or
        $manifest.ctest.errors -ne 0 -or $manifest.ctest.skipped -ne 0 -or
        $manifest.whp_preflight.success -ne $true) { throw 'Package manifest has invalid candidate evidence.' }
    if ($ExpectedCommit -and $manifest.commit -ne $ExpectedCommit.ToLowerInvariant()) { throw 'Package commit differs from expected commit.' }
    [xml]$junit = Get-Content -LiteralPath (Join-Path $extract 'verification/ctest-results.xml') -Raw
    $suite = $junit.testsuite
    if ($null -eq $suite -or [int]$suite.tests -ne [int]$manifest.ctest.tests -or
        [int]$suite.failures -ne 0 -or [int]$suite.skipped -ne 0 -or
        @($suite.testcase).Count -ne [int]$suite.tests) {
        throw 'Bundled CTest JUnit contradicts the manifest or omits test cases.'
    }
    # The expected test set travels with the package. The bundled JUnit must
    # cover exactly that set, and that set must include every test the
    # release contract's gates depend on. Without this check a package whose
    # JUnit proves a single passing test would satisfy every other check.
    $registryPath = Join-Path $extract 'verification/ctest-registry.json'
    if (-not (Test-Path -LiteralPath $registryPath -PathType Leaf)) {
        throw 'The package does not carry its CTest registry.'
    }
    $registry = Get-Content -LiteralPath $registryPath -Raw | ConvertFrom-Json
    if ($null -eq $registry -or [int]$registry.schema_version -ne 1) {
        throw 'The bundled CTest registry is malformed.'
    }
    $registryNames = @($registry.tests | ForEach-Object { [string]$_ })
    $requiredTests = @(
        'policy', 'wire', 'wire_fuzz', 'worker_launch', 'workers', 'worker_faults',
        'worker_terminal_replies', 'recovery_timeout', 'whp_setup', 'whp_smoke',
        'whp_io', 'whp_lifecycle', 'whp_isolation', 'cli', 'diagnostics',
        'supervisor_death', 'recovery_drill', 'recovery_tabletop',
        'whp_probe_contract', 'benchmark_schema', 'benchmark_acceptance',
        'benchmark_integrity', 'package_verifier', 'github_unit', 'github_pipeline',
        'adversarial', 'soak_harness', 'soak_installer', 'guest_exit_fuzz', 'doc_links',
        'publication_content'
    )
    $missingRequired = @($requiredTests | Where-Object { $registryNames -cnotcontains $_ })
    if ($missingRequired.Count -ne 0) {
        throw "The bundled CTest registry omits release-critical tests: $($missingRequired -join ', ')"
    }
    if ($registryNames.Count -ne @($registryNames | Sort-Object).Count) {
        throw 'The bundled CTest registry contains a duplicate test name.'
    }
    if ($suite.HasAttribute('errors') -and [int]$suite.GetAttribute('errors') -ne 0) {
        throw 'Bundled CTest JUnit contains errors.'
    }
    $seenCaseNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $junitCaseNames = [System.Collections.Generic.List[string]]::new()
    foreach ($testcase in @($suite.testcase)) {
        $caseName = [string]$testcase.name
        if ([string]::IsNullOrWhiteSpace($caseName)) { throw 'Bundled CTest JUnit has an unnamed test case.' }
        if (-not $seenCaseNames.Add($caseName)) { throw "Bundled CTest JUnit has a duplicate CTest case name: $caseName" }
        $null = $junitCaseNames.Add($caseName)
        if ($null -ne $testcase.SelectSingleNode("*[local-name()='failure' or local-name()='error' or local-name()='skipped']") -or
            ($testcase.HasAttribute('status') -and $testcase.GetAttribute('status') -ne 'run')) {
            throw "Bundled CTest JUnit has a failed CTest case: $caseName"
        }
    }
    $registrySorted = @($registryNames | Sort-Object)
    $junitSorted = @($junitCaseNames | Sort-Object)
    if ($registryNames.Count -ne [int]$suite.tests) {
        throw 'The bundled CTest registry contradicts the bundled JUnit test count.'
    }
    if (@(Compare-Object -CaseSensitive -ReferenceObject $registrySorted -DifferenceObject $junitSorted).Count -ne 0) {
        throw 'The bundled CTest JUnit does not cover the bundled CTest registry exactly once.'
    }
    $preflight = Get-Content -LiteralPath (Join-Path $extract 'verification/whp-preflight.json') -Raw | ConvertFrom-Json
    $requiredProbeOperations = @(
        'WHvGetCapability(HypervisorPresent)', 'WHvCreatePartition',
        'WHvSetPartitionProperty(ProcessorCount=1)', 'WHvSetupPartition',
        'WHvCreateVirtualProcessor(0)', 'WHvDeleteVirtualProcessor(0)', 'WHvDeletePartition'
    )
    $probeOperations = @($preflight.checks | ForEach-Object { [string]$_.operation })
    if ($preflight.success -ne $true -or $preflight.partition_probe -ne 'passed' -or
        $preflight.mode -ne 'partition-probe' -or $preflight.architecture -ne 'X64' -or
        $preflight.hypervisor_present -ne $true -or
        $probeOperations.Count -ne $requiredProbeOperations.Count -or
        ($probeOperations -join "`n") -cne ($requiredProbeOperations -join "`n") -or
        @($preflight.checks | Where-Object { $_.hresult -ne '0x00000000' }).Count -ne 0) {
        throw 'Bundled WHP preflight contradicts the manifest or contains a failed operation.'
    }
    $probeOs = [string]$preflight.os
    if ($probeOs -notmatch '^Microsoft Windows (\d+)\.(\d+)\.(\d+)(?:\.\d+)?$') {
        throw 'Bundled WHP preflight host OS is missing or malformed.'
    }
    $manifestOs = [version]$manifest.host.os_version
    if ($manifest.host.architecture -ne 'x64' -or $manifest.host.matrix_row -ne 'A' -or
        [int]$Matches[1] -ne $manifestOs.Major -or [int]$Matches[2] -ne $manifestOs.Minor -or
        [int]$Matches[3] -ne $manifestOs.Build) {
        throw 'Bundled WHP preflight host OS differs from the package manifest.'
    }

    $expectedPaths = @{}
    foreach ($file in $manifest.files) {
        $relative = [string]$file.path
        if ($relative -notmatch '^[A-Za-z0-9_./-]+$' -or $relative.StartsWith('/') -or
            @($relative.Split('/') | Where-Object { $_ -eq '..' -or $_ -eq '.' }).Count -ne 0 -or
            $expectedPaths.ContainsKey($relative)) { throw "Invalid or duplicate manifest path: $relative" }
        $path = Join-Path $extract $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Manifest file is missing: $relative" }
        if ((Get-Item -LiteralPath $path).Length -ne [long]$file.bytes -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $file.sha256) {
            throw "Manifest size/hash mismatch: $relative"
        }
        $expectedPaths[$relative] = $file.sha256
    }
    $requiredPayload = @(
        'bin/hybrid_vmm.exe', 'bin/hybrid_benchmark.exe',
        'readme.md', 'architecture.md', 'license',
        'docs/cli.md', 'docs/build-and-test.md', 'docs/diagnostic-schema.md',
        'docs/limitations.md', 'docs/recovery-runbook.md',
        'docs/release-candidate.md', 'docs/release-contract.md',
        'verification/whp-preflight.json', 'verification/ctest-results.xml',
        'verification/ctest-registry.json'
    )
    if ($expectedPaths.Count -ne $requiredPayload.Count -or
        @($requiredPayload | Where-Object { -not $expectedPaths.ContainsKey($_) }).Count -ne 0) {
        throw 'Package manifest does not contain the required payload set.'
    }
    $actualPaths = @(Get-ChildItem -LiteralPath $extract -Recurse -File | ForEach-Object {
        [System.IO.Path]::GetRelativePath($extract, $_.FullName).Replace('\', '/')
    })
    if ($actualPaths.Count -ne $expectedPaths.Count + 1 -or
        @($actualPaths | Where-Object { $_ -ne 'manifest.json' -and -not $expectedPaths.ContainsKey($_) }).Count -ne 0) {
        throw 'Archive contains an unmanifested file or a manifest entry is missing.'
    }
    if ($ReferenceManifest) {
        $reference = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ReferenceManifest).Path -Raw | ConvertFrom-Json
        if ($reference.commit -ne $manifest.commit -or
            ($reference.toolchain | ConvertTo-Json -Compress) -ne ($manifest.toolchain | ConvertTo-Json -Compress)) {
            throw 'Rebuild commit or toolchain differs from reference manifest.'
        }
        $referencePayload = @{}
        foreach ($file in $reference.files) {
            if (-not $file.path.StartsWith('verification/')) { $referencePayload[$file.path] = $file.sha256 }
        }
        foreach ($path in $expectedPaths.Keys) {
            if ($path.StartsWith('verification/')) { continue }
            if (-not $referencePayload.ContainsKey($path) -or $referencePayload[$path] -ne $expectedPaths[$path]) {
                throw "Rebuilt payload differs from reference manifest: $path"
            }
            $null = $referencePayload.Remove($path)
        }
        if ($referencePayload.Count -ne 0) { throw 'Reference manifest contains unmatched payload files.' }
    }
    Write-Output "verified_commit=$($manifest.commit)"
    Write-Output "verified_sha256=$actualHash"
    Write-Output "verified_files=$($expectedPaths.Count)"
} finally {
    if (Test-Path -LiteralPath $extract) {
        $resolved = [System.IO.Path]::GetFullPath($extract)
        if (-not $resolved.StartsWith($tempRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'Refusing to remove extraction path outside temporary directory.'
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
