[CmdletBinding()]
param([Parameter(Mandatory)][string]$Verifier,
      [Parameter(Mandatory)][string]$PowerShellExecutable,
      [Parameter(Mandatory)][string]$FixtureDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixtureRoot = [System.IO.Path]::GetFullPath($FixtureDirectory)
$stage = Join-Path $fixtureRoot 'stage'
$verification = Join-Path $stage 'verification'
$commit = '0123456789abcdef0123456789abcdef01234567'
$junitPath = Join-Path $verification 'ctest-results.xml'
$preflightPath = Join-Path $verification 'whp-preflight.json'
$registryPath = Join-Path $verification 'ctest-registry.json'
# The release-critical test set every candidate must carry. The verifier
# refuses a package whose registry omits one of them.
$requiredRegistryTests = @(
    'policy', 'wire', 'wire_fuzz', 'worker_launch', 'workers', 'worker_faults',
    'worker_terminal_replies', 'recovery_timeout', 'whp_setup', 'whp_smoke',
    'whp_io', 'whp_lifecycle', 'whp_isolation', 'cli', 'diagnostics',
    'supervisor_death', 'recovery_drill', 'recovery_tabletop',
    'whp_probe_contract', 'benchmark_schema', 'benchmark_acceptance',
    'benchmark_integrity', 'package_verifier', 'github_unit', 'github_pipeline',
    'adversarial', 'soak_harness', 'soak_installer', 'guest_exit_fuzz', 'doc_links',
    'publication_content'
)
$requiredPayload = @(
    'bin/hybrid_vmm.exe', 'bin/hybrid_benchmark.exe',
    'readme.md', 'architecture.md', 'license',
    'docs/cli.md', 'docs/build-and-test.md', 'docs/diagnostic-schema.md',
    'docs/limitations.md', 'docs/recovery-runbook.md',
    'docs/release-candidate.md', 'docs/release-contract.md'
)
$probeOperations = @(
    'WHvGetCapability(HypervisorPresent)', 'WHvCreatePartition',
    'WHvSetPartitionProperty(ProcessorCount=1)', 'WHvSetupPartition',
    'WHvCreateVirtualProcessor(0)', 'WHvDeleteVirtualProcessor(0)', 'WHvDeletePartition'
)

function New-Archive([string]$Name, [string]$SecondCase, [string]$SecondResult = '',
                     [bool]$EmptyProbe = $false, [string]$ProbeOs = 'Microsoft Windows 10.0.26300',
                     [bool]$DuplicateProbe = $false, [bool]$Sparse = $false,
                     [bool]$OmitLicense = $false, [string[]]$RegistryTests = $requiredRegistryTests,
                     [bool]$DuplicateCase = $false, [bool]$OmitRegistry = $false,
                     [string[]]$RegistryFileTests) {
    if (Test-Path -LiteralPath $stage) {
        $resolvedStage = [System.IO.Path]::GetFullPath($stage)
        if (-not $resolvedStage.StartsWith($fixtureRoot + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'Fixture stage escaped its root.'
        }
        Remove-Item -LiteralPath $resolvedStage -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $verification -Force
    if (-not $Sparse) {
        foreach ($relative in $requiredPayload) {
            if ($OmitLicense -and $relative -eq 'license') { continue }
            $path = Join-Path $stage $relative
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
            "Fixture payload: $relative" | Set-Content -LiteralPath $path -Encoding utf8NoBOM
        }
    }
    $probeChecks = if ($EmptyProbe) { @() } else {
        @($probeOperations | ForEach-Object { [ordered]@{ operation = $_; hresult = '0x00000000' } })
    }
    if ($DuplicateProbe) { $probeChecks[6] = $probeChecks[5] }
    [ordered]@{ success = $true; partition_probe = 'passed'; mode = 'partition-probe';
                architecture = 'X64'; os = $ProbeOs; hypervisor_present = $true; checks = @($probeChecks) } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $preflightPath -Encoding utf8NoBOM
    $secondXml = if ($SecondResult) {
        "<testcase name=`"$SecondCase`">$SecondResult</testcase>"
    } else { "<testcase name=`"$SecondCase`"/>" }
    # The bundled JUnit must cover exactly the bundled CTest registry, and the
    # registry must carry every release-critical test.
    $caseXml = [System.Text.StringBuilder]::new()
    foreach ($name in @($RegistryTests)) {
        $inner = if ($name -ceq $SecondCase) { $SecondResult } else { '' }
        $null = $caseXml.Append("<testcase name=`"$name`">$inner</testcase>")
    }
    $caseCount = @($RegistryTests).Count
    if ($DuplicateCase) {
        # A repeated case name must be rejected as a duplicate.
        $null = $caseXml.Append("<testcase name=`"$($RegistryTests[0])`"/>")
        $caseCount++
    }
    "<testsuite tests=`"$caseCount`" failures=`"0`" skipped=`"0`">$($caseXml.ToString())</testsuite>" |
        Set-Content -LiteralPath $junitPath -Encoding utf8NoBOM
    $registryTests = if ($null -eq $RegistryFileTests) { @($RegistryTests) } else { @($RegistryFileTests) }
    [ordered]@{ schema_version = 1; generated_from = 'ctest --show-only=json-v1'; tests = @($registryTests) } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $registryPath -Encoding utf8NoBOM
    $manifestFiles = @('verification/ctest-results.xml', 'verification/whp-preflight.json',
        'verification/ctest-registry.json')
    if ($OmitRegistry) {
        $manifestFiles = @($manifestFiles | Where-Object { $_ -ne 'verification/ctest-registry.json' })
        Remove-Item -LiteralPath $registryPath -Force -ErrorAction SilentlyContinue
    }
    if (-not $Sparse) {
        $manifestFiles += @($requiredPayload | Where-Object { -not ($OmitLicense -and $_ -eq 'license') })
    }
    $files = $manifestFiles | ForEach-Object {
        $path = Join-Path $stage $_
        [ordered]@{
            path = $_
            bytes = (Get-Item -LiteralPath $path).Length
            sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
    [ordered]@{
        schema_version = 1
        commit = $commit
        host = [ordered]@{ os_version = '10.0.26300.0'; architecture = 'x64'; matrix_row = 'A' }
        ctest = [ordered]@{ tests = $caseCount; failures = 0; errors = 0; skipped = 0 }
        whp_preflight = [ordered]@{ success = $true; partition_probe = 'passed' }
        files = @($files)
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $stage 'manifest.json') -Encoding utf8NoBOM
    $archive = Join-Path $fixtureRoot "$Name.zip"
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal -Force
    $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    $sidecar = Join-Path $fixtureRoot "$Name.zip.sha256"
    "$hash  $Name.zip" | Set-Content -LiteralPath $sidecar -Encoding ascii
    return @{ archive = $archive; sidecar = $sidecar }
}

function Invoke-Verification($Package) {
    $output = @(& $PowerShellExecutable -NoProfile -File $Verifier -Archive $Package.archive `
        -ChecksumFile $Package.sidecar -ExpectedCommit $commit 2>&1)
    return @{ exit = $LASTEXITCODE; output = ($output -join "`n") }
}

function Add-DuplicateEntry($Package, [string]$EntryPath) {
    $archive = [System.IO.Compression.ZipFile]::Open(
        $Package.archive, [System.IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = $archive.CreateEntry($EntryPath)
        $stream = $entry.Open()
        try {
            $bytes = [System.IO.File]::ReadAllBytes($junitPath)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
    } finally { $archive.Dispose() }
    $hash = (Get-FileHash -LiteralPath $Package.archive -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([System.IO.Path]::GetFileName($Package.archive))" |
        Set-Content -LiteralPath $Package.sidecar -Encoding ascii
}

$sparse = Invoke-Verification (New-Archive 'sparse' 'wire' '' $false 'Microsoft Windows 10.0.26300' $false $true)
if ($sparse.exit -eq 0 -or $sparse.output -notmatch 'required payload') {
    throw "Package without executables and operator documents was accepted: $($sparse.output)"
}
$valid = Invoke-Verification (New-Archive 'valid' 'wire')
if ($valid.exit -ne 0 -or $valid.output -notmatch 'verified_files=15') {
    throw "Valid package was rejected: $($valid.output)"
}
$withoutLicense = Invoke-Verification (New-Archive 'without-license' 'wire' '' $false 'Microsoft Windows 10.0.26300' $false $false $true)
if ($withoutLicense.exit -eq 0 -or $withoutLicense.output -notmatch 'required payload') {
    throw "Package without the licence notice was accepted: $($withoutLicense.output)"
}
$duplicate = Invoke-Verification (New-Archive -Name 'duplicate' -SecondCase 'policy' -DuplicateCase $true)
if ($duplicate.exit -eq 0 -or $duplicate.output -notmatch 'duplicate CTest case name') {
    throw "Duplicate CTest case name was accepted or misdiagnosed: $($duplicate.output)"
}
# A registry that omits a release-critical test must be refused: a candidate
# must not be able to claim the release contract's gates with a shorter
# test set.
$thinRegistry = @($requiredRegistryTests | Where-Object { $_ -ne 'whp_smoke' })
$thin = Invoke-Verification (New-Archive -Name 'thin-registry' -SecondCase 'wire' -RegistryTests $thinRegistry)
if ($thin.exit -eq 0 -or $thin.output -notmatch 'release-critical') {
    throw "A package whose registry omits a release-critical test was accepted: $($thin.output)"
}
foreach ($newGate in @('adversarial', 'soak_harness', 'soak_installer', 'guest_exit_fuzz', 'doc_links', 'publication_content')) {
    $omitted = @($requiredRegistryTests | Where-Object { $_ -ne $newGate })
    $result = Invoke-Verification (New-Archive -Name "without-$newGate" -SecondCase 'wire' -RegistryTests $omitted)
    if ($result.exit -eq 0 -or $result.output -notmatch 'release-critical') {
        throw "A package without $newGate was accepted: $($result.output)"
    }
}
# A registry that disagrees with the bundled JUnit must be refused.
$mismatched = Invoke-Verification (New-Archive -Name 'mismatched-registry' -SecondCase 'wire' `
    -RegistryFileTests ($requiredRegistryTests + 'unlisted_test'))
if ($mismatched.exit -eq 0 -or $mismatched.output -notmatch 'registry') {
    throw "A package whose registry disagrees with its JUnit was accepted: $($mismatched.output)"
}
# A package that carries no registry at all must be refused.
$noRegistry = Invoke-Verification (New-Archive -Name 'no-registry' -SecondCase 'wire' -OmitRegistry $true)
if ($noRegistry.exit -eq 0 -or $noRegistry.output -notmatch 'registry|required payload') {
    throw "A package without a CTest registry was accepted: $($noRegistry.output)"
}
foreach ($resultElement in @('failure', 'error', 'skipped')) {
    $hiddenResult = Invoke-Verification (New-Archive "hidden-$resultElement" 'wire' "<$resultElement/>")
    if ($hiddenResult.exit -eq 0 -or $hiddenResult.output -notmatch 'failed CTest case') {
        throw "JUnit $resultElement test-case result was hidden by zero suite totals: $($hiddenResult.output)"
    }
}
$emptyProbe = Invoke-Verification (New-Archive 'empty-probe' 'wire' '' $true)
if ($emptyProbe.exit -eq 0 -or $emptyProbe.output -notmatch 'WHP preflight') {
    throw "Empty WHP probe was accepted as release evidence: $($emptyProbe.output)"
}
$duplicateProbe = Invoke-Verification (New-Archive 'duplicate-probe' 'wire' '' $false 'Microsoft Windows 10.0.26300' $true)
if ($duplicateProbe.exit -eq 0 -or $duplicateProbe.output -notmatch 'WHP preflight') {
    throw "Duplicate WHP operation hid missing partition cleanup: $($duplicateProbe.output)"
}
$wrongOs = Invoke-Verification (New-Archive 'wrong-os' 'wire' '' $false 'Microsoft Windows 10.0.19045')
if ($wrongOs.exit -eq 0 -or $wrongOs.output -notmatch 'host OS') {
    throw "WHP probe from a different host build was accepted: $($wrongOs.output)"
}
foreach ($collision in @(
    @{ name = 'duplicate-zip-entry'; path = 'verification/ctest-results.xml' },
    @{ name = 'case-colliding-zip-entry'; path = 'Verification/ctest-results.xml' }
)) {
    $package = New-Archive $collision.name 'wire'
    Add-DuplicateEntry $package $collision.path
    $result = Invoke-Verification $package
    if ($result.exit -eq 0 -or $result.output -notmatch 'Duplicate archive entry') {
        throw "Colliding ZIP entry was accepted or misdiagnosed: $($result.output)"
    }
}
Write-Host 'PASS valid package accepted; duplicate and hidden failed/error/skipped cases rejected.'
