<#
.SYNOPSIS
The Atlas-facing adapter: a local named-pipe endpoint in front of the Atlas
supervisor.

.DESCRIPTION
This process holds no GitHub credential. It exposes six verbs over a Windows
named pipe restricted to the adapter account, SYSTEM and, when configured, one
service account: submit, cancel, inspect, result and health.

It re-resolves every workload from its own copy of the policy table, so a
defect in the GitHub-facing service cannot widen what may run.

.PARAMETER Config
Path to the integration configuration.

.PARAMETER IntegrationRoot
The integration directory that holds the policy table.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Config,
    [Parameter(Mandatory)][string]$IntegrationRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $IntegrationRoot 'atlasgithub.common.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.policy.psm1') -Force
Import-Module (Join-Path $IntegrationRoot 'atlasgithub.atlas.psm1') -Force

$configuration = Get-AtlasGitHubConfig -Path $Config
$policyPath = Resolve-AtlasPath -Base $IntegrationRoot -Path ([string]$configuration.policy.path)
$null = Import-AtlasPolicy -Path $policyPath
# Both the current pipe secret and the previous one are accepted, so that the
# secret can be rotated without a window in which the two ends disagree.
$pipeSecrets = Get-AtlasSecretPair -EnvironmentVariable ([string]$configuration.atlas.secret_env) `
    -PreviousEnvironmentVariable ([string]$configuration.atlas.previous_secret_env)

$supervisorPath = Resolve-AtlasRepoPath -IntegrationRoot $IntegrationRoot -Path ([string]$configuration.atlas.supervisor_path)

$supervisor = New-AtlasSupervisor -SupervisorPath $supervisorPath -WorkingDirectory (Split-Path -Parent $supervisorPath)
$pipe = $null
try {
    $pipe = Start-AtlasPipeServer -PipeName ([string]$configuration.atlas.pipe_name) `
        -ServiceSid ([string]$configuration.atlas.service_sid)

# The readiness record is written only after the pipe exists, so that a
# supervisor reading it can treat it as "the adapter is accepting requests".
Write-AtlasLog -Level 'info' -Event 'adapter_started' -Fields @{
    pipe = [string]$configuration.atlas.pipe_name
    policy_version = (Get-AtlasPolicyVersion)
    supervisor = $supervisorPath
}

    while ($true) {
        $null = $pipe.WaitForConnection()
        $payload = ''
        # A bounded read that times out disposes the pipe instance, because a
        # pending named-pipe read can only be cancelled by closing the handle.
        # The instance is then replaced so the next client is served promptly.
        $rearm = $false
        try {
            $line = Read-AtlasPipeLine -Stream $pipe -MaxBytes 65536 -TimeoutMilliseconds 15000
            if ([string]::IsNullOrWhiteSpace($line)) { throw 'The request was empty.' }
            $envelope = $line | ConvertFrom-Json
            if (-not (Test-AtlasAnySecret -Candidate ([string]$envelope.secret) -Secrets $pipeSecrets)) {
                throw 'The pipe secret did not verify.'
            }
            $request = $envelope.request
            $verb = [string]$request.verb
            $reply = switch ($verb) {
                'submit' { Invoke-AtlasAdapterVerb -Verb 'submit' -VmName ([string]$request.vm) -WorkloadId ([string]$request.workload_id) -Supervisor $supervisor }
                'cancel' { Invoke-AtlasAdapterVerb -Verb 'cancel' -VmName ([string]$request.vm) -Supervisor $supervisor }
                'inspect' { Invoke-AtlasAdapterVerb -Verb 'inspect' -VmName ([string]$request.vm) -Supervisor $supervisor }
                'result' { Invoke-AtlasAdapterVerb -Verb 'result' -VmName ([string]$request.vm) -Supervisor $supervisor }
                'delete' { Invoke-AtlasAdapterVerb -Verb 'delete' -VmName ([string]$request.vm) -Supervisor $supervisor }
                'health' { Invoke-AtlasAdapterVerb -Verb 'health' -Supervisor $supervisor }
                default { throw "Unknown adapter verb '$verb'." }
            }
            $payload = @{ ok = $true; reply = $reply } | ConvertTo-Json -Compress -Depth 8
        }
        catch {
            $payload = @{ ok = $false; error = 'The adapter rejected the request.' } | ConvertTo-Json -Compress -Depth 4
            Write-AtlasLog -Level 'warn' -Event 'adapter_request_rejected' -Fields @{ error_type = $_.Exception.GetType().Name }
            if ($_.Exception -is [System.TimeoutException]) { $rearm = $true }
        }
        finally {
            if ($rearm) {
                # The timed-out client gets no reply: it never sent a request.
                # The instance is replaced so the next client is not queued
                # behind a stream that can no longer be read.
                Write-AtlasLog -Level 'warn' -Event 'adapter_request_timed_out' -Fields @{}
                try { $pipe.Dispose() } catch { }
                $pipe = Start-AtlasPipeServer -PipeName ([string]$configuration.atlas.pipe_name) `
                    -ServiceSid ([string]$configuration.atlas.service_sid)
            } else {
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
                    $pipe.Write($bytes, 0, $bytes.Length)
                    $pipe.Flush()
                }
                catch {
                    # The client went away before the reply was written. There is
                    # nothing to report to it, so the adapter only disconnects.
                    Write-AtlasLog -Level 'warn' -Event 'adapter_reply_not_delivered' -Fields @{}
                }
                try { $pipe.Disconnect() } catch { }
            }
        }
    }
}
finally {
    if ($null -ne $pipe) { try { $pipe.Dispose() } catch { } }
    Stop-AtlasSupervisor -Supervisor $supervisor
    Write-AtlasLog -Level 'info' -Event 'adapter_stopped' -Fields @{}
}
