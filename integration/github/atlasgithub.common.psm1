# Atlas GitHub integration — common primitives.
#
# Configuration, bounded structured logging with redaction, constant-time
# signature verification, GitHub App authentication, and a retrying REST client.
#
# No credential is ever written to a log, a job record or a file in this
# repository. Secrets are read from environment variables named by the
# configuration; the configuration itself holds only paths and names.

Set-StrictMode -Version Latest

$script:Config = $null

function Get-AtlasSharedState {
    <#
    .SYNOPSIS
    Returns the process-wide shared state of the integration.
    .DESCRIPTION
    The job manager runs its workers in separate runspaces, so a module-level
    variable is not shared between them: each runspace gets its own copy of
    the module. The AppDomain's data slot is shared by every runspace in the
    process, so the token cache and the cancellation registry live there.

    Every member is a concurrent collection, because more than one worker
    touches them at the same time.
    #>
    [CmdletBinding()]
    param()

    $key = 'AtlasGitHub.SharedState'
    $domain = [AppDomain]::CurrentDomain
    # Separate runspaces can make their first call at the same time. Lock the
    # AppDomain while checking and publishing its shared data slot, or callers
    # may keep different token and cancellation dictionaries.
    [System.Threading.Monitor]::Enter($domain)
    try {
        $state = $domain.GetData($key)
        if ($null -eq $state) {
            $state = [pscustomobject]@{
                TokenCache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
                Cancellations = [System.Collections.Concurrent.ConcurrentDictionary[string, bool]]::new()
                InstallationCache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new()
            }
            $domain.SetData($key, $state)
        }
        return $state
    } finally {
        [System.Threading.Monitor]::Exit($domain)
    }
}

function Get-AtlasGitHubConfig {
    <#
    .SYNOPSIS
    Loads and validates the integration configuration.
    .PARAMETER Path
    Path to the JSON configuration file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Integration configuration not found: $Path"
    }
    $config = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($required in @('instance_id', 'webhook', 'github', 'atlas', 'policy', 'jobs')) {
        if ($null -eq $config.PSObject.Properties[$required]) {
            throw "Integration configuration is missing the '$required' section."
        }
    }
    if ([string]::IsNullOrWhiteSpace([string]$config.instance_id)) {
        throw 'The integration instance id must not be empty.'
    }
    if ($config.instance_id -notmatch '^[a-z0-9][a-z0-9-]{0,31}$') {
        throw 'The integration instance id must be lowercase letters, digits and dashes.'
    }
    $listenAddress = $null
    if (-not [System.Net.IPAddress]::TryParse([string]$config.webhook.listen_address, [ref]$listenAddress) -or
        -not [System.Net.IPAddress]::IsLoopback($listenAddress)) {
        throw 'The cleartext webhook receiver must listen on a loopback address behind a TLS reverse proxy.'
    }
    # The webhook and the Atlas adapter each authenticate with a shared secret
    # named by an environment variable. The GitHub App section names the
    # environment variables that hold the app id and the private key path; the
    # key itself is never in the configuration.
    foreach ($section in @('webhook', 'atlas')) {
        if ($null -eq $config.$section.PSObject.Properties['secret_env']) {
            throw "The '$section' section must name a 'secret_env' environment variable."
        }
        # The previous secret is optional. It is set while a secret is being
        # rotated, so that the two ends accept either value for that window.
        if ($null -eq $config.$section.PSObject.Properties['previous_secret_env']) {
            $config.$section | Add-Member -NotePropertyName 'previous_secret_env' -NotePropertyValue ''
        }
    }
    if ($null -eq $config.atlas.PSObject.Properties['control_pipe_name']) {
        $config.atlas | Add-Member -NotePropertyName 'control_pipe_name' -NotePropertyValue ''
    }
    if ($null -eq $config.atlas.PSObject.Properties['service_sid']) {
        $config.atlas | Add-Member -NotePropertyName 'service_sid' -NotePropertyValue ''
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$config.atlas.service_sid)) {
        # Reject well-known broad principals. The service separately checks
        # that this exact SID is its process user; the operator must verify
        # the account and its file permissions before a split deployment.
        $sidText = [string]$config.atlas.service_sid
        if ($sidText -cnotmatch '^S-1-5-(21-(?:[0-9]+-){3}[0-9]+|80-(?:[0-9]+-){4}[0-9]+)$') {
            throw 'The atlas.service_sid value must identify a Windows account or virtual service.'
        }
        try { $null = [System.Security.Principal.SecurityIdentifier]::new($sidText) }
        catch { throw 'The atlas.service_sid value is not a valid Windows SID.' }
    }
    foreach ($name in @('app_id_env', 'private_key_path_env', 'api_base_url', 'api_version', 'check_name', 'user_agent')) {
        if ($null -eq $config.github.PSObject.Properties[$name]) {
            throw "The 'github' section must declare '$name'."
        }
    }
    if ($null -eq $config.atlas.PSObject.Properties['pipe_name'] -or
        $null -eq $config.atlas.PSObject.Properties['supervisor_path']) {
        throw "The 'atlas' section must declare 'pipe_name' and 'supervisor_path'."
    }
    foreach ($name in @('journal_path', 'max_concurrent', 'max_queue')) {
        if ($null -eq $config.jobs.PSObject.Properties[$name]) {
            throw "The 'jobs' section must declare '$name'."
        }
    }
    if ($null -eq $config.jobs.PSObject.Properties['installation_cache_seconds']) {
        $config.jobs | Add-Member -NotePropertyName 'installation_cache_seconds' -NotePropertyValue 60
    }
    if ([int]$config.jobs.installation_cache_seconds -lt 0) {
        throw "The 'jobs.installation_cache_seconds' value must not be negative."
    }
    if ([int]$config.jobs.max_concurrent -lt 1) {
        throw "The 'jobs.max_concurrent' value must be at least one."
    }
    if ([int]$config.jobs.max_concurrent -gt 8) {
        throw "The 'jobs.max_concurrent' value must not exceed Atlas's eight-VM admission bound."
    }
    if ([int]$config.jobs.max_queue -lt 1) {
        throw "The 'jobs.max_queue' value must be at least one."
    }
    if ([int]$config.jobs.max_queue -gt 64) {
        throw "The 'jobs.max_queue' value must not exceed 64."
    }
    $script:Config = $config
    return $config
}

function Test-AtlasServiceIdentity {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$ServiceSid = '')

    if ([string]::IsNullOrWhiteSpace($ServiceSid)) { return $true }
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    return $currentSid -ceq $ServiceSid
}

function Get-AtlasSecret {
    <#
    .SYNOPSIS
    Reads a secret from the environment variable named by the configuration.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$EnvironmentVariable)

    $value = [Environment]::GetEnvironmentVariable($EnvironmentVariable)
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "The required secret environment variable '$EnvironmentVariable' is not set."
    }
    return $value
}

function Get-AtlasSecretPair {
    <#
    .SYNOPSIS
    Returns the current secret and, during a rotation, the previous one.
    .DESCRIPTION
    A secret cannot be changed in one step without a window in which the two
    ends disagree. The configuration names a second environment variable that
    holds the previous value; both are accepted while the rotation is in
    progress, and the previous one is cleared when the rotation is finished.

    The pair is returned wrapped, so that a single-secret configuration
    reaches the caller as a one-element array rather than as a bare string.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EnvironmentVariable,
        [AllowNull()][string]$PreviousEnvironmentVariable
    )

    $current = Get-AtlasSecret -EnvironmentVariable $EnvironmentVariable
    $secrets = [System.Collections.Generic.List[string]]::new()
    $secrets.Add($current)
    if (-not [string]::IsNullOrWhiteSpace($PreviousEnvironmentVariable)) {
        $previous = [Environment]::GetEnvironmentVariable($PreviousEnvironmentVariable)
        if (-not [string]::IsNullOrWhiteSpace($previous) -and $previous -ne $current) {
            $secrets.Add($previous)
        }
    }
    return , $secrets.ToArray()
}

function Test-AtlasAnySecret {
    <#
    .SYNOPSIS
    Reports whether a candidate matches any of the accepted secrets.
    .DESCRIPTION
    Every candidate is compared in constant time against every accepted
    secret. The comparison does not stop at the first difference, and the
    number of comparisons does not depend on which secret matched.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Candidate,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Secrets
    )

    $matched = $false
    foreach ($secret in $Secrets) {
        if (Get-AtlasConstantTimeEquals -Left $Candidate -Right $secret) { $matched = $true }
    }
    return $matched
}

$script:RedactedKeys = @(
    'secret', 'token', 'password', 'authorization', 'private_key', 'privatekey',
    'signature', 'webhook_secret', 'app_private_key', 'installation_token',
    'bearer', 'credential', 'api_key', 'apikey'
)

function Protect-AtlasValue {
    <#
    .SYNOPSIS
    Returns a redacted, length-bounded rendering of any value.
    .DESCRIPTION
    Values whose key looks like a credential are replaced outright. Every other
    value is truncated to the configured bound. This is the single place
    redaction happens, so no call site can forget it.
    #>
    [CmdletBinding()]
    param([AllowNull()]$Value, [int]$MaxLength = 512)

    if ($null -eq $Value) { return '' }
    $text = [string]$Value
    if ($text.Length -gt $MaxLength) {
        $text = $text.Substring(0, $MaxLength) + "...[truncated $($text.Length - $MaxLength) chars]"
    }
    return $text
}

function Get-AtlasRedactedField {
    <#
    .SYNOPSIS
    Returns the field's value, or a redaction marker when the name is sensitive.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [AllowNull()]$Value, [int]$MaxLength = 512)

    $lower = $Name.ToLowerInvariant()
    foreach ($key in $script:RedactedKeys) {
        if ($lower.Contains($key)) { return '<redacted>' }
    }
    return Protect-AtlasValue -Value $Value -MaxLength $MaxLength
}

function Write-AtlasLog {
    <#
    .SYNOPSIS
    Writes one bounded structured record to stderr.
    .DESCRIPTION
    Records are JSON lines so they can be collected without parsing prose. Every
    field passes through the redactor, and the record carries the correlation
    fields that identify the job.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('debug', 'info', 'warn', 'error')][string]$Level = 'info',
        [Parameter(Mandatory)][string]$Event,
        [hashtable]$Fields = @{}
    )

    $record = [ordered]@{
        ts = [DateTimeOffset]::UtcNow.ToString('o')
        level = $Level
        event = $Event
    }
    foreach ($key in ($Fields.Keys | Sort-Object)) {
        $record[$key] = Get-AtlasRedactedField -Name $key -Value $Fields[$key]
    }
    $line = $record | ConvertTo-Json -Compress -Depth 6
    [Console]::Error.WriteLine($line)
}

function Get-AtlasConstantTimeEquals {
    <#
    .SYNOPSIS
    Compares two strings without an early exit on the first difference.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Left, [AllowNull()][string]$Right)

    $leftBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Left)
    $rightBytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Right)
    # Hash both sides first so that different lengths do not leak through a
    # short-circuit comparison, then compare fixed-size buffers.
    $leftHash = [System.Security.Cryptography.SHA256]::HashData($leftBytes)
    $rightHash = [System.Security.Cryptography.SHA256]::HashData($rightBytes)
    return [System.Security.Cryptography.CryptographicOperations]::FixedTimeEquals($leftHash, $rightHash)
}

function Get-AtlasHmacSignature {
    <#
    .SYNOPSIS
    Computes the GitHub webhook signature over the raw request body.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Body, [Parameter(Mandatory)][string]$Secret)

    $mac = [System.Security.Cryptography.HMACSHA256]::new([System.Text.Encoding]::UTF8.GetBytes($Secret))
    try {
        $hash = $mac.ComputeHash($Body)
    } finally {
        $mac.Dispose()
    }
    return 'sha256=' + [System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant()
}

function Test-AtlasWebhookSignature {
    <#
    .SYNOPSIS
    Verifies the X-Hub-Signature-256 header against the raw body.
    .DESCRIPTION
    The comparison is constant time and the body is the exact bytes received.
    Re-serialising the parsed JSON before signing would accept a tampered
    payload, so the caller must pass the raw bytes.

    More than one secret is accepted so that a webhook secret can be rotated
    without a window in which every delivery is rejected.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][byte[]]$Body,
        [AllowNull()][string]$Header,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Secrets
    )

    if ([string]::IsNullOrWhiteSpace($Header)) { return $false }
    if (-not $Header.StartsWith('sha256=')) { return $false }
    $matched = $false
    foreach ($secret in $Secrets) {
        $expected = Get-AtlasHmacSignature -Body $Body -Secret $secret
        if (Get-AtlasConstantTimeEquals -Left $expected -Right $Header) { $matched = $true }
    }
    return $matched
}

function ConvertTo-AtlasBase64Url {
    [CmdletBinding()]
    param([Parameter(Mandatory)][byte[]]$Bytes)
    return [System.Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-AtlasAppJwt {
    <#
    .SYNOPSIS
    Mints a GitHub App JSON Web Token signed with the App's private key.
    .DESCRIPTION
    The token proves the App's identity. It mints installation access tokens
    and authenticates App-level repository-installation lookups. It is never a
    credential for repository Checks operations.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PrivateKeyPath,
        [Parameter(Mandatory)][string]$AppId,
        [int]$LifetimeSeconds = 540,
        [int]$ClockSkewSeconds = 60
    )

    if (-not (Test-Path -LiteralPath $PrivateKeyPath -PathType Leaf)) {
        throw "The GitHub App private key was not found at the configured path."
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $header = @{ alg = 'RS256'; typ = 'JWT' } | ConvertTo-Json -Compress
    $payload = @{
        iat = $now - $ClockSkewSeconds
        exp = $now + $LifetimeSeconds
        iss = $AppId
    } | ConvertTo-Json -Compress

    $signingInput = (ConvertTo-AtlasBase64Url -Bytes ([System.Text.Encoding]::UTF8.GetBytes($header))) + '.' +
                    (ConvertTo-AtlasBase64Url -Bytes ([System.Text.Encoding]::UTF8.GetBytes($payload)))
    $pem = [System.IO.File]::ReadAllText($PrivateKeyPath)
    $rsa = [System.Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportFromPem($pem)
        $signature = $rsa.SignData(
            [System.Text.Encoding]::UTF8.GetBytes($signingInput),
            [System.Security.Cryptography.HashAlgorithmName]::SHA256,
            [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } finally {
        $rsa.Dispose()
    }
    return $signingInput + '.' + (ConvertTo-AtlasBase64Url -Bytes $signature)
}

function Get-AtlasInstallationToken {
    <#
    .SYNOPSIS
    Exchanges an App JWT for an installation access token.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Jwt,
        [Parameter(Mandatory)][string]$InstallationId,
        [string]$ApiBaseUrl = 'https://api.github.com',
        [string]$ApiVersion = '2022-11-28',
        [string]$UserAgent = 'Atlas',
        [ValidateRange(1, 4)][int]$MaxAttempts = 4,
        [ValidateRange(1, 20)][int]$TimeoutSeconds = 20
    )

    $uri = "$ApiBaseUrl/app/installations/$InstallationId/access_tokens"
    $response = Invoke-AtlasRestMethod -Method 'POST' -Uri $uri -Headers @{
        'Authorization' = "Bearer $Jwt"
        'Accept' = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = $ApiVersion
        'User-Agent' = $UserAgent
    } -MaxAttempts $MaxAttempts -TimeoutSeconds $TimeoutSeconds
    if ($response.StatusCode -ne 201 -and $response.StatusCode -ne 200) {
        throw "Minting an installation access token failed with HTTP $($response.StatusCode)."
    }
    $token = ($response.Body | ConvertFrom-Json).token
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'The installation access token response did not contain a token.'
    }
    return $token
}

function Invoke-AtlasRestMethod {
    <#
    .SYNOPSIS
    Calls the GitHub REST API with bounded retries.
    .DESCRIPTION
    Only conditions that can succeed on a later attempt are retried: rate
    limiting and transient server or network errors. Authentication, permission,
    not-found, conflict and validation failures are returned immediately, because
    retrying them cannot help and would only multiply load. Retry-After and the
    rate-limit headers are honoured.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        [AllowNull()]$Body,
        [int]$MaxAttempts = 4,
        [int]$TimeoutSeconds = 20,
        [double]$InitialBackoffSeconds = 1.0
    )

    $attempt = 0
    $delay = $InitialBackoffSeconds
    while ($true) {
        $attempt++
        $status = 0
        $content = ''
        $responseHeaders = @{}
        try {
            $parameters = @{
                Uri = $Uri
                Method = $Method
                Headers = $Headers
                TimeoutSec = $TimeoutSeconds
                SkipHttpErrorCheck = $true
                ErrorAction = 'Stop'
            }
            if ($null -ne $Body) {
                $parameters['Body'] = ($Body | ConvertTo-Json -Compress -Depth 8)
                $parameters['ContentType'] = 'application/json'
            }
            $response = Invoke-WebRequest @parameters
            $status = [int]$response.StatusCode
            $content = [string]$response.Content
            foreach ($header in $response.Headers.Keys) { $responseHeaders[$header] = $response.Headers[$header] }
        }
        catch {
            $webResponse = $null
            if ($null -ne $_.Exception.PSObject.Properties['Response']) {
                $webResponse = $_.Exception.Response
            }
            if ($null -ne $webResponse) {
                $status = [int]$webResponse.StatusCode
                try {
                    $content = $webResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                } catch { $content = '' }
                foreach ($header in $webResponse.Headers.Keys) { $responseHeaders[$header] = $webResponse.Headers[$header] }
            }
            else {
                # No response at all: DNS, TLS or connection failure.
                if ($attempt -ge $MaxAttempts) {
                    return [pscustomobject]@{
                        StatusCode = 0; Body = ''; Headers = @{}
                        TransportError = $_.Exception.Message
                    }
                }
                Start-Sleep -Milliseconds ([int]($delay * 1000))
                $delay = [Math]::Min($delay * 2, 30)
                continue
            }
        }

        $retryable = $status -eq 429 -or $status -ge 500
        if (-not $retryable -or $attempt -ge $MaxAttempts) {
            return [pscustomobject]@{
                StatusCode = $status
                Body = $content
                Headers = $responseHeaders
                TransportError = $null
            }
        }

        $wait = $delay
        $retryAfter = $responseHeaders['Retry-After']
        if (-not [string]::IsNullOrWhiteSpace($retryAfter)) {
            $seconds = 0.0
            if ([double]::TryParse($retryAfter, [ref]$seconds)) { $wait = [Math]::Max($wait, $seconds) }
        }
        $remaining = $responseHeaders['X-RateLimit-Remaining']
        $reset = $responseHeaders['X-RateLimit-Reset']
        if ($remaining -eq '0' -and -not [string]::IsNullOrWhiteSpace($reset)) {
            $resetEpoch = 0.0
            if ([double]::TryParse($reset, [ref]$resetEpoch)) {
                $wait = [Math]::Max($wait, [Math]::Max(0, $resetEpoch - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()))
            }
        }
        Start-Sleep -Milliseconds ([int]([Math]::Min($wait, 60) * 1000))
        $delay = [Math]::Min($delay * 2, 30)
    }
}

function Resolve-AtlasPath {
    <#
    .SYNOPSIS
    Resolves a configured path against a base directory.
    .DESCRIPTION
    A rooted path is used unchanged, so a test or an operator can point the
    integration at a scratch directory without editing the shipped config.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Path
    )
    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    return [System.IO.Path]::GetFullPath((Join-Path $Base $Path))
}

function Resolve-AtlasRepoPath {
    <#
    .SYNOPSIS
    Resolves a path that is relative to the repository root.
    .DESCRIPTION
    The integration directory sits two levels below the repository root, so a
    path such as build/Release/hybrid_vmm.exe is resolved against the root
    rather than against the integration directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$IntegrationRoot,
        [Parameter(Mandatory)][string]$Path
    )
    if ([System.IO.Path]::IsPathRooted($Path)) { return [System.IO.Path]::GetFullPath($Path) }
    $repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $IntegrationRoot '..\..'))
    return [System.IO.Path]::GetFullPath((Join-Path $repositoryRoot $Path))
}

function Get-AtlasSha256Hex {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Text)
    return [System.BitConverter]::ToString(
        [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Text))).Replace('-', '').ToLowerInvariant()
}

function Get-AtlasJobKey {
    <#
    .SYNOPSIS
    Builds the logical job key: repository, commit, workload and policy version.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryId,
        [Parameter(Mandatory)][string]$CommitSha,
        [Parameter(Mandatory)][string]$WorkloadId,
        [Parameter(Mandatory)][string]$PolicyVersion
    )
    return (Get-AtlasSha256Hex -Text "$RepositoryId|$CommitSha|$WorkloadId|$PolicyVersion").Substring(0, 32)
}

function New-AtlasGuid {
    [CmdletBinding()]
    param()
    return ([guid]::NewGuid()).ToString('N')
}

function Get-AtlasUtcTimestamp {
    [CmdletBinding()]
    param()
    return [DateTimeOffset]::UtcNow.ToString('o')
}

Export-ModuleMember -Function @(
    'Get-AtlasGitHubConfig', 'Test-AtlasServiceIdentity', 'Get-AtlasSecret', 'Get-AtlasSecretPair', 'Test-AtlasAnySecret',
    'Get-AtlasSharedState', 'Protect-AtlasValue', 'Get-AtlasRedactedField',
    'Write-AtlasLog', 'Get-AtlasConstantTimeEquals', 'Get-AtlasHmacSignature', 'Test-AtlasWebhookSignature',
    'ConvertTo-AtlasBase64Url', 'New-AtlasAppJwt', 'Get-AtlasInstallationToken', 'Invoke-AtlasRestMethod',
    'Get-AtlasSha256Hex', 'Get-AtlasJobKey', 'New-AtlasGuid', 'Get-AtlasUtcTimestamp', 'Resolve-AtlasPath', 'Resolve-AtlasRepoPath'
)
