# Atlas GitHub integration — webhook receiver.
#
# The receiver validates a GitHub webhook delivery and turns it into a job
# request. It never executes a workload inside the request: the handler
# validates, creates the job, enqueues it and answers.
#
# The HTTP surface is deliberately minimal. It is intended to sit behind a
# TLS-terminating reverse proxy, because GitHub reaches it over the internet.
# It implements only what GitHub's webhook POST needs.

Set-StrictMode -Version Latest

$script:AllowedEvents = @('check_suite', 'installation', 'installation_repositories', 'ping')

function Read-AtlasHttpHead {
    <#
    .SYNOPSIS
    Reads the request head, bounded.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.Stream]$Stream,
        [Parameter(Mandatory)][int]$MaxBytes,
        [int]$TimeoutMilliseconds = 10000
    )

    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    $buffer = [System.Collections.Generic.List[byte]]::new()
    $one = [byte[]]::new(1)
    $state = 0
    while ($buffer.Count -lt $MaxBytes) {
        $remaining = $TimeoutMilliseconds - [int]$deadline.ElapsedMilliseconds
        if ($remaining -le 0) { throw 'The request head timed out.' }
        if ($Stream.CanTimeout) { $Stream.ReadTimeout = $remaining }
        $read = $Stream.Read($one, 0, 1)
        if ($read -le 0) { break }
        $buffer.Add($one[0])
        # Detect the end of the head: \r\n\r\n
        $count = $buffer.Count
        if ($count -ge 4 -and
            $buffer[$count - 4] -eq 13 -and $buffer[$count - 3] -eq 10 -and
            $buffer[$count - 2] -eq 13 -and $buffer[$count - 1] -eq 10) {
            $state = 1
            break
        }
    }
    if ($state -ne 1) { throw 'The request head was incomplete or too large.' }
    return [System.Text.Encoding]::UTF8.GetString($buffer.ToArray())
}

function ConvertTo-AtlasHttpRequest {
    <#
    .SYNOPSIS
    Parses a request head into a method, target and headers.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Head)

    $lines = $Head -split "`r`n"
    $requestLine = $lines[0]
    $parts = $requestLine -split ' '
    if ($parts.Count -lt 2) { throw 'The request line is malformed.' }
    $method = $parts[0].ToUpperInvariant()
    $target = $parts[1]

    $headers = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $lines[1..($lines.Count - 1)]) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $index = $line.IndexOf(':')
        if ($index -lt 1) { throw 'A request header is malformed.' }
        $name = $line.Substring(0, $index).Trim()
        $value = $line.Substring($index + 1).Trim()
        if ($name -notmatch '^[A-Za-z0-9-]+$') { throw 'A request header name is malformed.' }
        if ($headers.ContainsKey($name)) { throw 'A request header is repeated.' }
        $headers[$name] = $value
    }
    return [pscustomobject]@{ Method = $method; Target = $target; Headers = $headers }
}

function Read-AtlasHttpBody {
    <#
    .SYNOPSIS
    Reads exactly Content-Length bytes, bounded.
    .DESCRIPTION
    Chunked transfer encoding is refused: a body whose length is not declared
    cannot be signed reliably, and GitHub always declares Content-Length.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.Stream]$Stream,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Headers,
        [Parameter(Mandatory)][int]$MaxBytes,
        [int]$TimeoutMilliseconds = 10000
    )

    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    if ($Headers.ContainsKey('Transfer-Encoding')) {
        throw 'Chunked transfer encoding is not accepted.'
    }
    if (-not $Headers.ContainsKey('Content-Length')) {
        throw 'The request does not declare a Content-Length.'
    }
    $length = 0
    if (-not [int]::TryParse($Headers['Content-Length'], [ref]$length) -or $length -lt 0) {
        throw 'The Content-Length is malformed.'
    }
    if ($length -gt $MaxBytes) { throw 'The request body is too large.' }
    $body = [byte[]]::new($length)
    $read = 0
    while ($read -lt $length) {
        $remaining = $TimeoutMilliseconds - [int]$deadline.ElapsedMilliseconds
        if ($remaining -le 0) { throw 'The request body timed out.' }
        if ($Stream.CanTimeout) { $Stream.ReadTimeout = $remaining }
        $count = $Stream.Read($body, $read, $length - $read)
        if ($count -le 0) { throw 'The request body was shorter than its Content-Length.' }
        $read += $count
    }
    return $body
}

function Get-AtlasWebhookJobRequest {
    <#
    .SYNOPSIS
    Validates a delivery and extracts the job request it implies.
    .DESCRIPTION
    The order of checks is the order of the threat model: signature first, then
    event, then delivery, then the payload's own fields. A delivery that fails
    any check is rejected.

    More than one webhook secret is accepted, so that the secret can be
    rotated without a window in which every delivery is rejected.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Headers,
        [Parameter(Mandatory)][byte[]]$Body,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Secrets,
        [AllowEmptyString()][string]$WorkloadId
    )

    if (-not (Test-AtlasWebhookSignature -Body $Body -Header $Headers['X-Hub-Signature-256'] -Secrets $Secrets)) {
        throw 'The webhook signature did not verify.'
    }
    $event = [string]$Headers['X-GitHub-Event']
    if ($event -notin $script:AllowedEvents) {
        throw "The '$event' event is not accepted."
    }
    $delivery = [string]$Headers['X-GitHub-Delivery']
    # GitHub delivery identifiers are UUIDs. The delivery identifier is the
    # idempotency key for a job, so the external form is required to be exactly
    # the shape GitHub sends rather than merely a safe character string.
    if ($delivery -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        throw 'The delivery identifier is malformed.'
    }

    # GitHub sends a signed ping when an App webhook is created or updated.
    # Acknowledging it proves reachability and keeps the App's delivery record
    # healthy; it creates no work and reads no payload field.
    if ($event -eq 'ping') {
        return [pscustomobject]@{
            kind = 'ping'
            delivery_id = $delivery
            event = $event
            installation_id = ''
        }
    }

    $payload = [System.Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
    if ($null -eq $payload.PSObject.Properties['installation']) {
        throw 'The payload names no installation.'
    }
    $installationId = [string]$payload.installation.id
    if ($installationId -notmatch '^[0-9]+$') { throw 'The installation identifier is malformed.' }

    $repository = $null
    $commitSha = $null
    $pullRequest = $null
    switch ($event) {
        'check_suite' {
            if ([string]$payload.action -ne 'requested') {
                return [pscustomobject]@{
                    kind = 'ignored_check_suite'
                    delivery_id = $delivery
                    event = $event
                    installation_id = $installationId
                }
            }
            if ($null -eq $payload.PSObject.Properties['check_suite']) { throw 'The payload names no check suite.' }
            $repository = $payload.repository
            $commitSha = [string]$payload.check_suite.head_sha
        }
        'installation' {
            # No workload: the installation event only confirms the App.
            return [pscustomobject]@{
                kind = 'installation'
                delivery_id = $delivery
                event = $event
                installation_id = $installationId
            }
        }
        'installation_repositories' {
            return [pscustomobject]@{
                kind = 'installation_repositories'
                delivery_id = $delivery
                event = $event
                installation_id = $installationId
            }
        }
    }

    if ($null -eq $repository) { throw 'The payload names no repository.' }
    if ([string]::IsNullOrWhiteSpace($WorkloadId)) { throw "The '$event' event names no workload." }
    $repositoryId = [string]$repository.id
    if ($repositoryId -notmatch '^[0-9]+$') { throw 'The repository identifier is malformed.' }
    $fullName = [string]$repository.full_name
    if ($fullName -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or
        @($fullName.Split('/') | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) {
        throw 'The repository name is malformed.'
    }
    if ($commitSha -notmatch '^[0-9a-f]{40}$') { throw 'The commit SHA is malformed.' }

    return [pscustomobject]@{
        kind = 'workload'
        delivery_id = $delivery
        event = $event
        installation_id = $installationId
        repository_id = $repositoryId
        repository_full_name = $fullName
        commit_sha = $commitSha
        pull_request_number = $pullRequest
        workload_id = $WorkloadId
    }
}

function Write-AtlasHttpResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.IO.Stream]$Stream,
        [Parameter(Mandatory)][int]$StatusCode,
        [string]$Reason = 'OK'
    )
    $body = ''
    $head = "HTTP/1.1 $StatusCode $Reason`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($head + $body)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

Export-ModuleMember -Function @(
    'Read-AtlasHttpHead', 'ConvertTo-AtlasHttpRequest', 'Read-AtlasHttpBody',
    'Get-AtlasWebhookJobRequest', 'Write-AtlasHttpResponse'
)
