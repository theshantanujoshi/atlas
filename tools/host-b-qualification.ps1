[CmdletBinding()]
param(
    [string]$KitDirectory = $PSScriptRoot,
    [string]$WorkDirectory = '',
    [switch]$InstallPowerShell,
    [switch]$SkipBuild
)

<#
.SYNOPSIS
Runs the Atlas host B qualification on this machine.

.DESCRIPTION
Implements the qualification sequence in docs/day-5-t8-host-b-intake.md,
steps (2) to (5):

  1. Record the host identity and the toolchain actually used.
  2. Run the WHP partition probe and keep its JSON and exit code.
  3. Verify the candidate archive and executables against the kit manifest.
  4. Build the candidate's source and run the complete Release CTest suite on
     real WHP, keeping the full output, the test count, failures and skips,
     and the focused lifecycle, isolation, negative-I/O, worker-failure and
     supervisor-death results from that same build.
  5. Assemble the evidence bundle and write a machine-readable verdict.

A missing prerequisite, a failed probe, a skipped hardware test or a failed
test is a failure. Nothing is reported as passed that did not run.

The script re-launches itself under PowerShell 7 when it is started with
Windows PowerShell 5.1, because the project's test suite requires pwsh 7.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --------------------------------------------------------------- pwsh 7 gate
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($null -eq $pwsh) {
        Write-Host 'PowerShell 7 is required. Install it with:'
        Write-Host '  winget install --id Microsoft.PowerShell --exact --source winget'
        exit 2
    }
    Write-Host 'Re-launching under PowerShell 7...'
    & $pwsh.Source -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath @PSBoundParameters
    exit $LASTEXITCODE
}

$KitDirectory = (Resolve-Path -LiteralPath $KitDirectory).Path
$Evidence = Join-Path $KitDirectory 'evidence'
if (Test-Path -LiteralPath $Evidence) { Remove-Item -Recurse -Force $Evidence }
New-Item -ItemType Directory -Path $Evidence -Force | Out-Null
if ([string]::IsNullOrWhiteSpace($WorkDirectory)) { $WorkDirectory = Join-Path $KitDirectory 'work' }
$WorkDirectory = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($WorkDirectory)

$steps = [System.Collections.Generic.List[object]]::new()
function Step([string]$Name, [string]$Outcome, [string]$Detail) {
    $steps.Add([ordered]@{
        step = $Name; outcome = $Outcome; detail = $Detail
        at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    })
    Write-Host ("[{0}] {1}: {2}" -f $steps.Count, $Name, $Outcome)
}
function Write-JsonFile([string]$Path, $Value) {
    [System.IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
}
function Sha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() }
# CIM objects differ between Windows builds and editions, so read optional
# properties defensively instead of assuming they exist.
function Get-Optional($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

Write-Host "Atlas host B qualification"
Write-Host "  kit     : $KitDirectory"
Write-Host "  work    : $WorkDirectory"
Write-Host "  evidence: $Evidence"

# --------------------------------------------------- 0. kit integrity check
$kitSums = Join-Path $KitDirectory 'SHA256SUMS.txt'
$kitOk = $true
if (Test-Path -LiteralPath $kitSums) {
    foreach ($line in (Get-Content -LiteralPath $kitSums)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split '  ', 2
        $file = Join-Path $KitDirectory ($parts[1] -replace '/', '\')
        if (-not (Test-Path -LiteralPath $file) -or (Sha256 $file) -ne $parts[0]) {
            $kitOk = $false
            Write-Host "  kit file does not match its recorded hash: $($parts[1])"
        }
    }
}
Step 'kit-integrity' $(if ($kitOk) { 'ok' } else { 'FAILED' }) 'kit files match their recorded SHA-256'

$kitManifest = Get-Content -LiteralPath (Join-Path $KitDirectory 'kit-manifest.json') -Raw | ConvertFrom-Json
$candidateCommit = [string]$kitManifest.candidate_commit
$candidateArchive = Get-ChildItem -LiteralPath (Join-Path $KitDirectory 'candidate') -Filter '*.zip' -File | Select-Object -First 1
$sourceArchive = Get-ChildItem -LiteralPath (Join-Path $KitDirectory 'source') -Filter '*.zip' -File | Select-Object -First 1

# ------------------------------------------------- 1. host identity, toolchain
$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$feature = Get-CimInstance Win32_OptionalFeature -Filter "Name='HypervisorPlatform'" -ErrorAction SilentlyContinue
$battery = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
$hostInfo = [ordered]@{
    at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    machine = $env:COMPUTERNAME
    os_caption = $os.Caption
    os_version = [string]$os.Version
    os_build = [int]$os.BuildNumber
    os_architecture = $os.OSArchitecture
    cpu_name = $cpu.Name
    cpu_cores = $cpu.NumberOfCores
    cpu_logical = $cpu.NumberOfLogicalProcessors
    total_memory_kib = $os.TotalVisibleMemorySize
    free_memory_kib = $os.FreePhysicalMemory
    whp_feature_state = $(if ($null -ne $feature) {
        $installState = Get-Optional $feature 'InstallState' $null
        if ($null -ne $installState) {
            # Win32_OptionalFeature.InstallState: 1 Enabled, 2 Disabled, 3 Absent.
            switch ([int]$installState) { 1 { 'Enabled' } 2 { 'Disabled' } 3 { 'Absent' } default { "InstallState $installState" } }
        } else { [string](Get-Optional $feature 'Status' 'unknown') }
    } else { 'unknown' })
    whp_feature_install_state = Get-Optional $feature 'InstallState' $null
    whp_feature_note = 'The optional-feature state can read Disabled on a host where WHP works, because the hypervisor is already running. The partition probe below is the authoritative check.'
    hypervisor_present = $null -ne (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
    processes = @(Get-Process).Count
    powershell_version = [string]$PSVersionTable.PSVersion
}
try { $hostInfo['on_battery'] = ($null -ne $battery -and $battery.BatteryStatus -eq 1) } catch { }
try { $hostInfo['power_plan'] = (powercfg /getactivescheme | Out-String).Trim() } catch { }
Write-JsonFile -Path (Join-Path $Evidence 'host-metadata.json') -Value $hostInfo
Write-Host ("  host: {0} {1}, {2} cores/{3} logical, WHP feature {4}" -f `
    $os.Caption, $os.Version, $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors, $hostInfo.whp_feature_state)
Step 'host-identity' 'ok' "Windows build $($os.BuildNumber) x64, $($cpu.Name)"

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$generator = $null
$vsVersion = $null
$vsRoot = $null
if (Test-Path -LiteralPath $vswhere) {
    $vsRoot = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Out-String).Trim()
    $vsVersion = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationVersion | Out-String).Trim()
}
if ($vsVersion -match '^(\d+)\.(\d+)') {
    # The generator name carries the product year, not the minor version:
    # Visual Studio 17 is 2022 and Visual Studio 18 is 2026.
    $generator = switch ([int]$Matches[1]) {
        17 { 'Visual Studio 17 2022' }
        18 { 'Visual Studio 18 2026' }
        default { $null }
    }
}

# CMake is not always on PATH. Prefer it, then the Visual Studio copy.
$cmakePath = $null
$cmakeCommand = Get-Command cmake -ErrorAction SilentlyContinue
if ($null -ne $cmakeCommand) {
    $cmakePath = [string]$cmakeCommand.Source
} elseif ($vsRoot) {
    $bundled = Join-Path $vsRoot 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
    if (Test-Path -LiteralPath $bundled) { $cmakePath = $bundled }
}
if ([string]::IsNullOrWhiteSpace($cmakePath)) {
    Step 'prerequisites' 'FAILED' 'CMake was not found on PATH or in the Visual Studio installation.'
    Write-Host 'CMake 3.20 or newer is required. Install the Visual Studio C++ workload or add CMake to PATH.'
    exit 3
}
$ctest = Join-Path (Split-Path -Parent $cmakePath) 'ctest.exe'
if (-not (Test-Path -LiteralPath $ctest)) { $ctest = 'ctest' }

$toolchain = [ordered]@{
    at_utc = [DateTimeOffset]::UtcNow.ToString('o')
    visual_studio_installation = $vsVersion
    visual_studio_path = $vsRoot
    generator = $(if ($generator) { $generator } else { 'CMake default (no Visual Studio generator detected)' })
    cmake = (& $cmakePath --version | Select-Object -First 1)
    cmake_path = $cmakePath
    powershell = [string]$PSVersionTable.PSVersion
    architecture = $env:PROCESSOR_ARCHITECTURE
    note = 'The candidate was built with Visual Studio 17 14.44 / MSVC 19.44 / CMake 3.31.6-msvc6. A different toolchain here produces a separately rebuilt binary for the test run; the candidate executables are still verified by hash.'
}
Write-JsonFile -Path (Join-Path $Evidence 'toolchain.json') -Value $toolchain
Write-Host ("  toolchain: {0} / {1}" -f $toolchain.visual_studio_installation, $toolchain.cmake)
Step 'toolchain' 'ok' $toolchain.generator

if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    Step 'prerequisites' 'FAILED' "x64 required, found $env:PROCESSOR_ARCHITECTURE"
    Write-Host 'The qualification requires a 64-bit Windows host.'
    exit 3
}

# ------------------------------------------------------ 2. WHP partition probe
$sourceRoot = Join-Path $WorkDirectory 'atlas-source'
if (Test-Path -LiteralPath $WorkDirectory) { Remove-Item -Recurse -Force $WorkDirectory }
New-Item -ItemType Directory -Path $WorkDirectory -Force | Out-Null
Expand-Archive -LiteralPath $sourceArchive.FullName -DestinationPath $WorkDirectory -Force
$preflightPath = Join-Path $Evidence 'whp-preflight.json'
& pwsh -NoProfile -File (Join-Path $sourceRoot 'tools/probe-whp.ps1') -ProbePartition |
    Set-Content -LiteralPath $preflightPath -Encoding utf8NoBOM
$preflightExit = $LASTEXITCODE
Write-Host "  WHP preflight exit: $preflightExit"
Step 'whp-preflight' $(if ($preflightExit -eq 0) { 'ok' } else { 'FAILED' }) "probe exit $preflightExit"

# ------------------------------------------------- 3. candidate identity
$archiveHash = Sha256 $candidateArchive.FullName
$archiveMatches = $archiveHash -eq [string]$kitManifest.candidate_archive_sha256
$stage = Join-Path $WorkDirectory 'candidate'
Expand-Archive -LiteralPath $candidateArchive.FullName -DestinationPath $stage -Force
$candidateManifest = Get-Content -LiteralPath (Join-Path $stage 'manifest.json') -Raw | ConvertFrom-Json
$exeOk = $true
foreach ($file in ($candidateManifest.files | Where-Object { $_.path -like 'bin/*' })) {
    $path = Join-Path $stage ($file.path -replace '/', '\')
    if (-not (Test-Path -LiteralPath $path) -or (Sha256 $path) -ne $file.sha256) { $exeOk = $false }
}
$licensePresent = Test-Path -LiteralPath (Join-Path $stage 'LICENSE')
$verifyExit = -1
$verifyOut = Join-Path $Evidence 'verify-release-package.txt'
& pwsh -NoProfile -File (Join-Path $sourceRoot 'tools/verify-release-package.ps1') `
    -Archive $candidateArchive.FullName -ChecksumFile "$($candidateArchive.FullName).sha256" `
    -ExpectedCommit $candidateCommit 2>&1 | Tee-Object -FilePath $verifyOut | Write-Host
$verifyExit = $LASTEXITCODE
Write-Host ("  candidate archive hash {0}; executables match {1}; licence present {2}; verifier exit {3}" -f `
    $(if ($archiveMatches) { 'matches' } else { 'DIFFERS' }), $exeOk, $licensePresent, $verifyExit)
Step 'candidate-identity' $(if ($archiveMatches -and $exeOk -and $verifyExit -eq 0 -and $licensePresent) { 'ok' } else { 'FAILED' }) `
    "archive=$archiveMatches executables=$exeOk licence=$licensePresent verifier=$verifyExit"

# ------------------------------------- 4. build and the complete Release suite
$buildDir = Join-Path $WorkDirectory 'build'
$configureArgs = @('-S', $sourceRoot, '-B', $buildDir, '-A', 'x64')
if ($generator) { $configureArgs += @('-G', $generator) }
$buildOk = $false
if (-not $SkipBuild) {
    Write-Host "  configuring: cmake $($configureArgs -join ' ')"
    & $cmakePath @configureArgs 2>&1 | Tee-Object -FilePath (Join-Path $Evidence 'cmake-configure.txt') | Write-Host
    $configureExit = $LASTEXITCODE
    if ($configureExit -ne 0 -and $generator) {
        # The detected generator may not be the one CMake can use here. Fall
        # back to CMake's default generator rather than failing the run.
        Write-Host '  the detected generator was refused; retrying with the CMake default generator'
        $configureArgs = @('-S', $sourceRoot, '-B', $buildDir, '-A', 'x64')
        & $cmakePath @configureArgs 2>&1 | Tee-Object -FilePath (Join-Path $Evidence 'cmake-configure-default.txt') | Write-Host
        $configureExit = $LASTEXITCODE
        $toolchain.generator = 'CMake default generator'
    }
    if ($configureExit -eq 0) {
        & $cmakePath --build $buildDir --config Release 2>&1 | Tee-Object -FilePath (Join-Path $Evidence 'cmake-build.txt') | Write-Host
        $buildExit = $LASTEXITCODE
        $buildOk = ($buildExit -eq 0)
    } else { $buildExit = $configureExit }
    Step 'build' $(if ($buildOk) { 'ok' } else { 'FAILED' }) "configure/build exit $buildExit"
} else {
    Step 'build' 'skipped' '-SkipBuild was given; the existing build was used'
}

$junit = Join-Path $Evidence 'ctest-results.xml'
$suiteOk = $false
$suite = $null
if ($buildOk) {
    Write-Host '  running the complete Release CTest suite on real WHP'
    & $ctest --test-dir $buildDir -C Release --output-on-failure --output-junit $junit 2>&1 |
        Tee-Object -FilePath (Join-Path $Evidence 'ctest-output.txt') | Write-Host
    $suiteExit = $LASTEXITCODE
    $suite = ([xml](Get-Content $junit -Raw)).testsuite
    $failures = [int]$suite.failures
    $errors = if ($suite.HasAttribute('errors')) { [int]$suite.GetAttribute('errors') } else { 0 }
    $skipped = [int]$suite.skipped
    $tests = [int]$suite.tests
    $suiteOk = ($suiteExit -eq 0 -and $failures -eq 0 -and $errors -eq 0 -and $skipped -eq 0 -and $tests -gt 0)
    Write-Host "  suite: $tests tests, $failures failures, $errors errors, $skipped skipped"
    Step 'release-suite' $(if ($suiteOk) { 'ok' } else { 'FAILED' }) "tests=$tests failures=$failures errors=$errors skipped=$skipped"

    $focused = @('whp_lifecycle', 'whp_isolation', 'whp_io', 'workers', 'worker_faults',
        'supervisor_death', 'recovery_drill', 'recovery_timeout')
    $focusedRows = @($suite.testcase | Where-Object { $focused -contains [string]$_.name } | ForEach-Object {
        $case = $_
        # A passing test case has no failure or skipped element at all, so the
        # properties are read defensively.
        $status = 'passed'
        if ($null -ne $case.PSObject.Properties['failure'] -or $null -ne $case.PSObject.Properties['error']) {
            $status = 'failed'
        } elseif ($null -ne $case.PSObject.Properties['skipped']) { $status = 'skipped' }
        [ordered]@{ name = [string]$case.name; status = $status }
    })
    Write-JsonFile -Path (Join-Path $Evidence 'focused-results.json') -Value $focusedRows
    $focusedOk = ($focusedRows.Count -eq $focused.Count) -and @($focusedRows | Where-Object { $_.status -ne 'passed' }).Count -eq 0
    Step 'focused-results' $(if ($focusedOk) { 'ok' } else { 'FAILED' }) "$($focusedRows.Count) focused hardware cases recorded"
} else {
    Step 'release-suite' 'not-run' 'the build did not succeed'
}

# --------------------------- artifact-level drills on the frozen candidate
$artifactExe = Join-Path $stage 'bin/hybrid_vmm.exe'
$artifactOk = $true
if (Test-Path -LiteralPath $artifactExe) {
    & pwsh -NoProfile -File (Join-Path $sourceRoot 'tools/fuzz-guest-exits.ps1') `
        -Executable $artifactExe -OutputDirectory (Join-Path $Evidence 'guest-exit-fuzz') 2>&1 |
        Tee-Object -FilePath (Join-Path $Evidence 'fuzz-guest-exits.txt') | Write-Host
    $fuzzExit = $LASTEXITCODE
    & pwsh -NoProfile -File (Join-Path $sourceRoot 'tests/recovery-drill.ps1') `
        -Executable $artifactExe -FixtureDirectory (Join-Path $Evidence 'recovery-fixtures') 2>&1 |
        Tee-Object -FilePath (Join-Path $Evidence 'recovery-drill.txt') | Write-Host
    $drillExit = $LASTEXITCODE
    & pwsh -NoProfile -File (Join-Path $sourceRoot 'tools/recovery-smoke.ps1') -Executable $artifactExe 2>&1 |
        Tee-Object -FilePath (Join-Path $Evidence 'recovery-smoke.txt') | Write-Host
    $smokeExit = $LASTEXITCODE
    $artifactOk = ($fuzzExit -eq 0 -and $drillExit -eq 0 -and $smokeExit -eq 0)
    Step 'candidate-drills' $(if ($artifactOk) { 'ok' } else { 'FAILED' }) "fuzz=$fuzzExit recovery-drill=$drillExit smoke=$smokeExit"
} else {
    Step 'candidate-drills' 'not-run' 'the candidate executable was not extracted'
}

# ----------------------------------------------- 5. bundle and the verdict
$lines = @()
foreach ($file in (Get-ChildItem -LiteralPath $Evidence -Recurse -File | Sort-Object FullName)) {
    $relative = [System.IO.Path]::GetRelativePath($Evidence, $file.FullName).Replace('\', '/')
    if ($relative -eq 'SHA256SUMS.txt') { continue }
    $lines += "$((Sha256 $file.FullName))  $relative"
}
[System.IO.File]::WriteAllText((Join-Path $Evidence 'SHA256SUMS.txt'),
    (($lines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

$failed = @($steps | Where-Object { $_.outcome -ne 'ok' })
$verdict = [ordered]@{
    schema_version = 1
    drill = 'host-b-qualification'
    candidate_commit = $candidateCommit
    candidate_archive_sha256 = $archiveHash
    host = $hostInfo
    toolchain = $toolchain
    steps = $steps
    ctest = $(if ($null -ne $suite) { [ordered]@{
        tests = [int]$suite.tests; failures = [int]$suite.failures
        errors = $(if ($suite.HasAttribute('errors')) { [int]$suite.GetAttribute('errors') } else { 0 })
        skipped = [int]$suite.skipped
    } } else { $null })
    passed = ($failed.Count -eq 0)
    failed_steps = @($failed | ForEach-Object { $_.step })
    completed_utc = [DateTimeOffset]::UtcNow.ToString('o')
    note = 'A skipped hardware test, a failed probe or a missing prerequisite is a failure. One host running twice does not satisfy the two-host gate.'
}
Write-JsonFile -Path (Join-Path $Evidence 'host-b-verdict.json') -Value $verdict

Write-Host ''
Write-Host ('VERDICT: {0}' -f $(if ($verdict.passed) { 'PASSED' } else { 'FAILED' }))
if ($failed.Count -ne 0) {
    Write-Host 'Failed steps:'
    foreach ($item in $failed) { Write-Host ("  {0}: {1}" -f $item.step, $item.detail) }
}
Write-Host ''
Write-Host "Evidence bundle: $Evidence"
Write-Host 'Send the bundle back for review. The release owner reviews and approves or rejects host B explicitly.'
exit $(if ($verdict.passed) { 0 } else { 1 })
