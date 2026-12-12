# Atlas GitHub integration — a mock GitHub API for the integration tests.
#
# The mock speaks the small part of the REST API the integration uses, over a
# loopback TCP listener. It records every request so that a test can assert on
# the check-run lifecycle, and it can be told to fail so that the retry,
# rate-limit and outage paths are exercised against real HTTP rather than
# against a stubbed function.

Set-StrictMode -Version Latest

# Keep the fixture's Add/Clear interface and FIFO pagination while making
# enumeration a stable snapshot across the test and accept runspaces.
if ($null -eq ('Atlas.Tests.MockCheckRunCollection' -as [type])) {
    Add-Type -TypeDefinition @'
namespace Atlas.Tests {
    public sealed class MockCheckRunCollection : System.Collections.Concurrent.ConcurrentQueue<object> {
        public void Add(object item) { Enqueue(item); }
    }
}
'@
}

function Start-AtlasMockGitHubApi {
    <#
    .SYNOPSIS
    Starts the mock GitHub API and returns its control object.
    .PARAMETER Port
    The loopback port to listen on.
    #>
    [CmdletBinding()]
    param([int]$Port = 18100)

    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $Port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port

    $state = [pscustomobject]@{
        listener = $listener
        port = $Port
        base_url = "http://127.0.0.1:$Port"
        # The accept loop records requests on its own runspace while the test
        # runspace reads them. A concurrent queue makes the snapshot safe.
        requests = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        # A swallowed handler failure would surface only as a transport error
        # in the client. Record it so tests can tell a mock defect from a
        # deliberately injected fault.
        errors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        # Opt-in, FIFO responses for deterministic recovery schedules. Each
        # matching response replaces one endpoint reply. AfterEndpoint also
        # models a POST committing remotely before its response is lost locally.
        responses = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        failure_mode = $null
        failure_status = 500
        failure_count = 0
        failure_path_like = ''
        failure_method = ''
        # Optional latency only for a matching injected fault, capped at 5 s.
        failure_delay_milliseconds = 0
        check_run_id = 4242
        app_id = 123456
        check_runs = [Atlas.Tests.MockCheckRunCollection]::new()
        hidden_check_run_sha = ''
        hidden_check_run_lookups = 0
        token = 'a-test-installation-token'
        installation_id = 987654
        repository_id = 555111
        repository_full_name = 'atlas-example/atlas-example'
        stop = $false
    }

    # The accept loop runs on its own runspace. A thread-pool task cannot run
    # a PowerShell script block, because the thread it lands on has no
    # runspace.
    $shell = [PowerShell]::Create()
    $null = $shell.AddScript({
        param($State)
        while (-not $State.stop) {
            try { $client = $State.listener.AcceptTcpClient() } catch { break }
            try {
                $stream = $client.GetStream()
                # The head is read here rather than by a module function: the
                # accept loop runs in its own runspace, where the module's
                # functions are not defined.
                $headBuffer = [System.Collections.Generic.List[byte]]::new()
                $headByte = [byte[]]::new(1)
                while ($headBuffer.Count -lt 65536) {
                    $read = $stream.Read($headByte, 0, 1)
                    if ($read -le 0) { break }
                    $headBuffer.Add($headByte[0])
                    $count = $headBuffer.Count
                    if ($count -ge 4 -and $headBuffer[$count - 4] -eq 13 -and $headBuffer[$count - 3] -eq 10 -and
                        $headBuffer[$count - 2] -eq 13 -and $headBuffer[$count - 1] -eq 10) { break }
                }
                $head = [System.Text.Encoding]::UTF8.GetString($headBuffer.ToArray())
                $lines = $head -split "`r`n"
                $requestLine = $lines[0] -split ' '
                $headers = @{}
                foreach ($line in $lines[1..($lines.Count - 1)]) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    $index = $line.IndexOf(':')
                    if ($index -lt 1) { continue }
                    $headers[$line.Substring(0, $index).Trim()] = $line.Substring($index + 1).Trim()
                }
                $length = 0
                if ($headers.ContainsKey('Content-Length')) { $length = [int]$headers['Content-Length'] }
                $body = ''
                if ($length -gt 0) {
                    $buffer = [byte[]]::new($length)
                    $read = 0
                    while ($read -lt $length) {
                        $count = $stream.Read($buffer, $read, $length - $read)
                        if ($count -le 0) { break }
                        $read += $count
                    }
                    $body = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
                }
                $State.requests.Enqueue([pscustomobject]@{
                    method = $requestLine[0]
                    path = $requestLine[1]
                    headers = $headers
                    body = $body
                })

                $status = 200
                $payload = '{}'
                $extraHeaders = ''
                $declaredLength = $null
                $omitLength = $false
                $planned = $null
                if ($State.responses.TryPeek([ref]$planned) -and
                    $requestLine[0] -eq $planned.method -and $requestLine[1] -like $planned.path_like) {
                    $null = $State.responses.TryDequeue([ref]$planned)
                } else { $planned = $null }
                $failureApplies = ($null -ne $State.failure_mode -and $State.failure_count -gt 0)
                if ($failureApplies -and -not [string]::IsNullOrWhiteSpace([string]$State.failure_method)) {
                    $failureApplies = ($requestLine[0] -eq $State.failure_method)
                }
                if ($failureApplies -and -not [string]::IsNullOrWhiteSpace([string]$State.failure_path_like)) {
                    $failureApplies = ($requestLine[1] -like $State.failure_path_like)
                }
                if ($null -ne $planned -and -not $planned.after_endpoint) {
                    if ($planned.disconnect) { continue }
                    $status = $planned.status
                    if ($null -ne $planned.body) { $payload = $planned.body }
                    if (-not [string]::IsNullOrEmpty($planned.location)) {
                        $extraHeaders = "Location: $($planned.location)`r`n"
                    }
                } elseif ($failureApplies) {
                    $delay = $State.failure_delay_milliseconds
                    if ($delay -isnot [int] -or $delay -lt 0 -or $delay -gt 5000) {
                        throw 'Mock failure delay must be an integer from 0 through 5000 milliseconds.'
                    }
                    $State.failure_count--
                    if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
                    $status = $State.failure_status
                    $payload = '{"message":"mock failure"}'
                } elseif ($requestLine[1] -eq '/oversize-announced') {
                    # Announce more than the client limit without sending the
                    # body. A bounded client rejects from headers immediately;
                    # a buffering client waits for an impossible full body.
                    $payload = ''
                    $declaredLength = 2097152
                } elseif ($requestLine[1] -eq '/oversize-not-found') {
                    # Even a 404 cannot mean absence when its body violates
                    # the transport bound.
                    $status = 404
                    $payload = ''
                    $declaredLength = 2097152
                } elseif ($requestLine[1] -eq '/oversize-streamed') {
                    # Exercise the read limit when no Content-Length exists.
                    $payload = 'x' * 1048577
                    $omitLength = $true
                } elseif ($requestLine[1] -eq '/redirect-test') {
                    # A redirect must never be followed: the Authorization
                    # header would travel to the new origin. The test asserts
                    # that the client reports the 302 and never requests /stolen.
                    $status = 302
                    $extraHeaders = "Location: http://127.0.0.1:$($State.port)/stolen`r`n"
                } elseif ($requestLine[1] -like '/app/installations/*/access_tokens') {
                    if ([string]$headers['Authorization'] -notmatch '^Bearer [^.]+\.[^.]+\.[^.]+$') {
                        $status = 401
                        $payload = '{"message":"App JWT required"}'
                    } else {
                        $status = 201
                        $payload = '{"token":"' + $State.token + '","expires_at":"2099-01-01T00:00:00Z"}'
                    }
                } elseif ($requestLine[0] -eq 'GET' -and
                    $requestLine[1] -eq "/repos/$($State.repository_full_name)") {
                    if ([string]$headers['Authorization'] -cne "Bearer $($State.token)") {
                        $status = 401
                        $payload = '{"message":"installation token required"}'
                    } else {
                        $payload = @{ id = $State.repository_id; full_name = $State.repository_full_name } |
                            ConvertTo-Json -Compress
                    }
                } elseif ($requestLine[1] -like '*/installation') {
                    # The installation that GitHub reports for the repository.
                    # The mock can be told to report none, so that the
                    # authorization cross-check can be exercised.
                    if ([string]$headers['Authorization'] -notmatch '^Bearer [^.]+\.[^.]+\.[^.]+$') {
                        $status = 401
                        $payload = '{"message":"App JWT required"}'
                    } elseif ($State.installation_id -le 0) {
                        $status = 404
                        $payload = '{"message":"Not Found"}'
                    } else {
                        $status = 200
                        $payload = '{"id":' + $State.installation_id + '}'
                    }
                } elseif ($requestLine[0] -eq 'GET' -and $requestLine[1] -like '*/commits/*/check-runs?*') {
                    $sha = ($requestLine[1] -split '/commits/')[1].Split('/')[0]
                    $runs = @($State.check_runs.ToArray() | Where-Object { $_.head_sha -ceq $sha })
                    if ($sha -ceq [string]$State.hidden_check_run_sha -and
                        $State.hidden_check_run_lookups -gt 0) {
                        $State.hidden_check_run_lookups--
                        $runs = @()
                    }
                    $page = 1
                    $perPage = 30
                    if ($requestLine[1] -match '(?:\?|&)page=(\d+)') { $page = [int]$Matches[1] }
                    if ($requestLine[1] -match '(?:\?|&)per_page=(\d+)') { $perPage = [int]$Matches[1] }
                    $selected = @($runs | Select-Object -Skip (($page - 1) * $perPage) -First $perPage)
                    $payload = @{ total_count = $runs.Count; check_runs = $selected } | ConvertTo-Json -Compress -Depth 6
                } elseif ($requestLine[0] -eq 'POST' -and $requestLine[1] -like '*/check-runs') {
                    $created = $body | ConvertFrom-Json
                    # GitHub assigns a fresh identifier to every Check Run.
                    # Reusing one would make a lookup by ID ambiguous as soon as
                    # a test run creates more than one.
                    $createdId = [long]$State.check_run_id
                    $State.check_run_id = $createdId + 1
                    $State.check_runs.Add([pscustomobject]@{
                        id = $createdId
                        head_sha = [string]$created.head_sha
                        name = [string]$created.name
                        external_id = [string]$created.external_id
                        status = 'queued'
                        app = @{ id = $State.app_id }
                    })
                    $status = 201
                    $payload = '{"id":' + $createdId + ',"status":"queued"}'
                } elseif ($requestLine[0] -eq 'GET' -and $requestLine[1] -match '/check-runs/([0-9]+)$') {
                    $id = [long]$Matches[1]
                    $run = $State.check_runs.ToArray() | Where-Object { [long]$_.id -eq $id } | Select-Object -First 1
                    if ($null -eq $run) {
                        $status = 404
                        $payload = '{"message":"Not Found"}'
                    } else {
                        $payload = $run | ConvertTo-Json -Compress -Depth 6
                    }
                } elseif ($requestLine[1] -match '/check-runs/([0-9]+)$') {
                    $id = [long]$Matches[1]
                    $run = $State.check_runs.ToArray() | Where-Object { [long]$_.id -eq $id } | Select-Object -First 1
                    if ($null -eq $run) {
                        $status = 404
                        $payload = '{"message":"Not Found"}'
                    } else {
                        if ($requestLine[0] -eq 'PATCH') {
                            $updated = $body | ConvertFrom-Json
                            if ($null -ne $updated.PSObject.Properties['status']) {
                                $run | Add-Member -NotePropertyName status -NotePropertyValue ([string]$updated.status) -Force
                            }
                            if ($null -ne $updated.PSObject.Properties['conclusion']) {
                                $run | Add-Member -NotePropertyName conclusion -NotePropertyValue ([string]$updated.conclusion) -Force
                            }
                        }
                        $payload = $run | ConvertTo-Json -Compress -Depth 6
                    }
                }
                if ($null -ne $planned -and $planned.after_endpoint) {
                    if ($planned.disconnect) { continue }
                    $status = $planned.status
                    if ($null -ne $planned.body) { $payload = $planned.body }
                    if (-not [string]::IsNullOrEmpty($planned.location)) {
                        $extraHeaders = "Location: $($planned.location)`r`n"
                    }
                }
                $contentLength = if ($null -eq $declaredLength) { [System.Text.Encoding]::UTF8.GetByteCount($payload) } else { $declaredLength }
                $lengthHeader = if ($omitLength) { '' } else { "Content-Length: $contentLength`r`n" }
                $response = "HTTP/1.1 $status OK`r`nContent-Type: application/json`r`n$($extraHeaders)$($lengthHeader)Connection: close`r`n`r`n$payload"
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($response)
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            } catch {
                $State.errors.Enqueue([pscustomobject]@{
                    message = $_.Exception.Message
                    detail = $_.Exception.ToString()
                })
            }
            finally {
                try { $client.Dispose() } catch { }
            }
        }
    })
    $null = $shell.AddArgument($state)
    $handle = $shell.BeginInvoke()

    $state | Add-Member -NotePropertyName accept_shell -NotePropertyValue $shell
    $state | Add-Member -NotePropertyName accept_handle -NotePropertyValue $handle
    return $state
}

function Add-AtlasMockResponse {
    <# Queues at most 32 one-shot replies; no scripts execute in the listener. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PATCH')][string]$Method,
        [Parameter(Mandatory)][ValidateLength(1, 4096)][string]$PathLike,
        [ValidateRange(200, 599)][int]$Status = 200,
        [AllowNull()][ValidateLength(0, 1048576)][string]$Body = $null,
        [switch]$Disconnect,
        [switch]$AfterEndpoint,
        [ValidateLength(0, 4096)][string]$Location = ''
    )
    if ($State.responses.Count -ge 32) { throw 'The mock response schedule is full.' }
    if ($Location -match '[\r\n]') { throw 'The mock redirect location must be one header value.' }
    $State.responses.Enqueue([pscustomobject]@{
        method = $Method; path_like = $PathLike; status = $Status
        body = $(if ($PSBoundParameters.ContainsKey('Body')) { $Body } else { $null })
        disconnect = [bool]$Disconnect; after_endpoint = [bool]$AfterEndpoint; location = $Location
    })
}

function Stop-AtlasMockGitHubApi {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$State)
    $State.stop = $true
    try { $State.listener.Stop() } catch { }
    try { $State.accept_shell.Stop() } catch { }
    try { $State.accept_shell.Dispose() } catch { }
}

function Get-AtlasMockRequest {
    <#
    .SYNOPSIS
    Returns the recorded requests that match a method and path fragment.
    .DESCRIPTION
    The result is one array object, so that an empty result is still an
    array rather than nothing. A caller must therefore index the result
    directly: wrapping the call in @() would produce an array holding the
    array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State,
        [string]$Method = '',
        [string]$PathLike = ''
    )
    $matched = @($State.requests.ToArray() | Where-Object {
        ($Method -eq '' -or $_.method -eq $Method) -and
        ($PathLike -eq '' -or $_.path -like $PathLike)
    })
    # The array is returned wrapped, so that an empty result reaches the
    # caller as an empty array rather than as nothing.
    return , $matched
}

Export-ModuleMember -Function @(
    'Start-AtlasMockGitHubApi', 'Stop-AtlasMockGitHubApi', 'Get-AtlasMockRequest', 'Add-AtlasMockResponse'
)
