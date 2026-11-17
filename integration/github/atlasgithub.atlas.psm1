# Atlas GitHub integration — the Atlas adapter.
#
# This module is the Atlas-facing half of the integration. It runs in its own
# process, holds no GitHub credential, and exposes exactly six verbs over a
# Windows named pipe: submit, cancel, inspect, result and health.
#
# It drives the existing Atlas supervisor through its documented CLI contract.
# It does not reimplement the VM lifecycle, does not speak the worker protocol,
# and never sees a WHP handle, a job handle or guest memory.

Set-StrictMode -Version Latest

# The adapter resolves workloads from its own copy of the policy table, so the
# GitHub-facing side cannot state what should run.
# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Policy)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.policy.psm1') -Global -ErrorAction Stop
}

$script:Supervisor = $null
$script:SupervisorLock = [System.Threading.Semaphore]::new(1, 1)
$script:VmOwners = @{}

function Get-AtlasPolicy {
    <#
    .SYNOPSIS
    Resolves the policy table path relative to the integration root.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$IntegrationRoot)
    return (Join-Path $IntegrationRoot 'config/workloads.json')
}

function New-AtlasSupervisor {
    <#
    .SYNOPSIS
    Starts the Atlas supervisor process.
    .DESCRIPTION
    The supervisor is started with redirected standard streams: commands are
    written to its standard input and one JSON event is read back per command
    from its standard output.

    Standard error is deliberately not redirected. The supervisor writes one
    structured diagnostic line per failure, and the adapter lives for as long
    as the service does, so a redirected stream would accumulate every
    diagnostic the supervisor ever wrote in the adapter's memory with no
    bound. The supervisor inherits the adapter's error stream instead: the
    diagnostics still reach the operator's error log, and the adapter keeps no
    copy of them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SupervisorPath,
        [Parameter(Mandatory)][string]$WorkingDirectory
    )

    if (-not (Test-Path -LiteralPath $SupervisorPath -PathType Leaf)) {
        throw "The Atlas supervisor executable was not found at '$SupervisorPath'."
    }
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $SupervisorPath
    $start.WorkingDirectory = $WorkingDirectory
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    # Inherited, never redirected: see the note above.
    $start.RedirectStandardError = $false
    $start.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    if (-not $process.Start()) { throw 'The Atlas supervisor did not start.' }
    return [pscustomobject]@{
        Process = $process
    }
}

function Read-AtlasSupervisorEvent {
    <#
    .SYNOPSIS
    Reads one JSON event from the supervisor, with a bounded wait.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Supervisor,
        [int]$TimeoutMilliseconds = 30000
    )

    $task = $Supervisor.Process.StandardOutput.ReadLineAsync()
    if (-not $task.Wait($TimeoutMilliseconds)) {
        throw [System.TimeoutException]::new('The Atlas supervisor did not answer within the control bound.')
    }
    $line = $task.Result
    if ($null -eq $line) {
        throw 'The Atlas supervisor closed its output stream.'
    }
    if ([string]::IsNullOrWhiteSpace($line)) {
        throw 'The Atlas supervisor returned an empty event.'
    }
    try { return $line | ConvertFrom-Json } catch { throw 'The Atlas supervisor returned a malformed event.' }
}

function Send-AtlasSupervisorCommand {
    <#
    .SYNOPSIS
    Sends one command to the supervisor and returns its event.
    .DESCRIPTION
    The supervisor processes one command at a time, so the call is serialised.
    An error event is returned to the caller rather than thrown, because the
    caller has to map it onto a job result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Supervisor,
        [Parameter(Mandatory)][string]$Command,
        [int]$TimeoutMilliseconds = 30000
    )

    if (-not $script:SupervisorLock.WaitOne($TimeoutMilliseconds)) {
        throw 'The Atlas supervisor command lock timed out.'
    }
    try {
        if ($null -ne $Supervisor.PSObject.Properties['CommandChannelRetired'] -and
            [bool]$Supervisor.CommandChannelRetired) {
            throw 'The Atlas supervisor command channel was retired after a timeout.'
        }
        if ($Supervisor.Process.HasExited) { throw 'The Atlas supervisor is not running.' }
        $Supervisor.Process.StandardInput.WriteLine($Command)
        $Supervisor.Process.StandardInput.Flush()
        return Read-AtlasSupervisorEvent -Supervisor $Supervisor -TimeoutMilliseconds $TimeoutMilliseconds
    } catch [System.TimeoutException] {
        # The read is still pending. A late reply must never be consumed as the
        # response to a later command, so retire the channel before releasing
        # the lock and stop the supervisor that owns it.
        $Supervisor | Add-Member -NotePropertyName CommandChannelRetired -NotePropertyValue $true -Force
        try {
            if (-not $Supervisor.Process.HasExited) {
                $Supervisor.Process.Kill($true)
                $null = $Supervisor.Process.WaitForExit(5000)
            }
        } catch { }
        throw
    } finally {
        # Release returns the previous count. Its value must not reach the
        # output stream, or it would be returned to the caller alongside the
        # event and turn the event into an array.
        $null = $script:SupervisorLock.Release()
    }
}

function Stop-AtlasSupervisor {
    <#
    .SYNOPSIS
    Asks the supervisor to shut down and waits for it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Supervisor)

    try {
        if (-not $Supervisor.Process.HasExited) {
            $null = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command 'quit' -TimeoutMilliseconds 10000
            if (-not $Supervisor.Process.WaitForExit(15000)) {
                $Supervisor.Process.Kill()
                $null = $Supervisor.Process.WaitForExit(5000)
            }
        }
    } catch {
        if (-not $Supervisor.Process.HasExited) {
            $Supervisor.Process.Kill()
        }
    }
}

function Get-AtlasVmName {
    <#
    .SYNOPSIS
    Derives the Atlas VM name for a job.
    .DESCRIPTION
    The name is derived from the job key and is always a valid Atlas name:
    valid VM-name characters, 32 characters or fewer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobKey,
        [string]$Prefix = 'gh'
    )
    if ($Prefix -cnotmatch '^[a-z0-9][a-z0-9_.-]{0,6}$') {
        throw 'The Atlas VM name prefix must be one to seven valid VM-name characters.'
    }
    return "$Prefix-$($JobKey.Substring(0, 24))"
}

function Test-AtlasVmName {
    <#
    .SYNOPSIS
    Reports whether a name is one the Atlas supervisor accepts for a VM.
    .DESCRIPTION
    The adapter interpolates the VM name into a whitespace-delimited
    supervisor command. The name is therefore validated against the shape the
    supervisor itself enforces, so that a malformed name can never become
    extra command arguments. This is the adapter's own boundary, not the
    callee's.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$VmName)

    if ([string]::IsNullOrWhiteSpace($VmName)) { return $false }
    if ($VmName.Length -gt 32) { return $false }
    return $VmName -cmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$'
}

function Invoke-AtlasAdapterVerb {
    <#
    .SYNOPSIS
    Executes one adapter verb against the supervisor.
    .DESCRIPTION
    The verb names an operation on an Atlas VM. Every verb is bounded and
    every reply is a snapshot the caller can translate into a job result.

    The submit verb resolves the workload from this side's own policy table.
    The caller names a workload identifier and never states a payload, a size
    or a deadline.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Verb,
        [AllowNull()][string]$VmName,
        [AllowNull()][string]$WorkloadId,
        [Parameter(Mandatory)][object]$Supervisor
    )

    # Every verb except health names a VM. The name is validated here, before
    # it is interpolated into a supervisor command, so that a malformed name
    # cannot inject extra arguments into that command.
    if ($Verb -ne 'health' -and -not (Test-AtlasVmName -VmName $VmName)) {
        throw "The VM name for '$Verb' is malformed."
    }

    switch ($Verb) {
        'health' {
            $event = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command 'list'
            if ([string]$event.event -cne 'list') {
                throw 'The Atlas supervisor did not return a list event.'
            }
            return [pscustomobject]@{
                ok = $true
                supervisor_pid = $Supervisor.Process.Id
                alive = -not $Supervisor.Process.HasExited
                policy_fingerprint = Get-AtlasPolicyFingerprint
                vms = @($event.vms | ForEach-Object { [string]$_.name })
            }
        }
        'submit' {
            if ([string]::IsNullOrWhiteSpace($WorkloadId)) { throw 'submit requires a workload identifier.' }
            $workload = Resolve-AtlasWorkload -WorkloadId $WorkloadId
            # Submit is idempotent. If the guest already exists, from an
            # earlier attempt that was interrupted before it finished, the
            # current state is returned instead of a second execution.
            $existing = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "inspect $VmName"
            if ([string]$existing.event -ne 'error') {
                $owner = $script:VmOwners[$VmName]
                if ($null -eq $owner -or
                    [string]$owner.workload_id -cne $WorkloadId -or
                    [string]$owner.policy_fingerprint -cne (Get-AtlasPolicyFingerprint) -or
                    [string]$existing.name -cne $VmName -or
                    [string]$existing.payload -cne [string]$workload.Payload -or
                    [uint64]$existing.ram_bytes -ne ([uint64]$workload.RamKib * 1024) -or
                    [uint32]$existing.deadline_ms -ne [uint32]$workload.DeadlineMs) {
                    throw 'An existing Atlas VM does not match the accepted workload and owner.'
                }
                return [pscustomobject]@{ ok = $true; existing = $true; snapshot = $existing }
            }
            $created = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "create $VmName $($workload.Payload) $($workload.RamKib) $($workload.DeadlineMs)"
            if ([string]$created.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$created.message; stage = 'initialize' }
            }
            $configured = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "configure $VmName"
            if ([string]$configured.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$configured.message; stage = 'configure' }
            }
            $started = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "start $VmName"
            if ([string]$started.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$started.message; stage = 'start' }
            }
            $script:VmOwners[$VmName] = [pscustomobject]@{
                workload_id = $WorkloadId
                policy_fingerprint = Get-AtlasPolicyFingerprint
            }
            return [pscustomobject]@{ ok = $true; snapshot = $started }
        }
        'inspect' {
            $event = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "inspect $VmName"
            if ([string]$event.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$event.message; stage = 'inspect' }
            }
            return [pscustomobject]@{ ok = $true; snapshot = $event }
        }
        'cancel' {
            $event = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "stop $VmName"
            if ([string]$event.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$event.message; stage = 'stop' }
            }
            return [pscustomobject]@{ ok = $true; snapshot = $event }
        }
        'result' {
            $event = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "inspect $VmName"
            if ([string]$event.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$event.message; stage = 'result' }
            }
            $terminal = ([string]$event.state -eq 'stopped' -or [string]$event.state -eq 'failed')
            return [pscustomobject]@{ ok = $true; terminal = $terminal; snapshot = $event }
        }
        'delete' {
            $event = Send-AtlasSupervisorCommand -Supervisor $Supervisor -Command "delete $VmName"
            if ([string]$event.event -eq 'error') {
                return [pscustomobject]@{ ok = $false; error = [string]$event.message; stage = 'cleanup' }
            }
            $script:VmOwners.Remove($VmName)
            return [pscustomobject]@{ ok = $true; snapshot = $event }
        }
        default { throw "Unknown adapter verb '$Verb'." }
    }
}

function New-AtlasPipeSecurity {
    <#
    .SYNOPSIS
    Builds the pipe ACL for the adapter account, SYSTEM and an optional service account.
    .DESCRIPTION
    The pipe is local only. The ACL names exactly two principals: the account
    the integration runs as, and SYSTEM. No other user on the machine and no
    other principal is granted access, so a process running as another account
    cannot open the pipe even if it learns its name.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$ServiceSid = '')

    # The pipe access-control types live in System.IO.Pipes itself on the
    # supported runtime. They are not in a separate loadable assembly.
    $security = [System.IO.Pipes.PipeSecurity]::new()
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $system = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $principals = @($identity, $system)
    if (-not [string]::IsNullOrWhiteSpace($ServiceSid)) {
        if ($ServiceSid -cnotmatch '^S-1-5-(21-(?:[0-9]+-){3}[0-9]+|80-(?:[0-9]+-){4}[0-9]+)$') {
            throw 'The adapter pipe service SID must identify a Windows account or virtual service.'
        }
        $principals += [System.Security.Principal.SecurityIdentifier]::new($ServiceSid)
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($sid in $principals) {
        if (-not $seen.Add($sid.Value)) { continue }
        $rule = [System.IO.Pipes.PipeAccessRule]::new(
            $sid,
            [System.IO.Pipes.PipeAccessRights]::FullControl,
            [System.Security.AccessControl.AccessControlType]::Allow)
        $security.AddAccessRule($rule)
    }
    return $security
}

function Start-AtlasPipeServer {
    <#
    .SYNOPSIS
    Creates the named pipe the GitHub-facing service connects to.
    .DESCRIPTION
    The pipe is local only and is restricted to the adapter account, SYSTEM
    and, if configured, one service account SID.
    There is no TCP listener anywhere in the Atlas-facing direction.

    The handle is not inheritable, so the Atlas supervisor the adapter starts
    cannot inherit the pipe handle.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [AllowEmptyString()][string]$ServiceSid = ''
    )

    $security = New-AtlasPipeSecurity -ServiceSid $ServiceSid
    # The additional-access-rights argument is empty, so that the ACL above is
    # the whole of the pipe's access control.
    return [System.IO.Pipes.NamedPipeServerStreamAcl]::Create(
        $PipeName,
        [System.IO.Pipes.PipeDirection]::InOut,
        4,
        [System.IO.Pipes.PipeTransmissionMode]::Byte,
        [System.IO.Pipes.PipeOptions]::Asynchronous,
        65536,
        65536,
        $security,
        [System.IO.HandleInheritability]::None,
        [System.IO.Pipes.PipeAccessRights]0)
}

function Read-AtlasPipeLine {
    <#
    .SYNOPSIS
    Reads one newline-terminated line from a pipe, with a size cap and a deadline.
    .DESCRIPTION
    The adapter must never block forever on a client that connects and then
    says nothing: a single such client would wedge every later request.
    The read is therefore bounded in both size and time, and a partial line is
    discarded rather than completed.

    A named pipe cannot time a blocking read: NamedPipeServerStream reports
    CanTimeout = False and rejects ReadTimeout. The bound is therefore
    enforced with an asynchronous read and a bounded wait. When the bound is
    reached the pending read is cancelled by disposing the stream, and a
    System.TimeoutException is thrown. The caller must then arm a fresh pipe
    instance before it serves the next client.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.Stream]$Stream,
        [int]$MaxBytes = 65536,
        [int]$TimeoutMilliseconds = 15000
    )

    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
    $buffer = [System.Collections.Generic.List[byte]]::new()
    $one = [byte[]]::new(1)
    while ($buffer.Count -lt $MaxBytes) {
        $remaining = ($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) { break }
        $task = $Stream.ReadAsync($one, 0, 1)
        $completed = $false
        try {
            $completed = $task.Wait([int][math]::Min($remaining, 60000))
        } catch {
            # The read faulted: the original error is rethrown below.
            $completed = $true
        }
        if (-not $completed) {
            # The only way to cancel a pending named-pipe read is to close the
            # handle, so the stream is disposed here and the caller re-arms.
            try { $Stream.Dispose() } catch { }
            throw [System.TimeoutException]::new('The request line did not arrive within the control bound.')
        }
        $read = $task.GetAwaiter().GetResult()
        if ($read -le 0) { break }
        if ($one[0] -eq 10) {
            return [System.Text.Encoding]::UTF8.GetString($buffer.ToArray())
        }
        $buffer.Add($one[0])
    }
    if ($buffer.Count -ge $MaxBytes) { throw 'The request line was too large.' }
    return [System.Text.Encoding]::UTF8.GetString($buffer.ToArray())
}

function Invoke-AtlasPipeRequest {
    <#
    .SYNOPSIS
    Sends one request to the Atlas adapter and returns its reply.
    .DESCRIPTION
    This is the client half of the trust boundary. The request carries the
    per-instance secret and the workload identity; it never carries a command.

    The transport envelope and the verb reply are two different things. The
    envelope says whether the adapter handled the request at all; the reply
    says what the verb returned. This function returns the reply and throws
    when the envelope reports a refusal, so that every caller sees one shape:
    a verb result, or an exception.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PipeName,
        [Parameter(Mandatory)][hashtable]$Request,
        [Parameter(Mandatory)][string]$Secret,
        [int]$TimeoutMilliseconds = 30000
    )

    $pipe = [System.IO.Pipes.NamedPipeClientStream]::new('.', $PipeName, [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $pipe.Connect($TimeoutMilliseconds)
        $payload = @{ secret = $Secret; request = $Request } | ConvertTo-Json -Compress -Depth 8
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
        $pipe.Write($bytes, 0, $bytes.Length)
        $pipe.Flush()
        $reader = [System.IO.StreamReader]::new($pipe, [System.Text.Encoding]::UTF8)
        $task = $reader.ReadLineAsync()
        if (-not $task.Wait($TimeoutMilliseconds)) {
            throw 'The Atlas adapter did not answer within the control bound.'
        }
        $line = $task.Result
        if ([string]::IsNullOrWhiteSpace($line)) { throw 'The Atlas adapter returned an empty reply.' }
        $envelope = $line | ConvertFrom-Json
        if ($null -eq $envelope.PSObject.Properties['ok']) {
            throw 'The Atlas adapter returned a malformed reply.'
        }
        if (-not [bool]$envelope.ok) {
            $message = 'The Atlas adapter refused the request.'
            if ($null -ne $envelope.PSObject.Properties['error']) {
                $message = [string]$envelope.error
            }
            throw $message
        }
        if ($null -eq $envelope.PSObject.Properties['reply']) {
            throw 'The Atlas adapter returned a malformed reply.'
        }
        return $envelope.reply
    } finally {
        $pipe.Dispose()
    }
}

Export-ModuleMember -Function @(
    'Get-AtlasPolicy', 'New-AtlasSupervisor', 'Read-AtlasSupervisorEvent', 'Send-AtlasSupervisorCommand',
    'Stop-AtlasSupervisor', 'Get-AtlasVmName', 'Invoke-AtlasAdapterVerb', 'New-AtlasPipeSecurity',
    'Start-AtlasPipeServer', 'Read-AtlasPipeLine', 'Invoke-AtlasPipeRequest', 'Test-AtlasVmName'
)
