[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path ([IO.Path]::GetTempPath()) ('atlas-ingress-' + [guid]::NewGuid().ToString('N'))),
    [string]$Case = '*'
)
# Host-only: the production listener, parser, HMAC and journal run unchanged.
# Only reconciliation/manager/control are inert fixtures: no API, pipe or VMM.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$integrationRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../integration/github'))
$serviceScript = Join-Path $integrationRoot 'atlasgithub.service.ps1'
$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path
Import-Module (Join-Path $integrationRoot 'atlasgithub.common.psm1') -Force
Import-Module (Join-Path $integrationRoot 'atlasgithub.jobs.psm1') -Force
Import-Module (Join-Path $integrationRoot 'atlasgithub.webhook.psm1') -Force
$results = [Collections.Generic.List[object]]::new()
$failures = 0
$secret = 'local-ingress-fixture-only'

function Assert-Ingress([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function New-IngressClient([int]$Port) {
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $connect = $client.ConnectAsync([Net.IPAddress]::Loopback, $Port)
        Assert-Ingress ($connect.Wait(1000)) 'loopback connect exceeded one second'
        $null = $connect.GetAwaiter().GetResult()
        $client.NoDelay = $true
        $client.GetStream().ReadTimeout = 14000
        $client.GetStream().WriteTimeout = 1000
        return $client
    } catch { $client.Dispose(); throw }
}
function Send-IngressText($Client, [string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $Client.GetStream().Write($bytes, 0, $bytes.Length)
}
function Receive-IngressStatus($Client) {
    $head = Read-AtlasHttpHead -Stream $Client.GetStream() -MaxBytes 4096 -TimeoutMilliseconds 14000
    Assert-Ingress ($head -match '^HTTP/1\.1 ([0-9]{3}) ') 'response was not HTTP/1.1'
    return [int]$Matches[1]
}
function New-IngressRequest([string]$Event = 'ping', [string]$Sha = ('a' * 40)) {
    $bodyText = if ($Event -eq 'ping') { '{}' } else {
        @{ action = 'requested'; installation = @{ id = 1 }; repository = @{ id = 2; full_name = 'o/r' };
            check_suite = @{ head_sha = $Sha } } | ConvertTo-Json -Depth 5 -Compress
    }
    $body = [Text.Encoding]::UTF8.GetBytes($bodyText)
    $signature = Get-AtlasHmacSignature -Body $body -Secret $secret
    $delivery = [guid]::NewGuid().ToString()
    $head = "POST /webhook HTTP/1.1`r`nHost: localhost`r`nContent-Length: $($body.Length)`r`n" +
        "X-GitHub-Event: $Event`r`nX-GitHub-Delivery: $delivery`r`nX-Hub-Signature-256: $signature`r`n`r`n"
    return [pscustomobject]@{ head = $head; body = $bodyText; delivery = $delivery }
}
function Invoke-IngressRequest($Fixture, $Request) {
    $client = New-IngressClient $Fixture.port
    try {
        Send-IngressText $client ($Request.head + $Request.body)
        return Receive-IngressStatus $client
    } finally { $client.Dispose() }
}
function Start-IngressFixture([string]$Name) {
    $root = Join-Path $OutputDirectory ($Name + '-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'config') -Force
    Get-ChildItem -LiteralPath $integrationRoot -Filter '*.psm1' | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $root
    }
    Copy-Item -LiteralPath (Join-Path $integrationRoot 'config/workloads.json') -Destination (Join-Path $root 'config')
    # Holds the job queue until the test explicitly allows one dequeue.
    # No job is executed; this isolates admission from guest/API timing.
    @'
function Invoke-AtlasJobReconciliation { param($Jobs,$Config,$JournalPath,$PipeSecret,$PolicyPath) return , @() }
function Start-AtlasJobManager {
    param($Queue,$Jobs,$Config,$JournalPath,$PipeSecret,$PolicyPath,$IntegrationRoot)
    $drained = $false
    while ($true) {
        if (-not $drained -and (Test-Path -LiteralPath (Join-Path $IntegrationRoot 'dequeue-once'))) {
            $item = $null
            if ($Queue.TryDequeue([ref]$item)) {
                $drained = $true
                [IO.File]::WriteAllText((Join-Path $IntegrationRoot 'dequeued'), 'one item removed without execution')
            }
        }
        Start-Sleep -Milliseconds 50
    }
}
function Start-AtlasControlPipe {
    param($PipeName,$Secret,$Jobs,$Shutdown,$JournalPath)
    while (-not $Shutdown.IsCancellationRequested) { Start-Sleep -Milliseconds 50 }
}
Export-ModuleMember -Function Invoke-AtlasJobReconciliation,Start-AtlasJobManager,Start-AtlasControlPipe
'@ | Add-Content -LiteralPath (Join-Path $root 'atlasgithub.service.psm1')
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $probe.Start()
    $port = ([Net.IPEndPoint]$probe.LocalEndpoint).Port
    $probe.Stop()
    $config = Get-Content -LiteralPath (Join-Path $integrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
    $config.webhook.listen_port = $port
    $config.webhook.max_head_bytes = 4096
    $config.webhook.max_body_bytes = 1024
    $config.webhook.secret_env = 'ATLAS_INGRESS_FIXTURE_WEBHOOK'
    $config.atlas.secret_env = 'ATLAS_INGRESS_FIXTURE_PIPE'
    $config.github.api_base_url = 'https://127.0.0.1:1' # Also fail local if an unexpected code path attempts HTTP.
    $config.jobs.max_queue = 1
    $journal = Join-Path $root 'jobs.jsonl'
    $config.jobs.journal_path = $journal
    $configPath = Join-Path $root 'service.json'
    $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $configPath
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh.exe'))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($arg in @('-NoProfile', '-File', $serviceScript, '-Config', $configPath, '-IntegrationRoot', $root)) {
        $start.ArgumentList.Add($arg)
    }
    $start.Environment['ATLAS_INGRESS_FIXTURE_WEBHOOK'] = $secret
    $start.Environment['ATLAS_INGRESS_FIXTURE_PIPE'] = $secret
    $process = [Diagnostics.Process]::Start($start)
    $fixture = [pscustomobject]@{ root = $root; port = $port; journal = $journal; process = $process;
        stdout = $process.StandardOutput.ReadToEndAsync(); stderr = $process.StandardError.ReadToEndAsync() }
    try {
        $ready = [Diagnostics.Stopwatch]::StartNew()
        while ($ready.ElapsedMilliseconds -lt 8000) {
            Assert-Ingress (-not $process.HasExited) 'listener exited during startup; see fixture stderr'
            try {
                Assert-Ingress ((Invoke-IngressRequest $fixture (New-IngressRequest)) -eq 202) 'startup ping was not accepted'
                return $fixture
            } catch { $lastReadinessError = $_; Start-Sleep -Milliseconds 100 }
        }
        throw "listener readiness exceeded eight seconds: $lastReadinessError"
    } catch { Stop-IngressFixture $fixture; throw }
}
function Stop-IngressFixture($Fixture) {
    try {
        if (-not $Fixture.process.HasExited) { $Fixture.process.Kill($true) }
        Assert-Ingress ($Fixture.process.WaitForExit(5000)) 'owned fixture did not exit after termination'
        $Fixture.stdout.GetAwaiter().GetResult() | Set-Content -LiteralPath (Join-Path $Fixture.root 'stdout.log')
        $Fixture.stderr.GetAwaiter().GetResult() | Set-Content -LiteralPath (Join-Path $Fixture.root 'stderr.log')
    } finally { $Fixture.process.Dispose() }
}
function Test-Ingress([string]$Name, [scriptblock]$Body) {
    if ($Name -notlike $Case) { return }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $measurement = & $Body
        $results.Add([pscustomobject]@{ name = $Name; passed = $true; elapsed_ms = $watch.ElapsedMilliseconds; measurement = $measurement })
        Write-Host "PASS $Name ($($watch.ElapsedMilliseconds) ms)"
    } catch {
        $script:failures++
        $results.Add([pscustomobject]@{ name = $Name; passed = $false; elapsed_ms = $watch.ElapsedMilliseconds; error = $_.ToString() })
        Write-Host "FAIL $Name`: $_"
    }
}

Test-Ingress 'header stall delays a queued signed ping but recovers' {
    $f = Start-IngressFixture 'header-stall'
    $slow = $null; $good = $null
    try {
        $slow = New-IngressClient $f.port
        Send-IngressText $slow 'POST /webhook HTTP/1.1'
        Start-Sleep -Milliseconds 250
        $good = New-IngressClient $f.port
        $request = New-IngressRequest
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Send-IngressText $good ($request.head + $request.body)
        Start-Sleep -Milliseconds 400
        Assert-Ingress (-not $good.GetStream().DataAvailable) 'signed ping bypassed the serial slow client'
        Assert-Ingress ((Receive-IngressStatus $slow) -eq 400) 'stalled header was not rejected'
        Assert-Ingress ((Receive-IngressStatus $good) -eq 202) 'queued ping did not recover'
        Assert-Ingress ($watch.ElapsedMilliseconds -ge 8000 -and $watch.ElapsedMilliseconds -lt 12000) 'header stall escaped its read bound'
        return @{ queued_ping_ms = $watch.ElapsedMilliseconds; journal_created = (Test-Path -LiteralPath $f.journal) }
    } finally { if ($slow) { $slow.Dispose() }; if ($good) { $good.Dispose() }; Stop-IngressFixture $f }
}

Test-Ingress 'one request shares the ten second header and body budget' {
    $f = Start-IngressFixture 'combined-budget'
    $slow = $null; $good = $null
    try {
        $slow = New-IngressClient $f.port
        $request = New-IngressRequest
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Send-IngressText $slow $request.head.Substring(0, $request.head.Length - 2)
        Start-Sleep -Milliseconds 6000
        Send-IngressText $slow "`r`n" # Complete the head, but leave the declared body unread.
        $good = New-IngressClient $f.port
        $ping = New-IngressRequest
        Send-IngressText $good ($ping.head + $ping.body)
        Assert-Ingress ((Receive-IngressStatus $slow) -eq 400) 'incomplete body was not rejected'
        $rejectionMs = $watch.ElapsedMilliseconds
        Assert-Ingress ((Receive-IngressStatus $good) -eq 202) 'ping after incomplete body did not recover'
        Assert-Ingress ($rejectionMs -ge 9000 -and $rejectionMs -lt 12000) "combined read budget was $rejectionMs ms"
        return @{ rejection_ms = $rejectionMs; recovery_ms = $watch.ElapsedMilliseconds }
    } finally { if ($slow) { $slow.Dispose() }; if ($good) { $good.Dispose() }; Stop-IngressFixture $f }
}

Test-Ingress 'full job queue rejects without journal or dedupe and permits redelivery' {
    $f = Start-IngressFixture 'queue-full'
    try {
        $first = New-IngressRequest 'check_suite' ('a' * 40)
        $second = New-IngressRequest 'check_suite' ('b' * 40)
        Assert-Ingress ((Invoke-IngressRequest $f $first) -eq 202) 'first job was not admitted'
        $before = (Get-FileHash -LiteralPath $f.journal -Algorithm SHA256).Hash
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-Ingress ((Invoke-IngressRequest $f $second) -eq 503) 'full queue did not return 503'
        Assert-Ingress ($watch.ElapsedMilliseconds -lt 2000) 'full queue rejection exceeded two seconds'
        Assert-Ingress ((Get-FileHash -LiteralPath $f.journal -Algorithm SHA256).Hash -eq $before) 'rejected request changed journal'
        Assert-Ingress ((Invoke-IngressRequest $f $first) -eq 202) 'accepted duplicate lost idempotent acknowledgement'
        Assert-Ingress ((Invoke-IngressRequest $f (New-IngressRequest)) -eq 202) 'full work queue rejected no-work ping'
        $rejectionMs = $watch.ElapsedMilliseconds
        $replayed = Read-AtlasJournal -JournalPath $f.journal
        Assert-Ingress ($replayed.Count -eq 1) 'capacity rejection created a second durable job'
        [IO.File]::WriteAllText((Join-Path $f.root 'dequeue-once'), 'release one slot')
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath (Join-Path $f.root 'dequeued')) -and $wait.ElapsedMilliseconds -lt 2000) {
            Start-Sleep -Milliseconds 50
        }
        Assert-Ingress (Test-Path -LiteralPath (Join-Path $f.root 'dequeued')) 'inert manager did not release the requested queue slot'
        Assert-Ingress ((Invoke-IngressRequest $f $second) -eq 202) 'capacity-rejected delivery could not be admitted after one dequeue'
        $replayed = Read-AtlasJournal -JournalPath $f.journal
        Assert-Ingress ($replayed.Count -eq 2) 'redelivery did not durably create its job'
        $secondJob = @($replayed.Values | Where-Object { $_.commit_sha -eq ('b' * 40) })
        Assert-Ingress ($secondJob.Count -eq 1 -and $second.delivery -in $secondJob[0].delivery_ids) 'redelivery identity was not retained'
        return @{ capacity_response_ms = $rejectionMs; durable_jobs_after_redelivery = $replayed.Count; rejected_delivery = $second.delivery }
    } finally { if ($f) { Stop-IngressFixture $f } }
}

Test-Ingress 'malformed and oversized requests cannot journal work' {
    $f = Start-IngressFixture 'input-limits'
    try {
        $requests = @(
            "POST /webhook HTTP/1.1`r`nContent-Length: 1025`r`n`r`n",
            "POST /webhook HTTP/1.1`r`nContent-Length: 2`r`nContent-Length: 2`r`n`r`n",
            "POST /webhook HTTP/1.1`r`nTransfer-Encoding: chunked`r`nContent-Length: 2`r`n`r`n",
            "POST /elsewhere HTTP/1.1`r`nContent-Length: 2`r`n`r`n",
            "POST /webhook HTTP/1.1`r`nContent-Length: 2`r`n`r`n{}",
            # Fill exactly the head ceiling without terminating it. Extra
            # unread bytes can make Windows reset TCP on close and hide 400.
            ("POST /webhook HTTP/1.1`r`nX-Padding: ".PadRight(4096, 'x'))
        )
        foreach ($text in $requests) {
            $client = New-IngressClient $f.port
            try {
                Send-IngressText $client $text
                Assert-Ingress ((Receive-IngressStatus $client) -eq 400) 'malformed or oversized request escaped HTTP rejection'
            } finally { $client.Dispose() }
        }
        Assert-Ingress (-not (Test-Path -LiteralPath $f.journal)) 'invalid requests created a journal'
        Assert-Ingress ((Invoke-IngressRequest $f (New-IngressRequest)) -eq 202) 'listener did not recover after invalid input'
        return @{ rejections = $requests.Count; journal_created = $false }
    } finally { Stop-IngressFixture $f }
}

Test-Ingress 'trickled bytes do not reset header or body deadlines' {
    $measurements = @{}
    foreach ($part in @('head', 'body')) {
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $client = $null; $server = $null; $shell = [PowerShell]::Create()
        try {
            $client = New-IngressClient ([Net.IPEndPoint]$listener.LocalEndpoint).Port
            $server = $listener.AcceptTcpClient()
            $null = $shell.AddScript({
                param($Module, $Stream, $Part)
                Import-Module $Module -Force
                $watch = [Diagnostics.Stopwatch]::StartNew()
                try {
                    if ($Part -eq 'head') {
                        $null = Read-AtlasHttpHead -Stream $Stream -MaxBytes 4096 -TimeoutMilliseconds 600
                    } else {
                        $null = Read-AtlasHttpBody -Stream $Stream -Headers @{ 'Content-Length' = '100' } -MaxBytes 1024 -TimeoutMilliseconds 600
                    }
                    return @{ rejected = $false; elapsed_ms = $watch.ElapsedMilliseconds }
                } catch {
                    $exception = $_.Exception
                    $timeout = $_.ToString() -match 'timed out'
                    while ($exception) {
                        if ($exception -is [Net.Sockets.SocketException] -and $exception.SocketErrorCode -eq [Net.Sockets.SocketError]::TimedOut) { $timeout = $true }
                        $exception = $exception.InnerException
                    }
                    return @{ rejected = $true; timeout = $timeout; elapsed_ms = $watch.ElapsedMilliseconds }
                }
            }).AddArgument((Join-Path $integrationRoot 'atlasgithub.webhook.psm1')).AddArgument($server.GetStream()).AddArgument($part)
            $handle = $shell.BeginInvoke()
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while (-not $handle.IsCompleted -and $watch.ElapsedMilliseconds -lt 2500) {
                Send-IngressText $client 'x'
                Start-Sleep -Milliseconds 80
            }
            Assert-Ingress ($handle.IsCompleted) "$part trickle escaped bounded test duration"
            $measured = @($shell.EndInvoke($handle))[0]
            Assert-Ingress ($measured.rejected -and $measured.timeout) "$part failed for something other than its intended timeout"
            Assert-Ingress ($measured.elapsed_ms -ge 500 -and $measured.elapsed_ms -lt 1200) "$part trickle reset the total read deadline"
            $measurements[$part] = $measured
        } finally {
            if ($client) { $client.Dispose() }; if ($server) { $server.Dispose() }
            $listener.Stop(); $shell.Dispose()
        }
    }
    return $measurements
}

$summary = [ordered]@{ utc = [DateTimeOffset]::UtcNow.ToString('o'); scope = 'loopback listener with inert manager/control/reconciliation; no WHP or external HTTP';
    service_sha256 = (Get-FileHash -LiteralPath $serviceScript -Algorithm SHA256).Hash; results = @($results); failed = $failures }
$summary | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'results.json')
Assert-Ingress ($results.Count -gt 0) 'no ingress test matched the requested case'
if ($failures -gt 0) { exit 1 }
Write-Host "All $($results.Count) bounded ingress tests passed. Evidence: $OutputDirectory"
