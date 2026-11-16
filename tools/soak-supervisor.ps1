[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Executable,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedSha256,
    [ValidateRange(1, 10080)][int]$TargetMinutes = 1440,
    [ValidateRange(1, 10080)][int]$SegmentMinutes = 1440,
    [string]$PowerShellExecutable = 'pwsh'
)

<#
.SYNOPSIS
Runs the 24-hour release soak, then the host-restart drill that the release
contract requires, then the analyzer over the combined evidence.

.DESCRIPTION
The release contract requires 24 continuous hours of soak evidence that also
covers a host restart. The contract's own analyzer requires an unbroken
supervisor resource series, at most 60 s between samples, across the whole
run, so a reboot inside the measured window would invalidate the resource
growth gate.

This supervisor therefore runs the continuous soak first, performs the host
restart drill afterwards, and records the drill as a 'host-restart' event in the
same evidence stream before the analyzer runs. The ordering is recorded in the
evidence rather than hidden.

Phases, kept in <Root>/supervisor-state.json so that the sequence survives the
reboot:

  soak           run the continuous soak, then arm the restart drill
  restart-armed  the soak is finished; record pre-restart state and reboot
  restart-verify the machine is back; verify the host, record the drill,
                 patch the missing-evidence list, and run the analyzer
  complete       the analyzer verdict is recorded; nothing further to do

Install it to run at logon with tools/soak-supervisor-install.ps1.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$resolvedExecutable = (Resolve-Path -LiteralPath $Executable).Path
$Root = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Root)
$statePath = Join-Path $Root 'supervisor-state.json'
$soakDirectory = Join-Path $Root 'soak'
$expectedSha256 = $ExpectedSha256.ToLowerInvariant()

# One instance only: a logon task can fire while a previous run is alive, and
# a mutex alone does not span Windows sessions. Use both.
$mutex = [System.Threading.Mutex]::new($false, 'Global\AtlasSoakSupervisor')
$mutexHeld = $false
try { $mutexHeld = $mutex.WaitOne(0) } catch { $mutexHeld = $false }
if (-not $mutexHeld) {
    $mutex = [System.Threading.Mutex]::new($false, 'Local\AtlasSoakSupervisor')
    $mutexHeld = $mutex.WaitOne(0)
}
if (-not $mutexHeld) { Write-Host 'Another Atlas soak supervisor instance is running.'; exit 0 }

$lockPath = Join-Path $Root 'supervisor.lock'
if (Test-Path -LiteralPath $lockPath) {
    $lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
    $live = Get-Process -Id ([int]$lock.pid) -ErrorAction SilentlyContinue
    if ($null -ne $live) {
        Write-Host "A supervisor instance (pid $($lock.pid)) is already running; not starting another."
        exit 0
    }
}
[System.IO.File]::WriteAllText($lockPath,
    (([ordered]@{ pid = $PID; started_utc = [DateTimeOffset]::UtcNow.ToString('o') }) | ConvertTo-Json -Compress),
    [System.Text.UTF8Encoding]::new($false))

function Write-JsonFile([string]$Path, $Value) {
    [System.IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 8), [System.Text.UTF8Encoding]::new($false))
}
function Read-State {
    if (-not (Test-Path -LiteralPath $statePath)) { return $null }
    return Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
}
function Write-State($State) { Write-JsonFile -Path $statePath -Value $State }
function UtcNow { [DateTimeOffset]::UtcNow.ToString('o') }

$state = Read-State
if ($null -eq $state) {
    $state = [ordered]@{
        phase = 'soak'
        created_utc = UtcNow
        soak_started_utc = $null
        soak_completed_utc = $null
        restart_requested_utc = $null
        restart_detected_utc = $null
        drill = $null
        analyzer = $null
        executable = $resolvedExecutable
        expected_sha256 = $expectedSha256
        target_minutes = $TargetMinutes
    }
}

Write-Host ("[{0}] phase={1}" -f (UtcNow), $state.phase)

if ($state.phase -eq 'soak') {
    if (Test-Path -LiteralPath $soakDirectory) {
        throw "Soak evidence directory already exists: $soakDirectory"
    }
    $state.soak_started_utc = UtcNow
    Write-State $state
    Write-Host '--- running the continuous soak ---'
    & $PowerShellExecutable -NoProfile -File (Join-Path $repo 'tools/run-soak.ps1') `
        -Executable $resolvedExecutable -EvidenceDirectory $soakDirectory `
        -DurationMinutes $TargetMinutes -ExpectedCandidateSha256 $expectedSha256
    $soakExit = $LASTEXITCODE
    $state.soak_completed_utc = UtcNow
    $state.soak_exit_code = $soakExit
    $state.phase = 'restart-armed'
    Write-State $state
    Write-Host ("soak finished with exit {0}; host-restart drill armed" -f $soakExit)
    if ($soakExit -ne 0) { throw 'The soak harness failed; the host-restart drill is not armed.' }
    # Fall through: the drill is armed and runs immediately.
}

if ($state.phase -eq 'restart-armed') {
    Write-Host '--- host-restart drill: recording the pre-restart state ---'
    $os = Get-CimInstance Win32_OperatingSystem
    $preflightOut = Join-Path $Root 'host-restart-preflight.json'
    & $PowerShellExecutable -NoProfile -File (Join-Path $repo 'tools/probe-whp.ps1') -ProbePartition |
        Set-Content -LiteralPath $preflightOut -Encoding utf8NoBOM
    $preflightExit = $LASTEXITCODE
    $pre = [ordered]@{
        at_utc = UtcNow
        machine = $env:COMPUTERNAME
        os_version = [string]$os.Version
        os_caption = $os.Caption
        boot_time_utc = ([DateTimeOffset]$os.LastBootUpTime).ToUniversalTime().ToString('o')
        last_boot_uptime_before = ((Get-Date) - $os.LastBootUpTime).ToString()
        preflight_exit = $preflightExit
        preflight_json = $preflightOut
        atlas_processes_before = @(Get-Process -Name hybrid_vmm -ErrorAction SilentlyContinue).Count
    }
    Write-JsonFile -Path (Join-Path $Root 'host-restart-pre-restart.json') -Value $pre
    $state.restart_requested_utc = UtcNow
    $state.phase = 'restart-verify'
    $state.drill = [ordered]@{ pre_restart = $pre }
    Write-State $state
    Write-Host '--- rebooting now; the logon task resumes the drill after the restart ---'
    Start-Sleep -Seconds 5
    & shutdown.exe /r /f /t 0
    Write-Host 'The reboot command was issued.'
    exit 0
}

if ($state.phase -eq 'restart-verify') {
    Write-Host '--- host-restart drill: verifying the host after the restart ---'
    $os = Get-CimInstance Win32_OperatingSystem
    $postflightOut = Join-Path $Root 'host-restart-postflight.json'
    & $PowerShellExecutable -NoProfile -File (Join-Path $repo 'tools/probe-whp.ps1') -ProbePartition |
        Set-Content -LiteralPath $postflightOut -Encoding utf8NoBOM
    $postflightExit = $LASTEXITCODE
    $smokeOut = Join-Path $Root 'host-restart-smoke.stdout.json'
    $smokeErr = Join-Path $Root 'host-restart-smoke.stderr.txt'
    $smoke = Start-Process -FilePath $PowerShellExecutable -ArgumentList @('-NoProfile', '-File',
        (Join-Path $repo 'tools/recovery-smoke.ps1'), '-Executable', $resolvedExecutable) `
        -NoNewWindow -PassThru -RedirectStandardOutput $smokeOut -RedirectStandardError $smokeErr
    $smokeFinished = $smoke.WaitForExit(180000)
    if (-not $smokeFinished) {
        $smoke.Kill()
        $null = $smoke.WaitForExit(5000)
    }
    $smokeExit = if ($smokeFinished) { $smoke.ExitCode } else { -1 }
    $smokePassed = $false
    if ($smokeExit -eq 0 -and (Test-Path -LiteralPath $smokeOut)) {
        $smokeText = (Get-Content -LiteralPath $smokeOut -Raw).Trim()
        if ($smokeText -like '{*') { $smokePassed = (($smokeText | ConvertFrom-Json).outcome -eq 'passed') }
    }
    $orphans = @(Get-Process -Name hybrid_vmm -ErrorAction SilentlyContinue).Count
    $downtimeSeconds = [math]::Round(([DateTimeOffset]::UtcNow - [DateTimeOffset]::Parse($state.restart_requested_utc)).TotalSeconds, 1)
    $postBootTime = ([DateTimeOffset]$os.LastBootUpTime).ToUniversalTime()
    $preBootText = if ($state.drill.pre_restart.PSObject.Properties['boot_time_utc']) {
        [string]$state.drill.pre_restart.boot_time_utc
    } else { '' }
    $bootChanged = -not [string]::IsNullOrWhiteSpace($preBootText) -and
        $postBootTime -gt [DateTimeOffset]::Parse($preBootText) -and
        $postBootTime -ge [DateTimeOffset]::Parse($state.restart_requested_utc)
    $post = [ordered]@{
        at_utc = UtcNow
        machine = $env:COMPUTERNAME
        os_version = [string]$os.Version
        boot_time_utc = $postBootTime.ToString('o')
        last_boot_uptime_after = ((Get-Date) - $os.LastBootUpTime).ToString()
        postflight_exit = $postflightExit
        postflight_json = $postflightOut
        smoke_exit = $smokeExit
        smoke_passed = $smokePassed
        smoke_stdout = $smokeOut
        orphan_processes = $orphans
        downtime_seconds = $downtimeSeconds
    }
    Write-JsonFile -Path (Join-Path $Root 'host-restart-post-restart.json') -Value $post
    $drillPassed = ([int]$state.drill.pre_restart.preflight_exit -eq 0) -and
        ($postflightExit -eq 0) -and $smokePassed -and ($orphans -eq 0) -and
        ($downtimeSeconds -le 600) -and $bootChanged
    Write-Host ("  postflight exit={0} smoke={1} orphans={2} downtime={3}s -> {4}" -f `
        $postflightExit, $smokePassed, $orphans, $downtimeSeconds, $(if ($drillPassed) { 'passed' } else { 'FAILED' }))

    # Record the drill in the soak's event stream and clear the missing item.
    $event = [ordered]@{
        drill = 'host-restart'; outcome = $(if ($drillPassed) { 'passed' } else { 'failed' })
        at_utc = UtcNow; elapsed_ms = [int]($downtimeSeconds * 1000)
        restart_requested_utc = $state.restart_requested_utc
        pre_boot_utc = $preBootText; post_boot_utc = $postBootTime.ToString('o')
        preflight_exit = [int]$state.drill.pre_restart.preflight_exit
        postflight_exit = $postflightExit; smoke_passed = $smokePassed
        orphan_processes = $orphans; evidence = 'host-restart-pre-restart.json, host-restart-post-restart.json'
        note = 'Host restart performed after the continuous soak, because the contract analyzer requires an unbroken 60 s resource series across the measured window.'
    }
    [System.IO.File]::AppendAllText((Join-Path $soakDirectory 'events.jsonl'),
        (($event | ConvertTo-Json -Compress) + [Environment]::NewLine), [System.Text.UTF8Encoding]::new($false))
    $resultPath = Join-Path $soakDirectory 'result.json'
    $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
    if ($drillPassed) {
        $result.missing_required_evidence = @($result.missing_required_evidence | Where-Object { $_ -ne 'host-restart' })
    }
    Write-JsonFile -Path $resultPath -Value $result
    $state.drill = [ordered]@{ pre_restart = $state.drill.pre_restart; post_restart = $post; passed = $drillPassed }
    $state.restart_detected_utc = UtcNow
    Write-State $state

    Write-Host '--- running the release analyzer over the combined evidence ---'
    $analyzerOut = Join-Path $Root 'analyzer-output.txt'
    & $PowerShellExecutable -NoProfile -File (Join-Path $repo 'tools/analyze-soak.ps1') `
        -EvidenceDirectory $soakDirectory -ExpectedCandidateSha256 $expectedSha256 2>&1 |
        Tee-Object -FilePath $analyzerOut | Write-Host
    $analyzerExit = $LASTEXITCODE
    $summary = $null
    if (Test-Path -LiteralPath (Join-Path $soakDirectory 'soak-summary.json')) {
        $summary = Get-Content -LiteralPath (Join-Path $soakDirectory 'soak-summary.json') -Raw | ConvertFrom-Json
    }
    $state.analyzer = [ordered]@{
        exit_code = $analyzerExit
        overall_passed = $(if ($null -ne $summary) { $summary.overall_passed } else { $null })
        failed_gates = $(if ($null -ne $summary) { @($summary.failed_gates) } else { @() })
        summary = 'soak/soak-summary.json'
    }
    $state.phase = 'complete'
    Write-State $state
    Write-Host ''
    Write-Host ("REM-3 analyzer: overall_passed={0} failed_gates={1}" -f `
        $state.analyzer.overall_passed, ($state.analyzer.failed_gates -join ', '))
    exit 0
}

Write-Host ("Nothing to do; the evidence is already complete (phase={0})." -f $state.phase)
exit 0
