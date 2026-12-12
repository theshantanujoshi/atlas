<#
.SYNOPSIS
Unit tests for the Atlas GitHub integration.

.DESCRIPTION
These tests exercise the pure logic: signature verification, redaction,
policy validation, the job state machine, the durable journal, result mapping,
check output, idempotency keys and the retry policy. They touch neither the
network nor the Atlas supervisor, and they never use a real GitHub credential.

The pipeline test lives in atlasgithub.pipeline.ps1.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$IntegrationRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../integration/github'))
Import-Module (Join-Path $PSScriptRoot 'atlasgithub.mockapi.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.policy.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.checks.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.webhook.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.service.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force

$script:Passed = 0
function Test-Case([string]$Name, [scriptblock]$Body) {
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
function Assert-Throws {
    [CmdletBinding(DefaultParameterSetName = 'Reason')]
    param(
        [Parameter(Mandatory, Position = 0)][Alias('Body')][scriptblock]$AssertionAction,
        [Parameter(Mandatory, Position = 1)][string]$Message,
        [Parameter(Mandatory, ParameterSetName = 'Reason')]
        [ValidateNotNullOrEmpty()][string]$ExpectedReason,
        [Parameter(Mandatory, ParameterSetName = 'TypeOnly')]
        [ValidateNotNullOrEmpty()][string]$TypeOnlyBecause,
        [Parameter(Mandatory, ParameterSetName = 'TypeOnly')]
        [Parameter(ParameterSetName = 'Reason')]
        [type]$ExpectedType = [System.Management.Automation.RuntimeException],
        [string]$ExpectedErrorId = ''
    )
    $failure = $null
    # PowerShell uses dynamic scope: a parameter named Body would shadow a
    # caller's byte[] $body and turn a payload negative into a binding failure.
    try { $null = & $AssertionAction } catch { $failure = $_ }
    if ($null -eq $failure) { throw $Message }
    $exception = $failure.Exception
    # Only framework failures without a stable Atlas diagnostic may use a
    # type-only assertion. Unwrap invocation wrappers, not arbitrary causes.
    if ($PSCmdlet.ParameterSetName -eq 'TypeOnly') {
        while ($exception -is [System.Management.Automation.MethodInvocationException] -and
            $null -ne $exception.InnerException) { $exception = $exception.InnerException }
    }
    if ($exception.GetType() -ne $ExpectedType) {
        throw "${Message}: expected exception $($ExpectedType.FullName), got $($exception.GetType().FullName)."
    }
    if ($PSCmdlet.ParameterSetName -eq 'Reason' -and $exception.Message -cne $ExpectedReason) {
        throw "${Message}: expected reason '$ExpectedReason', got '$($exception.Message)'."
    }
    if ($ExpectedErrorId -and $failure.FullyQualifiedErrorId -cne $ExpectedErrorId) {
        throw "${Message}: expected error id '$ExpectedErrorId', got '$($failure.FullyQualifiedErrorId)'."
    }
}
function New-JournalPath {
    return (Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-journal-$([guid]::NewGuid().ToString('N')).jsonl"))
}
function Remove-Journal([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
}

Test-Case 'negative assertions reject unrelated exceptions and wrong reasons' {
    Assert-Throws {
        Assert-Throws { throw [System.InvalidOperationException]::new('target failure') } 'wrong type guard' `
            -ExpectedReason 'target failure'
    } 'the helper accepted an unrelated exception type' `
        -ExpectedReason 'wrong type guard: expected exception System.Management.Automation.RuntimeException, got System.InvalidOperationException.'
    Assert-Throws {
        Assert-Throws { throw 'unrelated failure' } 'wrong reason guard' -ExpectedReason 'target failure'
    } 'the helper accepted an unrelated failure reason' `
        -ExpectedReason "wrong reason guard: expected reason 'target failure', got 'unrelated failure'."
    Assert-Throws {
        Assert-Throws { } 'missing failure guard' -ExpectedReason 'target failure'
    } 'the helper accepted a body that did not throw' -ExpectedReason 'missing failure guard'
}

Test-Case 'negative assertions preserve the caller payload variable' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{')
    Assert-Throws {
        if ($body -isnot [byte[]] -or [System.Text.Encoding]::UTF8.GetString($body) -cne '{') {
            throw 'the assertion helper shadowed the caller payload'
        }
        throw 'the intended payload rejection'
    } 'the helper did not exercise the caller payload' -ExpectedReason 'the intended payload rejection'
}

$Secret = 'a-test-webhook-secret-value'
$Sha = '0123456789abcdef0123456789abcdef01234567'

Test-Case 'cleartext webhook listener refuses a public bind address' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-config-$([guid]::NewGuid().ToString('N')).json")
    try {
        $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
        $config.webhook.listen_address = '0.0.0.0'
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { Get-AtlasGitHubConfig -Path $path } 'a public cleartext bind was accepted' `
            -ExpectedReason 'The cleartext webhook receiver must listen on a loopback address behind a TLS reverse proxy.'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'configured service identity refuses a well-known broad SID' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-config-$([guid]::NewGuid().ToString('N')).json")
    try {
        $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
        $config.atlas.service_sid = 'S-1-1-0'
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { Get-AtlasGitHubConfig -Path $path } 'the Everyone SID was accepted' `
            -ExpectedReason 'The atlas.service_sid value must identify a Windows account or virtual service.'
        $config.atlas.service_sid = 'S-1-5-21-1-2-3-1001'
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        $loaded = Get-AtlasGitHubConfig -Path $path
        Assert-True ($loaded.atlas.service_sid -ceq $config.atlas.service_sid) `
            'a specific service-account SID was not retained'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'VM name prefix cannot erase the job identity' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-config-$([guid]::NewGuid().ToString('N')).json")
    $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
    try {
        $config.atlas.vm_name_prefix = 'a' * 32
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { $null = Get-AtlasGitHubConfig -Path $path } `
            'a prefix that truncates away every job key was accepted' `
            -ExpectedReason 'The ''atlas.vm_name_prefix'' value must be one to seven valid VM-name characters.'
        foreach ($badPrefix in @(('a' * 8), 'a b', '../a', '')) {
            $config.atlas.vm_name_prefix = $badPrefix
            $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
            Assert-Throws { $null = Get-AtlasGitHubConfig -Path $path } `
                "the malformed VM name prefix '$badPrefix' was accepted" `
                -ExpectedReason 'The ''atlas.vm_name_prefix'' value must be one to seven valid VM-name characters.'
            Assert-Throws { $null = Get-AtlasVmName -JobKey ('1' * 32) -Prefix $badPrefix } `
                "the VM name generator accepted prefix '$badPrefix'" `
                -ExpectedReason 'The Atlas VM name prefix must be one to seven valid VM-name characters.'
        }
        $config.atlas.vm_name_prefix = 'a' * 7
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        $loaded = Get-AtlasGitHubConfig -Path $path
        $first = Get-AtlasVmName -JobKey ('1' * 32) -Prefix $loaded.atlas.vm_name_prefix
        $second = Get-AtlasVmName -JobKey ('2' * 32) -Prefix $loaded.atlas.vm_name_prefix
        Assert-True ($first -cne $second -and $first.Length -le 32 -and $second.Length -le 32) `
            'the maximum valid prefix did not preserve distinct job identities'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'adapter pipe ACL grants only named identities' {
    $serviceSid = 'S-1-5-21-1-2-3-1001'
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $security = New-AtlasPipeSecurity -ServiceSid $serviceSid
    $identities = @($security.GetAccessRules($true, $false,
        [System.Security.Principal.SecurityIdentifier]) | ForEach-Object { $_.IdentityReference.Value })
    Assert-True ($identities.Count -eq 3) 'the pipe ACL contains an unexpected principal'
    foreach ($sid in @($currentSid, 'S-1-5-18', $serviceSid)) {
        Assert-True ($identities -contains $sid) "the pipe ACL omitted $sid"
    }
    Assert-Throws { New-AtlasPipeSecurity -ServiceSid 'S-1-1-0' } `
        'the pipe ACL granted access to Everyone' `
        -ExpectedReason 'The adapter pipe service SID must identify a Windows account or virtual service.'
    Assert-True (Test-AtlasServiceIdentity -ServiceSid $currentSid) 'the service rejected its configured account'
    Assert-True (-not (Test-AtlasServiceIdentity -ServiceSid $serviceSid)) `
        'the service accepted a different account SID'
}

Test-Case 'a silent pipe client cannot wedge the bounded pipe read' {
    # A named pipe cannot time a blocking read, so a client that connects and
    # says nothing used to park the reader forever and stall every later
    # request. The bound is enforced with an asynchronous read; the read must
    # return within the deadline and the server must be re-armable.
    # The reader runs in its own process so that a regression fails fast
    # instead of hanging the whole suite.
    $name = "atlas-unit-pipe-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    $modulePath = Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1'
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-unit-pipe-$([guid]::NewGuid().ToString('N'))")
    $null = New-Item -ItemType Directory -Path $scratch -Force
    $reader = Join-Path $scratch 'reader.ps1'
    $stdout = Join-Path $scratch 'reader.out.txt'
    $stderr = Join-Path $scratch 'reader.err.txt'
    $script = @"
param([string]`$Module, [string]`$PipeName)
Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'
Import-Module `$Module -Force
`$server = Start-AtlasPipeServer -PipeName `$PipeName
`$null = `$server.WaitForConnection()
try {
    Read-AtlasPipeLine -Stream `$server -MaxBytes 65536 -TimeoutMilliseconds 3000
    'no-timeout'
} catch [System.TimeoutException] {
    if (`$_.Exception.Message -ceq 'The request line did not arrive within the control bound.') { 'timeout' }
    else { 'wrong-timeout-reason' }
} catch {
    "other:`$(`$_.Exception.GetType().Name)"
}
"@
    Set-Content -LiteralPath $reader -Value $script -Encoding utf8NoBOM
    $child = $null
    $silent = $null
    try {
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        # Start-Process does not quote its argument list, so every path that
        # can contain a space is quoted here.
        $child = Start-Process -FilePath $pwsh -PassThru -NoNewWindow `
            -ArgumentList @('-NoProfile', '-File', ('"{0}"' -f $reader), '-Module', ('"{0}"' -f $modulePath),
                            '-PipeName', ('"{0}"' -f $name)) `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $silent = [System.IO.Pipes.NamedPipeClientStream]::new('.', $name, [System.IO.Pipes.PipeDirection]::InOut)
        $silent.Connect(15000)
        if (-not $child.WaitForExit(30000)) {
            try { $child.Kill($true) } catch { }
            throw 'The bounded pipe read did not return within the control bound.'
        }
        $outcome = if (Test-Path -LiteralPath $stdout) { (Get-Content -LiteralPath $stdout -Raw).Trim() } else { '' }
        Assert-True ($outcome -eq 'timeout') "The silent pipe client was not bounded by the control deadline: '$outcome'"
    } finally {
        if ($null -ne $silent) { try { $silent.Dispose() } catch { } }
        if ($null -ne $child -and -not $child.HasExited) { try { $child.Kill($true) } catch { } }
        if ($null -ne $child) { try { $child.Dispose() } catch { } }
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
    # The adapter re-arms the pipe after a timeout. A fresh instance must be
    # creatable with the same name once the timed-out one is gone.
    $rearmed = Start-AtlasPipeServer -PipeName $name
    try {
        Assert-True ($null -ne $rearmed) 'the pipe server could not be re-armed after a bounded-read timeout'
    } finally {
        try { $rearmed.Dispose() } catch { }
    }
}

Test-Case 'the adapter does not buffer the supervisor standard error without bound' {
    # The adapter lives as long as the service does. The supervisor writes one
    # diagnostic line per failure, so redirecting its standard error into the
    # adapter accumulated every diagnostic the supervisor ever wrote, with no
    # bound. The supervisor must inherit the adapter's error stream instead,
    # and the adapter must keep no copy of it.
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $supervisor = $null
    try {
        $supervisor = New-AtlasSupervisor -SupervisorPath $pwsh -WorkingDirectory (Split-Path -Parent $pwsh)
        Assert-True (-not $supervisor.Process.StartInfo.RedirectStandardError) `
            'the adapter redirected the supervisor standard error into an unbounded buffer'
        Assert-True ($null -eq $supervisor.PSObject.Properties['StderrTask']) `
            'the adapter kept an accumulating supervisor error task'
        Assert-True ($null -eq $supervisor.PSObject.Properties['Diagnostics']) `
            'the adapter kept an accumulating supervisor diagnostic buffer'
        # The child writes to the inherited error stream and exits; the
        # adapter holds nothing and the child is never blocked.
        $supervisor.Process.StandardInput.WriteLine("[Console]::Error.WriteLine('atlas-diagnostic')")
        $supervisor.Process.StandardInput.WriteLine('exit')
        $supervisor.Process.StandardInput.Flush()
        Assert-True ($supervisor.Process.WaitForExit(30000)) 'the supervised process did not exit'
        Assert-True ($supervisor.Process.ExitCode -eq 0) `
            "the supervised process failed with exit code $($supervisor.Process.ExitCode)"
    } finally {
        if ($null -ne $supervisor) {
            try { if (-not $supervisor.Process.HasExited) { $supervisor.Process.Kill($true) } } catch { }
            try { $supervisor.Process.Dispose() } catch { }
        }
    }
}

Test-Case 'the adapter refuses a VM name that could become extra command arguments' {
    # The adapter interpolates the VM name into a whitespace-delimited
    # supervisor command, so it must reject a name the supervisor would not
    # accept. The supervisor rejects it too, but the adapter's own boundary
    # must not depend on the callee's parser.
    foreach ($name in @('x 1 2 3 4', 'x`ncreate other', 'x;y', '', ' ', '-leading', ('a' * 33), 'a/b')) {
        Assert-True (-not (Test-AtlasVmName -VmName $name)) "a malformed VM name was accepted: '$name'"
    }
    foreach ($name in @('gh-0123456789abcdef01234567', 'a', 'A.b_c-d', '0')) {
        Assert-True (Test-AtlasVmName -VmName $name) "a valid VM name was rejected: '$name'"
    }
    # The verb must refuse the name before it issues any supervisor command.
    # The fake supervisor records whatever would have been written to it.
    $memory = [System.IO.MemoryStream]::new()
    $writer = [System.IO.StreamWriter]::new($memory)
    $writer.AutoFlush = $true
    $fake = [pscustomobject]@{
        Process = [pscustomobject]@{ StandardInput = $writer; StandardOutput = $null }
    }
    Assert-Throws {
        Invoke-AtlasAdapterVerb -Verb 'submit' -VmName 'x 1 2 3 4' -WorkloadId 'atlas-ci-v1' -Supervisor $fake
    } 'a malformed VM name was not rejected by the adapter' `
        -ExpectedReason "The VM name for 'submit' is malformed."
    $written = [System.Text.Encoding]::UTF8.GetString($memory.ToArray())
    Assert-True ([string]::IsNullOrWhiteSpace($written)) "the malformed VM name still reached the supervisor: '$written'"
}

Test-Case 'adapter health refuses a supervisor error event' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $input = [System.IO.MemoryStream]::new()
    $output = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{"event":"error","message":"list failed","vms":[]}' + "`n"))
    $writer = [System.IO.StreamWriter]::new($input)
    $reader = [System.IO.StreamReader]::new($output)
    $fake = [pscustomobject]@{
        Process = [pscustomobject]@{
            HasExited = $false
            Id = 1
            StandardInput = $writer
            StandardOutput = $reader
        }
    }
    try {
        Assert-Throws {
            $null = Invoke-AtlasAdapterVerb -Verb 'health' -Supervisor $fake
        } 'the adapter reported healthy after the supervisor rejected list' `
            -ExpectedReason 'The Atlas supervisor did not return a list event.'
    } finally {
        $reader.Dispose()
        $writer.Dispose()
        $output.Dispose()
        $input.Dispose()
    }
}

Test-Case 'a job cannot be created with a malformed delivery identifier' {
    # A malformed delivery identifier is written into the first durable
    # record and makes the journal unreplayable, so it is refused at the
    # point where it is accepted.
    Assert-Throws {
        New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId '../../etc/passwd'
    } 'a malformed delivery identifier was accepted' `
        -ExpectedReason 'The delivery identifier ''../../etc/passwd'' is malformed.'
    Assert-Throws {
        New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'short'
    } 'a short delivery identifier was accepted' `
        -ExpectedReason 'The delivery identifier ''short'' is malformed.'
}

Test-Case 'integration configuration bounds workers and queued jobs' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-config-$([guid]::NewGuid().ToString('N')).json")
    try {
        $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
        $config.jobs.max_concurrent = 9
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { Get-AtlasGitHubConfig -Path $path } 'nine concurrent jobs were accepted' `
            -ExpectedReason 'The ''jobs.max_concurrent'' value must not exceed Atlas''s eight-VM admission bound.'
        $config.jobs.max_concurrent = 8
        $config.jobs.max_queue = 65
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { Get-AtlasGitHubConfig -Path $path } 'an unbounded queue was accepted' `
            -ExpectedReason 'The ''jobs.max_queue'' value must not exceed 64.'
        $config.jobs.max_queue = 64
        $config.jobs.max_report_attempts = 61
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-Throws { Get-AtlasGitHubConfig -Path $path } 'an excessive reporting retry limit was accepted' `
            -ExpectedReason 'The ''jobs.max_report_attempts'' value must be between one and 60.'
        $config.jobs.max_report_attempts = 60
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        Assert-True ((Get-AtlasGitHubConfig -Path $path).jobs.max_report_attempts -eq 60) `
            'the documented maximum reporting retry limit was rejected'
        foreach ($sizeCase in @(
            @{ property = 'max_head_bytes'; value = 4095 },
            @{ property = 'max_head_bytes'; value = 1048577 },
            @{ property = 'max_body_bytes'; value = 1023 },
            @{ property = 'max_body_bytes'; value = 16777217 }
        )) {
            $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
            $expectedReason = if ($sizeCase.property -eq 'max_head_bytes') {
                "The 'webhook.max_head_bytes' value must be between 4096 and 1048576."
            } else { "The 'webhook.max_body_bytes' value must be between 1024 and 16777216." }
            $property = [string]$sizeCase.property
            $config.webhook.$property = $sizeCase.value
            $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
            Assert-Throws { Get-AtlasGitHubConfig -Path $path } `
                "the invalid $($sizeCase.property) bound $($sizeCase.value) was accepted" `
                -ExpectedReason $expectedReason
        }
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'the GitHub API base URL cannot carry a credential over cleartext' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-config-$([guid]::NewGuid().ToString('N')).json")
    try {
        $config = Get-Content -LiteralPath (Join-Path $IntegrationRoot 'config/service.example.json') -Raw | ConvertFrom-Json
        foreach ($bad in @(
            'http://api.github.com',
            'https://user:secret@api.github.com',
            'https://api.github.com/?next=http://evil.example',
            'https://api.github.com/#fragment',
            'api.github.com',
            ('a' * 2049)
        )) {
            $expectedReason = if ($bad.Length -gt 2048) {
                "The 'github.api_base_url' value is too long."
            } elseif ($bad -eq 'api.github.com') {
                "The 'github.api_base_url' value must be an absolute URL."
            } elseif ($bad -eq 'http://api.github.com') {
                "The 'github.api_base_url' value must use HTTPS; cleartext HTTP is accepted only for a loopback test endpoint."
            } else { "The 'github.api_base_url' value must not carry credentials, a query or a fragment." }
            $config.github.api_base_url = $bad
            $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
            Assert-Throws { $null = Get-AtlasGitHubConfig -Path $path } `
                "the malformed API base URL '$bad' was accepted" `
                -ExpectedReason $expectedReason
        }
        # A loopback cleartext endpoint is the only HTTP exception, and it is
        # the endpoint the integration tests use.
        $config.github.api_base_url = 'http://127.0.0.1:18100'
        $config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        $loaded = Get-AtlasGitHubConfig -Path $path
        Assert-True ($loaded.github.api_base_url -eq 'http://127.0.0.1:18100') `
            'the loopback test endpoint was not retained'
        Assert-Throws { Invoke-AtlasRestMethod -Method 'GET' -Uri 'http://api.github.com/x' } `
            'the REST client accepted a cleartext public endpoint' `
            -ExpectedReason 'The GitHub API request URI must be an absolute HTTPS URL.'
        Assert-Throws { Invoke-AtlasRestMethod -Method 'GET' -Uri 'https://user:secret@api.github.com/x' } `
            'the REST client accepted credentials in the request URI' `
            -ExpectedReason 'The GitHub API request URI must not carry credentials or a fragment.'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'restart refuses a recovered backlog above its admission bound' {
    Assert-AtlasRecoveryCapacity -RecoveredCount 20 -MaxQueue 16 -MaxConcurrent 4
    Assert-Throws {
        Assert-AtlasRecoveryCapacity -RecoveredCount 21 -MaxQueue 16 -MaxConcurrent 4
    } 'an oversized recovery backlog was accepted' `
        -ExpectedReason 'Recovered jobs exceed the configured queue and concurrency capacity.'
}

Test-Case 'worker durably preserves a precheck failure for GitHub reporting' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'a0b0c0d0-0001'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $config = [pscustomobject]@{ atlas = [pscustomobject]@{ vm_name_prefix = 'gh' } }
        $item = [pscustomobject]@{ job = $job }
        Start-AtlasJobWorker -Item $item -Config $config -JournalPath $journal `
            -PipeSecret 'test-secret' -PolicyPath (Join-Path $IntegrationRoot 'missing-policy.json')
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed[$job.job_id].state -eq 'REPORTING_FAILED') 'the worker lost an accepted job before reporting'
        Assert-True ($replayed[$job.job_id].result.job_state -eq 'FAILED') 'the durable failure result was lost'
        Assert-True ($replayed[$job.job_id].failure_stage -eq 'worker') 'the failure stage was lost'
    } finally { Remove-Journal $journal }
}

Test-Case 'a precheck failure obtains and completes one GitHub Check Run' {
    $portProbe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $portProbe.Start()
    $port = ([System.Net.IPEndPoint]$portProbe.LocalEndpoint).Port
    $portProbe.Stop()
    $mock = Start-AtlasMockGitHubApi -Port $port
    $mock.repository_full_name = 'o/r'
    $journal = New-JournalPath
    $keyPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-app-$([guid]::NewGuid().ToString('N')).pem")
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    [System.IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
    $rsa.Dispose()
    $env:ATLAS_PRECHECK_APP_ID = '123456'
    $env:ATLAS_PRECHECK_KEY = $keyPath
    try {
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'e0b0c0d0-0001'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        Start-AtlasJobWorker -Item ([pscustomobject]@{ job = $job }) `
            -Config ([pscustomobject]@{ atlas = [pscustomobject]@{ vm_name_prefix = 'gh' } }) `
            -JournalPath $journal -PipeSecret 'test-secret' `
            -PolicyPath (Join-Path $IntegrationRoot 'missing-policy.json')
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_PRECHECK_APP_ID'; private_key_path_env = 'ATLAS_PRECHECK_KEY'
                api_base_url = $mock.base_url; api_version = '2022-11-28'
                user_agent = 'Atlas'; check_name = 'Atlas'
            }
            jobs = [pscustomobject]@{ max_report_attempts = 3; installation_cache_seconds = 0 }
        }
        $reported = Complete-AtlasJobReport -Job $job -Config $config -Result $job.result `
            -FailureStage 'worker' -JournalPath $journal
        Assert-True ($reported.state -eq 'FAILED' -and $reported.github_check_run_id -eq '4242') `
            'the accepted precheck failure did not reach GitHub'
        Assert-True ((Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs').Count -eq 1) `
            'the precheck failure did not create exactly one Check Run'
        Assert-True ((Get-AtlasMockRequest -State $mock -Method 'PATCH' -PathLike '*/check-runs/*').Count -eq 1) `
            'the precheck failure did not complete its Check Run'
        Assert-True ((Read-AtlasJournal -JournalPath $journal)[$job.job_id].state -eq 'FAILED') `
            'the reported failure was not durable'
    } finally {
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Journal $journal
        Remove-Item -LiteralPath $keyPath -Force
        Remove-Item -LiteralPath 'env:ATLAS_PRECHECK_APP_ID' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_PRECHECK_KEY' -ErrorAction SilentlyContinue
    }
}

Test-Case 'job manager stops when a worker runspace exits' {
    $shell = [PowerShell]::Create()
    $queue = New-AtlasJobQueue
    $jobs = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
    $config = [pscustomobject]@{ jobs = [pscustomobject]@{ max_concurrent = 1 } }
    $null = $shell.AddScript({
        param($ServiceModule, $Queue, $Jobs, $Config, $BadRoot)
        Import-Module $ServiceModule -Force -ErrorAction Stop
        Start-AtlasJobManager -Queue $Queue -Jobs $Jobs -Config $Config `
            -JournalPath 'unused-journal' -PipeSecret 'test-secret' -PolicyPath 'unused-policy' `
            -IntegrationRoot $BadRoot
    })
    foreach ($argument in @(
        (Join-Path $IntegrationRoot 'atlasgithub.service.psm1'), $queue, $jobs, $config,
        (Join-Path $IntegrationRoot 'missing-worker-modules')
    )) { $null = $shell.AddArgument($argument) }
    $handle = $shell.BeginInvoke()
    try {
        Assert-True ($handle.AsyncWaitHandle.WaitOne(5000)) 'the manager remained live after its worker exited'
        Assert-True ($shell.HadErrors) 'the manager did not report worker loss'
    } finally {
        if (-not $handle.IsCompleted) { $shell.Stop() }
        $shell.Dispose()
    }
}

# --------------------------------------------------------------- signatures
Test-Case 'webhook signature accepts a correct signature' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"action":"opened"}')
    $signature = Get-AtlasHmacSignature -Body $body -Secret $Secret
    Assert-True (Test-AtlasWebhookSignature -Body $body -Header $signature -Secrets @($Secret)) 'a correct signature was rejected'
}

Test-Case 'webhook signature rejects a tampered body' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"action":"opened"}')
    $signature = Get-AtlasHmacSignature -Body $body -Secret $Secret
    $tampered = [System.Text.Encoding]::UTF8.GetBytes('{"action":"closed"}')
    Assert-True (-not (Test-AtlasWebhookSignature -Body $tampered -Header $signature -Secrets @($Secret))) 'a tampered body was accepted'
}

Test-Case 'webhook signature rejects the wrong secret' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"action":"opened"}')
    $signature = Get-AtlasHmacSignature -Body $body -Secret 'a-different-secret'
    Assert-True (-not (Test-AtlasWebhookSignature -Body $body -Header $signature -Secrets @($Secret))) 'the wrong secret was accepted'
}

Test-Case 'webhook signature rejects a missing or malformed header' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"action":"opened"}')
    Assert-True (-not (Test-AtlasWebhookSignature -Body $body -Header $null -Secrets @($Secret))) 'a missing header was accepted'
    Assert-True (-not (Test-AtlasWebhookSignature -Body $body -Header 'sha1=abc' -Secrets @($Secret))) 'a malformed header was accepted'
}

Test-Case 'webhook signature accepts the previous secret during a rotation' {
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"action":"opened"}')
    $old = Get-AtlasHmacSignature -Body $body -Secret 'the-old-secret'
    $new = Get-AtlasHmacSignature -Body $body -Secret 'the-new-secret'
    Assert-True (Test-AtlasWebhookSignature -Body $body -Header $old -Secrets @('the-new-secret', 'the-old-secret')) 'the previous secret was rejected during a rotation'
    Assert-True (Test-AtlasWebhookSignature -Body $body -Header $new -Secrets @('the-new-secret', 'the-old-secret')) 'the current secret was rejected during a rotation'
    Assert-True (-not (Test-AtlasWebhookSignature -Body $body -Header $old -Secrets @('the-new-secret'))) 'the previous secret was accepted after the rotation finished'
}

Test-Case 'constant-time comparison agrees with equality' {
    Assert-True (Get-AtlasConstantTimeEquals -Left 'abcdef' -Right 'abcdef') 'equal strings were reported different'
    Assert-True (-not (Get-AtlasConstantTimeEquals -Left 'abcdef' -Right 'abcdeg')) 'different strings were reported equal'
    Assert-True (-not (Get-AtlasConstantTimeEquals -Left 'abc' -Right 'abcdef')) 'different lengths were reported equal'
}

# ---------------------------------------------------------------- redaction
Test-Case 'redaction removes credential-shaped fields' {
    Assert-True ((Get-AtlasRedactedField -Name 'installation_token' -Value 'ghs_secret') -eq '<redacted>') 'a token was not redacted'
    Assert-True ((Get-AtlasRedactedField -Name 'private_key' -Value '-----BEGIN') -eq '<redacted>') 'a private key was not redacted'
    Assert-True ((Get-AtlasRedactedField -Name 'authorization' -Value 'Bearer x') -eq '<redacted>') 'an authorization header was not redacted'
}

Test-Case 'redaction bounds long values' {
    $bounded = Get-AtlasRedactedField -Name 'diagnostic' -Value ('x' * 2000) -MaxLength 100
    Assert-True ($bounded.Length -lt 200) 'a long diagnostic was not bounded'
}

Test-Case 'structured logs carry the correlation fields and no secret' {
    # The logger writes to stderr; capture it by redirecting the stream.
    $previous = [Console]::Error
    $writer = [System.IO.StringWriter]::new()
    [Console]::SetError($writer)
    try {
        Write-AtlasLog -Level 'info' -Event 'job_queued' -Fields @{
            job_id = 'abc123'; delivery_id = 'd1'; commit_sha = $Sha
            workload_id = 'atlas-ci-v1'; installation_token = 'ghs_should_not_appear'
        }
    } finally {
        [Console]::SetError($previous)
    }
    $output = $writer.ToString()
    Assert-True ($output -notmatch 'ghs_should_not_appear') 'a token reached the log'
    Assert-True ($output -match 'job_queued') 'the event was not logged'
    Assert-True ($output -match $Sha) 'the correlation fields were not logged'
}

# ------------------------------------------------------------------- policy
Test-Case 'policy resolves a known workload' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    Assert-True ($workload.Payload -eq 'memory') 'the payload was not resolved'
    Assert-True ($workload.RamKib -eq 1024) 'the RAM size was not resolved'
    Assert-True ($workload.PolicyVersion -eq 'v1') 'the policy version was not resolved'
}

Test-Case 'policy fingerprint changes when content changes without a version bump' {
    $original = Join-Path $IntegrationRoot 'config/workloads.json'
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-policy-$([guid]::NewGuid().ToString('N')).json")
    try {
        $raw = Get-Content -LiteralPath $original -Raw
        Set-Content -LiteralPath $path -Value $raw -Encoding utf8NoBOM
        $null = Import-AtlasPolicy -Path $path
        $first = Get-AtlasPolicyFingerprint
        $policy = $raw | ConvertFrom-Json
        $policy.description = 'Same version, changed policy file.'
        $policy | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8NoBOM
        $null = Import-AtlasPolicy -Path $path
        $second = Get-AtlasPolicyFingerprint
        Assert-True ($first -match '^[0-9a-f]{64}$') 'the fingerprint is not SHA-256 hex'
        Assert-True ($first -cne $second) 'policy content changed without changing its fingerprint'
        Assert-True ((Get-AtlasPolicyVersion) -eq 'v1') 'the test unexpectedly changed the version'
    } finally {
        $null = Import-AtlasPolicy -Path $original
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'policy rejects an unknown workload' {
    Assert-Throws { Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v2' } 'an unknown workload was resolved' `
        -ExpectedReason 'Workload ''atlas-ci-v2'' is not in the policy table.'
    Assert-Throws { Resolve-AtlasWorkload -WorkloadId '../../etc/passwd' } 'a path-shaped workload id was resolved' `
        -ExpectedReason 'Workload id ''../../etc/passwd'' is not a valid identifier.'
}

Test-Case 'policy rejects a table that names an unapproved payload' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-policy-$([guid]::NewGuid().ToString('N')).json")
    @'
{ "policy_version": "v1", "workloads": [ { "id": "x", "payload": "loop", "ram_kib": 1024, "deadline_ms": 2000,
  "seed": 0, "expect": { "outcome": "halted", "failure_stage": "none", "rax": 1 }, "job_timeout_ms": 30000, "max_console_bytes": 65536 } ] }
'@ | Set-Content -LiteralPath $path -Encoding utf8NoBOM
    Assert-Throws { Import-AtlasPolicy -Path $path } 'a policy naming a fault fixture was accepted' `
        -ExpectedReason 'Workload ''x'' names payload ''loop'', which is not an approved positive workload.'
    Remove-Item -LiteralPath $path -Force
}

Test-Case 'policy rejects a table outside the Atlas limits' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-policy-$([guid]::NewGuid().ToString('N')).json")
    @'
{ "policy_version": "v1", "workloads": [ { "id": "x", "payload": "memory", "ram_kib": 999, "deadline_ms": 2000,
  "seed": 0, "expect": { "outcome": "halted", "failure_stage": "none", "rax": 1 }, "job_timeout_ms": 30000, "max_console_bytes": 65536 } ] }
'@ | Set-Content -LiteralPath $path -Encoding utf8NoBOM
    Assert-Throws { Import-AtlasPolicy -Path $path } 'a policy with unaligned RAM was accepted' `
        -ExpectedReason 'Workload ''x'' requests 999 KiB, outside Atlas''s range.'
    Remove-Item -LiteralPath $path -Force
}

Test-Case 'policy rejects an invalid outer job deadline' {
    $original = Join-Path $IntegrationRoot 'config/workloads.json'
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-policy-$([guid]::NewGuid().ToString('N')).json")
    try {
        $policy = Get-Content -LiteralPath $original -Raw | ConvertFrom-Json
        foreach ($timeout in @(0, -1, 2000, 120001)) {
            $expectedReason = if ($timeout -lt 0) {
                "Workload 'atlas-ci-v1' must declare a numeric outer job timeout."
            } else {
                "Workload 'atlas-ci-v1' requests a $timeout ms outer job timeout; it must exceed the guest deadline and be at most 120000 ms."
            }
            $policy.workloads[0].job_timeout_ms = $timeout
            $policy | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8NoBOM
            Assert-Throws { Import-AtlasPolicy -Path $path } `
                "the policy accepted an invalid outer timeout of $timeout ms" `
                -ExpectedReason $expectedReason
        }
        $null = $policy.workloads[0].PSObject.Properties.Remove('job_timeout_ms')
        $policy | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8NoBOM
        Assert-Throws { Import-AtlasPolicy -Path $path } 'the policy accepted a missing outer timeout' `
            -ExpectedReason 'Workload ''atlas-ci-v1'' must declare a numeric outer job timeout.'
    } finally {
        $null = Import-AtlasPolicy -Path $original
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'policy rejects unsupported seed and invalid result or console bounds' {
    $original = Join-Path $IntegrationRoot 'config/workloads.json'
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-policy-$([guid]::NewGuid().ToString('N')).json")
    try {
        foreach ($change in @('seed', 'outcome', 'rax', 'console', 'fractional-ram',
                'fractional-deadline', 'missing-expect')) {
            $policy = Get-Content -LiteralPath $original -Raw | ConvertFrom-Json
            $expectedReason = switch ($change) {
                'seed' { "Workload 'atlas-ci-v1' requires an unsupported seed or exceeds the expected RAX or console bound." }
                'outcome' { "Workload 'atlas-ci-v1' must expect a clean halt from an approved positive payload." }
                'rax' { "Workload 'atlas-ci-v1' must declare a numeric expected RAX value." }
                'console' { "Workload 'atlas-ci-v1' requires an unsupported seed or exceeds the expected RAX or console bound." }
                'fractional-ram' { "Workload 'atlas-ci-v1' has an invalid ram_kib value." }
                'fractional-deadline' { "Workload 'atlas-ci-v1' has an invalid deadline_ms value." }
                'missing-expect' { "Workload 'atlas-ci-v1' declares no expected outcome." }
            }
            switch ($change) {
                'seed' { $policy.workloads[0].seed = 1 }
                'outcome' { $policy.workloads[0].expect.outcome = 'failed' }
                'rax' { $policy.workloads[0].expect.rax = -1 }
                'console' { $policy.workloads[0].max_console_bytes = 65537 }
                'fractional-ram' { $policy.workloads[0].ram_kib = 1024.5 }
                'fractional-deadline' { $policy.workloads[0].deadline_ms = 2000.5 }
                'missing-expect' { $null = $policy.workloads[0].PSObject.Properties.Remove('expect') }
            }
            $policy | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8NoBOM
            Assert-Throws { Import-AtlasPolicy -Path $path } "policy accepted invalid $change semantics" `
                -ExpectedReason $expectedReason
        }
    } finally {
        $null = Import-AtlasPolicy -Path $original
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'policy request validation rejects steering fields' {
    Assert-True (Test-AtlasPolicyRequest -Request ([pscustomobject]@{ workload = 'atlas-ci-v1' })) 'a clean request was rejected'
    Assert-True (-not (Test-AtlasPolicyRequest -Request ([pscustomobject]@{ workload = 'atlas-ci-v1'; command = 'powershell.exe -c dir' }))) 'a command was accepted'
    Assert-True (-not (Test-AtlasPolicyRequest -Request ([pscustomobject]@{ workload = 'atlas-ci-v1'; executable = 'C:\x.exe' }))) 'an executable path was accepted'
    Assert-True (-not (Test-AtlasPolicyRequest -Request ([pscustomobject]@{ workload = 'atlas-ci-v1'; guest_image = 'https://attacker.example/guest.bin' }))) 'a guest image was accepted'
    Assert-True (-not (Test-AtlasPolicyRequest -Request ([pscustomobject]@{ workload = 'atlas-ci-v1'; ram_kib = 65536 }))) 'a memory size was accepted'
}

# ------------------------------------------------------------ state machine
Test-Case 'the job state machine accepts the legal path' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COLLECTING_RESULT'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COMPLETED'
    Assert-True (Test-AtlasTerminalState -State $job.state) 'the job did not reach a terminal state'
    Assert-True ($null -ne $job.finished_at) 'the job was not stamped as finished'
    Remove-Journal $journal
}

Test-Case 'the job state machine refuses an illegal transition' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    Assert-Throws { Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING' } 'an illegal transition was accepted' `
        -ExpectedReason 'Illegal job transition from ''RECEIVED'' to ''RUNNING''.'
    Remove-Journal $journal
}

Test-Case 'the job state machine refuses to leave a terminal state' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REJECTED'
    Assert-Throws { Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING' } 'a terminal job was revived' `
        -ExpectedReason 'Illegal job transition from ''REJECTED'' to ''RUNNING''.'
    Remove-Journal $journal
}

# ------------------------------------------------------------------ journal
Test-Case 'one service owns a journal until its lease is released' {
    $journal = New-JournalPath
    $lease = $null
    $replacement = $null
    try {
        $lease = Enter-AtlasJournalLease -JournalPath $journal
        Assert-Throws { $null = Enter-AtlasJournalLease -JournalPath $journal } `
            'a second service acquired the same journal' `
            -ExpectedReason 'Another Atlas GitHub service owns this job journal.'
        $lease.Dispose()
        $lease = $null
        $replacement = Enter-AtlasJournalLease -JournalPath $journal
        Assert-True ($null -ne $replacement) 'a stopped service left the journal locked'
    } finally {
        if ($null -ne $replacement) { $replacement.Dispose() }
        if ($null -ne $lease) { $lease.Dispose() }
        Remove-Item -LiteralPath ($journal + '.owner.lock') -Force -ErrorAction SilentlyContinue
    }
}

Test-Case 'offline journal preflight preserves job and legacy delivery counts' {
    $journal = New-JournalPath
    $ledger = Get-AtlasDeliveryLedgerPath -JournalPath $journal
    $preflight = [System.IO.Path]::GetFullPath((Join-Path $IntegrationRoot '../../tools/inspect-atlas-github-journal.ps1'))
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId 'aaaaaaaa-1111-2222-3333-444444444444'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REJECTED'
        Add-AtlasDeliveryRecord -LedgerPath $ledger -DeliveryId 'bbbbbbbb-1111-2222-3333-444444444444'
        $raw = & $preflight -JournalPath $journal
        $summary = $raw | ConvertFrom-Json
        Assert-True ($summary.job_count -eq 1 -and $summary.nonterminal_job_count -eq 0) `
            'the preflight did not count the terminal job'
        Assert-True ($summary.journal_delivery_count -eq 1 -and
            $summary.legacy_only_delivery_count -eq 1 -and
            $summary.accepted_delivery_count -eq 2) 'the preflight lost a delivery'
        Assert-True ($summary.identity_sha256 -match '^[0-9a-f]{64}$' -and
            $summary.delivery_sha256 -match '^[0-9a-f]{64}$') 'the preflight did not hash its identities'
        Assert-True ($raw -notmatch 'o/r|aaaaaaaa-1111|bbbbbbbb-1111') `
            'the preflight printed a repository or delivery identifier'
        $lease = Enter-AtlasJournalLease -JournalPath $journal
        try {
            Assert-Throws { $null = & $preflight -JournalPath $journal } `
                'the preflight read a journal while a service held its lease' `
                -ExpectedReason 'Another Atlas GitHub service owns this job journal.'
        } finally { $lease.Dispose() }
    } finally {
        Remove-Journal $journal
        Remove-Journal $ledger
        Remove-Journal ($journal + '.owner.lock')
    }
}

Test-Case 'offline journal preflight accepts an empty journal' {
    $journal = New-JournalPath
    $preflight = [System.IO.Path]::GetFullPath((Join-Path $IntegrationRoot '../../tools/inspect-atlas-github-journal.ps1'))
    try {
        $null = New-Item -ItemType File -Path $journal
        $summary = (& $preflight -JournalPath $journal) | ConvertFrom-Json
        Assert-True ($summary.job_count -eq 0 -and $summary.accepted_delivery_count -eq 0) `
            'the empty preflight reported an accepted job or delivery'
        Assert-True ($summary.identity_sha256 -ceq `
            'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855') `
            'the empty identity digest was not SHA-256 of an empty stream'
    } finally {
        Remove-Journal $journal
        Remove-Journal ($journal + '.owner.lock')
    }
}

Test-Case 'offline journal compaction archives transitions without losing identities' {
    $journal = New-JournalPath
    $ledger = Get-AtlasDeliveryLedgerPath -JournalPath $journal
    $archive = $null
    $compactor = [System.IO.Path]::GetFullPath((Join-Path $IntegrationRoot '../../tools/compact-atlas-github-journal.ps1'))
    try {
        $job = New-AtlasJob -JobKey ('f' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId 'ffffffff-1111-2222-3333-444444444444'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $null = Add-AtlasJobDelivery -JournalPath $journal -Job $job -DeliveryId 'eeeeeeee-1111-2222-3333-444444444444'
        Add-AtlasDeliveryRecord -LedgerPath $ledger -DeliveryId 'dddddddd-1111-2222-3333-444444444444'
        $originalHash = (Get-FileHash -LiteralPath $journal -Algorithm SHA256).Hash.ToLowerInvariant()
        $result = (& $compactor -JournalPath $journal) | ConvertFrom-Json
        $archive = [string]$result.archive_path
        Assert-True ($result.job_count -eq 1 -and $result.legacy_delivery_count -eq 1) `
            'compaction changed job or legacy delivery counts'
        Assert-True ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $originalHash) `
            'compaction did not preserve the byte-for-byte original journal'
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed.Count -eq 1 -and $replayed[('f' * 32)].state -eq 'QUEUED' -and
            @($replayed[('f' * 32)].delivery_ids).Count -eq 2) `
            'compaction lost state or accepted deliveries'
        Assert-True (@(Get-Content -LiteralPath $journal).Count -eq 1) 'compaction retained superseded transitions'
        $null = Update-AtlasJobState -JournalPath $journal -Job $replayed[('f' * 32)] -To 'REPORTING_FAILED' `
            -Result ([pscustomobject]@{ job_state = 'FAILED'; outcome = 'failed' })
        Assert-True ((Read-AtlasJournal -JournalPath $journal)[('f' * 32)].state -eq 'REPORTING_FAILED') `
            'a transition after compaction did not replay'
    } finally {
        Remove-Journal $journal
        Remove-Journal $ledger
        Remove-Journal ($journal + '.owner.lock')
        if ($archive) { Remove-Journal $archive }
    }
}

Test-Case 'the journal replays into the same job state' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $replayed = Read-AtlasJournal -JournalPath $journal
    Assert-True ($replayed.Contains('key1')) 'the replay lost the job'
    Assert-True ($replayed['key1'].state -eq 'QUEUED') 'the replay returned the wrong state'
    Assert-True ($replayed['key1'].commit_sha -eq $Sha) 'the replay changed the commit SHA'
    Remove-Journal $journal
}

Test-Case 'legacy uncertain create replays with a no-repost marker' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('9' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId '99999999-1111-2222-3333-444444444444'
        $job.state = 'CHECK_CREATING'
        $null = $job.PSObject.Properties.Remove('check_create_attempted')
        $entry = [ordered]@{ at = [DateTimeOffset]::UtcNow.ToString('o'); job_id = $job.job_id; job = $job }
        [System.IO.File]::WriteAllText($journal, ($entry | ConvertTo-Json -Compress -Depth 8) + "`n")
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed[('9' * 32)].check_create_attempted -eq $true) `
            'a legacy uncertain create could POST a duplicate Check Run'
    } finally { Remove-Journal $journal }
}

Test-Case 'concurrent workers append complete distinct journal records' {
    $journal = New-JournalPath
    $modulePath = Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1'
    try {
        1..8 | ForEach-Object -Parallel {
            $ErrorActionPreference = 'Stop'
            Import-Module $using:modulePath -Force
            $worker = $_
            for ($i = 0; $i -lt 40; $i++) {
                $key = "$worker-$i"
                Add-AtlasJournalEntry -JournalPath $using:journal -Entry @{
                    job_id = $key
                    job = @{
                        job_id = $key; state = 'QUEUED'; delivery_ids = @()
                        installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                        commit_sha = 'a' * 40; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
                    }
                }
            }
        } -ThrottleLimit 8
        $lines = @([System.IO.File]::ReadAllLines($journal))
        Assert-True ($lines.Count -eq 320) "expected 320 journal records, got $($lines.Count)"
        $keys = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($line in $lines) {
            $entry = $line | ConvertFrom-Json
            Assert-True ($null -ne $entry.job) 'a journal record was torn or malformed'
            Assert-True ($keys.Add([string]$entry.job_id)) 'two records share an identity'
        }
    } finally { Remove-Journal $journal }
}

Test-Case 'concurrent deliveries to one job remain durable and replayable' {
    $journal = New-JournalPath
    $modulePath = Join-Path $IntegrationRoot 'atlasgithub.jobs.psm1'
    try {
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId '00000000'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        1..9 | ForEach-Object -Parallel {
            $ErrorActionPreference = 'Stop'
            Import-Module $using:modulePath -Force
            if ($_ -eq 9) {
                foreach ($state in @('STARTING', 'RUNNING', 'COLLECTING_RESULT', 'COMPLETED')) {
                    $null = Update-AtlasJobState -JournalPath $using:journal -Job $using:job -To $state
                }
                return
            }
            for ($i = 0; $i -lt 20; $i++) {
                $id = '{0:x8}-{1:x8}' -f $_, $i
                $null = Add-AtlasJobDelivery -JournalPath $using:journal -Job $using:job -DeliveryId $id
            }
        } -ThrottleLimit 9
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True (@($replayed[$job.job_id].delivery_ids).Count -eq 161) `
            'a concurrent delivery was lost from the journal'
        Assert-True (@($job.delivery_ids).Count -eq 161) `
            'a concurrent delivery was lost from the live job'
        Assert-True ($replayed[$job.job_id].state -eq 'COMPLETED' -and $job.state -eq 'COMPLETED') `
            'a concurrent delivery overwrote the job transition'
    } finally { Remove-Journal $journal }
}

Test-Case 'a failed journal write leaves in-memory job state unchanged' {
    $unwritableJournal = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-journal-dir-$([guid]::NewGuid().ToString('N'))")
    $null = New-Item -ItemType Directory -Path $unwritableJournal
    try {
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
            -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        Assert-Throws {
            Update-AtlasJobState -JournalPath $unwritableJournal -Job $job -To 'VALIDATED'
        } 'a journal write to a directory unexpectedly succeeded' `
            -ExpectedType ([System.UnauthorizedAccessException]) -TypeOnlyBecause 'Writing a directory is denied by the filesystem; its message is localized.'
        Assert-True ($job.state -eq 'RECEIVED') 'a failed write advanced the in-memory state'
        Assert-Throws {
            Add-AtlasJobDelivery -JournalPath $unwritableJournal -Job $job -DeliveryId 'd2d2d2d2'
        } 'a delivery append to a directory unexpectedly succeeded' `
            -ExpectedType ([System.UnauthorizedAccessException]) -TypeOnlyBecause 'Writing a directory is denied by the filesystem; its message is localized.'
        Assert-True (@($job.delivery_ids).Count -eq 1) 'a failed write added an in-memory delivery'
        $job.state = 'REPORTING_FAILED'
        Assert-Throws {
            Add-AtlasReportRetry -JournalPath $unwritableJournal -Job $job
        } 'a retry append to a directory unexpectedly succeeded' `
            -ExpectedType ([System.UnauthorizedAccessException]) -TypeOnlyBecause 'Writing a directory is denied by the filesystem; its message is localized.'
        Assert-True ($job.retry_count -eq 0) 'a failed write incremented the in-memory retry count'
    } finally { Remove-Item -LiteralPath $unwritableJournal -Force }
}

Test-Case 'an interrupted final journal line cannot corrupt the next record' {
    $journal = New-JournalPath
    try {
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'first'; job = @{
                job_id = 'first'; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        [System.IO.File]::AppendAllText($journal, '{"job_id":"interrupted"')
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'second'; job = @{
                job_id = 'second'; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        $lines = @([System.IO.File]::ReadAllLines($journal))
        Assert-True ($lines.Count -eq 2) 'an interrupted tail was retained or joined with a new record'
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed.Contains('first') -and $replayed.Contains('second')) 'a valid record was lost during tail repair'
    } finally { Remove-Journal $journal }
}

Test-Case 'a complete final record that lost only its newline is still durable' {
    # A torn write that loses exactly the final newline byte leaves a
    # complete, parseable record. It is durable evidence: the replay must
    # keep it, and the next append must re-terminate it rather than
    # destroying it.
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'aaaaaaaa-1111-2222-3333-444444444444'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $text = [System.IO.File]::ReadAllText($journal)
        Assert-True ($text.EndsWith("`n")) 'the journal did not end with a record terminator'
        [System.IO.File]::WriteAllText($journal, $text.Substring(0, $text.Length - 1))
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed.Contains('a' * 32)) 'the unterminated final record was dropped from the replay'
        Assert-True ([string]$replayed[('a' * 32)].state -eq 'QUEUED') `
            "the last durable transition was lost: $([string]$replayed[('a' * 32)].state)"
        # The next append must not destroy the record either.
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'b' * 32; job = @{
                job_id = 'b' * 32; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        $after = Read-AtlasJournal -JournalPath $journal
        Assert-True ($after.Contains('a' * 32) -and $after.Contains('b' * 32)) `
            'the next append destroyed the unterminated final record'
        Assert-True ([string]$after[('a' * 32)].state -eq 'QUEUED') `
            'the next append changed the state of the unterminated final record'
    } finally { Remove-Journal $journal }
}

Test-Case 'a complete final delivery record that lost only its newline is still durable' {
    $ledger = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-ledger-$([guid]::NewGuid().ToString('N')).jsonl")
    try {
        Add-AtlasDeliveryRecord -LedgerPath $ledger -DeliveryId 'delivery-one' -JobId 'job-one'
        $text = [System.IO.File]::ReadAllText($ledger)
        [System.IO.File]::WriteAllText($ledger, $text.Substring(0, $text.Length - 1))
        $seen = Read-AtlasDeliveryLedger -LedgerPath $ledger
        Assert-True ($seen.Contains('delivery-one')) 'the unterminated final delivery record was dropped'
        Add-AtlasDeliveryRecord -LedgerPath $ledger -DeliveryId 'delivery-two' -JobId 'job-two'
        $after = Read-AtlasDeliveryLedger -LedgerPath $ledger
        Assert-True ($after.Contains('delivery-one') -and $after.Contains('delivery-two')) `
            'the next ledger append destroyed the unterminated final record'
    } finally { Remove-Item -LiteralPath $ledger -Force -ErrorAction SilentlyContinue }
}

Test-Case 'journal replay refuses corruption before the final line' {
    $journal = New-JournalPath
    try {
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'first'; job = @{
                job_id = 'first'; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        [System.IO.File]::AppendAllText($journal, '{not-json}' + "`n")
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'second'; job = @{
                job_id = 'second'; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } 'a corrupt middle record was silently skipped' `
            -ExpectedReason 'The job journal contains a malformed complete record.'
    } finally { Remove-Journal $journal }
}

Test-Case 'journal replay refuses inconsistent state transitions' {
    foreach ($case in @(
        @{ from = 'RECEIVED'; to = 'VALIDATED'; snapshot = 'VALIDATED' },
        @{ from = 'VALIDATED'; to = 'RUNNING'; snapshot = 'RUNNING' },
        @{ from = 'VALIDATED'; to = 'QUEUED'; snapshot = 'VALIDATED' }
    )) {
        $journal = New-JournalPath
        try {
            $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
                -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
                -PolicyVersion 'v1' -EventType 'check_suite' `
                -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
            $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
            $snapshot = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
            $expectedReason = if ($case.from -eq 'RECEIVED') {
                'The job journal contains a discontinuous state transition.'
            } else { 'The job journal contains an invalid state transition.' }
            $snapshot.state = $case.snapshot
            Add-AtlasJournalEntry -JournalPath $journal -Entry @{
                job_id = $job.job_id; from = $case.from; to = $case.to; job = $snapshot
            }
            Assert-Throws { Read-AtlasJournal -JournalPath $journal } `
                "journal replay accepted $($case.from) -> $($case.to) with snapshot $($case.snapshot)" `
                -ExpectedReason $expectedReason
        } finally { Remove-Journal $journal }
    }
}

Test-Case 'journal replay refuses a revived terminal job' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REJECTED'
        $snapshot = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $snapshot.state = 'QUEUED'
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = $job.job_id; from = 'REJECTED'; to = 'QUEUED'; job = $snapshot
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } 'replay revived a rejected job' `
            -ExpectedReason 'The job journal contains an invalid state transition.'
    } finally { Remove-Journal $journal }
}

Test-Case 'journal replay refuses a changed or removed Check Run ID' {
    foreach ($replacement in @($null, '4243')) {
        $journal = New-JournalPath
        try {
            $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
                -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
                -PolicyVersion 'v1' -EventType 'check_suite' `
                -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
            $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
            $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
            $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
            $snapshot = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
            $snapshot.state = 'RUNNING'
            $snapshot.github_check_run_id = $replacement
            Add-AtlasJournalEntry -JournalPath $journal -Entry @{
                job_id = $job.job_id; from = 'STARTING'; to = 'RUNNING'; job = $snapshot
            }
            Assert-Throws { Read-AtlasJournal -JournalPath $journal } `
                'journal replay changed an assigned Check Run ID' `
                -ExpectedReason 'The job journal changed an assigned Check Run identifier.'
        } finally { Remove-Journal $journal }
    }
}

Test-Case 'journal replay refuses a record with conflicting job identities' {
    $journal = New-JournalPath
    try {
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = 'outer'; job = @{
                job_id = 'inner'; state = 'QUEUED'; delivery_ids = @()
                installation_id = '1'; repository_id = '2'; repository_full_name = 'o/r'
                commit_sha = $Sha; workload_id = 'atlas-ci-v1'; policy_version = 'v1'; event_type = 'check_suite'
            }
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } 'a conflicting job identity was accepted' `
            -ExpectedReason 'The job journal contains a conflicting job record.'
    } finally { Remove-Journal $journal }
}

Test-Case 'journal replay refuses a changed commit for the same job' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $changed = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        # Keep the transition valid so replay reaches the targeted identity/delivery check.
        $changed.state = 'QUEUED'
        $changed.commit_sha = 'f' * 40
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = $job.job_id; from = 'VALIDATED'; to = 'QUEUED'; job = $changed
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } `
            'a later record changed the immutable commit SHA' `
            -ExpectedReason 'The job journal changed an immutable job identity.'
    } finally { Remove-Journal $journal }
}

Test-Case 'journal replay refuses a changed policy fingerprint' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -PolicyFingerprint ('a' * 64) -EventType 'check_suite' `
            -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $changed = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        # Keep the transition valid so replay reaches the targeted identity/delivery check.
        $changed.state = 'QUEUED'
        $changed.policy_fingerprint = 'b' * 64
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = $job.job_id; from = 'VALIDATED'; to = 'QUEUED'; job = $changed
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } `
            'a later record changed the accepted policy identity' `
            -ExpectedReason 'The job journal changed an immutable job identity.'
    } finally { Remove-Journal $journal }
}

Test-Case 'journal replay refuses removal of an accepted delivery' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('a' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $changed = $job | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        # Keep the transition valid so replay reaches the targeted identity/delivery check.
        $changed.state = 'QUEUED'
        $changed.delivery_ids = @()
        Add-AtlasJournalEntry -JournalPath $journal -Entry @{
            job_id = $job.job_id; from = 'VALIDATED'; to = 'QUEUED'; job = $changed
        }
        Assert-Throws { Read-AtlasJournal -JournalPath $journal } `
            'a later record removed a previously accepted delivery' `
            -ExpectedReason 'The job journal removed an accepted delivery.'
    } finally { Remove-Journal $journal }
}

Test-Case 'a crash before dispatch recovers validated and queued jobs' {
    $journal = New-JournalPath
    try {
        foreach ($state in @('VALIDATED', 'QUEUED')) {
            $key = if ($state -eq 'VALIDATED') { 'a' * 32 } else { 'b' * 32 }
            $job = New-AtlasJob -JobKey $key -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
                -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId $key
            $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
            if ($state -eq 'QUEUED') { $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED' }
        }
        $replayed = Read-AtlasJournal -JournalPath $journal
        $config = [pscustomobject]@{ atlas = [pscustomobject]@{ pipe_name = 'unused'; vm_name_prefix = 'gh' } }
        $recovered = Invoke-AtlasJobReconciliation -Jobs $replayed -Config $config -JournalPath $journal `
            -PipeSecret 'unused' -PolicyPath (Join-Path $IntegrationRoot 'config/workloads.json')
        Assert-True ($recovered.Count -eq 2) 'a pre-dispatch job was lost during recovery'
        Assert-True (@($recovered | Where-Object { $_.job_id -eq ('a' * 32) }).Count -eq 1) 'the validated job was lost'
        Assert-True (@($recovered | Where-Object { $_.job_id -eq ('b' * 32) }).Count -eq 1) 'the queued job was lost'
    } finally { Remove-Journal $journal }
}

Test-Case 'a crash during Check Run creation preserves the no-repost marker' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('c' * 32) -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
            -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'CHECK_CREATING'
        $replayed = Read-AtlasJournal -JournalPath $journal
        $config = [pscustomobject]@{ atlas = [pscustomobject]@{ pipe_name = 'unused'; vm_name_prefix = 'gh' } }
        $recovered = Invoke-AtlasJobReconciliation -Jobs $replayed -Config $config -JournalPath $journal `
            -PipeSecret 'unused' -PolicyPath (Join-Path $IntegrationRoot 'config/workloads.json')
        Assert-True ($recovered.Count -eq 1) 'the uncertain create was lost'
        Assert-True ($recovered[0].state -eq 'CHECK_CREATING') 'the no-repost marker was cleared'
        Assert-True (-not (Test-AtlasJobTransition -From 'CHECK_CREATING' -To 'QUEUED')) `
            'an uncertain create could be requeued as a fresh job'
    } finally { Remove-Journal $journal }
}

Test-Case 'recovery keeps a missing collected result reportable' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('7' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' `
            -DeliveryId '77777777-1111-2222-3333-444444444444'
        foreach ($state in @('VALIDATED', 'QUEUED', 'STARTING', 'RUNNING', 'COLLECTING_RESULT')) {
            $job = Update-AtlasJobState -JournalPath $journal -Job $job -To $state
        }
        $jobs = Read-AtlasJournal -JournalPath $journal
        $config = [pscustomobject]@{
            atlas = [pscustomobject]@{ pipe_name = 'atlas-unit-unavailable'; vm_name_prefix = 'gh' }
            github = [pscustomobject]@{ app_id_env = 'ATLAS_UNIT_NO_APP'; private_key_path_env = 'ATLAS_UNIT_NO_KEY' }
        }
        $null = Invoke-AtlasJobReconciliation -Jobs $jobs -Config $config -JournalPath $journal `
            -PipeSecret 'unused' -PolicyPath (Join-Path $IntegrationRoot 'config/workloads.json')
        $replayed = Read-AtlasJournal -JournalPath $journal
        Assert-True ($replayed[('7' * 32)].state -eq 'REPORTING_FAILED' -and
            $replayed[('7' * 32)].result.job_state -eq 'SUPERVISOR_LOST') `
            'recovery lost the GitHub reporting path for a missing result'
    } finally { Remove-Journal $journal }
}

Test-Case 'a duplicate delivery is detected' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    Assert-True (Test-AtlasJobDelivered -Job $job -DeliveryId 'd1d1d1d1') 'a known delivery was not detected'
    Assert-True (-not (Test-AtlasJobDelivered -Job $job -DeliveryId 'd2d2d2d2')) 'an unknown delivery was reported as known'
    Remove-Journal $journal
}

Test-Case 'a transition does not clear the check run identifier or the diagnostic reference' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
    Assert-True ($job.github_check_run_id -eq '4242') "the check run identifier was cleared: '$($job.github_check_run_id)'"
    $replayed = Read-AtlasJournal -JournalPath $journal
    Assert-True ($replayed['key1'].github_check_run_id -eq '4242') 'the journal lost the check run identifier'
    Remove-Journal $journal
}

Test-Case 'a durable result whose report failed can be recorded and reported later' {
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key1' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COLLECTING_RESULT'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REPORTING_FAILED'
    Assert-True ($job.state -eq 'REPORTING_FAILED') "the job state was $($job.state)"
    Assert-True (Test-AtlasTerminalState -State 'REPORTING_FAILED') 'a reporting failure is not a terminal state'
    $job = Add-AtlasReportRetry -JournalPath $journal -Job $job
    $replayed = Read-AtlasJournal -JournalPath $journal
    Assert-True ($replayed['key1'].retry_count -eq 1) 'the report retry was not durable'
    # The reconciliation path reports it and the job may then complete.
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COMPLETED'
    Assert-True ($job.state -eq 'COMPLETED') "the job state was $($job.state)"
    Remove-Journal $journal
}

Test-Case 'report retries back off and cap journal pressure during an outage' {
    $delays = @(0..8 | ForEach-Object { Get-AtlasReportRetryDelaySeconds -RetryCount $_ })
    Assert-True ($delays[0] -eq 10) 'the first report retry is delayed too long'
    Assert-True ($delays[1] -eq 20 -and $delays[2] -eq 40) 'early retry delays do not double'
    Assert-True ($delays[7] -eq 900 -and $delays[8] -eq 900) 'retry delay has no fifteen-minute cap'
    Assert-True ((Get-AtlasReportRetryDelaySeconds -RetryCount ([int]::MaxValue)) -eq 900) `
        'a large durable retry count escaped the cap'
}

Test-Case 'exhausted reporting retries are abandoned without losing the result' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey 'key-abandon' -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'a0b0c0d0-0003'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $result = [pscustomobject]@{
            job_state = 'FAILED'; outcome = 'failed'; vm_lifecycle = 'stopped'
            guest_result = 'failed'; resource_policy = 'within policy'
            cleanup = 'released'; failure_stage = 'run'
        }
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COLLECTING_RESULT' `
            -Result $result -FailureStage 'run'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REPORTING_FAILED' `
            -Result $result -FailureStage 'run'
        for ($i = 0; $i -lt 3; $i++) {
            $job = Add-AtlasReportRetry -JournalPath $journal -Job $job
        }
        $config = [pscustomobject]@{
            jobs = [pscustomobject]@{ max_report_attempts = 3 }
            github = [pscustomobject]@{ app_id_env = 'ATLAS_ABSENT_ABANDON_APP_ID' }
        }
        $returned = Complete-AtlasJobReport -Job $job -Config $config -Result $result `
            -FailureStage 'run' -JournalPath $journal
        Assert-True ($returned.state -eq 'REPORT_ABANDONED') `
            "the exhausted report ended in '$($returned.state)'"
        $replayed = Read-AtlasJournal -JournalPath $journal
        $durable = $replayed[$job.job_id]
        Assert-True ($durable.state -eq 'REPORT_ABANDONED') 'the terminal state was not durable'
        Assert-True ($durable.result.job_state -eq 'FAILED') 'the durable result was lost'
        Assert-True ($durable.retry_count -eq 3) 'the attempt count was lost'
    } finally { Remove-Journal $journal }
}

Test-Case 'a reporting failure can end as a cancellation' {
    # A job that was cancelled while its result was durable, and whose
    # report then failed, must still be able to reach its real outcome.
    $journal = New-JournalPath
    $job = New-AtlasJob -JobKey 'key2' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
        -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'COLLECTING_RESULT'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'REPORTING_FAILED'
    $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'CANCELLED'
    Assert-True ($job.state -eq 'CANCELLED') "the job state was $($job.state)"
    Remove-Journal $journal
}

Test-Case 'a job refuses a malformed commit SHA' {
    Assert-Throws {
        New-AtlasJob -JobKey 'k' -InstallationId '1' -RepositoryId '2' -RepositoryFullName 'o/r' `
            -CommitSha 'main' -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1' -EventType 'push' -DeliveryId 'd1d1d1d1'
    } 'a branch name was accepted as a commit SHA' `
        -ExpectedReason 'The commit SHA ''main'' is not a full 40-character SHA.'
}

# ------------------------------------------------------------ result mapping
Test-Case 'a halted guest with the expected result completes the job' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $snapshot = [pscustomobject]@{
        state = 'stopped'; outcome = 'halted'; failure_stage = 'none'; rax = 1; output_hex = ''; diagnostic = ''
    }
    $result = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot
    Assert-True ($result.job_state -eq 'COMPLETED') "the job state was $($result.job_state)"
    Assert-True ($result.guest_result -eq 'matched') 'the guest result was not matched'
}

Test-Case 'a halted guest with the wrong result fails the job' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $snapshot = [pscustomobject]@{
        state = 'stopped'; outcome = 'halted'; failure_stage = 'none'; rax = 99; output_hex = ''; diagnostic = ''
    }
    $result = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot
    Assert-True ($result.job_state -eq 'FAILED') "the job state was $($result.job_state)"
    Assert-True ($result.failure_stage -eq 'guest_result') "the failure stage was $($result.failure_stage)"
}

Test-Case 'zero RAX is an enforced expectation and console bytes are bounded' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $workload.ExpectRax = [uint32]0
    $workload.MaxConsoleBytes = [uint32]1
    $snapshot = [pscustomobject]@{
        state = 'stopped'; outcome = 'halted'; failure_stage = 'none'; rax = 1; output_hex = '00'
    }
    Assert-True (-not ((Test-AtlasWorkloadExpectation -Workload $workload -Snapshot $snapshot).matched)) `
        'a nonzero RAX matched an expected zero'
    $snapshot.rax = 0
    $snapshot.output_hex = '0000'
    Assert-True (-not ((Test-AtlasWorkloadExpectation -Workload $workload -Snapshot $snapshot).matched)) `
        'console output exceeded the policy without failure'
    $snapshot.output_hex = '00'
    Assert-True ((Test-AtlasWorkloadExpectation -Workload $workload -Snapshot $snapshot).matched) `
        'valid zero RAX and one-byte output did not match'
}

Test-Case 'a failed guest keeps the Atlas failure stage' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $snapshot = [pscustomobject]@{
        state = 'failed'; outcome = 'failed'; failure_stage = 'run'; rax = 0; diagnostic = 'Execution deadline exceeded'
    }
    $result = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot
    Assert-True ($result.job_state -eq 'FAILED') "the job state was $($result.job_state)"
    Assert-True ($result.failure_stage -eq 'run') "the failure stage was $($result.failure_stage)"
}

Test-Case 'a cancelled guest is only cancelled when cancellation was requested' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $snapshot = [pscustomobject]@{
        state = 'stopped'; outcome = 'canceled'; failure_stage = 'none'; rax = 0; diagnostic = 'Host stop requested'
    }
    $cancelled = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot -CancellationRequested $true
    Assert-True ($cancelled.job_state -eq 'CANCELLED') "the job state was $($cancelled.job_state)"
    $unexpected = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot -CancellationRequested $false
    Assert-True ($unexpected.job_state -eq 'FAILED') "an unexpected cancellation was reported as $($unexpected.job_state)"
}

Test-Case 'a missing snapshot is a supervisor loss' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $result = Resolve-AtlasJobResult -Workload $workload -Snapshot $null
    Assert-True ($result.job_state -eq 'SUPERVISOR_LOST') "the job state was $($result.job_state)"
}

Test-Case 'a job timeout cannot be reported as guest success' {
    $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
    $snapshot = [pscustomobject]@{ state = 'stopped'; outcome = 'halted'; failure_stage = 'none'; rax = 1; output_hex = '' }
    $result = Resolve-AtlasJobResult -Workload $workload -Snapshot $snapshot -TimedOut $true
    Assert-True ($result.job_state -eq 'TIMED_OUT') 'a timed-out job was reported as success'
    Assert-True ($result.outcome -eq 'timed_out') 'the timeout outcome was not sanitized'
}

# ------------------------------------------------------------------- checks
Test-Case 'check conclusions never map an infrastructure failure to success' {
    foreach ($state in @('REJECTED', 'FAILED', 'WORKER_LOST', 'SUPERVISOR_LOST')) {
        Assert-True ((Get-AtlasCheckConclusion -State $state) -eq 'failure') "the state $state did not map to failure"
    }
    Assert-True ((Get-AtlasCheckConclusion -State 'COMPLETED') -eq 'success') 'a completed job did not map to success'
    Assert-True ((Get-AtlasCheckConclusion -State 'TIMED_OUT') -eq 'timed_out') 'a timeout did not map to timed_out'
    Assert-True ((Get-AtlasCheckConclusion -State 'CANCELLED') -eq 'cancelled') 'a cancellation did not map to cancelled'
}

Test-Case 'check output is bounded and carries no credential' {
    $job = [pscustomobject]@{ workload_id = 'atlas-ci-v1'; commit_sha = $Sha; policy_version = 'v1'; state = 'FAILED' }
    $output = Format-AtlasCheckOutput -Job $job -Result ([pscustomobject]@{
        job_state = 'FAILED'
        outcome = 'failed'; vm_lifecycle = 'failed'; guest_result = 'failed'
        resource_policy = 'within policy'; cleanup = 'released'
    }) -FailureStage 'run' -Diagnostic ('ghs_private_secret' + ('z' * 5000))
    Assert-True ($output.Length -lt 1200) 'the check output was not bounded'
    Assert-True ($output -match 'Failure stage: run') 'the failure stage was not reported'
    Assert-True ($output -notmatch 'ghs_private_secret') 'an untrusted diagnostic reached the Check Run'
}

Test-Case 'a reporting retry publishes the durable result, not the transient state' {
    $job = [pscustomobject]@{ workload_id = 'atlas-ci-v1'; commit_sha = $Sha; policy_version = 'v1'; state = 'REPORTING_FAILED' }
    $output = Format-AtlasCheckOutput -Job $job -Result ([pscustomobject]@{
        job_state = 'CANCELLED'
        outcome = 'cancelled'; vm_lifecycle = 'stopped'; guest_result = 'cancelled'
        resource_policy = 'within policy'; cleanup = 'released'
    })
    Assert-True ($output -match 'Result:     CANCELLED') "the output named the wrong result: $output"
    Assert-True ($output -notmatch 'REPORTING_FAILED') 'the output named the transient reporting state'
}

# -------------------------------------------------------------- idempotency
Test-Case 'the job key is stable for the same work and differs for a new commit' {
    $a = Get-AtlasJobKey -RepositoryId '2' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
    $b = Get-AtlasJobKey -RepositoryId '2' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
    $c = Get-AtlasJobKey -RepositoryId '2' -CommitSha ('ffffffffffffffffffffffffffffffffffffffff') -WorkloadId 'atlas-ci-v1' -PolicyVersion 'v1'
    Assert-True ($a -eq $b) 'the same work produced different keys'
    Assert-True ($a -ne $c) 'a different commit produced the same key'
    Assert-True ($a.Length -eq 32) 'the key length is not fixed'
}

# -------------------------------------------------------------------- retry
function Get-FreePort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

Test-Case 'the REST client rejects an oversized response from headers' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/oversize-announced" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 1 -TimeoutSeconds 2
        Assert-True ($response.StatusCode -eq 0) 'an oversized response retained a usable HTTP status'
        Assert-True ($response.TransportError -match 'size limit') `
            'the oversized response was not rejected by its declared length'
        Assert-True ([string]::IsNullOrEmpty($response.Body)) 'the oversized body was returned'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client bounds a response without Content-Length' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/oversize-streamed" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 1 -TimeoutSeconds 5
        Assert-True ($response.StatusCode -eq 0) 'an oversized streamed response retained a usable HTTP status'
        Assert-True ($response.TransportError -match 'size limit') `
            'a response without Content-Length bypassed the byte limit'
        Assert-True ([string]::IsNullOrEmpty($response.Body)) 'the oversized body was returned'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'an oversized 404 cannot be mistaken for an absent Check Run' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/oversize-not-found" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 1 -TimeoutSeconds 2
        Assert-True ($response.StatusCode -eq 0) 'the oversized 404 was treated as a real absence'
        Assert-True ($response.TransportError -match 'size limit') 'the size violation was lost'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client retries a server error and then succeeds' {
    # The retry is exercised against real HTTP, not against a stubbed
    # function, so that the status codes and the headers are the ones the
    # provider would really send.
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 1
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/test-retry" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 4 -InitialBackoffSeconds 0.05
        Assert-True ($response.StatusCode -eq 200) "the final status was $($response.StatusCode)"
        $requests = Get-AtlasMockRequest -State $mock -Method 'GET'
        Assert-True ($requests.Count -eq 2) "the client made $($requests.Count) requests"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client does not retry an authentication failure' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 401
        $mock.failure_count = 10
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/test-retry" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 4 -InitialBackoffSeconds 0.05
        Assert-True ($response.StatusCode -eq 401) "the final status was $($response.StatusCode)"
        $requests = Get-AtlasMockRequest -State $mock -Method 'GET'
        Assert-True ($requests.Count -eq 1) "the client made $($requests.Count) requests"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client retries a rate limit and then succeeds' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 429
        $mock.failure_count = 1
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/test-retry" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 4 -InitialBackoffSeconds 0.05
        Assert-True ($response.StatusCode -eq 200) "the final status was $($response.StatusCode)"
        $requests = Get-AtlasMockRequest -State $mock -Method 'GET'
        Assert-True ($requests.Count -eq 2) "the client made $($requests.Count) requests"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client gives up after the attempt limit' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 100
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/test-retry" `
            -Headers @{ 'User-Agent' = 'Atlas' } -MaxAttempts 3 -InitialBackoffSeconds 0.05
        Assert-True ($response.StatusCode -eq 503) "the final status was $($response.StatusCode)"
        $requests = Get-AtlasMockRequest -State $mock -Method 'GET'
        Assert-True ($requests.Count -eq 3) "the client made $($requests.Count) requests"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'background reporting API calls can use a single bounded attempt' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 503
        $mock.failure_count = 100
        Assert-Throws {
            Get-AtlasInstallationToken -Jwt 'test-jwt' -InstallationId '987654' `
                -ApiBaseUrl $mock.base_url -MaxAttempts 1 -TimeoutSeconds 1
        } 'token minting ignored the one-attempt budget' `
            -ExpectedReason 'Minting an installation access token failed with HTTP 503.'
        Assert-Throws {
            Get-AtlasRepositoryMetadata -RepositoryFullName 'atlas-example/atlas-example' `
                -Token 'test-token' -ApiBaseUrl $mock.base_url -MaxAttempts 1 -TimeoutSeconds 1
        } 'repository metadata ignored the one-attempt budget' `
            -ExpectedReason 'Reading repository metadata failed with HTTP 503.'
        Assert-Throws {
            Complete-AtlasCheckRun -RepositoryFullName 'atlas-example/atlas-example' `
                -CheckRunId 4242 -Conclusion 'failure' -Title 'test' -Summary 'test' `
                -Token 'test-token' -ApiBaseUrl $mock.base_url -MaxAttempts 1 -TimeoutSeconds 1
        } 'Check completion ignored the one-attempt budget' `
            -ExpectedReason 'Completing the check run failed with HTTP 503.'
        $requests = Get-AtlasMockRequest -State $mock
        Assert-True ($requests.Count -eq 3) "background API wrappers made $($requests.Count) requests"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client reports a network interruption after bounded attempts' {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "http://127.0.0.1:$port/disconnected" `
        -MaxAttempts 2 -TimeoutSeconds 1 -InitialBackoffSeconds 0.05
    Assert-True ($response.StatusCode -eq 0) 'a failed connection looked like an HTTP success'
    Assert-True (-not [string]::IsNullOrWhiteSpace([string]$response.TransportError)) 'the transport failure was not recorded'
}

Test-Case 'a conflicting check update is not treated as a successful report' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_status = 409
        $mock.failure_count = 1
        $mock.failure_method = 'PATCH'
        $mock.failure_path_like = '*/check-runs/*'
        Assert-Throws {
            Complete-AtlasCheckRun -RepositoryFullName 'o/r' -CheckRunId 4242 `
                -Conclusion 'failure' -Title 'failed' -Summary 'infrastructure failure' `
                -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
        } 'a conflicting update was accepted as success' `
            -ExpectedReason 'Completing the check run failed with HTTP 409.'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'a Check Run identity check rejects every mismatched binding' {
    $jobId = '0123456789abcdef0123456789abcdef'
    $base = [pscustomobject]@{
        id = 4242; head_sha = $Sha; name = 'Atlas'; external_id = $jobId
        status = 'queued'; app = @{ id = 123456 }
    }
    $params = @{
        CheckRun = $base; CommitSha = $Sha; JobId = $jobId
        CheckName = 'Atlas'; AppId = 123456
    }
    Assert-True (Test-AtlasCheckRunIdentity @params) 'the matching run was rejected'
    $differentCommit = $base.PSObject.Copy()
    $differentCommit.head_sha = ('b' * 40)
    Assert-True (-not (Test-AtlasCheckRunIdentity @params -CheckRun $differentCommit)) `
        'a run for another commit was accepted'
    $differentJob = $base.PSObject.Copy()
    $differentJob.external_id = ('c' * 32)
    Assert-True (-not (Test-AtlasCheckRunIdentity @params -CheckRun $differentJob)) `
        'a run for another job was accepted'
    $differentName = $base.PSObject.Copy()
    $differentName.name = 'Another check'
    Assert-True (-not (Test-AtlasCheckRunIdentity @params -CheckRun $differentName)) `
        'a run with another name was accepted'
    $differentApp = $base.PSObject.Copy()
    $differentApp.app = @{ id = 999999 }
    Assert-True (-not (Test-AtlasCheckRunIdentity @params -CheckRun $differentApp)) `
        'a run owned by another App was accepted'
    $completed = $base.PSObject.Copy()
    $completed.status = 'completed'
    Assert-True (-not (Test-AtlasCheckRunIdentity @params -CheckRun $completed)) `
        'a completed run was reattached for execution'
    Assert-True (Test-AtlasCheckRunIdentity @params -CheckRun $completed -AllowCompleted) `
        'a completed run was rejected for a report retry'
}

Test-Case 'a Check Run lookup treats only a 404 as absent' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $missing = Get-AtlasCheckRun -RepositoryFullName 'o/r' -CheckRunId 9999 `
            -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
        Assert-True ($null -eq $missing) 'a 404 did not mean the run is absent'
        foreach ($status in @(401, 403, 409)) {
            $mock.failure_mode = 'error'
            $mock.failure_status = $status
            $mock.failure_count = 10
            $mock.failure_method = 'GET'
            $mock.failure_path_like = '*/check-runs/9999'
            Assert-Throws {
                Get-AtlasCheckRun -RepositoryFullName 'o/r' -CheckRunId 9999 `
                    -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
            } "HTTP $status was treated as an absent Check Run" `
                -ExpectedReason "Reading the check run failed with HTTP $status."
        }
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'the REST client refuses to follow a redirect with its credential' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $response = Invoke-AtlasRestMethod -Method 'GET' -Uri "$($mock.base_url)/redirect-test" `
            -Headers @{ 'Authorization' = 'Bearer a-secret'; 'User-Agent' = 'Atlas' } `
            -MaxAttempts 1 -TimeoutSeconds 2
        # PowerShell may surface a refused redirect either as the 302 response
        # or as a transport failure, depending on the host. Both are a refusal;
        # neither may become a followed request.
        Assert-True ($response.StatusCode -in @(0, 302)) "the redirect became status $($response.StatusCode)"
        if ($response.StatusCode -eq 0) {
            Assert-True (-not [string]::IsNullOrWhiteSpace([string]$response.TransportError)) `
                'a refused redirect lost its failure reason'
        }
        $requests = Get-AtlasMockRequest -State $mock
        Assert-True ($requests.Count -eq 1) "the client followed the redirect ($($requests.Count) requests)"
        $stolen = Get-AtlasMockRequest -State $mock -PathLike '/stolen'
        Assert-True ($stolen.Count -eq 0) 'the credential was sent to the redirect target'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'a queued Check Run can be recovered by immutable job identity' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $params = @{
            RepositoryFullName = 'o/r'; CommitSha = $Sha; CheckName = 'Atlas'
            JobId = '0123456789abcdef0123456789abcdef'; AppId = 123456
            Token = 'a-test-installation-token'; ApiBaseUrl = $mock.base_url
        }
        $missing = Find-AtlasCheckRunByJobId @params
        Assert-True ($null -eq $missing) 'a nonexistent Check Run was found'
        $id = New-AtlasCheckRun -RepositoryFullName 'o/r' -CommitSha $Sha -CheckName 'Atlas' `
            -JobId $params.JobId -Token $params.Token -ApiBaseUrl $mock.base_url
        Assert-True ($id -eq 4242) 'the mock did not create the Check Run'
        $found = Find-AtlasCheckRunByJobId @params
        Assert-True ($found -eq $id) 'the prior Check Run was not recovered'
        $post = (Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs')[0]
        Assert-True (($post.body | ConvertFrom-Json).external_id -ceq $params.JobId) 'the job ID was not sent to GitHub'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'an uncertain Check Run create survives delayed lookup visibility' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $jobId = '0123456789abcdef0123456789abcdef'
        $id = New-AtlasCheckRun -RepositoryFullName 'o/r' -CommitSha $Sha -CheckName 'Atlas' `
            -JobId $jobId -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
        $mock.hidden_check_run_sha = $Sha
        $mock.hidden_check_run_lookups = 2
        $found = Find-AtlasCheckRunByJobId -RepositoryFullName 'o/r' -CommitSha $Sha `
            -CheckName 'Atlas' -JobId $jobId -AppId 123456 `
            -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url `
            -VisibilityAttempts 3 -VisibilityDelayMilliseconds 10
        Assert-True ($found -eq $id) 'the prior Check Run was lost during a visibility delay'
        $gets = Get-AtlasMockRequest -State $mock -Method 'GET' -PathLike '*/commits/*/check-runs?*'
        Assert-True ($gets.Count -eq 3) "the lookup made $($gets.Count) reads instead of three"
        $posts = Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs'
        Assert-True ($posts.Count -eq 1) 'the delayed run triggered another POST'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'a failed Check Run creation is never retried blindly' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $mock.failure_mode = 'error'
        $mock.failure_method = 'POST'
        $mock.failure_path_like = '*/check-runs'
        $mock.failure_status = 503
        $mock.failure_count = 10
        Assert-Throws {
            New-AtlasCheckRun -RepositoryFullName 'o/r' -CommitSha $Sha -CheckName 'Atlas' `
                -JobId '0123456789abcdef0123456789abcdef' `
                -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
        } 'a failed create was accepted' `
            -ExpectedReason 'Creating the check run failed with HTTP 503.'
        $posts = Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs'
        Assert-True ($posts.Count -eq 1) "a non-idempotent POST was retried $($posts.Count) times"
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'an ambiguous or unavailable Check Run lookup fails closed' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        $params = @{
            RepositoryFullName = 'o/r'; CommitSha = $Sha; CheckName = 'Atlas'
            JobId = '0123456789abcdef0123456789abcdef'; AppId = 123456
            Token = 'a-test-installation-token'; ApiBaseUrl = $mock.base_url
        }
        $null = New-AtlasCheckRun -RepositoryFullName 'o/r' -CommitSha $Sha -CheckName 'Atlas' `
            -JobId $params.JobId -Token $params.Token -ApiBaseUrl $mock.base_url
        $null = New-AtlasCheckRun -RepositoryFullName 'o/r' -CommitSha $Sha -CheckName 'Atlas' `
            -JobId $params.JobId -Token $params.Token -ApiBaseUrl $mock.base_url
        Assert-Throws { Find-AtlasCheckRunByJobId @params } 'duplicate remote runs were accepted' `
            -ExpectedReason 'More than one Check Run matches this Atlas job.'
        $mock.check_runs.Clear()
        $mock.check_runs.Add([pscustomobject]@{
            id = 4242; head_sha = $Sha; name = 'Atlas'; external_id = $params.JobId
            status = 'completed'; app = @{ id = 123456 }
        })
        Assert-Throws { Find-AtlasCheckRunByJobId @params } 'a completed remote run was reused' `
            -ExpectedReason 'A matching Check Run is no longer queued.'
        $mock.failure_mode = 'error'
        $mock.failure_method = 'GET'
        $mock.failure_path_like = '*/commits/*/check-runs?*'
        $mock.failure_status = 403
        $mock.failure_count = 1
        Assert-Throws { Find-AtlasCheckRunByJobId @params } 'a failed lookup allowed creation' `
            -ExpectedReason 'Looking up a prior check run failed with HTTP 403.'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

Test-Case 'Check Run recovery searches beyond the first API page' {
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    try {
        for ($i = 0; $i -lt 100; $i++) {
            $mock.check_runs.Add([pscustomobject]@{
                id = (5000 + $i); head_sha = $Sha; name = 'Atlas'
                external_id = "other-job-$i"; status = 'queued'; app = @{ id = 123456 }
            })
        }
        $mock.check_runs.Add([pscustomobject]@{
            id = 4242; head_sha = $Sha; name = 'Atlas'
            external_id = '0123456789abcdef0123456789abcdef'; status = 'queued'
            app = @{ id = 123456 }
        })
        $found = Find-AtlasCheckRunByJobId -RepositoryFullName 'o/r' -CommitSha $Sha `
            -CheckName 'Atlas' -JobId '0123456789abcdef0123456789abcdef' `
            -AppId 123456 -Token 'a-test-installation-token' -ApiBaseUrl $mock.base_url
        Assert-True ($found -eq 4242) 'a run on the second page was missed'
        $gets = Get-AtlasMockRequest -State $mock -Method 'GET' -PathLike '*/commits/*/check-runs?*'
        Assert-True ($gets.Count -eq 2) 'the lookup did not stop at the final page'
    } finally { Stop-AtlasMockGitHubApi -State $mock }
}

# ------------------------------------------------------------ secret rotation
Test-Case 'the secret pair carries the previous secret only during a rotation' {
    $env:ATLAS_UNIT_SECRET = 'the-current-secret'
    $env:ATLAS_UNIT_PREVIOUS = 'the-previous-secret'
    try {
        $pair = Get-AtlasSecretPair -EnvironmentVariable 'ATLAS_UNIT_SECRET' -PreviousEnvironmentVariable 'ATLAS_UNIT_PREVIOUS'
        Assert-True ($pair.Count -eq 2) "the pair holds $($pair.Count) secrets"
        Assert-True ($pair[0] -eq 'the-current-secret') 'the current secret is not first'
        Assert-True (Test-AtlasAnySecret -Candidate 'the-previous-secret' -Secrets $pair) 'the previous secret was rejected'
        Assert-True (-not (Test-AtlasAnySecret -Candidate 'an-unrelated-secret' -Secrets $pair)) 'an unrelated secret was accepted'

        # The rotation is finished: the previous secret is gone.
        $env:ATLAS_UNIT_PREVIOUS = ''
        $single = Get-AtlasSecretPair -EnvironmentVariable 'ATLAS_UNIT_SECRET' -PreviousEnvironmentVariable 'ATLAS_UNIT_PREVIOUS'
        Assert-True ($single.Count -eq 1) "the pair holds $($single.Count) secrets"
        Assert-True (-not (Test-AtlasAnySecret -Candidate 'the-previous-secret' -Secrets $single)) 'the previous secret was still accepted'
    } finally {
        Remove-Item -LiteralPath 'env:ATLAS_UNIT_SECRET' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_UNIT_PREVIOUS' -ErrorAction SilentlyContinue
    }
}

# -------------------------------------------------------- delivery recovery
Test-Case 'accepted delivery replays from the job journal without a ledger' {
    $journal = New-JournalPath
    $delivery = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    try {
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId $delivery
        $null = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        Assert-True (-not (Test-Path -LiteralPath (Get-AtlasDeliveryLedgerPath -JournalPath $journal))) `
            'the test unexpectedly created a separate ledger'
        $seen = Get-AtlasRecoveredDeliveries -Jobs (Read-AtlasJournal -JournalPath $journal)
        Assert-True ($seen.Count -eq 1 -and $seen.Contains($delivery)) `
            'the accepted delivery was not recovered from the durable job record'
    } finally { Remove-Journal $journal }
}

Test-Case 'recovery refuses one delivery assigned to two jobs' {
    $delivery = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    $first = New-AtlasJob -JobKey ('e' * 32) -InstallationId '987654' -RepositoryId '555111' `
        -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
        -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId $delivery
    $second = New-AtlasJob -JobKey ('f' * 32) -InstallationId '987654' -RepositoryId '555111' `
        -RepositoryFullName 'o/r' -CommitSha ('f' * 40) -WorkloadId 'atlas-ci-v1' `
        -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId $delivery
    Assert-Throws { Get-AtlasRecoveredDeliveries -Jobs @{ first = $first; second = $second } } `
        'one delivery was assigned to conflicting jobs' `
        -ExpectedReason 'The job journal assigns one delivery to conflicting jobs.'
}

# ---------------------------------------------------------- legacy ledger
Test-Case 'the delivery ledger records a delivery once' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-ledger-$([guid]::NewGuid().ToString('N')).jsonl")
    try {
        $seen = Read-AtlasDeliveryLedger -LedgerPath $path
        Assert-True ($seen.Count -eq 0) 'a missing ledger was not empty'
        Add-AtlasDeliveryRecord -LedgerPath $path -DeliveryId 'delivery-1' -JobId 'job-1'
        Add-AtlasDeliveryRecord -LedgerPath $path -DeliveryId 'delivery-2' -JobId 'job-2'
        $seen = Read-AtlasDeliveryLedger -LedgerPath $path
        Assert-True ($seen.Count -eq 2) "the ledger holds $($seen.Count) deliveries"
        Assert-True ($seen.Contains('delivery-1')) 'the first delivery is missing'
        Assert-True (-not $seen.Contains('delivery-3')) 'an unknown delivery is present'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'delivery replay refuses a corrupt complete record' {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-ledger-$([guid]::NewGuid().ToString('N')).jsonl")
    try {
        Add-AtlasDeliveryRecord -LedgerPath $path -DeliveryId 'delivery-1' -JobId 'job-1'
        [System.IO.File]::AppendAllText($path, '{not-json}' + "`n")
        Add-AtlasDeliveryRecord -LedgerPath $path -DeliveryId 'delivery-2' -JobId 'job-2'
        Assert-Throws { Read-AtlasDeliveryLedger -LedgerPath $path } 'corrupt delivery history was silently skipped' `
            -ExpectedReason 'The delivery ledger contains a malformed complete record.'
    } finally {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

# ------------------------------------------------------------- payload limits
Test-Case 'the webhook reader refuses a body larger than the limit' {
    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{}'))
    Assert-Throws {
        Read-AtlasHttpBody -Stream $stream -Headers @{ 'Content-Length' = '4096' } -MaxBytes 16
    } 'an oversized body was accepted' `
        -ExpectedReason 'The request body is too large.'
    $stream.Dispose()
}

Test-Case 'the webhook reader refuses chunked transfer encoding' {
    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{}'))
    Assert-Throws {
        Read-AtlasHttpBody -Stream $stream -Headers @{ 'Content-Length' = '2'; 'Transfer-Encoding' = 'chunked' } -MaxBytes 4096
    } 'a chunked body was accepted' `
        -ExpectedReason 'Chunked transfer encoding is not accepted.'
    $stream.Dispose()
}

Test-Case 'the webhook reader refuses a request without a content length' {
    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{}'))
    Assert-Throws {
        Read-AtlasHttpBody -Stream $stream -Headers @{} -MaxBytes 4096
    } 'a body without a content length was accepted' `
        -ExpectedReason 'The request does not declare a Content-Length.'
    $stream.Dispose()
}

Test-Case 'the webhook reader refuses a malformed content length' {
    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{}'))
    Assert-Throws {
        Read-AtlasHttpBody -Stream $stream -Headers @{ 'Content-Length' = 'not a number' } -MaxBytes 4096
    } 'a malformed content length was accepted' `
        -ExpectedReason 'The Content-Length is malformed.'
    $stream.Dispose()
}

Test-Case 'the webhook reader refuses a repeated header' {
    Assert-Throws {
        ConvertTo-AtlasHttpRequest -Head "POST /webhook HTTP/1.1`r`nHost: a`r`nHost: b`r`n`r`n"
    } 'a repeated header was accepted' `
        -ExpectedReason 'A request header is repeated.'
}

Test-Case 'the webhook reader accepts a case-insensitive content length' {
    $head = "POST /webhook HTTP/1.1`r`nHost: example`r`ncontent-length: 2`r`n`r`n"
    $request = ConvertTo-AtlasHttpRequest -Head $head
    $stream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes('{}'))
    try {
        $body = Read-AtlasHttpBody -Stream $stream -Headers $request.Headers -MaxBytes 16
        Assert-True ($body.Length -eq 2) "the body length was $($body.Length)"
    } finally {
        $stream.Dispose()
    }
}

# ------------------------------------------------------------ payload contents
function New-WebhookRequest([string]$Sha, [string]$Event = 'check_suite') {
    $payload = @{
        action = 'requested'
        installation = @{ id = 987654 }
        repository = @{ id = 555111; full_name = 'atlas-example/atlas-example' }
        check_suite = @{ head_sha = $Sha }
    } | ConvertTo-Json -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $signature = Get-AtlasHmacSignature -Body $bytes -Secret $Secret
    $headers = @{
        'X-Hub-Signature-256' = $signature
        'X-GitHub-Event' = $Event
        'X-GitHub-Delivery' = 'abcdef01-2345-6789-abcd-ef0123456789'
    }
    return [pscustomobject]@{ Headers = $headers; Body = $bytes }
}

Test-Case 'a signed payload becomes a job request' {
    $request = New-WebhookRequest -Sha $Sha
    $jobRequest = Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
        -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    Assert-True ($jobRequest.kind -eq 'workload') "the kind was $($jobRequest.kind)"
    Assert-True ($jobRequest.commit_sha -eq $Sha) 'the commit SHA was changed'
    Assert-True ($jobRequest.workload_id -eq 'atlas-ci-v1') 'the workload identifier was changed'
    Assert-True ($jobRequest.repository_id -eq '555111') 'the repository identifier was changed'
}

Test-Case 'a webhook delivery identifier must be a UUID' {
    $request = New-WebhookRequest -Sha $Sha
    $request.Headers['X-GitHub-Delivery'] = 'd1d1d1d1'
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a short legacy delivery identifier was accepted from the network' `
        -ExpectedReason 'The delivery identifier is malformed.'
    $request.Headers['X-GitHub-Delivery'] = 'abcdef01-2345-6789-abcd-ef012345678'
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a truncated UUID was accepted from the network' `
        -ExpectedReason 'The delivery identifier is malformed.'
}

Test-Case 'a delivery with GitHub header casing becomes a job request' {
    $request = New-WebhookRequest -Sha $Sha
    $head = "POST /webhook HTTP/1.1`r`n" +
        "Host: example`r`n" +
        "X-Github-Event: check_suite`r`n" +
        "X-Github-Delivery: abcdef01-2345-6789-abcd-ef0123456789`r`n" +
        "X-Hub-Signature-256: $($request.Headers['X-Hub-Signature-256'])`r`n" +
        "Content-Length: $($request.Body.Length)`r`n`r`n"
    $parsed = ConvertTo-AtlasHttpRequest -Head $head
    $jobRequest = Get-AtlasWebhookJobRequest -Headers $parsed.Headers -Body $request.Body `
        -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    Assert-True ($jobRequest.kind -eq 'workload') "the kind was $($jobRequest.kind)"
    Assert-True ($jobRequest.commit_sha -eq $Sha) 'the commit SHA was changed'
}

Test-Case 'a completed check suite does not create a job' {
    $request = New-WebhookRequest -Sha $Sha
    $body = [System.Text.Encoding]::UTF8.GetBytes((
        [System.Text.Encoding]::UTF8.GetString($request.Body) -replace '"requested"', '"completed"'))
    $request.Headers['X-Hub-Signature-256'] = Get-AtlasHmacSignature -Body $body -Secret $Secret
    $jobRequest = Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
        -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    Assert-True ($jobRequest.kind -eq 'ignored_check_suite') 'a completed suite created a job'
}

Test-Case 'pull request webhooks are outside the least privilege event scope' {
    $request = New-WebhookRequest -Sha $Sha -Event 'pull_request'
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a pull request event was accepted without its required permission' `
        -ExpectedReason 'The ''pull_request'' event is not accepted.'
}

Test-Case 'a payload whose commit is not a full SHA is refused' {
    $request = New-WebhookRequest -Sha 'abc1234'
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a short commit SHA was accepted' `
        -ExpectedReason 'The commit SHA is malformed.'
}

Test-Case 'a signed malformed JSON payload is refused' {
    $request = New-WebhookRequest -Sha $Sha
    $body = [System.Text.Encoding]::UTF8.GetBytes('{')
    $request.Headers['X-Hub-Signature-256'] = Get-AtlasHmacSignature -Body $body -Secret $Secret
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a malformed signed payload was accepted' `
        -ExpectedType ([System.ArgumentException]) -ExpectedErrorId 'System.ArgumentException,Microsoft.PowerShell.Commands.ConvertFromJsonCommand' -TypeOnlyBecause 'ConvertFrom-Json supplies parser text that varies by PowerShell version and locale.'
}

Test-Case 'a signed payload with a malformed installation identifier is refused' {
    $request = New-WebhookRequest -Sha $Sha
    # Preserve valid JSON so rejection reaches installation identity validation.
    $payload = [System.Text.Encoding]::UTF8.GetString($request.Body) | ConvertFrom-Json
    $payload.installation.id = '../secret'
    $body = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 6 -Compress))
    $request.Headers['X-Hub-Signature-256'] = Get-AtlasHmacSignature -Body $body -Secret $Secret
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a malformed installation identifier was accepted' `
        -ExpectedReason 'The installation identifier is malformed.'
}

Test-Case 'a payload whose repository name is malformed is refused' {
    $request = New-WebhookRequest -Sha $Sha
    $request.Headers['X-GitHub-Delivery'] = 'abcdef01-2345-6789-abcd-ef0123456789'
    $body = [System.Text.Encoding]::UTF8.GetBytes(
        '{"action":"requested","installation":{"id":1},"repository":{"id":2,"full_name":"not a repository"},"check_suite":{"head_sha":"' + $Sha + '"}}')
    $signature = Get-AtlasHmacSignature -Body $body -Secret $Secret
    $request.Headers['X-Hub-Signature-256'] = $signature
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'a malformed repository name was accepted' `
        -ExpectedReason 'The repository name is malformed.'
}

Test-Case 'repository path segments cannot be dot or dot-dot' {
    foreach ($fullName in @('../atlas', 'owner/..', './atlas', 'owner/.')) {
        $request = New-WebhookRequest -Sha $Sha
        $payload = [System.Text.Encoding]::UTF8.GetString($request.Body) | ConvertFrom-Json
        $payload.repository.full_name = $fullName
        $body = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 6 -Compress))
        $request.Headers['X-Hub-Signature-256'] = Get-AtlasHmacSignature -Body $body -Secret $Secret
        Assert-Throws {
            Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $body `
                -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
        } "repository path '$fullName' was accepted" -ExpectedReason 'The repository name is malformed.'
    }
}

Test-Case 'an installation event is acknowledged without creating work' {
    $payload = @{ action = 'created'; installation = @{ id = 987654 } } | ConvertTo-Json -Depth 4 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $signature = Get-AtlasHmacSignature -Body $bytes -Secret $Secret
    $headers = @{
        'X-Hub-Signature-256' = $signature
        'X-GitHub-Event' = 'installation'
        'X-GitHub-Delivery' = 'abcdef01-2345-6789-abcd-ef0123456789'
    }
    $jobRequest = Get-AtlasWebhookJobRequest -Headers $headers -Body $bytes -Secrets @($Secret) -WorkloadId ''
    Assert-True ($jobRequest.kind -eq 'installation') "the kind was $($jobRequest.kind)"
}

Test-Case 'a signed ping is acknowledged without creating work' {
    $payload = @{ zen = 'Keep it logically awesome.'; hook_id = 1 } | ConvertTo-Json -Depth 3 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $headers = @{
        'X-Hub-Signature-256' = Get-AtlasHmacSignature -Body $bytes -Secret $Secret
        'X-GitHub-Event' = 'ping'
        'X-GitHub-Delivery' = 'abcdef01-2345-6789-abcd-ef0123456789'
    }
    $jobRequest = Get-AtlasWebhookJobRequest -Headers $headers -Body $bytes -Secrets @($Secret) -WorkloadId ''
    Assert-True ($jobRequest.kind -eq 'ping') "the kind was $($jobRequest.kind)"
}

Test-Case 'an unsigned ping is refused' {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"zen":"Keep it logically awesome."}')
    $headers = @{
        'X-Hub-Signature-256' = 'sha256=' + ('0' * 64)
        'X-GitHub-Event' = 'ping'
        'X-GitHub-Delivery' = 'abcdef01-2345-6789-abcd-ef0123456789'
    }
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $headers -Body $bytes -Secrets @($Secret) -WorkloadId ''
    } 'an unsigned ping was accepted' `
        -ExpectedReason 'The webhook signature did not verify.'
}

Test-Case 'an event outside the allowlist is refused' {
    $request = New-WebhookRequest -Sha $Sha -Event 'workflow_run'
    Assert-Throws {
        Get-AtlasWebhookJobRequest -Headers $request.Headers -Body $request.Body `
            -Secrets @($Secret) -WorkloadId 'atlas-ci-v1'
    } 'an event outside the allowlist was accepted' `
        -ExpectedReason 'The ''workflow_run'' event is not accepted.'
}

# --------------------------------------------------------------- cancellation
Test-Case 'concurrent first access creates one shared state' {
    $key = 'AtlasGitHub.SharedState'
    $previous = [AppDomain]::CurrentDomain.GetData($key)
    [AppDomain]::CurrentDomain.SetData($key, $null)
    $modulePath = Join-Path $IntegrationRoot 'atlasgithub.common.psm1'
    $barrier = [System.Threading.Barrier]::new(16)
    $seen = [System.Collections.Concurrent.ConcurrentBag[object]]::new()
    try {
        1..16 | ForEach-Object -Parallel {
            $ErrorActionPreference = 'Stop'
            Import-Module $using:modulePath -Force
            if (-not ($using:barrier).SignalAndWait(30000)) { throw 'The shared-state barrier timed out.' }
            ($using:seen).Add((Get-AtlasSharedState))
        } -ThrottleLimit 16
        $states = @($seen.ToArray())
        Assert-True ($states.Count -eq 16) 'a runspace did not obtain shared state'
        foreach ($state in $states) {
            Assert-True ([object]::ReferenceEquals($states[0], $state)) `
                'concurrent first access created separate shared states'
        }
    } finally {
        $barrier.Dispose()
        [AppDomain]::CurrentDomain.SetData($key, $previous)
    }
}

Test-Case 'the shared state is visible in another runspace' {
    # The workers run in their own runspaces, so the cancellation registry and
    # the token cache have to live somewhere that a runspace shares. The
    # AppDomain's data slot is that place, and this test proves it.
    $state = Get-AtlasSharedState
    $shell = [PowerShell]::Create()
    $null = $shell.AddScript({ param($Key) [AppDomain]::CurrentDomain.GetData($Key) })
    $null = $shell.AddArgument('AtlasGitHub.SharedState')
    $handle = $shell.BeginInvoke()
    try {
        Assert-True ($handle.AsyncWaitHandle.WaitOne(10000)) 'the other runspace did not answer'
        $seen = $shell.EndInvoke($handle)[0]
    } finally { $shell.Dispose() }
    Assert-True ($null -ne $seen) 'the shared state was not visible in the other runspace'
    Assert-True ($seen.Cancellations -is [System.Collections.Concurrent.ConcurrentDictionary[string, bool]]) 'the shared state is not the expected one'
}

Test-Case 'a cancellation request is recorded and read back' {
    $jobId = 'a' * 32
    $unknownId = 'b' * 32
    $jobs = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
    $job = New-AtlasJob -JobKey $jobId -InstallationId '1' -RepositoryId '2' `
        -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
        -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId '00000000'
    $job.state = 'QUEUED'
    $jobs[$jobId] = $job
    Assert-True (-not (Test-AtlasJobCancelled -JobId $jobId)) 'a job was cancelled before it was asked'
    Assert-Throws { Request-AtlasJobCancellation -JobId $unknownId -Jobs $jobs } `
        'an unknown job reserved an unbounded cancellation entry' `
        -ExpectedReason 'The job does not exist.'
    Assert-True (-not (Test-AtlasJobCancelled -JobId $unknownId)) `
        'an unknown cancellation entered the registry'
    try {
        $null = Request-AtlasJobCancellation -JobId $jobId -Jobs $jobs
        Assert-True (Test-AtlasJobCancelled -JobId $jobId) 'the cancellation was not recorded'
        $job.state = 'COMPLETED'
        Assert-Throws { Request-AtlasJobCancellation -JobId $jobId -Jobs $jobs } `
            'a terminal job accepted a new cancellation' `
            -ExpectedReason 'The job is already terminal.'
    } finally {
        $removed = $false
        $null = (Get-AtlasSharedState).Cancellations.TryRemove($jobId, [ref]$removed)
    }
}

Test-Case 'a cancellation request is durable across journal replay' {
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey 'key-cancel' -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'a0b0c0d0-0004'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        Assert-True (Add-AtlasCancelRequest -JournalPath $journal -Job $job) `
            'the durable cancellation was not recorded'
        Assert-True (Test-AtlasJobCancellationRequested -Job $job) `
            'the in-memory job did not observe the cancellation'
        $replayed = Read-AtlasJournal -JournalPath $journal
        $durable = $replayed[$job.job_id]
        Assert-True (Test-AtlasJobCancellationRequested -Job $durable) `
            'the cancellation was lost across journal replay'
        Assert-True ($durable.github_check_run_id -eq '4242') `
            'the cancellation cleared the Check Run identity'
        Assert-True (-not (Add-AtlasCancelRequest -JournalPath $journal -Job $durable)) `
            'a duplicate cancellation appended another record'
    } finally { Remove-Journal $journal }
}

# --------------------------------------------------------------- app tokens
Test-Case 'the App JWT is a well formed RS256 token' {
    # A throwaway key pair generated for this test. It is not a GitHub key and
    # grants nothing.
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-key-$([guid]::NewGuid().ToString('N')).pem")
    try {
        [System.IO.File]::WriteAllText($path, $rsa.ExportRSAPrivateKeyPem())
        $jwt = New-AtlasAppJwt -PrivateKeyPath $path -AppId '12345'
        $parts = $jwt.Split('.')
        Assert-True ($parts.Count -eq 3) 'the token does not have three parts'
        $header = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String(
            $parts[0].Replace('-', '+').Replace('_', '/').PadRight($parts[0].Length + ((4 - $parts[0].Length % 4) % 4), '='))) | ConvertFrom-Json
        Assert-True ($header.alg -eq 'RS256') "the token algorithm is $($header.alg)"
        $payload = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String(
            $parts[1].Replace('-', '+').Replace('_', '/').PadRight($parts[1].Length + ((4 - $parts[1].Length % 4) % 4), '='))) | ConvertFrom-Json
        Assert-True ($payload.iss -eq '12345') 'the token issuer is wrong'
        Assert-True ($payload.exp -gt $payload.iat) 'the token does not expire'
        # The signature must verify against the public key.
        $signature = [System.Convert]::FromBase64String(
            $parts[2].Replace('-', '+').Replace('_', '/').PadRight($parts[2].Length + ((4 - $parts[2].Length % 4) % 4), '='))
        $verified = $rsa.VerifyData(
            [System.Text.Encoding]::UTF8.GetBytes("$($parts[0]).$($parts[1])"),
            $signature,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256,
            [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        Assert-True $verified 'the token signature did not verify'
    } finally {
        $rsa.Dispose()
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Test-Case 'the App JWT refuses a missing key file' {
    Assert-Throws { New-AtlasAppJwt -PrivateKeyPath 'C:\does\not\exist.pem' -AppId '1' } 'a missing key was accepted' `
        -ExpectedReason 'The GitHub App private key was not found at the configured path.'
}

# ------------------------------------------------------------- pipe contract
Test-Case 'a timed out supervisor lock is not released by its waiter' {
    $module = Get-Module 'atlasgithub.atlas'
    $lock = & $module { $script:SupervisorLock }
    Assert-True ($lock.WaitOne(0)) 'the test could not acquire the supervisor lock'
    try {
        Assert-Throws {
            $null = Send-AtlasSupervisorCommand -Supervisor ([pscustomobject]@{}) `
                -Command 'list' -TimeoutMilliseconds 1
        } 'the waiter did not report lock contention' `
            -ExpectedReason 'The Atlas supervisor command lock timed out.'
        Assert-True (-not $lock.WaitOne(0)) 'the timed out waiter released another caller''s lock'
    } finally {
        $null = $lock.Release()
    }
}

Test-Case 'a timed out supervisor reply retires the command channel' {
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-slow-supervisor-$([guid]::NewGuid().ToString('N'))")
    $null = New-Item -ItemType Directory -Path $scratch -Force
    $scriptPath = Join-Path $scratch 'slow.ps1'
    @'
while ($null -ne ($line = [Console]::ReadLine())) {
    Start-Sleep -Milliseconds 750
    [Console]::WriteLine('{"event":"list","vms":[]}')
}
'@ | Set-Content -LiteralPath $scriptPath -Encoding utf8NoBOM
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Get-Command pwsh -ErrorAction Stop).Source
    foreach ($argument in @('-NoProfile', '-File', $scriptPath)) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    $supervisor = [pscustomobject]@{ Process = $process }
    try {
        Assert-True ($process.Start()) 'the delayed supervisor fixture did not start'
        Assert-Throws {
            $null = Send-AtlasSupervisorCommand -Supervisor $supervisor `
                -Command 'list' -TimeoutMilliseconds 100
        } 'the delayed reply did not time out' -ExpectedType ([System.TimeoutException]) `
            -ExpectedReason 'The Atlas supervisor did not answer within the control bound.'
        Assert-True ($process.WaitForExit(5000)) 'the timed-out supervisor remained alive with a pending reply'
        Assert-Throws {
            $null = Send-AtlasSupervisorCommand -Supervisor $supervisor -Command 'list' -TimeoutMilliseconds 100
        } 'the timed-out command channel was reused' `
            -ExpectedReason 'The Atlas supervisor command channel was retired after a timeout.'
    } finally {
        try { if (-not $process.HasExited) { $process.Kill($true) } } catch { }
        $process.Dispose()
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Start-FakePipeServer([string]$PipeName, [string]$ReplyJson, [int]$MaxConnections = 1) {
    $server = Start-AtlasPipeServer -PipeName $PipeName
    $shell = [PowerShell]::Create()
    $null = $shell.AddScript({
        param($Server, $Reply, $MaxConnections)
        for ($index = 0; $index -lt $MaxConnections; $index++) {
            $null = $Server.WaitForConnection()
            $reader = [System.IO.StreamReader]::new($Server, [System.Text.Encoding]::UTF8, $false, 1024, $true)
            $null = $reader.ReadLine()
            $reader.Dispose()
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Reply + "`n")
            $Server.Write($bytes, 0, $bytes.Length)
            $Server.Flush()
            # Let the client consume the full reply before reusing this pipe.
            # A fast hosted runner can otherwise disconnect between the
            # client's asynchronous read and the following delete request.
            try { $Server.WaitForPipeDrain() } catch { }
            $Server.Disconnect()
        }
    })
    $null = $shell.AddArgument($server)
    $null = $shell.AddArgument($ReplyJson)
    $null = $shell.AddArgument($MaxConnections)
    $handle = $shell.BeginInvoke()
    return [pscustomobject]@{ Server = $server; Handle = $handle; Shell = $shell }
}

function Start-ReattachPipeServer([string]$PipeName, [string]$PolicyFingerprint, [int]$MaxConnections = 5) {
    $server = Start-AtlasPipeServer -PipeName $PipeName
    $requests = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $shell = [PowerShell]::Create()
    $null = $shell.AddScript({
        param($Server, $Fingerprint, $MaxConnections, $Requests)
        # health, inspect, cancel (terminal snapshot), cancel + delete cleanup
        for ($i = 0; $i -lt $MaxConnections; $i++) {
            $null = $Server.WaitForConnection()
            $reader = [System.IO.StreamReader]::new($Server, [System.Text.Encoding]::UTF8, $false, 1024, $true)
            $request = $reader.ReadLine() | ConvertFrom-Json
            $reader.Dispose()
            $Requests.Enqueue([string]$request.request.verb)
            $reply = if ($request.request.verb -eq 'health') {
                @{ ok = $true; reply = @{ ok = $true; policy_fingerprint = $Fingerprint } }
            } elseif ($request.request.verb -eq 'inspect' -or $request.request.verb -eq 'submit') {
                @{ ok = $true; reply = @{
                    ok = $true; terminal = $false
                    snapshot = @{ state = 'running'; outcome = ''; failure_stage = $null }
                } }
            } elseif ($request.request.verb -eq 'cancel') {
                @{ ok = $true; reply = @{
                    ok = $true; terminal = $true
                    snapshot = @{ state = 'stopped'; outcome = 'timed_out'; failure_stage = $null }
                } }
            } elseif ($request.request.verb -eq 'delete') {
                @{ ok = $true; reply = @{ ok = $true } }
            } else { throw 'Unexpected reattach pipe verb.' }
            $bytes = [System.Text.Encoding]::UTF8.GetBytes(($reply | ConvertTo-Json -Compress -Depth 6) + "`n")
            $Server.Write($bytes, 0, $bytes.Length)
            $Server.Flush()
            $Server.Disconnect()
        }
    })
    $null = $shell.AddArgument($server)
    $null = $shell.AddArgument($PolicyFingerprint)
    $null = $shell.AddArgument($MaxConnections)
    $null = $shell.AddArgument($requests)
    $handle = $shell.BeginInvoke()
    return [pscustomobject]@{ Server = $server; Handle = $handle; Shell = $shell; Requests = $requests }
}

Test-Case 'worker exception with an existing Check Run records an infrastructure result' {
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $reply = @{ ok = $true; reply = @{ ok = $true } } | ConvertTo-Json -Compress -Depth 4
    $fake = Start-FakePipeServer -PipeName $pipeName -ReplyJson $reply -MaxConnections 2
    $journal = New-JournalPath
    try {
        $job = New-AtlasJob -JobKey ('b' * 32) -InstallationId '1' -RepositoryId '2' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'a0b0c0d0-0002'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $config = [pscustomobject]@{
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_ABSENT_WORKER_APP_ID'
                private_key_path_env = 'ATLAS_ABSENT_WORKER_KEY'
            }
        }
        Start-AtlasJobWorker -Item ([pscustomobject]@{ job = $job }) -Config $config `
            -JournalPath $journal -PipeSecret 'test-secret' `
            -PolicyPath (Join-Path $IntegrationRoot 'missing-policy.json')
        $replayed = Read-AtlasJournal -JournalPath $journal
        $result = $replayed[$job.job_id]
        Assert-True ($result.state -eq 'REPORTING_FAILED') 'the existing Check Run was not held for reporting'
        Assert-True ($result.result.job_state -eq 'SUPERVISOR_LOST') 'the exception was accepted as success'
        Assert-True ($result.result.failure_stage -eq 'worker') 'the worker stage was lost'
        Assert-True ($result.result.cleanup -eq 'released') "VM cleanup was not confirmed: $($result.result.cleanup)"
    } finally {
        $finished = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        $fake.Server.Dispose()
        if ($finished) { $fake.Shell.EndInvoke($fake.Handle) }
        $fake.Shell.Dispose()
        Remove-Journal $journal
    }
}

Test-Case 'terminal guest recovery refuses success when VM deletion fails' {
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $reply = @{ ok = $true; reply = @{ ok = $false } } | ConvertTo-Json -Compress -Depth 4
    $fake = Start-FakePipeServer -PipeName $pipeName -ReplyJson $reply
    $journal = New-JournalPath
    try {
        $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_ABSENT_RECOVERY_APP_ID'
                private_key_path_env = 'ATLAS_ABSENT_RECOVERY_KEY'
            }
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
        }
        $snapshot = [pscustomobject]@{ state = 'stopped'; outcome = 'halted'; failure_stage = $null; rax = 1; output_hex = '' }
        $null = Complete-AtlasRecoveredTerminalGuest -Job $job -Config $config -JournalPath $journal `
            -PipeSecret 'a-secret' -VmName 'gh-terminal-recovery' -Snapshot $snapshot
        $replayed = Read-AtlasJournal -JournalPath $journal
        $result = $replayed[[string]$job.job_id]
        Assert-True ($result.state -eq 'REPORTING_FAILED') 'the terminal job was not held for reporting'
        Assert-True ($result.result.job_state -eq 'SUPERVISOR_LOST') 'unconfirmed cleanup was accepted as success'
        Assert-True ($result.result.failure_stage -eq 'cleanup') `
            "cleanup was not identified as the failure: $($result.result | ConvertTo-Json -Compress -Depth 5)"
        Assert-True ($result.result.cleanup -eq 'delete rejected') 'the rejected deletion was not recorded'
    } finally {
        $finished = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        $fake.Server.Dispose()
        if ($finished) { $fake.Shell.EndInvoke($fake.Handle) }
        $fake.Shell.Dispose()
        Remove-Journal $journal
    }
}

Test-Case 'a recovered running guest reuses its Check Run and original deadline' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $fingerprint = Get-AtlasPolicyFingerprint
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    $mock.repository_full_name = 'o/r'
    # The journal names a Check Run that an earlier process created. Seed the
    # mock with that run so recovery can re-confirm its identity with GitHub.
    $mock.check_runs.Add([pscustomobject]@{
        id = 4242
        head_sha = $Sha
        name = 'Atlas'
        external_id = ('f' * 32)
        status = 'queued'
        app = @{ id = 123456 }
    })
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $fake = Start-ReattachPipeServer -PipeName $pipeName -PolicyFingerprint $fingerprint
    $journal = New-JournalPath
    $keyPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-app-$([guid]::NewGuid().ToString('N')).pem")
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    [System.IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
    $rsa.Dispose()
    $env:ATLAS_REATTACH_APP_ID = '123456'
    $env:ATLAS_REATTACH_KEY = $keyPath
    try {
        $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
        $job = New-AtlasJob -JobKey ('f' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -PolicyFingerprint $fingerprint -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $job.started_at = [DateTimeOffset]::UtcNow.AddMilliseconds(-[int]$workload.JobTimeoutMs - 100).ToString('o')
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_REATTACH_APP_ID'; private_key_path_env = 'ATLAS_REATTACH_KEY'
                api_base_url = $mock.base_url; api_version = '2022-11-28'
                user_agent = 'Atlas'; check_name = 'Atlas'
            }
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
        }
        $result = Invoke-AtlasJobExecution -Job $job -Config $config -Workload $workload `
            -PipeSecret 'a-secret' -JournalPath $journal
        Assert-True ($result.state -eq 'TIMED_OUT') 'a restart extended the original timeout'
        Assert-True ($result.github_check_run_id -eq '4242') 'the existing Check Run ID was replaced'
        Assert-True ((Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs').Count -eq 0) `
            'reattachment created another Check Run'
        $reports = Get-AtlasMockRequest -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
        $completions = @($reports | Where-Object { $_.body -match '"status":"completed"' })
        Assert-True ($completions.Count -eq 1 -and $completions[0].body -match '"conclusion":"timed_out"') `
            'the recovered timeout was not reported on the existing Check Run'
        # The guest is stopped before it is deleted, and a recovered job never
        # submits the workload a second time.
        $verbs = @($fake.Requests.ToArray())
        Assert-True (@($verbs | Where-Object { $_ -eq 'submit' }).Count -eq 0) `
            'reattachment submitted the workload again'
        $deleteIndex = [array]::LastIndexOf([object[]]$verbs, 'delete')
        $cancelIndex = [array]::LastIndexOf([object[]]$verbs, 'cancel')
        Assert-True ($deleteIndex -ge 0 -and $cancelIndex -ge 0 -and $cancelIndex -lt $deleteIndex) `
            "the guest was not stopped before deletion: $($verbs -join ',')"
    } finally {
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        $fake.Shell.Dispose()
        $fake.Server.Dispose()
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Journal $journal
        Remove-Item -LiteralPath $keyPath -Force
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_APP_ID' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_KEY' -ErrorAction SilentlyContinue
    }
}

Test-Case 'a recovered job re-verifies the repository before touching its guest' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $fingerprint = Get-AtlasPolicyFingerprint
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    $mock.repository_full_name = 'o/r'
    # The signed job named repository 555111. GitHub now answers with another
    # repository identifier, which must stop the job before the guest is used.
    $mock.repository_id = 999999
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $fake = Start-ReattachPipeServer -PipeName $pipeName -PolicyFingerprint $fingerprint -MaxConnections 2
    $journal = New-JournalPath
    $keyPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-app-$([guid]::NewGuid().ToString('N')).pem")
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    [System.IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
    $rsa.Dispose()
    $env:ATLAS_REATTACH_APP_ID = '123456'
    $env:ATLAS_REATTACH_KEY = $keyPath
    try {
        $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
        $job = New-AtlasJob -JobKey ('d' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -PolicyFingerprint $fingerprint -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_REATTACH_APP_ID'; private_key_path_env = 'ATLAS_REATTACH_KEY'
                api_base_url = $mock.base_url; api_version = '2022-11-28'
                user_agent = 'Atlas'; check_name = 'Atlas'
            }
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
        }
        $result = Invoke-AtlasJobExecution -Job $job -Config $config -Workload $workload `
            -PipeSecret 'a-secret' -JournalPath $journal
        Assert-True ($result.state -eq 'REPORTING_FAILED' -and $result.result.job_state -eq 'REJECTED') `
            "the repository mismatch lost its recoverable failure: '$($result.state)'"
        Assert-True ($result.failure_stage -eq 'github_authorization') 'the authorization stage was lost'
        $verbs = @($fake.Requests.ToArray())
        Assert-True (@($verbs | Where-Object { $_ -eq 'submit' -or $_ -eq 'inspect' -or $_ -eq 'health' }).Count -eq 0) `
            "the guest was touched before authorization: $($verbs -join ',')"
        Assert-True ($verbs -contains 'cancel' -and $verbs -contains 'delete') `
            'the guest was not released after the repository mismatch'
        $completions = Get-AtlasMockRequest -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
        Assert-True ($completions.Count -eq 0) 'a result was reported for an unauthorized job'
        $posts = Get-AtlasMockRequest -State $mock -Method 'POST' -PathLike '*/check-runs'
        Assert-True ($posts.Count -eq 0) 'another Check Run was created during recovery'
    } finally {
        $fake.Server.Dispose()
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        try { $null = $fake.Shell.EndInvoke($fake.Handle) } catch { }
        $fake.Shell.Dispose()
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Journal $journal
        Remove-Item -LiteralPath $keyPath -Force
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_APP_ID' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_KEY' -ErrorAction SilentlyContinue
    }
}

Test-Case 'a recovered job refuses a revoked or replaced installation before touching its guest' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $fingerprint = Get-AtlasPolicyFingerprint
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    $mock.repository_full_name = 'o/r'
    # Prime the short authorization cache with the installation currently
    # bound to this repository, then simulate its replacement before recovery.
    # Reattachment must bypass that cache and ask GitHub again.
    $mock.installation_id = 998654
    $authConfig = [pscustomobject]@{
        github = [pscustomobject]@{
            api_base_url = $mock.base_url; api_version = '2022-11-28'; user_agent = 'Atlas'
        }
    }
    $primed = Test-AtlasRepositoryAuthorized -InstallationId '998654' -RepositoryFullName 'o/r' `
        -Config $authConfig -Token 'a.b.c' -CacheSeconds 60
    Assert-True $primed.authorized 'the initial installation authority was not cached'
    $mock.installation_id = 998655
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $fake = Start-ReattachPipeServer -PipeName $pipeName -PolicyFingerprint $fingerprint -MaxConnections 2
    $journal = New-JournalPath
    $keyPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-app-$([guid]::NewGuid().ToString('N')).pem")
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    [System.IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
    $rsa.Dispose()
    $env:ATLAS_REATTACH_APP_ID = '123456'
    $env:ATLAS_REATTACH_KEY = $keyPath
    try {
        $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
        $job = New-AtlasJob -JobKey ('e' * 32) -InstallationId '998654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -PolicyFingerprint $fingerprint -EventType 'check_suite' -DeliveryId 'e1e1e1e1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_REATTACH_APP_ID'; private_key_path_env = 'ATLAS_REATTACH_KEY'
                api_base_url = $mock.base_url; api_version = '2022-11-28'
                user_agent = 'Atlas'; check_name = 'Atlas'
            }
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
            jobs = [pscustomobject]@{ installation_cache_seconds = 60 }
        }
        $result = Invoke-AtlasJobExecution -Job $job -Config $config -Workload $workload `
            -PipeSecret 'a-secret' -JournalPath $journal
        Assert-True ($result.state -eq 'REPORTING_FAILED' -and $result.result.job_state -eq 'REJECTED') `
            "the installation mismatch lost its recoverable failure: '$($result.state)'"
        Assert-True ($result.failure_stage -eq 'github_authorization') 'the authorization stage was lost'
        $verbs = @($fake.Requests.ToArray())
        Assert-True (@($verbs | Where-Object { $_ -eq 'submit' -or $_ -eq 'inspect' -or $_ -eq 'health' }).Count -eq 0) `
            "the guest was touched before installation authorization: $($verbs -join ',')"
        Assert-True ($verbs -contains 'cancel' -and $verbs -contains 'delete') `
            'the recovered guest was not released after the installation mismatch'
        $completions = Get-AtlasMockRequest -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
        Assert-True ($completions.Count -eq 0) 'a result was reported after installation authorization failed'
    } finally {
        $fake.Server.Dispose()
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        try { $null = $fake.Shell.EndInvoke($fake.Handle) } catch { }
        $fake.Shell.Dispose()
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Journal $journal
        Remove-Item -LiteralPath $keyPath -Force
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_APP_ID' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_KEY' -ErrorAction SilentlyContinue
    }
}

Test-Case 'a recovered job refuses a stored Check Run for another commit' {
    $null = Import-AtlasPolicy -Path (Join-Path $IntegrationRoot 'config/workloads.json')
    $fingerprint = Get-AtlasPolicyFingerprint
    $mock = Start-AtlasMockGitHubApi -Port (Get-FreePort)
    $mock.repository_full_name = 'o/r'
    $mock.check_runs.Add([pscustomobject]@{
        id = 4242; head_sha = ('b' * 40); name = 'Atlas'; external_id = ('f' * 32)
        status = 'queued'; app = @{ id = 123456 }
    })
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $fake = Start-ReattachPipeServer -PipeName $pipeName -PolicyFingerprint $fingerprint -MaxConnections 2
    $journal = New-JournalPath
    $keyPath = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-app-$([guid]::NewGuid().ToString('N')).pem")
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    [System.IO.File]::WriteAllText($keyPath, $rsa.ExportRSAPrivateKeyPem())
    $rsa.Dispose()
    $env:ATLAS_REATTACH_APP_ID = '123456'
    $env:ATLAS_REATTACH_KEY = $keyPath
    try {
        $workload = Resolve-AtlasWorkload -WorkloadId 'atlas-ci-v1'
        $job = New-AtlasJob -JobKey ('f' * 32) -InstallationId '987654' -RepositoryId '555111' `
            -RepositoryFullName 'o/r' -CommitSha $Sha -WorkloadId 'atlas-ci-v1' `
            -PolicyVersion 'v1' -PolicyFingerprint $fingerprint -EventType 'check_suite' -DeliveryId 'd1d1d1d1'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'VALIDATED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'STARTING' -CheckRunId '4242'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'RUNNING'
        $job = Update-AtlasJobState -JournalPath $journal -Job $job -To 'QUEUED'
        $config = [pscustomobject]@{
            github = [pscustomobject]@{
                app_id_env = 'ATLAS_REATTACH_APP_ID'; private_key_path_env = 'ATLAS_REATTACH_KEY'
                api_base_url = $mock.base_url; api_version = '2022-11-28'
                user_agent = 'Atlas'; check_name = 'Atlas'
            }
            atlas = [pscustomobject]@{ pipe_name = $pipeName; vm_name_prefix = 'gh' }
        }
        $result = Invoke-AtlasJobExecution -Job $job -Config $config -Workload $workload `
            -PipeSecret 'a-secret' -JournalPath $journal
        Assert-True ($result.state -eq 'REPORTING_FAILED' -and $result.result.job_state -eq 'FAILED') `
            "the foreign Check Run failure lost its recoverable state: '$($result.state)'"
        Assert-True ($result.failure_stage -eq 'github_api') 'the Check Run failure was misattributed'
        $completions = Get-AtlasMockRequest -State $mock -Method 'PATCH' -PathLike '*/check-runs/*'
        Assert-True ($completions.Count -eq 0) 'a result was reported on a foreign Check Run'
        $verbs = @($fake.Requests.ToArray())
        Assert-True (@($verbs | Where-Object { $_ -eq 'submit' -or $_ -eq 'inspect' -or $_ -eq 'health' }).Count -eq 0) `
            "the guest was touched before the Check Run identity was confirmed: $($verbs -join ',')"
        Assert-True ($verbs -contains 'cancel' -and $verbs -contains 'delete') `
            'the guest was not released after the Check Run mismatch'
    } finally {
        $fake.Server.Dispose()
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        try { $null = $fake.Shell.EndInvoke($fake.Handle) } catch { }
        $fake.Shell.Dispose()
        Stop-AtlasMockGitHubApi -State $mock
        Remove-Journal $journal
        Remove-Item -LiteralPath $keyPath -Force
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_APP_ID' -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'env:ATLAS_REATTACH_KEY' -ErrorAction SilentlyContinue
    }
}

Test-Case 'the pipe client returns the adapter reply, not the transport envelope' {
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $reply = @{
        ok = $true
        reply = @{
            ok = $true; terminal = $true
            snapshot = [pscustomobject]@{ state = 'stopped'; outcome = 'halted'; rax = 1; output_hex = '' }
        }
    } | ConvertTo-Json -Compress -Depth 6
    $fake = Start-FakePipeServer -PipeName $pipeName -ReplyJson $reply
    try {
        $result = Invoke-AtlasPipeRequest -PipeName $pipeName -Secret 'a-secret' -Request @{ verb = 'result'; vm = 'gh-1' }
        Assert-True ($null -ne $result.ok) 'the reply carried no ok field'
        Assert-True ([bool]$result.ok) 'the reply was not ok'
        Assert-True ([bool]$result.terminal) 'the terminal flag was lost'
        Assert-True ($result.snapshot.state -eq 'stopped') 'the snapshot was lost'
    } finally {
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        $fake.Shell.Dispose()
        $fake.Server.Dispose()
    }
}

Test-Case 'the pipe client throws when the adapter refuses the request' {
    $pipeName = "atlas-github-unit-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $reply = @{ ok = $false; error = 'The pipe secret did not verify.' } | ConvertTo-Json -Compress -Depth 4
    $fake = Start-FakePipeServer -PipeName $pipeName -ReplyJson $reply
    try {
        Assert-Throws {
            Invoke-AtlasPipeRequest -PipeName $pipeName -Secret 'a-secret' -Request @{ verb = 'result'; vm = 'gh-1' }
        } 'a refused request was returned as a reply' `
            -ExpectedReason 'The pipe secret did not verify.'
    } finally {
        $null = $fake.Handle.AsyncWaitHandle.WaitOne(5000)
        $fake.Shell.Dispose()
        $fake.Server.Dispose()
    }
}

Write-Host "PASS unit suite: $script:Passed cases"
exit 0
