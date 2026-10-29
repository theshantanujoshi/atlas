[CmdletBinding()]
param([Parameter(Mandatory)][string]$Verifier,
      [Parameter(Mandatory)][string]$PowerShellExecutable,
      [Parameter(Mandatory)][string]$FixtureDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$fixtureRoot = [System.IO.Path]::GetFullPath($FixtureDirectory)
$stage = Join-Path $fixtureRoot 'stage'
$verification = Join-Path $stage 'verification'
$null = New-Item -ItemType Directory -Path $verification -Force
$commit = '0123456789abcdef0123456789abcdef01234567'
$junitPath = Join-Path $verification 'ctest-results.xml'
$preflightPath = Join-Path $verification 'whp-preflight.json'
'{"success":true,"partition_probe":"passed","checks":[{"hresult":"0x00000000"}]}' |
    Set-Content -LiteralPath $preflightPath -Encoding utf8NoBOM

function New-Archive([string]$Name, [string]$SecondCase, [string]$SecondResult = '') {
    $secondXml = if ($SecondResult) {
        "<testcase name=`"$SecondCase`">$SecondResult</testcase>"
    } else { "<testcase name=`"$SecondCase`"/>" }
    "<testsuite tests=`"2`" failures=`"0`" skipped=`"0`"><testcase name=`"policy`"/>$secondXml</testsuite>" |
        Set-Content -LiteralPath $junitPath -Encoding utf8NoBOM
    $files = @('verification/ctest-results.xml', 'verification/whp-preflight.json') | ForEach-Object {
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
        ctest = [ordered]@{ tests = 2; failures = 0; errors = 0; skipped = 0 }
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

$valid = Invoke-Verification (New-Archive 'valid' 'wire')
if ($valid.exit -ne 0 -or $valid.output -notmatch 'verified_files=2') {
    throw "Valid package was rejected: $($valid.output)"
}
$duplicate = Invoke-Verification (New-Archive 'duplicate' 'policy')
if ($duplicate.exit -eq 0 -or $duplicate.output -notmatch 'duplicate CTest case name') {
    throw "Duplicate CTest case name was accepted or misdiagnosed: $($duplicate.output)"
}
foreach ($resultElement in @('failure', 'error', 'skipped')) {
    $hiddenResult = Invoke-Verification (New-Archive "hidden-$resultElement" 'wire' "<$resultElement/>")
    if ($hiddenResult.exit -eq 0 -or $hiddenResult.output -notmatch 'failed CTest case') {
        throw "JUnit $resultElement test-case result was hidden by zero suite totals: $($hiddenResult.output)"
    }
}
Write-Host 'PASS valid package accepted; duplicate and hidden failed/error/skipped cases rejected.'
