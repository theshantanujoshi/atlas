<#
.SYNOPSIS
Integration tests for the Atlas GitHub integration.

.DESCRIPTION
These tests run the real components: a real webhook is delivered over TCP
with a real HMAC signature, the real service creates the job, the real named
pipe carries the request, and the real Atlas supervisor runs a real WHP guest.
Only the GitHub API is a local mock, so that the check-run lifecycle, the
retry policy and the outage path can be observed without a GitHub
installation.

Nothing here uses a GitHub credential. The App key is a throwaway pair
generated for the test.
#>
[CmdletBinding()]
param(
    # The Atlas supervisor the adapter runs. The default is the Release
    # build in the repository; the test registration passes the built target
    # so that the test runs against the executable that was just built.
    [string]$SupervisorPath,
    [string]$OnlyCase = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$IntegrationRoot = Join-Path $RepositoryRoot 'integration/github'
if ([string]::IsNullOrWhiteSpace($SupervisorPath)) {
    $SupervisorPath = Join-Path $RepositoryRoot 'build/Release/hybrid_vmm.exe'
}
Import-Module (Join-Path $PSScriptRoot 'atlasgithub.mockapi.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force

$script:Passed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
    if (-not [string]::IsNullOrWhiteSpace($OnlyCase) -and $Name -ne $OnlyCase) { return }
    try {
        & $Body
        $script:Passed++
        Write-Host "PASS $Name"
    } catch {
        Write-Host "FAIL $Name : $($_.Exception.Message)"
        throw
    }
}
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Get-FreePort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

$WorkRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-github-pipeline-$([guid]::NewGuid().ToString('N'))")
New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null

# A throwaway App key. It authorises nothing.
$KeyPath = Join-Path $WorkRoot 'app-test-key.pem'
$rsa = [System.Security.Cryptography.RSA]::Create(2048)
[System.IO.File]::WriteAllText($KeyPath, $rsa.ExportRSAPrivateKeyPem())
$rsa.Dispose()

$WebhookSecret = 'pipeline-test-webhook-secret'
$PipeSecret = 'pipeline-test-pipe-secret'
$env:ATLAS_PIPELINE_APP_ID = '123456'
$env:ATLAS_PIPELINE_KEY = $KeyPath
$env:ATLAS_PIPELINE_WEBHOOK_SECRET = $WebhookSecret
$env:ATLAS_PIPELINE_PIPE_SECRET = $PipeSecret

# The cancellation case needs a workload that is still running when the stop
# arrives. The approved memory payload halts in microseconds, so the stop
# would race the guest and report a successful completion instead. The
# approved benchmark payload runs for about 110 ms, which is long enough to
# interrupt deterministically. Only the payload changes; the workload
# identifier and policy version stay those of the production policy.
Add-Type -TypeDefinition @'
public static class AtlasPipelineBenchmark {
    public static uint Expected(uint seed) {
        uint value = seed;
        for (int index = 0; index < 100000000; index++) {
            value = value * 1664525u + 1013904223u;
        }
        return value;
    }
}
'@
$testPolicy = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/workloads.json') -Raw | ConvertFrom-Json
$testPolicy.description = 'Pipeline test policy: the benchmark payload keeps the guest running long enough to observe cancellation.'
$testWorkload = @($testPolicy.workloads | Where-Object { $_.id -eq 'atlas-ci-v1' })[0]
$testWorkload.description = 'The bounded virtualization check using the benchmark payload for the pipeline cancellation test.'
$testWorkload.payload = 'benchmark'
$testWorkload.deadline_ms = 60000
$testWorkload.job_timeout_ms = 90000
$testWorkload.expect.rax = [int][AtlasPipelineBenchmark]::Expected(0)
$testPolicyPath = Join-Path $WorkRoot 'workloads.json'
$testPolicy | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $testPolicyPath -Encoding utf8NoBOM

$mock = $null
$adapter = $null
$service = $null

function New-WebhookPayload([string]$Sha) {
    return @{
        action = 'requested'
        installation = @{ id = 987654 }
        repository = @{ id = 555111; full_name = 'atlas-example/atlas-example'; name = 'atlas-example' }
        check_suite = @{ head_sha = $Sha }
    } | ConvertTo-Json -Depth 8 -Compress
}

function Send-Webhook([int]$Port, [string]$Body, [string]$Secret, [string]$Event = 'check_suite', [string]$Delivery = '') {
    # Every delivery gets its own identifier unless the caller names one.
    # The service accepts a delivery at most once, so a test that reuses an
    # identifier is testing the deduplication rather than a new job.
    if ([string]::IsNullOrWhiteSpace($Delivery)) { $Delivery = ([guid]::NewGuid().ToString()) }
    $signature = Get-AtlasHmacSignature -Body ([System.Text.Encoding]::UTF8.GetBytes($Body)) -Secret $Secret
    $head = "POST /webhook HTTP/1.1`r`n" +
        "Host: 127.0.0.1:$Port`r`n" +
        "Content-Type: application/json`r`n" +
        "Content-Length: $($Body.Length)`r`n" +
        "X-GitHub-Event: $Event`r`n" +
        "X-GitHub-Delivery: $Delivery`r`n" +
        "X-Hub-Signature-256: $signature`r`n`r`n"
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $Port)
        $stream = $client.GetStream()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($head + $Body)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
        $response = $reader.ReadLine()
        return $response
    } finally { $client.Dispose() }
}

function Send-OversizedWebhookHead([int]$Port) {
    # The body limit must be enforced from Content-Length before any body read.
    # Send headers only, so a mistaken body read cannot silently pass this test.
    $head = "POST /webhook HTTP/1.1`r`n" +
        "Host: 127.0.0.1:$Port`r`n" +
        "Content-Type: application/json`r`n" +
        "Content-Length: 1048577`r`n" +
        "X-GitHub-Event: check_suite`r`n" +
        "X-GitHub-Delivery: $([guid]::NewGuid().ToString())`r`n" +
        "X-Hub-Signature-256: sha256=$('0' * 64)`r`n`r`n"
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $client.Connect('127.0.0.1', $Port)
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::UTF8)
        return $reader.ReadLine()
    } finally { $client.Dispose() }
}

function Wait-For([scriptblock]$Condition, [int]$TimeoutSeconds = 60, [string]$Message = 'condition') {
    # The condition's own value is returned, so that a caller can wait for a
    # value and not only for the fact that it appeared.
    $watch = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $watch) {
        $value = & $Condition
        if ($value) { return $value }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $Message."
}

function Get-MockRequestList([object]$State, [string]$Method = '', [string]$PathLike = '') {
    # Get-AtlasMockRequest deliberately returns its matches as one array object
    # so an empty result is still an array. Enumerating it here lets the
    # pipeline tests filter the matches without nesting the array.
    $matched = Get-AtlasMockRequest -State $State -Method $Method -PathLike $PathLike
    foreach ($request in $matched) { $request }
}

function Test-PipePresent([string]$PipeName) {
    <#
    .SYNOPSIS
    Reports whether a named pipe exists, without connecting to it.
    .DESCRIPTION
    Test-Path on \\.\pipe\<name> opens a connection to the pipe, which both
    consumes one of the adapter's connection slots and leaves the adapter
    blocked on a read that never completes. Enumerating the pipe namespace
    observes the pipe without touching it.
    #>
    $found = @(Get-ChildItem '\\.\pipe\' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq $PipeName })
    return ($found.Count -gt 0)
}

function Send-ControlRequest([string]$PipeName, [string]$Secret, [hashtable]$Request) {
    # The control pipe is a local named pipe. The request carries the
    # per-instance secret and never a GitHub credential.
    $payload = @{ secret = $Secret; request = $Request } | ConvertTo-Json -Compress -Depth 6
    $client = [System.IO.Pipes.NamedPipeClientStream]::new('.', $PipeName, [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $client.Connect(10000)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
        $client.Write($bytes, 0, $bytes.Length)
        $client.Flush()
        $reader = [System.IO.StreamReader]::new($client, [System.Text.Encoding]::UTF8)
        $line = $reader.ReadLine()
        if ([string]::IsNullOrWhiteSpace($line)) { throw 'The control pipe returned an empty reply.' }
        return $line | ConvertFrom-Json
    } finally { $client.Dispose() }
}

function Get-JournalEntry([string]$JournalPath, [string]$Sha, [string]$To) {
    if (-not (Test-Path -LiteralPath $JournalPath)) { return $null }
    $found = @(Get-Content -LiteralPath $JournalPath | ForEach-Object { $_ | ConvertFrom-Json } |
        Where-Object { $_.job.commit_sha -eq $Sha -and $_.to -eq $To })
    if ($found.Count -eq 0) { return $null }
    return $found[-1]
}

try {
    $mockPort = Get-FreePort
    $servicePort = Get-FreePort
    $pipeName = "atlas-github-pipeline-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $controlPipeName = "$pipeName-control"
    $mock = Start-AtlasMockGitHubApi -Port $mockPort
    Write-Host "  mock GitHub API on 127.0.0.1:$mockPort"

    $config = [ordered]@{
        instance_id = 'pipeline-test'
        webhook = [ordered]@{
            listen_address = '127.0.0.1'; listen_port = $servicePort
            max_head_bytes = 65536; max_body_bytes = 1048576
            secret_env = 'ATLAS_PIPELINE_WEBHOOK_SECRET'
        }
        github = [ordered]@{
            api_base_url = $mock.base_url; api_version = '2022-11-28'
            app_id_env = 'ATLAS_PIPELINE_APP_ID'; private_key_path_env = 'ATLAS_PIPELINE_KEY'
            check_name = 'Atlas Virtualization Check'; user_agent = 'Atlas/0.1 (test)'
        }
        atlas = [ordered]@{
            pipe_name = $pipeName; secret_env = 'ATLAS_PIPELINE_PIPE_SECRET'
            control_pipe_name = $controlPipeName
            supervisor_path = $SupervisorPath
            vm_name_prefix = 'gh'
        }
        policy = [ordered]@{ path = $testPolicyPath }
        jobs = [ordered]@{
            journal_path = (Join-Path $WorkRoot 'jobs.jsonl')
            max_concurrent = 2; max_queue = 8
            installation_cache_seconds = 0
            max_report_attempts = 3
        }
        logging = [ordered]@{ level = 'info' }
    }
    $configPath = Join-Path $WorkRoot 'service.json'
    $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $configPath -Encoding utf8NoBOM

    Write-Host '  starting the Atlas adapter'
    $adapterOut = Join-Path $WorkRoot 'adapter.out.txt'
    $adapterErr = Join-Path $WorkRoot 'adapter.err.txt'
    $adapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
        -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
            '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
        -RedirectStandardOutput $adapterOut -RedirectStandardError $adapterErr
    Assert-True (Wait-For { Test-PipePresent $pipeName } 30 'the adapter pipe to appear') 'the adapter pipe did not appear'

    Write-Host '  starting the service'
    # A journal that already holds a job left running by a previous service
    # is written before the service starts, so that the reconciliation path
    # is exercised on a real startup.
    $orphanJob = [ordered]@{
        job_id = ('a' * 32)
        installation_id = '987654'
        repository_id = '555111'
        repository_full_name = 'atlas-example/atlas-example'
        pull_request_number = $null
        event_type = 'check_suite'
        commit_sha = ('b' * 40)
        workload_id = 'atlas-ci-v1'
        policy_version = 'v1'
        created_at = [DateTimeOffset]::UtcNow.ToString('o')
        queued_at = [DateTimeOffset]::UtcNow.ToString('o')
        started_at = [DateTimeOffset]::UtcNow.ToString('o')
        finished_at = $null
        state = 'RUNNING'
        result = $null
        failure_stage = $null
        github_check_run_id = '9002'
        retry_count = 0
        diagnostic_reference = $null
        delivery_ids = @('cccccccc-dddd-eeee-ffff-000000000000')
    }
    $orphanEntry = [ordered]@{
        at = [DateTimeOffset]::UtcNow.ToString('o')
        job_id = $orphanJob.job_id
        from = 'RUNNING'
        to = 'RUNNING'
        note = 'left behind by a previous service'
        job = $orphanJob
    }
    $orphanJournal = Join-Path $WorkRoot 'jobs.jsonl'
    ($orphanEntry | ConvertTo-Json -Compress -Depth 8) | Set-Content -LiteralPath $orphanJournal -Encoding utf8NoBOM
    $uncertainJob = ($orphanJob | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
    $uncertainJob.job_id = ('9' * 32)
    $uncertainJob.commit_sha = ('9' * 40)
    $uncertainJob.state = 'CHECK_CREATING'
    $uncertainJob.started_at = $null
    $uncertainJob.github_check_run_id = $null
    $uncertainJob.delivery_ids = @('99999999-9999-9999-9999-999999999999')
    $uncertainEntry = [ordered]@{
        at = [DateTimeOffset]::UtcNow.ToString('o')
        job_id = $uncertainJob.job_id
        from = 'CHECK_CREATING'
        to = 'CHECK_CREATING'
        note = 'remote create outcome unknown after a previous crash'
        job = $uncertainJob
    }
    ($uncertainEntry | ConvertTo-Json -Compress -Depth 8) | Add-Content -LiteralPath $orphanJournal -Encoding utf8NoBOM
    # The orphaned job already owns a Check Run in the mock, as a previous
    # service would have created before it stopped. Reconciliation must report
    # the recovered infrastructure failure to that same run rather than create
    # a second one.
    $mock.check_runs.Add([pscustomobject]@{
        id = 9002; head_sha = ('b' * 40); name = 'Atlas Virtualization Check'
        external_id = ('a' * 32); status = 'queued'; app = @{ id = 123456 }
    })

    $serviceOut = Join-Path $WorkRoot 'service.out.txt'
    $serviceErr = Join-Path $WorkRoot 'service.err.txt'
    $service = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
        -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.service.ps1')),
            '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
        -RedirectStandardOutput $serviceOut -RedirectStandardError $serviceErr
    Assert-True (Wait-For {
        try {
            $probe = [System.Net.Sockets.TcpClient]::new()
            $probe.Connect('127.0.0.1', $servicePort)
            $probe.Dispose()
            $true
        } catch [System.Net.Sockets.SocketException] {
            if ($_.Exception.GetBaseException().SocketErrorCode -ne [System.Net.Sockets.SocketError]::ConnectionRefused) { throw }
            $false
        }
    } 30 'the service to accept connections') 'the service did not start listening'
    Assert-True (Wait-For { Test-PipePresent $controlPipeName } 30 'the control pipe to appear') 'the control pipe did not appear'

    Test-Case 'a second service cannot recover the active journal' {
        $secondConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $secondConfig.instance_id = 'pipeline-second-service'
        $secondConfig.webhook.listen_port = Get-FreePort
        $secondConfig.atlas.control_pipe_name = "$controlPipeName-second"
        $secondConfigPath = Join-Path $WorkRoot 'service-second.json'
        $secondConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $secondConfigPath -Encoding utf8NoBOM
        $secondOut = Join-Path $WorkRoot 'service-second.out.txt'
        $secondErr = Join-Path $WorkRoot 'service-second.err.txt'
        $second = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $secondConfigPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
            -RedirectStandardOutput $secondOut -RedirectStandardError $secondErr
        try {
            Assert-True ($second.WaitForExit(10000)) 'the second service did not refuse the journal promptly'
            Assert-True ($second.ExitCode -ne 0) 'the second service accepted an active journal'
            Assert-True ((Get-Content -LiteralPath $secondErr -Raw) -match 'Another Atlas GitHub service owns this job journal') `
                'the second service failed for a reason other than journal ownership'
            Assert-True (-not $service.HasExited) 'the journal owner exited while a second service started'
        } finally {
            if (-not $second.HasExited) { $second.Kill() }
            $second.Dispose()
        }
    }

    Test-Case 'a pipe startup failure stops the adapter supervisor' {
        $baseline = @(Get-CimInstance Win32_Process -Filter "Name='hybrid_vmm.exe'" |
            Where-Object { $_.CommandLine -notmatch '--worker' } |
            ForEach-Object { [int]$_.ProcessId })
        $badConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $blockedPipe = "atlas-pipeline-blocked-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $badConfig.atlas.pipe_name = $blockedPipe
        $badConfigPath = Join-Path $WorkRoot 'adapter-bad-pipe.json'
        $badConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $badConfigPath -Encoding utf8NoBOM
        $badOut = Join-Path $WorkRoot 'adapter-bad-pipe.out.txt'
        $badErr = Join-Path $WorkRoot 'adapter-bad-pipe.err.txt'
        $badFailure = Join-Path $WorkRoot 'adapter-bad-pipe.failure.json'
        $badDriver = Join-Path $WorkRoot 'capture-adapter-failure.ps1'
        @'
param([string]$AdapterPath, [string]$Config, [string]$IntegrationRoot, [string]$FailurePath)
$ErrorActionPreference = 'Stop'
try {
    & $AdapterPath -Config $Config -IntegrationRoot $IntegrationRoot
    exit 0
} catch {
    $cause = $_.Exception.GetBaseException()
    @{ type = $cause.GetType().FullName; hresult = $cause.HResult } |
        ConvertTo-Json -Compress | Set-Content -LiteralPath $FailurePath -Encoding utf8NoBOM
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
'@ | Set-Content -LiteralPath $badDriver -Encoding utf8NoBOM
        # Hold every instance of the name so that the adapter's pipe creation
        # fails after it has already started its supervisor. This exercises the
        # cleanup path, not merely configuration validation.
        $blockers = @()
        $badAdapter = $null
        try {
            for ($i = 0; $i -lt 4; $i++) {
                $blockers += Start-AtlasPipeServer -PipeName $blockedPipe
            }
            $badAdapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
                -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f $badDriver),
                    '-AdapterPath', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
                    '-Config', ('"{0}"' -f $badConfigPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot),
                    '-FailurePath', ('"{0}"' -f $badFailure)) `
                -RedirectStandardOutput $badOut -RedirectStandardError $badErr
            Assert-True ($badAdapter.WaitForExit(15000)) 'the adapter with an unavailable pipe did not exit'
            Assert-True ($badAdapter.ExitCode -ne 0) 'the adapter accepted an unavailable pipe'
            $failure = Get-Content -LiteralPath $badFailure -Raw | ConvertFrom-Json
            # ERROR_PIPE_BUSY (231): use the native code, never localized display text.
            Assert-True ($failure.type -ceq 'System.IO.IOException' -and $failure.hresult -eq -2147024665) `
                "the adapter failed outside the exhausted-pipe branch: $($failure | ConvertTo-Json -Compress)"
            $after = @(Get-CimInstance Win32_Process -Filter "Name='hybrid_vmm.exe'" |
                Where-Object { $_.CommandLine -notmatch '--worker' } |
                ForEach-Object { [int]$_.ProcessId })
            $extra = @($after | Where-Object { $baseline -notcontains $_ })
            Assert-True ($extra.Count -eq 0) 'the failed adapter left an extra Atlas supervisor running'
        } finally {
            if ($null -ne $badAdapter -and -not $badAdapter.HasExited) { $badAdapter.Kill() }
            if ($null -ne $badAdapter) { $badAdapter.Dispose() }
            foreach ($blocker in $blockers) { $blocker.Dispose() }
        }
    }

    # ------------------------------------------------------------- happy path
    Test-Case 'a signed webhook produces a completed check run' {
        $sha = '1111111111111111111111111111111111111111'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') "the webhook was answered with '$response'"

        Assert-True (Wait-For {
            @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count -ge 1
        } 60 'the check run to be created') 'no check run was created'

        $completed = Wait-For {
            # The variable is not called $matches: that name is the automatic
            # variable that -match writes to, and using it here would replace
            # the request list with the last match.
            $allReports = Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
            $recorded = @($allReports | Where-Object {
                $_.body -match $sha -and $_.body -match '"status":"completed"'
            })
            if ($recorded.Count -ge 1) { $recorded[-1] } else { $null }
        } 90 'the check run to complete'
        Assert-True ($completed.body -match '"conclusion":"success"') "the conclusion was not success: $($completed.body)"
        Assert-True ($completed.body -match 'Atlas Virtualization Check') 'the check title was not set'
        Assert-True ($completed.body -match 'Guest:      matched') "the guest result was not reported: $($completed.body)"

        $created = (Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs')[0]
        Assert-True ($created.body -match '"head_sha":"' + $sha + '"') "the check run was not created for the job's commit: $($created.body)"
        Assert-True ($created.headers['Authorization'] -match 'Bearer ') 'the request carried no bearer token'
    }

    # A remote POST can succeed before Atlas journals its response. Seed the
    # remote run, then submit the same immutable job and verify it is adopted.
    Test-Case 'an unjournalled Check Run is recovered without a second POST' {
        $sha = 'ffffffffffffffffffffffffffffffffffffffff'
        $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
            -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
        $mock.check_runs.Add([pscustomobject]@{
            id = 9001; head_sha = $sha; name = 'Atlas Virtualization Check'
            external_id = $jobId; status = 'queued'; app = @{ id = 123456 }
        })
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the recovered job was not accepted'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'COMPLETED'
        } 90 'the recovered run to complete'
        Assert-True ($entry.job.github_check_run_id -eq '9001') 'the recovered run ID was not journalled'
        $posts = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match $sha })
        Assert-True ($posts.Count -eq 0) 'recovery created a second Check Run'
    }
    Test-Case 'an uncertain remote create is not posted twice after restart' {
        $sha = '9999999999999999999999999999999999999999'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
        } 60 'the uncertain create to remain recoverable'
        Assert-True ($entry.job.failure_stage -eq 'github_api' -and
            $entry.job.check_create_attempted -eq $true) `
            'the uncertain create lost its failure stage or no-repost marker'
        $posts = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match $sha })
        Assert-True ($posts.Count -eq 0) 'an uncertain create was posted twice'
    }

    # ------------------------------------------------------- duplicate webhook
    Test-Case 'a duplicate delivery creates exactly one logical job' {
        $sha = '2222222222222222222222222222222222222222'
        $body = New-WebhookPayload $sha
        $first = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret -Delivery 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $second = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret -Delivery 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        Assert-True ($first -like 'HTTP/1.1 202*') 'the first delivery was not accepted'
        Assert-True ($second -like 'HTTP/1.1 202*') 'the duplicate delivery was not accepted'

        Assert-True (Wait-For {
            @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
                Where-Object { $_.body -match '2222222222222222222222222222222222222222' }).Count -ge 1
        } 60 'the check run for the duplicate SHA') 'no check run was created for the SHA'

        # Give the duplicate time to be processed, then confirm no second run.
        Start-Sleep -Seconds 5
        $created = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match '2222222222222222222222222222222222222222' })
        Assert-True ($created.Count -eq 1) "the duplicate delivery produced $($created.Count) check runs"
    }

    Test-Case 'a new delivery cannot inherit a job from another installation or name' {
        $sha = 'a7' * 20
        $body = New-WebhookPayload $sha
        $first = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($first -like 'HTTP/1.1 202*') 'the first delivery was not accepted'

        $installationDelivery = 'a1111111-1111-4111-8111-111111111111'
        $otherInstallation = $body | ConvertFrom-Json
        $otherInstallation.installation.id = 987655
        $installationResponse = Send-Webhook -Port $servicePort `
            -Body ($otherInstallation | ConvertTo-Json -Compress -Depth 8) `
            -Secret $WebhookSecret -Delivery $installationDelivery
        Assert-True ($installationResponse -like 'HTTP/1.1 409*') `
            "a changed installation inherited the job: '$installationResponse'"

        $nameDelivery = 'a2222222-2222-4222-8222-222222222222'
        $otherName = $body | ConvertFrom-Json
        $otherName.repository.full_name = 'atlas-example/renamed'
        $nameResponse = Send-Webhook -Port $servicePort `
            -Body ($otherName | ConvertTo-Json -Compress -Depth 8) `
            -Secret $WebhookSecret -Delivery $nameDelivery
        Assert-True ($nameResponse -like 'HTTP/1.1 409*') `
            "a changed repository name inherited the job: '$nameResponse'"

        $journal = Join-Path $WorkRoot 'jobs.jsonl'
        Assert-True (-not (Select-String -LiteralPath $journal -Pattern $installationDelivery -Quiet)) `
            'the conflicting installation delivery was journalled'
        Assert-True (-not (Select-String -LiteralPath $journal -Pattern $nameDelivery -Quiet)) `
            'the conflicting repository delivery was journalled'

        $sameJob = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($sameJob -like 'HTTP/1.1 202*') `
            'a matching new delivery was not accepted after the conflicts'
    }

    # -------------------------------------------------------- invalid signature
    Test-Case 'a webhook with an invalid signature is rejected' {
        $before = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        $body = New-WebhookPayload '3333333333333333333333333333333333333333'
        $response = Send-Webhook -Port $servicePort -Body $body -Secret 'the-wrong-secret'
        Assert-True ($response -like 'HTTP/1.1 400*') "the unsigned delivery was answered with '$response'"
        Start-Sleep -Seconds 2
        $after = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        Assert-True ($after -eq $before) 'a rejected delivery still created a check run'
    }

    Test-Case 'a signed malformed JSON webhook is rejected before a job is created' {
        $before = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        $response = Send-Webhook -Port $servicePort -Body '{' -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 400*') "malformed signed JSON was answered with '$response'"
        $after = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        Assert-True ($after -eq $before) 'malformed signed JSON created a Check Run'
    }

    Test-Case 'an oversized declared webhook body is rejected before it is read' {
        $before = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        $response = Send-OversizedWebhookHead -Port $servicePort
        Assert-True ($response -like 'HTTP/1.1 400*') "oversized declared body was answered with '$response'"
        $after = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        Assert-True ($after -eq $before) 'oversized declared body created a Check Run'
    }

    Test-Case 'a signed repository dot segment is rejected at live ingress' {
        $sha = 'e5' * 20
        $before = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        $payload = New-WebhookPayload $sha | ConvertFrom-Json
        $payload.repository.full_name = '../atlas'
        $body = $payload | ConvertTo-Json -Compress -Depth 8
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 400*') "the dot-segment repository was answered with '$response'"
        $journal = Join-Path $WorkRoot 'jobs.jsonl'
        $hasJob = (Test-Path -LiteralPath $journal) -and
            (Select-String -LiteralPath $journal -Pattern $sha -Quiet)
        Assert-True (-not $hasJob) 'the dot-segment repository created a job'
        $after = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        Assert-True ($after -eq $before) 'the dot-segment repository created a Check Run'
    }

    Test-Case 'a signed malformed installation ID is rejected at live ingress' {
        $sha = 'e6' * 20
        $before = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        $payload = New-WebhookPayload $sha | ConvertFrom-Json
        $payload.installation.id = '../987654'
        $body = $payload | ConvertTo-Json -Compress -Depth 8
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 400*') "the malformed installation ID was answered with '$response'"
        $journal = Join-Path $WorkRoot 'jobs.jsonl'
        $hasJob = (Test-Path -LiteralPath $journal) -and
            (Select-String -LiteralPath $journal -Pattern $sha -Quiet)
        Assert-True (-not $hasJob) 'the malformed installation ID created a job'
        $after = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs').Count
        Assert-True ($after -eq $before) 'the malformed installation ID created a Check Run'
    }

    # ------------------------------------------------------------ unknown event
    Test-Case 'an event outside the allowlist is rejected' {
        $body = New-WebhookPayload '4444444444444444444444444444444444444444'
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret -Event 'workflow_run'
        Assert-True ($response -like 'HTTP/1.1 400*') "the unlisted event was answered with '$response'"
    }

    # ----------------------------------------------------------- GitHub outage
    Test-Case 'a GitHub outage leaves a durable result rather than a lost job' {
        # Only the reporting calls fail. The token is still minted and the
        # workload still runs, so the result is durable before the report is
        # attempted.
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 1000
        $mock.failure_path_like = '*/check-runs*'
        $mock.failure_method = 'PATCH'
        $sha = '5555555555555555555555555555555555555555'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $null = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
        } 120 'the job to reach REPORTING_FAILED' 'the job did not reach REPORTING_FAILED'
        $mock.failure_mode = $null
        $mock.failure_count = 0
        $mock.failure_path_like = ''
        $mock.failure_method = ''
        $reported = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'COMPLETED'
        } 60 'the pending result to be reported without a service restart'
        Assert-True ($reported.job.retry_count -ge 1) 'the reporting retry was not recorded'
    }

    Test-Case 'a deferred Check Run report refuses a changed repository ID' {
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 1000
        $mock.failure_path_like = '*/check-runs*'
        $mock.failure_method = 'PATCH'
        $sha = 'd4' * 20
        try {
            $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
            Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
            $pending = Wait-For {
                Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
            } 120 'the Check Run report to become pending'
            $retryBefore = [int]$pending.job.retry_count
            $patchesBefore = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*').Count
            $mock.repository_id = 999999
            $mock.failure_mode = $null
            $mock.failure_count = 0
            $mock.failure_path_like = ''
            $mock.failure_method = ''
            $retry = Wait-For {
                $entry = Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') `
                    -Sha $sha -To 'REPORTING_FAILED'
                if ($null -ne $entry -and [int]$entry.job.retry_count -gt $retryBefore) { $entry }
            } 60 'the report retry against a changed repository'
            Assert-True ($retry.job.result.job_state -eq 'COMPLETED') 'the durable guest result was lost'
            $patchesAfter = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*').Count
            Assert-True ($patchesAfter -eq $patchesBefore) 'the report PATCH reached a different repository ID'
        } finally {
            $mock.repository_id = 555111
            $mock.failure_mode = $null
            $mock.failure_count = 0
            $mock.failure_path_like = ''
            $mock.failure_method = ''
        }
        $completed = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'COMPLETED'
        } 60 'the report to complete after restoring repository identity'
        Assert-True ($null -ne $completed) 'the Check Run was not completed after identity recovery'
    }

    Test-Case 'a GitHub outage before the run preserves a reportable failure' {
        # Every call fails, including token mint and Check Run creation. The
        # accepted job must keep a durable result for reporting after recovery.
        $sha = '6666666666666666666666666666666666666666'
        $body = New-WebhookPayload $sha
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 1000
        $mock.failure_path_like = ''
        $mock.failure_method = ''
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $entry = Wait-For {
            $journal = Join-Path $WorkRoot 'jobs.jsonl'
            if (-not (Test-Path -LiteralPath $journal)) { return $null }
            $found = @(Get-Content -LiteralPath $journal | ForEach-Object { $_ | ConvertFrom-Json } |
                Where-Object { $_.job.commit_sha -eq $sha -and $_.to -eq 'REPORTING_FAILED' })
            if ($found.Count -ge 1) { $found[-1] } else { $null }
        } 120 'the job to retain its failure' 'the job did not reach a durable reportable state'
        Assert-True ($entry.job.failure_stage -eq 'github_api' -and
            $entry.job.result.job_state -eq 'FAILED') 'the durable infrastructure failure was lost'
        Assert-True ([string]::IsNullOrEmpty([string]$entry.job.github_check_run_id)) 'the job holds a check run that could not be created'
        $mock.failure_mode = $null
        $mock.failure_count = 0
        $reported = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'FAILED'
        } 90 'the recovered failure report to complete'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$reported.job.github_check_run_id)) `
            'the recovered failure was not bound to a Check Run'
        $patches = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match '"conclusion":"failure"' })
        Assert-True ($patches.Count -ge 1) 'GitHub did not receive a terminal failure'
    }

    # ------------------------------------------------- installation authority
    Test-Case 'a repository name resolving to another ID is rejected' {
        $mock.repository_id = 999999
        try {
            $sha = 'd3' * 20
            $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
            Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
            $entry = Wait-For {
                Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
            } 120 'the mismatched repository to retain a reportable rejection'
            Assert-True ($entry.job.failure_stage -eq 'github_authorization') `
                'the repository mismatch lost its authorization stage'
            Assert-True ([string]::IsNullOrWhiteSpace([string]$entry.job.github_check_run_id)) `
                'a Check Run was created for a different repository ID'
            $lookup = @(Get-MockRequestList -State $mock -Method 'GET' `
                -PathLike '/repos/atlas-example/atlas-example')
            Assert-True ($lookup.Count -ge 1) 'the repository ID was not checked with GitHub'
        } finally { $mock.repository_id = 555111 }
        $reported = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REJECTED'
        } 90 'the authorization failure to reach GitHub after identity recovery'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$reported.job.github_check_run_id)) `
            'the rejected job lacked a completed Check Run'
    }

    Test-Case 'a delivery whose installation does not cover the repository is rejected' {
        # GitHub reports no installation for the repository, so the delivery's
        # claim is false and no workload may run.
        $mock.installation_id = 0
        $sha = '7777777777777777777777777777777777777777'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
        } 120 'the job to retain a reportable rejection' 'the job lost its failure result'
        Assert-True ($entry.job.failure_stage -eq 'github_authorization') "the failure stage was $($entry.job.failure_stage)"
        $mock.installation_id = 987654
        $reported = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REJECTED'
        } 90 'the installation failure to reach GitHub after authority recovery'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$reported.job.github_check_run_id)) `
            'the rejected job lacked a completed Check Run'
    }

    Test-Case 'a delivery whose installation does cover the repository runs' {
        # The same repository, with the installation restored. The job must
        # reach a completed check run.
        $sha = '8888888888888888888888888888888888888888'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'COMPLETED'
        } 120 'the job to complete' 'the job did not complete'
        Assert-True ($null -ne $entry) 'the job did not complete'
    }

    # --------------------------------------------------------- control pipe
    Test-Case 'a job left running by a previous service is reconciled at startup' {
        # The journal was written before the service started. The guest does
        # not exist, so the reconciliation must resolve the job to a terminal
        # state rather than leave it running.
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha ('b' * 40) -To 'SUPERVISOR_LOST'
        } 60 'the orphaned job to be reconciled' 'the orphaned job was not reconciled'
        Assert-True ($entry.job.failure_stage -eq 'atlas_adapter') "the failure stage was $($entry.job.failure_stage)"
        Assert-True ($null -ne $entry.job.finished_at) 'the reconciled job was not stamped as finished'
        $allReports = Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
        $reports = @($allReports | Where-Object {
            $_.body -match ('b' * 40) -and $_.body -match '"conclusion":"failure"'
        })
        Assert-True ($reports.Count -ge 1) 'the vanished guest was not reported as an infrastructure failure'
    }

    Test-Case 'the control pipe cancels a job and reports it as cancelled' {
        # The job is accepted before cancellation, so arbitrary unknown IDs
        # cannot accumulate in the process-wide cancellation registry.
        $sha = 'a1' * 20
        $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
            -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $reply = Send-ControlRequest -PipeName $controlPipeName -Secret $PipeSecret -Request @{
            op = 'cancel'; job_id = $jobId
        }
        Assert-True ([bool]$reply.ok) "the cancellation was refused: $($reply | ConvertTo-Json -Compress)"
        Assert-True ([bool]$reply.reply.cancelled) 'the cancellation was not recorded'

        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'CANCELLED'
        } 120 'the job to be cancelled' 'the job was not cancelled'
        Assert-True ($null -ne $entry) 'the job was not cancelled'
        Assert-True ([string]::IsNullOrEmpty([string]$entry.job.failure_stage)) `
            "the cancelled job kept failure stage '$($entry.job.failure_stage)'"

        $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"cancelled"' })
        Assert-True ($reports.Count -ge 1) 'the cancelled job did not conclude its Check Run as cancelled'
        $lateReply = Send-ControlRequest -PipeName $controlPipeName -Secret $PipeSecret -Request @{
            op = 'cancel'; job_id = $jobId
        }
        Assert-True (-not [bool]$lateReply.ok) 'a terminal job accepted another cancellation'
    }

    Test-Case 'the control pipe refuses a request with the wrong secret' {
        $reply = Send-ControlRequest -PipeName $controlPipeName -Secret 'the-wrong-secret' -Request @{
            op = 'status'; job_id = ('a' * 32)
        }
        Assert-True (-not [bool]$reply.ok) 'a request with the wrong secret was accepted'
    }

    Test-Case 'the control pipe refuses cancellation of an unknown job' {
        $reply = Send-ControlRequest -PipeName $controlPipeName -Secret $PipeSecret -Request @{
            op = 'cancel'; job_id = ('f' * 32)
        }
        Assert-True (-not [bool]$reply.ok) 'an unknown job entered the cancellation registry'
    }

    Test-Case 'the control pipe refuses an unknown operation' {
        $reply = Send-ControlRequest -PipeName $controlPipeName -Secret $PipeSecret -Request @{
            op = 'delete-everything'; job_id = ('a' * 32)
        }
        Assert-True (-not [bool]$reply.ok) 'an unknown operation was accepted'
    }

    # --------------------------------------------------------- journal review
    Test-Case 'the journal records no credential and keeps the commit fixed' {        $journal = Join-Path $WorkRoot 'jobs.jsonl'
        Assert-True (Test-Path -LiteralPath $journal) 'the journal was not written'
        $text = Get-Content -LiteralPath $journal -Raw
        Assert-True ($text -notmatch 'ATLAS_PIPELINE_WEBHOOK_SECRET') 'the webhook secret reached the journal'
        Assert-True ($text -notmatch 'ATLAS_PIPELINE_PIPE_SECRET') 'the pipe secret reached the journal'
        Assert-True ($text -notmatch 'BEGIN RSA PRIVATE KEY') 'private key material reached the journal'
        $entries = @($text -split "`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_ | ConvertFrom-Json })
        foreach ($entry in $entries) {
            Assert-True ($entry.job.commit_sha -match '^[0-9a-f]{40}$') 'the journal recorded a commit that is not a full SHA'
        }
    }

    Test-Case 'service restart during a guest run recovers the same Check Run' {
        $sha = 'b5' * 20
        $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
            -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
        $vmName = Get-AtlasVmName -JobKey $jobId -Prefix 'gh'
        $delivery = 'b5b5b5b5-1111-2222-3333-444444444444'
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) `
            -Secret $WebhookSecret -Delivery $delivery
        Assert-True ($response -like 'HTTP/1.1 202*') 'the live-restart delivery was not accepted'

        $running = $null
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ([DateTime]::UtcNow -lt $deadline) {
            $probe = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{
                verb = 'result'; vm = $vmName
            }
            if ($probe.ok -and -not $probe.terminal -and
                [string]$probe.snapshot.state -eq 'running' -and
                [int]$probe.snapshot.worker_pid -gt 0) {
                $running = $probe.snapshot
                break
            }
            Start-Sleep -Milliseconds 5
        }
        Assert-True ($null -ne $running) 'the benchmark guest was not observed running before restart'
        $service.Kill()
        Assert-True ($service.WaitForExit(5000)) 'the test ingress did not exit'

        $journal = Join-Path $WorkRoot 'jobs.jsonl'
        $runningEntry = Get-JournalEntry -JournalPath $journal -Sha $sha -To 'RUNNING'
        Assert-True ($null -ne $runningEntry -and
            -not [string]::IsNullOrWhiteSpace([string]$runningEntry.job.github_check_run_id)) `
            'the running job lost its Check Run identity before restart'
        Assert-True ($null -eq (Get-JournalEntry -JournalPath $journal -Sha $sha -To 'COMPLETED')) `
            'the job completed before the service stopped'
        $before = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True (@($before.vms) -contains $vmName) 'the guest vanished with the ingress process'

        $script:service = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
            -RedirectStandardOutput (Join-Path $WorkRoot 'service.guest-restart.out.txt') `
            -RedirectStandardError (Join-Path $WorkRoot 'service.guest-restart.err.txt')
        Assert-True (Wait-For {
            try {
                $probe = [System.Net.Sockets.TcpClient]::new()
                $probe.Connect('127.0.0.1', $servicePort)
                $probe.Dispose()
                $true
            } catch [System.Net.Sockets.SocketException] {
                if ($_.Exception.GetBaseException().SocketErrorCode -ne [System.Net.Sockets.SocketError]::ConnectionRefused) { throw }
                $false
            }
        } 30 'the service to restart during guest recovery') 'the service did not restart'
        $completed = Wait-For {
            Get-JournalEntry -JournalPath $journal -Sha $sha -To 'COMPLETED'
        } 90 'the recovered guest job to complete'
        Assert-True ($completed.job.github_check_run_id -eq $runningEntry.job.github_check_run_id) `
            'restart replaced the original Check Run ID'
        $created = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match $sha })
        Assert-True ($created.Count -eq 1) 'restart created a second Check Run'
        $reported = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"success"' })
        Assert-True ($reported.Count -ge 1) 'recovery did not report the successful guest result'
        $after = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True (@($after.vms) -notcontains $vmName) 'recovery left the guest VM behind'
    }

    Test-Case 'a live service restart resumes a pending Check Run' {
        $sha = 'dddddddddddddddddddddddddddddddddddddddd'
        $delivery = 'dddddddd-1111-2222-3333-444444444444'
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 1000
        $mock.failure_method = 'PATCH'
        $mock.failure_path_like = '*/check-runs/*'
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) `
            -Secret $WebhookSecret -Delivery $delivery
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted'
        $pending = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'REPORTING_FAILED'
        } 120 'the report to become pending'
        Assert-True ($null -ne $pending) 'the result was not journalled'

        $service.Kill()
        $null = $service.WaitForExit(5000)
        $mock.failure_mode = $null
        $mock.failure_count = 0
        $mock.failure_method = ''
        $mock.failure_path_like = ''
        $script:service = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
            -RedirectStandardOutput $serviceOut -RedirectStandardError $serviceErr
        Assert-True (Wait-For {
            try {
                $probe = [System.Net.Sockets.TcpClient]::new()
                $probe.Connect('127.0.0.1', $servicePort)
                $probe.Dispose()
                $true
            } catch [System.Net.Sockets.SocketException] {
                if ($_.Exception.GetBaseException().SocketErrorCode -ne [System.Net.Sockets.SocketError]::ConnectionRefused) { throw }
                $false
            }
        } 30 'the restarted service to listen') 'the service did not restart'
        $reported = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'COMPLETED'
        } 60 'the pending Check Run to complete after restart'
        Assert-True ($reported.job.github_check_run_id -eq $pending.job.github_check_run_id) 'the Check Run ID changed'
        $created = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match $sha })
        Assert-True ($created.Count -eq 1) 'restart created a duplicate Check Run'
        Assert-True (-not (Test-Path -LiteralPath ((Join-Path $WorkRoot 'jobs.jsonl') + '.deliveries'))) `
            'the current service still writes a separate delivery ledger'
        $redelivery = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) `
            -Secret $WebhookSecret -Delivery $delivery
        Assert-True ($redelivery -like 'HTTP/1.1 202*') 'the journal-backed redelivery was not acknowledged'
        Start-Sleep -Milliseconds 200
        $created = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
            Where-Object { $_.body -match $sha })
        Assert-True ($created.Count -eq 1) 'a redelivery after restart created another Check Run'
    }

    Test-Case 'policy drift with the same version fails before guest execution' {
        $originalPolicy = Get-Content -LiteralPath $testPolicyPath -Raw
        try {
            $changedPolicy = $originalPolicy | ConvertFrom-Json
            $changedPolicy.description = 'Pipeline policy drift under the same v1 label.'
            $changedPolicy | ConvertTo-Json -Depth 10 |
                Set-Content -LiteralPath $testPolicyPath -Encoding utf8NoBOM

            $sha = 'c3' * 20
            $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
            Assert-True ($response -like 'HTTP/1.1 202*') 'the drift test delivery was not accepted'
            $entry = Wait-For {
                Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'FAILED'
            } 90 'the policy drift job to fail closed'
            Assert-True ($entry.job.failure_stage -eq 'policy') `
                "the drift was not attributed to policy: $($entry.job.failure_stage)"
            $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
                Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"failure"' -and
                    $_.body -match 'Failure stage: policy' })
            Assert-True ($reports.Count -ge 1) 'policy drift did not produce a failure Check Run'
            $health = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
            $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
                -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
            $vmName = Get-AtlasVmName -JobKey $jobId -Prefix 'gh'
            Assert-True (@($health.vms) -notcontains $vmName) 'policy drift started an Atlas VM'
        } finally {
            [System.IO.File]::WriteAllText($testPolicyPath, $originalPolicy)
        }
    }

    Test-Case 'a worker killed during the guest run fails its Check Run and cleans up' {
        $sha = 'd5' * 20
        $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
            -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
        $vmName = Get-AtlasVmName -JobKey $jobId -Prefix 'gh'
        $acceptedAt = [DateTime]::UtcNow
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the worker-loss delivery was not accepted'

        $running = $null
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ([DateTime]::UtcNow -lt $deadline) {
            $probe = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{
                verb = 'result'; vm = $vmName
            }
            if ($probe.ok -and -not $probe.terminal -and
                [string]$probe.snapshot.state -eq 'running' -and
                [int]$probe.snapshot.worker_pid -gt 0) {
                $running = $probe.snapshot
                break
            }
            Start-Sleep -Milliseconds 5
        }
        Assert-True ($null -ne $running) 'the benchmark guest was not observed running'

        # The PID came from this job's VM snapshot. Verify it is a new worker
        # running the exact test executable before stopping the process.
        $victim = [System.Diagnostics.Process]::GetProcessById([int]$running.worker_pid)
        $expectedExecutable = [System.IO.Path]::GetFullPath($SupervisorPath)
        Assert-True ($victim.StartTime.ToUniversalTime() -ge $acceptedAt.AddSeconds(-1)) `
            'the worker PID predates this test delivery'
        Assert-True ([string]::Equals($victim.MainModule.FileName, $expectedExecutable,
                [System.StringComparison]::OrdinalIgnoreCase)) `
            'the worker PID does not name the test executable'
        $victim.Kill()
        Assert-True ($victim.WaitForExit(5000)) 'the test-owned worker did not exit'

        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'FAILED'
        } 90 'the killed-worker job to fail'
        Assert-True ($entry.job.failure_stage -eq 'worker') `
            "worker loss was attributed to '$($entry.job.failure_stage)'"
        $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"failure"' -and
                $_.body -match 'Failure stage: worker' })
        Assert-True ($reports.Count -ge 1) 'worker loss did not conclude the Check Run as failure'
        $health = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True (@($health.vms) -notcontains $vmName) 'the killed-worker VM was not deleted'
    }

    # ------------------------------------------------------- worker teardown
    Test-Case 'no Atlas worker survives the completed jobs' {
        $workers = @(Get-CimInstance Win32_Process -Filter "Name='hybrid_vmm.exe'" | Where-Object {
            $_.CommandLine -match '--worker' })
        $ours = @($workers | Where-Object { $_.CommandLine -match 'gh-' })
        Assert-True ($ours.Count -eq 0) "$($ours.Count) Atlas workers were left running"
    }

    Test-Case 'supervisor loss concludes the Check Run as infrastructure failure' {
        $health = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True ($health.ok -and $health.alive -and [int]$health.supervisor_pid -gt 0) `
            'the test adapter did not identify its live supervisor'
        $testSupervisor = [System.Diagnostics.Process]::GetProcessById([int]$health.supervisor_pid)
        $testSupervisor.Kill()
        Assert-True ($testSupervisor.WaitForExit(5000)) 'the test supervisor did not exit'

        $sha = 'f1' * 20
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the delivery was not accepted after supervisor loss'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'SUPERVISOR_LOST'
        } 90 'the supervisor-loss job to be reported'
        Assert-True ($entry.job.failure_stage -eq 'atlas_adapter') 'supervisor loss lost its infrastructure stage'
        $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"failure"' })
        Assert-True ($reports.Count -ge 1) 'supervisor loss left the Check Run open'

        # Restore an independent live adapter/supervisor pair for the next
        # adapter-loss case. Otherwise that case would only exercise the
        # already-dead supervisor from this test.
        $adapter.Kill()
        Assert-True ($adapter.WaitForExit(5000)) 'the test adapter did not exit for restart'
        $script:adapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
                '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
            -RedirectStandardOutput (Join-Path $WorkRoot 'adapter.restart.out.txt') `
            -RedirectStandardError (Join-Path $WorkRoot 'adapter.restart.err.txt')
        Assert-True (Wait-For { Test-PipePresent $pipeName } 30 'the restarted adapter pipe') `
            'the test adapter did not restart'
        $restored = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True ($restored.ok -and $restored.alive -and
            [int]$restored.supervisor_pid -ne [int]$health.supervisor_pid) `
            'the restarted adapter did not create an independent supervisor'
    }

    Test-Case 'supervisor death during a guest run fails the Check Run and kills its worker' {
        $health = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True ($health.ok -and $health.alive -and [int]$health.supervisor_pid -gt 0) `
            'the test adapter did not identify its supervisor'
        $supervisor = [System.Diagnostics.Process]::GetProcessById([int]$health.supervisor_pid)
        $expectedExecutable = [System.IO.Path]::GetFullPath($SupervisorPath)
        Assert-True ([string]::Equals($supervisor.MainModule.FileName, $expectedExecutable,
                [System.StringComparison]::OrdinalIgnoreCase)) `
            'the supervisor PID does not name the test executable'

        $sha = 'e5' * 20
        $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
            -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
        $vmName = Get-AtlasVmName -JobKey $jobId -Prefix 'gh'
        $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the mid-guest supervisor-loss delivery was not accepted'

        $running = $null
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ([DateTime]::UtcNow -lt $deadline) {
            $probe = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{
                verb = 'result'; vm = $vmName
            }
            if ($probe.ok -and -not $probe.terminal -and
                [string]$probe.snapshot.state -eq 'running' -and
                [int]$probe.snapshot.worker_pid -gt 0) {
                $running = $probe.snapshot
                break
            }
            Start-Sleep -Milliseconds 5
        }
        Assert-True ($null -ne $running) 'the benchmark guest was not observed running'
        $worker = [System.Diagnostics.Process]::GetProcessById([int]$running.worker_pid)
        Assert-True ([string]::Equals($worker.MainModule.FileName, $expectedExecutable,
                [System.StringComparison]::OrdinalIgnoreCase)) `
            'the worker PID does not name the test executable'
        $supervisor.Kill()
        Assert-True ($supervisor.WaitForExit(5000)) 'the test supervisor did not exit'
        Assert-True ($worker.WaitForExit(5000)) 'supervisor death left its test worker running'

        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'SUPERVISOR_LOST'
        } 90 'the mid-guest supervisor-loss job to be reported'
        Assert-True ($entry.job.failure_stage -eq 'atlas_adapter') `
            "supervisor loss was attributed to '$($entry.job.failure_stage)'"
        $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"failure"' })
        Assert-True ($reports.Count -ge 1) 'mid-guest supervisor loss left the Check Run open'

        # Restore this test-owned adapter/supervisor pair for the following
        # adapter-loss and policy-drift cases.
        $adapter.Refresh()
        if (-not $adapter.HasExited) {
            $adapter.Kill()
            Assert-True ($adapter.WaitForExit(5000)) 'the test adapter did not exit for restart'
        }
        $script:adapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
                '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
            -RedirectStandardOutput (Join-Path $WorkRoot 'adapter.mid-guest-restart.out.txt') `
            -RedirectStandardError (Join-Path $WorkRoot 'adapter.mid-guest-restart.err.txt')
        Assert-True (Wait-For { Test-PipePresent $pipeName } 30 'the replacement adapter pipe') `
            'the adapter did not restart after supervisor death'
        $restored = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
        Assert-True ($restored.ok -and $restored.alive -and
            [int]$restored.supervisor_pid -ne [int]$health.supervisor_pid) `
            'the replacement adapter did not create a new supervisor'
    }

    Test-Case 'adapter loss after check creation concludes the check as failure' {
        $adapter.Kill()
        $null = $adapter.WaitForExit(5000)
        $sha = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee'
        $body = New-WebhookPayload $sha
        $response = Send-Webhook -Port $servicePort -Body $body -Secret $WebhookSecret
        Assert-True ($response -like 'HTTP/1.1 202*') 'the webhook was not accepted'
        $entry = Wait-For {
            Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'SUPERVISOR_LOST'
        } 150 'the failed job to be reported'
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$entry.job.github_check_run_id)) `
            'the failed job lost its check run ID'
        $remoteRuns = @($mock.check_runs | Where-Object { $_.head_sha -ceq $sha })
        Assert-True ($remoteRuns.Count -eq 1 -and
            [string]$entry.job.github_check_run_id -eq [string]$remoteRuns[0].id) `
            'the failed job did not name the Check Run created for its commit'
        $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
            Where-Object { $_.body -match '"conclusion":"failure"' })
        Assert-True ($reports.Count -ge 1) 'adapter loss left the check run open'
    }

    Test-Case 'adapter policy drift fails before guest execution' {
        $originalPolicy = Get-Content -LiteralPath $testPolicyPath -Raw
        try {
            $changedPolicy = $originalPolicy | ConvertFrom-Json
            $changedPolicy.description = 'Adapter loaded a different policy under the same v1 label.'
            $changedPolicy | ConvertTo-Json -Depth 10 |
                Set-Content -LiteralPath $testPolicyPath -Encoding utf8NoBOM
            $script:adapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
                -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
                    '-Config', ('"{0}"' -f $configPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
                -RedirectStandardOutput (Join-Path $WorkRoot 'adapter.policy-drift.out.txt') `
                -RedirectStandardError (Join-Path $WorkRoot 'adapter.policy-drift.err.txt')
            Assert-True (Wait-For { Test-PipePresent $pipeName } 30 'the drifted adapter pipe') `
                'the drifted adapter did not start'
            $changedHealth = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret `
                -Request @{ verb = 'health' }
            $originalHash = [Convert]::ToHexString(
                [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($originalPolicy))
            ).ToLowerInvariant()
            Assert-True ([string]$changedHealth.policy_fingerprint -cne $originalHash) `
                'the adapter did not load the changed policy'

            # The service and its workers now see the original file, while
            # this adapter retains the changed policy in memory.
            [System.IO.File]::WriteAllText($testPolicyPath, $originalPolicy)
            $sha = 'c4' * 20
            $response = Send-Webhook -Port $servicePort -Body (New-WebhookPayload $sha) -Secret $WebhookSecret
            Assert-True ($response -like 'HTTP/1.1 202*') 'the adapter-drift delivery was not accepted'
            $entry = Wait-For {
                Get-JournalEntry -JournalPath (Join-Path $WorkRoot 'jobs.jsonl') -Sha $sha -To 'FAILED'
            } 90 'the adapter-drift job to fail closed'
            Assert-True ($entry.job.failure_stage -eq 'policy') 'adapter drift lost its policy failure stage'
            Assert-True ($entry.job.result.diagnostic -eq
                'The Atlas adapter workload policy does not match the accepted policy.') `
                'the adapter mismatch branch did not run'
            $reports = @(Get-MockRequestList -State $mock -Method 'PATCH' -PathLike '*/check-runs/*' |
                Where-Object { $_.body -match $sha -and $_.body -match '"conclusion":"failure"' -and
                    $_.body -match 'Failure stage: policy' })
            Assert-True ($reports.Count -ge 1) 'adapter policy drift did not fail the Check Run'
            $jobId = Get-AtlasJobKey -RepositoryId '555111' -CommitSha $sha `
                -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
            $vmName = Get-AtlasVmName -JobKey $jobId -Prefix 'gh'
            $health = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret $PipeSecret -Request @{ verb = 'health' }
            Assert-True (@($health.vms) -notcontains $vmName) 'adapter policy drift started an Atlas VM'
        } finally {
            [System.IO.File]::WriteAllText($testPolicyPath, $originalPolicy)
        }
    }

    Test-Case 'ingress exits when its worker pool stops without a webhook' {
        $faultRoot = Join-Path $WorkRoot 'fault-integration'
        Copy-Item -LiteralPath $IntegrationRoot -Destination $faultRoot -Recurse
        $faultModule = Join-Path $faultRoot 'atlasgithub.service.psm1'
        [System.IO.File]::AppendAllText($faultModule,
            "`nfunction Start-AtlasJobWorkerLoop { throw 'test-owned worker exit' }`n")
        $faultConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $faultConfig.instance_id = 'pipeline-worker-exit'
        $faultConfig.webhook.listen_port = Get-FreePort
        $faultConfig.atlas.pipe_name = "atlas-github-fault-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $faultConfig.atlas.control_pipe_name = "$($faultConfig.atlas.pipe_name)-control"
        $faultConfig.jobs.journal_path = Join-Path $WorkRoot 'fault-jobs.jsonl'
        $faultConfig.jobs.max_concurrent = 1
        $faultConfigPath = Join-Path $WorkRoot 'fault-service.json'
        $faultConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $faultConfigPath -Encoding utf8NoBOM
        $faultOut = Join-Path $WorkRoot 'fault-service.out.txt'
        $faultErr = Join-Path $WorkRoot 'fault-service.err.txt'
        $faultService = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $faultRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $faultRoot)) `
            -RedirectStandardOutput $faultOut -RedirectStandardError $faultErr
        try {
            Assert-True (Wait-For { $faultService.Refresh(); $faultService.HasExited } 20 `
                'the ingress to exit after worker loss') 'the ingress remained live with no workers'
            Assert-True ($faultService.ExitCode -ne 0) 'the ingress exited successfully after worker loss'
            $logs = Get-Content -LiteralPath $faultErr -Raw
            Assert-True ($logs -match 'job_worker_stopped') 'the manager did not observe its worker exit'
            Assert-True ($logs -match 'service_runspace_stopped') 'the ingress did not observe manager exit'
            Assert-True (-not (Test-Path -LiteralPath $faultConfig.jobs.journal_path)) `
                'the failure drill unexpectedly accepted a job'
        } finally {
            $faultService.Refresh()
            if (-not $faultService.HasExited) {
                $faultService.Kill()
                $null = $faultService.WaitForExit(5000)
            }
            $faultService.Dispose()
        }
    }

    Test-Case 'ingress exits when its control pipe stops without a webhook' {
        $faultRoot = Join-Path $WorkRoot 'control-fault-integration'
        Copy-Item -LiteralPath $IntegrationRoot -Destination $faultRoot -Recurse
        $faultModule = Join-Path $faultRoot 'atlasgithub.service.psm1'
        [System.IO.File]::AppendAllText($faultModule,
            "`nfunction Start-AtlasControlPipe { throw 'test-owned control exit' }`n")
        $faultConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $faultConfig.instance_id = 'pipeline-control-exit'
        $faultConfig.webhook.listen_port = Get-FreePort
        $faultConfig.atlas.pipe_name = "atlas-github-fault-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $faultConfig.atlas.control_pipe_name = "$($faultConfig.atlas.pipe_name)-control"
        $faultConfig.jobs.journal_path = Join-Path $WorkRoot 'control-fault-jobs.jsonl'
        $faultConfig.jobs.max_concurrent = 1
        $faultConfigPath = Join-Path $WorkRoot 'control-fault-service.json'
        $faultConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $faultConfigPath -Encoding utf8NoBOM
        $faultErr = Join-Path $WorkRoot 'control-fault-service.err.txt'
        $faultService = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $faultRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $faultRoot)) `
            -RedirectStandardOutput (Join-Path $WorkRoot 'control-fault-service.out.txt') `
            -RedirectStandardError $faultErr
        try {
            Assert-True (Wait-For { $faultService.Refresh(); $faultService.HasExited } 20 `
                'the ingress to exit after control pipe loss') 'the ingress remained live without its control pipe'
            Assert-True ($faultService.ExitCode -ne 0) 'the ingress exited successfully after control pipe loss'
            $logs = Get-Content -LiteralPath $faultErr -Raw
            Assert-True ($logs -match 'service_runspace_stopped') 'the ingress did not observe control pipe exit'
            Assert-True ($logs -match '"control_stopped":"True"') 'the control failure was not identified'
            Assert-True (-not (Test-Path -LiteralPath $faultConfig.jobs.journal_path)) `
                'the failure drill unexpectedly accepted a job'
        } finally {
            $faultService.Refresh()
            if (-not $faultService.HasExited) {
                $faultService.Kill()
                $null = $faultService.WaitForExit(5000)
            }
            $faultService.Dispose()
        }
    }

    Test-Case 'an internal journal failure is answered with 5xx so the delivery is redelivered' {
        # GitHub treats 4xx as permanent and does not redeliver it. A journal
        # write failure is a service-side failure, so the delivery must be
        # answered with 5xx and the service must stop rather than run on a
        # broken journal and lose every later delivery the same way.
        $faultRoot = Join-Path $WorkRoot 'journal-fault-integration'
        Copy-Item -LiteralPath $IntegrationRoot -Destination $faultRoot -Recurse
        $faultModule = Join-Path $faultRoot 'atlasgithub.jobs.psm1'
        [System.IO.File]::AppendAllText($faultModule,
            "`nfunction Add-AtlasJournalEntry { throw 'test-owned journal write failure' }`n")
        $faultConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $faultConfig.instance_id = 'pipeline-journal-fault'
        $faultConfig.webhook.listen_port = Get-FreePort
        $faultConfig.atlas.pipe_name = "atlas-gh-journal-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $faultConfig.atlas.control_pipe_name = "$($faultConfig.atlas.pipe_name)-control"
        $faultConfig.jobs.journal_path = Join-Path $WorkRoot 'journal-fault-jobs.jsonl'
        $faultConfig.jobs.max_concurrent = 1
        $faultConfigPath = Join-Path $WorkRoot 'journal-fault-service.json'
        $faultConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $faultConfigPath -Encoding utf8NoBOM
        $faultErr = Join-Path $WorkRoot 'journal-fault.err.txt'
        $faultService = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $faultRoot 'atlasgithub.service.ps1')),
                '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $faultRoot)) `
            -RedirectStandardOutput (Join-Path $WorkRoot 'journal-fault.out.txt') `
            -RedirectStandardError $faultErr
        try {
            $sha = 'e9' * 20
            $response = Send-Webhook -Port $faultConfig.webhook.listen_port -Body (New-WebhookPayload $sha) `
                -Secret $WebhookSecret
            Assert-True ($response -notlike 'HTTP/1.1 400*') `
                "an internal journal failure was answered as a client error: '$response'"
            Assert-True ($response -like 'HTTP/1.1 5*') `
                "an internal journal failure was not answered with a 5xx: '$response'"
            Assert-True (Wait-For { $faultService.Refresh(); $faultService.HasExited } 20 `
                'the ingress to exit after an internal journal failure') `
                'the ingress stayed live on a broken journal'
            Assert-True ($faultService.ExitCode -ne 0) `
                'the ingress exited successfully after an internal journal failure'
            $logs = Get-Content -LiteralPath $faultErr -Raw
            Assert-True ($logs -match 'webhook_ingress_failed') `
                'the internal failure was not recorded as an ingress failure'
        } finally {
            $faultService.Refresh()
            if (-not $faultService.HasExited) {
                $faultService.Kill()
                $null = $faultService.WaitForExit(5000)
            }
            $faultService.Dispose()
        }
    }

    Test-Case 'a failed post-acceptance transition stops ingress and recovers once' {
        $faultRoot = Join-Path $WorkRoot 'acceptance-fault-integration'
        Copy-Item -LiteralPath $IntegrationRoot -Destination $faultRoot -Recurse
        $faultScript = Join-Path $faultRoot 'atlasgithub.service.ps1'
        $source = [System.IO.File]::ReadAllText($faultScript)
        $needle = '            $job = Update-AtlasJobState -JournalPath $journalPath -Job $job -To ''QUEUED'''
        Assert-True ($source.Contains($needle)) 'the acceptance fault injection point was not found'
        [System.IO.File]::WriteAllText($faultScript,
            $source.Replace($needle, "            throw 'test-owned post-acceptance failure'"))

        $faultConfig = $config | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $faultConfig.instance_id = 'pipeline-acceptance-fault'
        $faultConfig.webhook.listen_port = Get-FreePort
        $faultConfig.atlas.pipe_name = "atlas-gh-acceptance-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        $faultConfig.atlas.control_pipe_name = "$($faultConfig.atlas.pipe_name)-control"
        $faultConfig.jobs.journal_path = Join-Path $WorkRoot 'acceptance-fault-jobs.jsonl'
        $faultConfigPath = Join-Path $WorkRoot 'acceptance-fault-service.json'
        $faultConfig | ConvertTo-Json -Depth 8 |
            Set-Content -LiteralPath $faultConfigPath -Encoding utf8NoBOM
        $faultErr = Join-Path $WorkRoot 'acceptance-fault.err.txt'
        $faultAdapter = $null
        $faultService = $null
        $restartedService = $null
        $sha = 'e7' * 20
        $deliveryId = 'eeeeeeee-7777-4444-8888-eeeeeeeeeeee'
        try {
            # Earlier cases intentionally leave the main adapter with a drifted
            # policy. This recovery drill needs its own clean adapter so the
            # injected journal failure is the only cause of job interruption.
            $faultAdapter = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
                -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.atlasadapter.ps1')),
                    '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
                -RedirectStandardOutput (Join-Path $WorkRoot 'acceptance-adapter.out.txt') `
                -RedirectStandardError (Join-Path $WorkRoot 'acceptance-adapter.err.txt')
            Assert-True (Wait-For { Test-PipePresent ([string]$faultConfig.atlas.pipe_name) } 30 `
                'the acceptance adapter pipe') 'the acceptance adapter did not start'
            $faultService = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
                -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f $faultScript),
                    '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $faultRoot)) `
                -RedirectStandardOutput (Join-Path $WorkRoot 'acceptance-fault.out.txt') `
                -RedirectStandardError $faultErr
            Assert-True (Wait-For {
                (Test-Path -LiteralPath $faultErr) -and
                    (Select-String -LiteralPath $faultErr -Pattern 'reconciliation_complete' -Quiet)
            } 30 'the fault service to finish startup') 'the fault service did not start'
            $response = Wait-For {
                try { Send-Webhook -Port ([int]$faultConfig.webhook.listen_port) `
                    -Body (New-WebhookPayload $sha) -Secret $WebhookSecret -Delivery $deliveryId }
                catch [System.Net.Sockets.SocketException] {
                    if ($_.Exception.GetBaseException().SocketErrorCode -ne [System.Net.Sockets.SocketError]::ConnectionRefused) { throw }
                    $null
                }
            } 15 'the fault service to accept a delivery'
            Assert-True ($response -like 'HTTP/1.1 503*') "post-acceptance failure returned '$response'"
            Assert-True (Wait-For { $faultService.Refresh(); $faultService.HasExited } 20 `
                'the fault service to stop') 'ingress stayed live after acceptance failed'
            Assert-True ($faultService.ExitCode -ne 0) 'the fault service exited successfully'

            $journal = [string]$faultConfig.jobs.journal_path
            $accepted = Get-JournalEntry -JournalPath $journal -Sha $sha -To 'VALIDATED'
            Assert-True ($null -ne $accepted) 'the accepted job was not durable before the fault'
            $entries = @(Get-Content -LiteralPath $journal | Where-Object { $_ -match $sha })
            Assert-True ($entries.Count -eq 1) 'the failed ingress wrote more than one job record'

            $restartedService = Start-Process -FilePath 'pwsh' -PassThru -WindowStyle Hidden `
                -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f (Join-Path $IntegrationRoot 'atlasgithub.service.ps1')),
                    '-Config', ('"{0}"' -f $faultConfigPath), '-IntegrationRoot', ('"{0}"' -f $IntegrationRoot)) `
                -RedirectStandardOutput (Join-Path $WorkRoot 'acceptance-restart.out.txt') `
                -RedirectStandardError (Join-Path $WorkRoot 'acceptance-restart.err.txt')
            $completed = Wait-For {
                Get-JournalEntry -JournalPath $journal -Sha $sha -To 'COMPLETED'
            } 90 'the accepted job to recover and complete'
            Assert-True ($null -ne $completed) 'the accepted job was lost during restart'
            $redelivery = Send-Webhook -Port ([int]$faultConfig.webhook.listen_port) `
                -Body (New-WebhookPayload $sha) -Secret $WebhookSecret -Delivery $deliveryId
            Assert-True ($redelivery -like 'HTTP/1.1 202*') 'the recovered delivery was not acknowledged'
            $posts = @(Get-MockRequestList -State $mock -Method 'POST' -PathLike '*/check-runs' |
                Where-Object { $_.body -match $sha })
            Assert-True ($posts.Count -eq 1) 'recovery created duplicate Check Runs'
        } finally {
            foreach ($process in @($restartedService, $faultService, $faultAdapter)) {
                if ($null -eq $process) { continue }
                $process.Refresh()
                if (-not $process.HasExited) {
                    $process.Kill()
                    $null = $process.WaitForExit(5000)
                }
                $process.Dispose()
            }
        }
    }
}
finally {
    if ($null -ne $service) { try { $service.Kill(); $null = $service.WaitForExit(5000) } catch { } }
    if ($null -ne $adapter) { try { $adapter.Kill(); $null = $adapter.WaitForExit(5000) } catch { } }
    if ($null -ne $mock) { try { Stop-AtlasMockGitHubApi -State $mock } catch { } }
    foreach ($name in @('ATLAS_PIPELINE_APP_ID', 'ATLAS_PIPELINE_KEY', 'ATLAS_PIPELINE_WEBHOOK_SECRET', 'ATLAS_PIPELINE_PIPE_SECRET')) {
        Remove-Item -LiteralPath "env:$name" -ErrorAction SilentlyContinue
    }
    if ($env:ATLAS_PIPELINE_KEEP_WORK -eq '1') {
        # The operator keeps the work directory so that a failed run can be
        # inspected: the adapter and service logs are the first thing to read.
        Write-Host "kept work directory: $WorkRoot"
    }
    elseif (Test-Path -LiteralPath $WorkRoot) { Remove-Item -Recurse -Force $WorkRoot -ErrorAction SilentlyContinue }
}

# A run that executed no cases must never report PASS, and an unfiltered run
# must match the declared registry size so case-count drift fails loudly here
# instead of silently contradicting the documentation.
$expectedCases = 38
if ($script:Passed -eq 0) {
    Write-Host "FAIL integration pipeline: no cases ran"
    exit 1
}
if ([string]::IsNullOrWhiteSpace($OnlyCase) -and $script:Passed -ne $expectedCases) {
    Write-Host "FAIL integration pipeline: ran $($script:Passed) cases but the registry declares $expectedCases; update `$expectedCases when adding or removing a case"
    exit 1
}
Write-Host "PASS integration pipeline: $script:Passed cases"
exit 0
