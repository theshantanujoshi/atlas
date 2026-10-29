[CmdletBinding()]
param([Parameter(Mandatory)][string]$Recorder,
      [Parameter(Mandatory)][string]$Executable,
      [Parameter(Mandatory)][string]$PowerShellExecutable,
      [Parameter(Mandatory)][string]$FixtureDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$caseRoot = Join-Path $FixtureDirectory ([guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $caseRoot -Force

function Invoke-Recorder([string]$OutputPath, [string[]]$InputLines) {
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $PowerShellExecutable
    foreach ($argument in @('-NoProfile', '-File', $Recorder, '-Executable', $Executable,
                             '-OutputPath', $OutputPath)) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw 'Tabletop recorder could not start.' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        foreach ($line in $InputLines) { $process.StandardInput.WriteLine($line) }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(10000)) {
            $process.Kill()
            $null = $process.WaitForExit(5000)
            throw 'Tabletop recorder did not finish after input ended.'
        }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        return @{ exit = $process.ExitCode; output = $stdout.Result; error = $stderr.Result }
    } finally { $process.Dispose() }
}

$partialPath = Join-Path $caseRoot 'partial.json'
$partial = Invoke-Recorder $partialPath @('Example Operator', 'Has not read implementation',
    'Example Observer', 'Direct operator entry', '', 'card-one diagnosis', 'card-one action')
if ($partial.exit -eq 0 -or -not (Test-Path -LiteralPath $partialPath -PathType Leaf)) {
    throw "Interrupted tabletop was accepted or lost its record: $($partial.output) $($partial.error)"
}
$record = Get-Content -LiteralPath $partialPath -Raw | ConvertFrom-Json
if ($record.status -ne 'incomplete' -or $record.session_method -ne 'Direct operator entry' -or
    @($record.cards).Count -ne 1 -or
    $record.cards[0].diagnosis -ne 'card-one diagnosis' -or
    $record.cards[0].action -ne 'card-one action' -or
    $null -ne $record.cards[0].verification -or
    $null -ne $record.cards[0].answered_at_utc -or
    $null -ne $record.completed_at_utc) {
    throw 'Interrupted tabletop did not retain its exact partial card.'
}
$partialHash = (Get-FileHash -LiteralPath $partialPath -Algorithm SHA256).Hash
$overwrite = Invoke-Recorder $partialPath @('Another Operator')
if ($overwrite.exit -eq 0 -or (Get-FileHash -LiteralPath $partialPath -Algorithm SHA256).Hash -ne $partialHash) {
    throw 'Recorder overwrote an existing tabletop record.'
}

$misentryPath = Join-Path $caseRoot 'misentered-reveal.json'
$misentry = Invoke-Recorder $misentryPath @('Example Operator', 'Has not read implementation',
    'Example Observer', 'Direct operator entry', 'diagnosis typed at reveal prompt')
$misentryRecord = Get-Content -LiteralPath $misentryPath -Raw | ConvertFrom-Json
if ($misentry.exit -eq 0 -or $misentryRecord.status -ne 'incomplete' -or
    @($misentryRecord.cards).Count -ne 0 -or $misentry.error -notmatch 'reveal prompt') {
    throw 'Nonempty reveal input was silently discarded.'
}

$completePath = Join-Path $caseRoot 'complete.json'
$answers = @('Example Operator', 'Has not read implementation', 'Example Observer',
             'Direct operator entry')
foreach ($index in 1..6) {
    $answers += @('', "diagnosis-$index", $(if ($index -eq 3) { '' } else { "action-$index" }),
                  "verification-$index")
}
$complete = Invoke-Recorder $completePath $answers
if ($complete.exit -ne 0) { throw "Complete tabletop failed: $($complete.output) $($complete.error)" }
$record = Get-Content -LiteralPath $completePath -Raw | ConvertFrom-Json
if ($record.status -ne 'awaiting_review' -or $record.session_method -ne 'Direct operator entry' -or
    @($record.cards).Count -ne 6 -or
    $null -eq $record.completed_at_utc) { throw 'Complete tabletop was not saved for review.' }
foreach ($index in 1..6) {
    $card = $record.cards[$index - 1]
    $expectedAction = if ($index -eq 3) { '' } else { "action-$index" }
    if ($card.id -ne $index -or $card.diagnosis -ne "diagnosis-$index" -or
        $card.action -cne $expectedAction -or $card.verification -ne "verification-$index" -or
        $null -eq $card.detected_at_utc -or $null -eq $card.answered_at_utc -or
        $card.elapsed_ms -lt 0) { throw "Card $index answers or timestamps shifted." }
}
Write-Host 'PASS partial input preserved, existing record protected, and six cards aligned.'
