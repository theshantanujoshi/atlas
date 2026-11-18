# Atlas GitHub integration — workload policy engine.
#
# The only thing a GitHub event may influence is a workload identifier. This
# module maps that identifier to a known Atlas configuration and refuses
# everything else. The Atlas Adapter loads the same table and applies the same
# checks, so a defect in the GitHub-facing service cannot widen the policy.

Set-StrictMode -Version Latest

# The four positive workloads Atlas is approved to run. The fault and
# cancellation fixtures in src/payload.cpp are deliberately excluded: a check run
# has to report a real workload result, not a designed failure.
$script:ApprovedPayloads = @('smoke', 'memory', 'benchmark', 'console-burst')

# Atlas's own limits, mirrored here so that the policy is rejected before it
# ever reaches the supervisor. These are the ranges in src/config.cpp.
$script:MinRamKib = 64
$script:MaxRamKib = 16384
$script:MinDeadlineMs = 1
$script:MaxDeadlineMs = 60000
$script:MaxJobTimeoutMs = 120000
$script:MaxConsoleBytes = 65536

$script:Policy = $null
$script:PolicyFingerprint = $null

function Import-AtlasPolicy {
    <#
    .SYNOPSIS
    Loads and validates the workload policy table.
    .DESCRIPTION
    The table is the single definition of what a GitHub event may run. Loading
    validates every entry against Atlas's own limits, so a malformed or
    over-broad table fails at startup rather than at execution time.

    The function loads the table into module state and returns nothing. A
    loader that returned the table would put it into the caller's output
    stream, where a caller that expects one object would silently receive
    the table instead.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Workload policy table not found: $Path"
    }
    $raw = Get-Content -LiteralPath $Path -Raw
    $policy = $raw | ConvertFrom-Json
    if ([string]::IsNullOrWhiteSpace([string]$policy.policy_version)) {
        throw 'The workload policy table must declare a policy_version.'
    }
    if ($policy.policy_version -notmatch '^v[0-9]{1,3}$') {
        throw "The policy version '$($policy.policy_version)' is not in the supported form."
    }
    $workloads = @($policy.workloads)
    if ($workloads.Count -eq 0) {
        throw 'The workload policy table declares no workloads.'
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($workload in $workloads) {
        $id = [string]$workload.id
        if ($id -notmatch '^[a-z0-9][a-z0-9-]{0,63}$') {
            throw "Workload id '$id' must be lowercase letters, digits and dashes."
        }
        if (-not $seen.Add($id)) { throw "Workload id '$id' is declared twice." }
        if ($script:ApprovedPayloads -notcontains [string]$workload.payload) {
            throw "Workload '$id' names payload '$($workload.payload)', which is not an approved positive workload."
        }
        foreach ($field in @('ram_kib', 'deadline_ms')) {
            if ($null -eq $workload.PSObject.Properties[$field] -or
                [string]$workload.$field -cnotmatch '^[1-9][0-9]{0,5}$') {
                throw "Workload '$id' has an invalid $field value."
            }
        }
        $ram = [int]$workload.ram_kib
        if ($ram -lt $script:MinRamKib -or $ram -gt $script:MaxRamKib -or ($ram % 4) -ne 0) {
            throw "Workload '$id' requests $ram KiB, outside Atlas's range."
        }
        $deadline = [int]$workload.deadline_ms
        if ($deadline -lt $script:MinDeadlineMs -or $deadline -gt $script:MaxDeadlineMs) {
            throw "Workload '$id' requests a $deadline ms deadline, outside Atlas's range."
        }
        if ($null -eq $workload.PSObject.Properties['job_timeout_ms'] -or
            [string]$workload.job_timeout_ms -cnotmatch '^[0-9]{1,6}$') {
            throw "Workload '$id' must declare a numeric outer job timeout."
        }
        $jobTimeout = [int]$workload.job_timeout_ms
        if ($jobTimeout -le $deadline -or $jobTimeout -gt $script:MaxJobTimeoutMs) {
            throw "Workload '$id' requests a $jobTimeout ms outer job timeout; it must exceed the guest deadline and be at most $($script:MaxJobTimeoutMs) ms."
        }
        if ($null -eq $workload.PSObject.Properties['expect'] -or $null -eq $workload.expect -or
            $null -eq $workload.expect.PSObject.Properties['outcome'] -or
            $null -eq $workload.expect.PSObject.Properties['failure_stage'] -or
            [string]::IsNullOrWhiteSpace([string]$workload.expect.outcome)) {
            throw "Workload '$id' declares no expected outcome."
        }
        if ([string]$workload.expect.outcome -cne 'halted' -or
            [string]$workload.expect.failure_stage -cne 'none') {
            throw "Workload '$id' must expect a clean halt from an approved positive payload."
        }
        foreach ($field in @('seed', 'max_console_bytes')) {
            if ($null -eq $workload.PSObject.Properties[$field] -or
                [string]$workload.$field -cnotmatch '^(0|[1-9][0-9]{0,9})$') {
                throw "Workload '$id' has an invalid $field value."
            }
        }
        if ($null -eq $workload.PSObject.Properties['expect'] -or
            $null -eq $workload.expect.PSObject.Properties['rax'] -or
            [string]$workload.expect.rax -cnotmatch '^(0|[1-9][0-9]{0,9})$') {
            throw "Workload '$id' must declare a numeric expected RAX value."
        }
        # The adapter's documented create command has no seed argument.
        if ([uint64]$workload.seed -ne 0 -or
            [uint64]$workload.expect.rax -gt [uint32]::MaxValue -or
            [uint64]$workload.max_console_bytes -gt $script:MaxConsoleBytes) {
            throw "Workload '$id' requires an unsupported seed or exceeds the expected RAX or console bound."
        }
    }

    $script:Policy = $policy
    $script:PolicyFingerprint = [Convert]::ToHexString(
        [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($raw))
    ).ToLowerInvariant()
}

function Get-AtlasPolicyVersion {
    [CmdletBinding()]
    param()
    if ($null -eq $script:Policy) { throw 'The workload policy has not been loaded.' }
    return [string]$script:Policy.policy_version
}

function Get-AtlasPolicyFingerprint {
    [CmdletBinding()]
    param()
    if ($null -eq $script:PolicyFingerprint) { throw 'The workload policy has not been loaded.' }
    return [string]$script:PolicyFingerprint
}

function Resolve-AtlasWorkload {
    <#
    .SYNOPSIS
    Resolves a workload identifier to a known Atlas configuration.
    .DESCRIPTION
    This is the only conversion from GitHub input into Atlas input. The result
    contains nothing that came from the event: the payload, size, deadline and
    expectation all come from the policy table.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$WorkloadId)

    if ($null -eq $script:Policy) { throw 'The workload policy has not been loaded.' }
    if ($WorkloadId -notmatch '^[a-z0-9][a-z0-9-]{0,63}$') {
        throw "Workload id '$WorkloadId' is not a valid identifier."
    }
    $entry = @($script:Policy.workloads | Where-Object { [string]$_.id -eq $WorkloadId })
    if ($entry.Count -eq 0) {
        throw "Workload '$WorkloadId' is not in the policy table."
    }
    $workload = $entry[0]
    return [pscustomobject]@{
        WorkloadId = [string]$workload.id
        PolicyVersion = [string]$script:Policy.policy_version
        Payload = [string]$workload.payload
        RamKib = [int]$workload.ram_kib
        DeadlineMs = [int]$workload.deadline_ms
        Seed = [uint32]$workload.seed
        ExpectOutcome = [string]$workload.expect.outcome
        ExpectFailureStage = [string]$workload.expect.failure_stage
        ExpectRax = [uint32]$workload.expect.rax
        JobTimeoutMs = [int]$workload.job_timeout_ms
        MaxConsoleBytes = [uint32]$workload.max_console_bytes
    }
}

function Test-AtlasPolicyRequest {
    <#
    .SYNOPSIS
    Rejects a request that carries anything beyond a workload identifier.
    .DESCRIPTION
    The webhook payload may name a workload and nothing else. Any additional
    field that looks like an attempt to steer the execution is rejected before
    the job is created. This is a belt-and-braces check: the receiver does not
    read those fields, but a future change might.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()]$Request)

    if ($null -eq $Request) { return $false }
    $forbidden = @(
        'command', 'cmd', 'exec', 'executable', 'path', 'script', 'args', 'arguments',
        'powershell', 'pwsh', 'cmd_exe', 'image', 'guest_image', 'image_url', 'url',
        'payload_path', 'host_path', 'vm_name', 'ram', 'ram_kib', 'memory', 'deadline',
        'deadline_ms', 'cpu', 'cpus', 'network', 'volume', 'mount', 'secret', 'token',
        'env', 'environment', 'entrypoint'
    )
    foreach ($property in $Request.PSObject.Properties) {
        $name = $property.Name.ToLowerInvariant()
        if ($name -in @('workload', 'workload_id', 'policy_version')) { continue }
        if ($forbidden -contains $name) { return $false }
    }
    return $true
}

Export-ModuleMember -Function @(
    'Import-AtlasPolicy', 'Get-AtlasPolicyVersion', 'Get-AtlasPolicyFingerprint',
    'Resolve-AtlasWorkload', 'Test-AtlasPolicyRequest'
)
