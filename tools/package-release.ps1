[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BuildDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$Commit,
    [Parameter(Mandatory)][string]$PreflightJson,
    [Parameter(Mandatory)][string]$CtestJunit,
    [string]$ExpectedToolchain = 'docs/results/toolchain.json',
    [int]$ExpectedWindowsBuild = 26300
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Require-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Missing required file: $Path" }
    return (Resolve-Path -LiteralPath $Path).Path
}
function Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
# HEAD and a clean tree say nothing about the git-ignored build output. Tie it
# to this checkout: `git checkout` rewrites every file it changes, so a tracked
# build input newer than the binaries, or any tracked file newer than the JUnit
# record, means they were built or tested from a different tree.
function Assert-BuildMatchesCheckout([string]$Root, [string]$Build, [string[]]$Binaries, [string]$Junit) {
    $cacheText = Get-Content -LiteralPath (Require-File (Join-Path $Build 'CMakeCache.txt')) -Raw
    if ($cacheText -notmatch '(?m)^CMAKE_HOME_DIRECTORY:INTERNAL=(.+?)\r?$' -or
        -not [string]::Equals([System.IO.Path]::GetFullPath($Matches[1]).TrimEnd('\'), $Root.TrimEnd('\'),
                              [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Build directory was not configured from this checkout.'
    }
    $tracked = @(& git -C $Root ls-files)
    if ($LASTEXITCODE -ne 0 -or $tracked.Count -eq 0) { throw 'Could not list tracked files.' }
    $newest = {
        param([string[]]$Paths)
        @($Paths | ForEach-Object { (Get-Item -LiteralPath (Join-Path $Root $_)).LastWriteTimeUtc } | Sort-Object)[-1]
    }
    $binaryTimes = @($Binaries | ForEach-Object { (Get-Item -LiteralPath $_).LastWriteTimeUtc } | Sort-Object)
    $buildInputs = @('cmakelists.txt') + @($tracked | Where-Object { $_ -like 'src/*' -or $_ -like 'include/*' })
    if ((& $newest $buildInputs) -gt $binaryTimes[0]) {
        throw 'A tracked build input is newer than the packaged binaries; rebuild this checkout before packaging.'
    }
    $junitTime = (Get-Item -LiteralPath $Junit).LastWriteTimeUtc
    if ($junitTime -lt $binaryTimes[-1] -or $junitTime -lt (& $newest $tracked)) {
        throw 'CTest JUnit predates the packaged binaries or this checkout; rerun the suite before packaging.'
    }
}

$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$build = (Resolve-Path -LiteralPath $BuildDirectory).Path
$preflightPath = Require-File $PreflightJson
$junitPath = Require-File $CtestJunit
$expectedPath = Require-File $ExpectedToolchain
if ($Commit -notmatch '^[0-9a-fA-F]{40}$') { throw 'Commit must be a full 40-character Git SHA.' }
$commitHash = $Commit.ToLowerInvariant()
$head = (& git -C $root rev-parse HEAD).Trim().ToLowerInvariant()
if ($LASTEXITCODE -ne 0 -or $head -ne $commitHash) { throw 'Checkout HEAD does not match requested commit.' }
$dirty = @(& git -C $root status --porcelain)
if ($LASTEXITCODE -ne 0 -or $dirty.Count -ne 0) { throw 'Candidate packaging requires a clean checkout.' }

$expected = Get-Content -LiteralPath $expectedPath -Raw | ConvertFrom-Json
$compilerFiles = @(Get-ChildItem -LiteralPath (Join-Path $build 'CMakeFiles') -Filter CMakeCXXCompiler.cmake -File -Recurse)
if ($compilerFiles.Count -ne 1) { throw 'Expected exactly one CMake C++ compiler record.' }
$compilerText = Get-Content -LiteralPath $compilerFiles[0].FullName -Raw
if ($compilerText -notmatch 'set\(CMAKE_CXX_COMPILER_VERSION "([^"]+)"\)') { throw 'CMake compiler version is unavailable.' }
$compilerVersion = $Matches[1]
$projectPath = Require-File (Join-Path $build 'hybrid_vmm.vcxproj')
[xml]$project = Get-Content -LiteralPath $projectPath -Raw
$sdkNode = $project.SelectSingleNode("//*[local-name()='WindowsTargetPlatformVersion']")
if ($null -eq $sdkNode) { throw 'Windows SDK target is unavailable.' }
$sdkVersion = [string]$sdkNode.InnerText
$cmakeVersion = (& cmake --version | Select-Object -First 1) -replace '^cmake version ', ''
if ($LASTEXITCODE -ne 0) { throw 'CMake version query failed.' }
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vswhere = Require-File $vswhere
$vsRoot = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath).Trim()
if ($LASTEXITCODE -ne 0 -or -not $vsRoot) { throw 'Visual Studio C++ installation is unavailable.' }
$vsVersion = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationVersion).Trim()
$defaultToolsetPath = Require-File (Join-Path $vsRoot 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt')
$toolset = (Get-Content -LiteralPath $defaultToolsetPath -Raw).Trim()
if (-not (Test-Path -LiteralPath (Join-Path $vsRoot "VC/Tools/MSVC/$toolset") -PathType Container)) {
    throw "Default MSVC toolset directory is unavailable: $toolset"
}
$osVersion = [Environment]::OSVersion.Version
if ($osVersion.Build -ne $ExpectedWindowsBuild) { throw "Windows build $($osVersion.Build) differs from approved build $ExpectedWindowsBuild." }
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Candidate must be packaged on Windows x64.' }
if ($compilerVersion -ne $expected.compiler_version_from_cmake -or
    $toolset -ne $expected.toolset -or
    $cmakeVersion -ne $expected.cmake_version -or
    $sdkVersion -ne $expected.windows_sdk) {
    throw "Toolchain mismatch: compiler=$compilerVersion toolset=$toolset cmake=$cmakeVersion sdk=$sdkVersion"
}
if (-not $vsVersion.StartsWith('17.14.')) { throw "Visual Studio installation version is outside approved 17.14 series: $vsVersion" }

$preflight = Get-Content -LiteralPath $preflightPath -Raw | ConvertFrom-Json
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
    throw 'WHP partition/vCPU preflight did not pass every operation.'
}
$probeOs = [string]$preflight.os
if ($probeOs -notmatch '^Microsoft Windows (\d+)\.(\d+)\.(\d+)(?:\.\d+)?$') {
    throw 'WHP preflight host OS is missing or malformed.'
}
if ([int]$Matches[1] -ne $osVersion.Major -or [int]$Matches[2] -ne $osVersion.Minor -or
    [int]$Matches[3] -ne $osVersion.Build) {
    throw 'WHP preflight host OS differs from the packaging host.'
}
[xml]$junit = Get-Content -LiteralPath $junitPath -Raw
$suite = $junit.testsuite
$errorCount = if ($null -ne $suite -and $suite.HasAttribute('errors')) { [int]$suite.GetAttribute('errors') } else { 0 }
if ($null -eq $suite -or [int]$suite.tests -lt 1 -or [int]$suite.failures -ne 0 -or
    $errorCount -ne 0 -or [int]$suite.skipped -ne 0) {
    throw 'Complete Release CTest JUnit must contain tests with zero failures, errors, and skips.'
}
$testListing = (& ctest --test-dir $build -C Release --show-only=json-v1 | Out-String) | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Could not list the complete current CTest suite.' }
$listedNames = @($testListing.tests | ForEach-Object { [string]$_.name } | Sort-Object)
$junitNames = @($suite.testcase | ForEach-Object { [string]$_.name } | Sort-Object)
if ($listedNames.Count -ne [int]$suite.tests -or $junitNames.Count -ne $listedNames.Count -or
    @(Compare-Object -CaseSensitive -ReferenceObject $listedNames -DifferenceObject $junitNames).Count -ne 0) {
    throw 'CTest JUnit does not cover every currently configured test exactly once.'
}
# The expected test set travels with the package. A verifier that only sees
# the artifact can then prove that the bundled JUnit covers the whole
# configured suite instead of accepting any non-empty result.
$ctestRegistry = [ordered]@{
    schema_version = 1
    generated_from = 'ctest --show-only=json-v1'
    tests = @($listedNames)
}
foreach ($testcase in @($suite.testcase)) {
    if ($null -ne $testcase.SelectSingleNode("*[local-name()='failure' or local-name()='error' or local-name()='skipped']") -or
        ($testcase.HasAttribute('status') -and $testcase.GetAttribute('status') -ne 'run')) {
        throw "CTest JUnit contains a failed test case: $($testcase.name)"
    }
}
Assert-BuildMatchesCheckout -Root $root -Build $build -Junit $junitPath -Binaries @(
    (Require-File (Join-Path $build 'Release/hybrid_vmm.exe')),
    (Require-File (Join-Path $build 'Release/hybrid_benchmark.exe')))

# Resolve against the PowerShell location; .NET would use the process directory.
$out = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (-not (Test-Path -LiteralPath $out -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $out -Force
}
$name = "atlas-$($commitHash.Substring(0, 12))-windows-x64"
$stage = Join-Path $out $name
$zip = Join-Path $out "$name.zip"
$checksum = Join-Path $out "$name.zip.sha256"
if ((Test-Path -LiteralPath $stage) -or (Test-Path -LiteralPath $zip) -or (Test-Path -LiteralPath $checksum)) {
    throw "Candidate output already exists: $name"
}
$null = New-Item -ItemType Directory -Path $stage
$registryPath = Join-Path $stage 'verification/ctest-registry.json'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $registryPath) -Force
$ctestRegistry | ConvertTo-Json -Depth 4 |
    Set-Content -LiteralPath $registryPath -Encoding utf8NoBOM
$payload = [ordered]@{
    'bin/hybrid_vmm.exe' = (Join-Path $build 'Release/hybrid_vmm.exe')
    'bin/hybrid_benchmark.exe' = (Join-Path $build 'Release/hybrid_benchmark.exe')
    'readme.md' = (Join-Path $root 'readme.md')
    'architecture.md' = (Join-Path $root 'architecture.md')
    'license' = (Join-Path $root 'license')
    'docs/cli.md' = (Join-Path $root 'docs/cli.md')
    'docs/build-and-test.md' = (Join-Path $root 'docs/build-and-test.md')
    'docs/diagnostic-schema.md' = (Join-Path $root 'docs/diagnostic-schema.md')
    'docs/limitations.md' = (Join-Path $root 'docs/limitations.md')
    'docs/recovery-runbook.md' = (Join-Path $root 'docs/recovery-runbook.md')
    'docs/release-candidate.md' = (Join-Path $root 'docs/release-candidate.md')
    'docs/release-contract.md' = (Join-Path $root 'docs/release-contract.md')
    'verification/whp-preflight.json' = $preflightPath
    'verification/ctest-results.xml' = $junitPath
    'verification/ctest-registry.json' = $registryPath
}
$files = @()
foreach ($relative in $payload.Keys) {
    $source = Require-File $payload[$relative]
    $destination = Join-Path $stage $relative
    $parent = Split-Path -Parent $destination
    if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    # The licence is text too: a redistributed copy must carry the notice, and
    # its bytes must not depend on the checkout's line ending policy.
    if ($relative.EndsWith('.md', [System.StringComparison]::OrdinalIgnoreCase) -or
        $relative -eq 'license') {
        # Git checkouts may use LF or CRLF on Windows; package one canonical form.
        $content = [System.IO.File]::ReadAllText($source).Replace("`r`n", "`n").Replace("`r", "`n")
        [System.IO.File]::WriteAllText($destination, $content, [System.Text.UTF8Encoding]::new($false))
    } elseif (-not [string]::Equals(
        [System.IO.Path]::GetFullPath($source),
        [System.IO.Path]::GetFullPath($destination),
        [System.StringComparison]::OrdinalIgnoreCase)) {
        # The generated CTest registry already lives at its package path.
        Copy-Item -LiteralPath $source -Destination $destination
    }
    $files += [ordered]@{
        path = $relative
        bytes = (Get-Item -LiteralPath $destination).Length
        sha256 = Sha256 $destination
    }
}
$manifest = [ordered]@{
    schema_version = 1
    project = 'Atlas restricted Windows/WHP release candidate'
    commit = $commitHash
    created_at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    host = [ordered]@{ os_version = $osVersion.ToString(); architecture = 'x64'; matrix_row = 'A' }
    toolchain = [ordered]@{
        visual_studio_installation = $vsVersion
        msvc_toolset = $toolset
        compiler = $compilerVersion
        cmake = $cmakeVersion
        windows_sdk = $sdkVersion
        generator = $expected.build_generator
        configuration = 'Release'
    }
    whp_preflight = [ordered]@{ success = $true; partition_probe = 'passed' }
    ctest = [ordered]@{ tests = [int]$suite.tests; failures = 0; errors = 0; skipped = 0 }
    files = $files
}
$manifestPath = Join-Path $stage 'manifest.json'
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8NoBOM
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal
"$(Sha256 $zip)  $name.zip" | Set-Content -LiteralPath $checksum -Encoding ascii
Write-Output "candidate=$zip"
Write-Output "sha256=$(Sha256 $zip)"
Write-Output "manifest=$manifestPath"
