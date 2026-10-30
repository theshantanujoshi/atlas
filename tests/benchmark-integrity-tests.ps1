[CmdletBinding()]
param([Parameter(Mandatory)][string]$Acceptance,
      [Parameter(Mandatory)][string]$Summary,
      [Parameter(Mandatory)][string]$Samples,
      [Parameter(Mandatory)][string]$FixtureDirectory,
      [Parameter(Mandatory)][string]$PowerShellExecutable)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$null = New-Item -ItemType Directory -Path $FixtureDirectory -Force
$rows = @(Import-Csv -LiteralPath $Samples)
$target = @($rows | Where-Object {
    $_.workload -eq 'cpu' -and $_.vm_count -eq '8' -and
    $_.sample_index -eq '0' -and $_.worker_index -eq '1'
})
if ($target.Count -ne 1) { throw 'Could not select the benchmark fixture row.' }
$target[0].batch_wall_ms = '999999'
$mutatedSamples = Join-Path $FixtureDirectory 'inconsistent.csv'
$rows | Export-Csv -LiteralPath $mutatedSamples -NoTypeInformation -Encoding utf8NoBOM
$summaryData = Get-Content -LiteralPath $Summary -Raw | ConvertFrom-Json
$summaryData.csv_sha256 = (Get-FileHash -LiteralPath $mutatedSamples -Algorithm SHA256).Hash.ToLowerInvariant()
$mutatedSummary = Join-Path $FixtureDirectory 'summary.json'
$summaryData | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $mutatedSummary -Encoding utf8NoBOM
$output = @(& $PowerShellExecutable -NoProfile -File $Acceptance -Summary $mutatedSummary -Samples $mutatedSamples 2>&1)
if ($LASTEXITCODE -eq 0 -or ($output -join "`n") -notmatch 'Inconsistent batch_wall_ms') {
    throw "Acceptance check admitted inconsistent worker rows: $($output -join "`n")"
}

$rows = @(Import-Csv -LiteralPath $Samples)
$slow = @($rows | Where-Object {
    $_.workload -eq 'startup' -and $_.vm_count -eq '8' -and
    $_.sample_index -in @('0', '1')
})
if ($slow.Count -ne 16) { throw 'Could not select two complete eight-VM startup samples.' }
foreach ($row in $slow) { $row.batch_wall_ms = '999999' }
$mutatedSamples = Join-Path $FixtureDirectory 'slow-startup.csv'
$rows | Export-Csv -LiteralPath $mutatedSamples -NoTypeInformation -Encoding utf8NoBOM
$summaryData = Get-Content -LiteralPath $Summary -Raw | ConvertFrom-Json
$summaryData.csv_sha256 = (Get-FileHash -LiteralPath $mutatedSamples -Algorithm SHA256).Hash.ToLowerInvariant()
$mutatedSummary = Join-Path $FixtureDirectory 'slow-startup-summary.json'
$summaryData | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $mutatedSummary -Encoding utf8NoBOM
$output = @(& $PowerShellExecutable -NoProfile -File $Acceptance -Summary $mutatedSummary -Samples $mutatedSamples 2>&1)
if ($LASTEXITCODE -eq 0 -or ($output -join "`n") -notmatch 'eight-VM full lifecycle') {
    throw "Acceptance check admitted slow raw startup samples behind an unchanged summary: $($output -join "`n")"
}
$rows = @(Import-Csv -LiteralPath $Samples)
$missingOutput = @($rows | Where-Object {
    $_.workload -eq 'startup' -and $_.vm_count -eq '1' -and
    $_.sample_index -eq '0' -and $_.worker_index -eq '0'
})
if ($missingOutput.Count -ne 1) { throw 'Could not select first-output fixture row.' }
$missingOutput[0].guest_first_output_ms = '-1'
$mutatedSamples = Join-Path $FixtureDirectory 'missing-first-output.csv'
$rows | Export-Csv -LiteralPath $mutatedSamples -NoTypeInformation -Encoding utf8NoBOM
$summaryData = Get-Content -LiteralPath $Summary -Raw | ConvertFrom-Json
$summaryData.csv_sha256 = (Get-FileHash -LiteralPath $mutatedSamples -Algorithm SHA256).Hash.ToLowerInvariant()
$mutatedSummary = Join-Path $FixtureDirectory 'missing-first-output-summary.json'
$summaryData | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $mutatedSummary -Encoding utf8NoBOM
$output = @(& $PowerShellExecutable -NoProfile -File $Acceptance -Summary $mutatedSummary -Samples $mutatedSamples 2>&1)
if ($LASTEXITCODE -eq 0 -or ($output -join "`n") -notmatch 'first output') {
    throw "Acceptance check admitted a missing first-output measurement: $($output -join "`n")"
}
Write-Host 'PASS inconsistent worker rows, forged summary, and missing first output rejected.'
