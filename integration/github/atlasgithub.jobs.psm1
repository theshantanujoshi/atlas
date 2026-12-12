# Atlas GitHub integration — job model, state machine and durable journal.
#
# A job is the unit of work between a GitHub event and a Check Run. Its state
# is durable: every transition is appended to a journal before it is acted on, so
# that a crash leaves a replayable record rather than an ambiguous state.

Set-StrictMode -Version Latest

# A dependency is imported into the global session only when it is not already
# loaded. A nested import would otherwise unbind the caller's copy.
if ($null -eq (Get-Module AtlasGitHub.Common)) {
    Import-Module (Join-Path $PSScriptRoot 'atlasgithub.common.psm1') -Global -ErrorAction Stop
}

$script:States = @(
    'RECEIVED', 'VALIDATED', 'QUEUED', 'CHECK_CREATING', 'STARTING', 'RUNNING', 'COLLECTING_RESULT',
    'COMPLETED', 'REJECTED', 'FAILED', 'TIMED_OUT', 'CANCELLED', 'WORKER_LOST',
    'SUPERVISOR_LOST', 'REPORTING_FAILED', 'REPORT_ABANDONED'
)

$script:TerminalStates = @(
    'COMPLETED', 'REJECTED', 'FAILED', 'TIMED_OUT', 'CANCELLED', 'WORKER_LOST',
    'SUPERVISOR_LOST', 'REPORTING_FAILED', 'REPORT_ABANDONED'
)

# The only legal transitions. Anything else is a defect and is refused.
$script:Transitions = @{
    'RECEIVED'         = @('VALIDATED', 'REJECTED')
    'VALIDATED'        = @('QUEUED', 'REJECTED')
    'QUEUED'           = @('CHECK_CREATING', 'STARTING', 'RUNNING', 'CANCELLED', 'REJECTED', 'FAILED', 'REPORTING_FAILED')
    'CHECK_CREATING'   = @('STARTING', 'FAILED', 'REPORTING_FAILED')
    'STARTING'         = @('RUNNING', 'COLLECTING_RESULT', 'QUEUED', 'FAILED', 'TIMED_OUT', 'CANCELLED', 'SUPERVISOR_LOST')
    'RUNNING'          = @('COLLECTING_RESULT', 'QUEUED', 'FAILED', 'TIMED_OUT', 'CANCELLED', 'WORKER_LOST', 'SUPERVISOR_LOST')
    'COLLECTING_RESULT' = @('COMPLETED', 'FAILED', 'TIMED_OUT', 'REPORTING_FAILED', 'WORKER_LOST', 'SUPERVISOR_LOST')
    'COMPLETED'        = @('REPORTING_FAILED')
    'REPORTING_FAILED' = @('REPORTING_FAILED', 'COMPLETED', 'REJECTED', 'FAILED', 'TIMED_OUT', 'CANCELLED', 'WORKER_LOST', 'SUPERVISOR_LOST', 'REPORT_ABANDONED')
    'REJECTED'         = @()
    'FAILED'           = @()
    'TIMED_OUT'        = @()
    'CANCELLED'        = @()
    'WORKER_LOST'      = @()
    'SUPERVISOR_LOST'  = @()
    'REPORT_ABANDONED' = @('REPORTING_FAILED')
}

function Get-AtlasJobStates {
    [CmdletBinding()]
    param()
    return , $script:States
}

function Test-AtlasTerminalState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$State)
    return $script:TerminalStates -contains $State
}

function Test-AtlasJobTransition {
    <#
    .SYNOPSIS
    Reports whether a state transition is legal.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$From,
        [Parameter(Mandatory)][string]$To
    )
    if (-not $script:Transitions.ContainsKey($From)) { return $false }
    return $script:Transitions[$From] -contains $To
}

function New-AtlasJob {
    <#
    .SYNOPSIS
    Creates a job record.
    .DESCRIPTION
    The commit SHA is fixed here and never changed, so a result can only ever be
    reported against the commit the job was created for.

    The optional values are untyped on purpose. A typed string parameter that
    is not supplied becomes an empty string, not null, and an empty string
    would overwrite a value that a later transition must not clear.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JobKey,
        [Parameter(Mandatory)][string]$InstallationId,
        [Parameter(Mandatory)][string]$RepositoryId,
        [Parameter(Mandatory)][string]$RepositoryFullName,
        [Parameter(Mandatory)][string]$CommitSha,
        [Parameter(Mandatory)][string]$WorkloadId,
        [Parameter(Mandatory)][string]$PolicyVersion,
        [AllowNull()][string]$PolicyFingerprint,
        [Parameter(Mandatory)][string]$EventType,
        [AllowNull()]$PullRequestNumber,
        [Parameter(Mandatory)][string]$DeliveryId
    )

    if ($CommitSha -notmatch '^[0-9a-f]{40}$') {
        throw "The commit SHA '$CommitSha' is not a full 40-character SHA."
    }
    # The job record is the durable identity of the work. Validate every
    # identity field here as well as at the webhook boundary, so a future
    # caller cannot create a job that the journal reader would reject.
    if ($InstallationId -notmatch '^[0-9]{1,20}$') {
        throw "The installation identifier '$InstallationId' is malformed."
    }
    if ($RepositoryId -notmatch '^[0-9]{1,20}$') {
        throw "The repository identifier '$RepositoryId' is malformed."
    }
    if ($RepositoryFullName -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -or
        @($RepositoryFullName.Split('/') | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) {
        throw "The repository name '$RepositoryFullName' is malformed."
    }
    if ($WorkloadId -notmatch '^[a-z0-9][a-z0-9-]{0,63}$') {
        throw "The workload identifier '$WorkloadId' is malformed."
    }
    if ($PolicyVersion -notmatch '^v[0-9]{1,3}$') {
        throw "The policy version '$PolicyVersion' is malformed."
    }
    if (-not [string]::IsNullOrWhiteSpace($PolicyFingerprint) -and $PolicyFingerprint -notmatch '^[0-9a-f]{64}$') {
        throw 'The policy fingerprint is malformed.'
    }
    if ($EventType -notmatch '^[a-z_]{1,32}$') {
        throw "The event type '$EventType' is malformed."
    }
    if ($null -ne $PullRequestNumber -and
        ([string]$PullRequestNumber -notmatch '^[0-9]{1,10}$' -or [long]$PullRequestNumber -lt 1)) {
        throw 'The pull request number is malformed.'
    }
    # The delivery identifier is written into the first durable record for the
    # job. A malformed one is rejected here, not only by the recovery reader:
    # a journal that cannot be replayed is a permanent outage.
    if ($DeliveryId -notmatch '^[0-9a-fA-F-]{8,64}$') {
        throw "The delivery identifier '$DeliveryId' is malformed."
    }
    return [pscustomobject]@{
        job_id = $JobKey
        installation_id = $InstallationId
        repository_id = $RepositoryId
        repository_full_name = $RepositoryFullName
        pull_request_number = $PullRequestNumber
        event_type = $EventType
        commit_sha = $CommitSha
        workload_id = $WorkloadId
        policy_version = $PolicyVersion
        policy_fingerprint = $PolicyFingerprint
        created_at = [DateTimeOffset]::UtcNow.ToString('o')
        queued_at = $null
        started_at = $null
        finished_at = $null
        state = 'RECEIVED'
        result = $null
        failure_stage = $null
        github_check_run_id = $null
        check_create_attempted = $false
        retry_count = 0
        cancel_requested = $false
        diagnostic_reference = $null
        delivery_ids = @($DeliveryId)
    }
}

function Test-AtlasJournalRecordText {
    <#
    .SYNOPSIS
    Reports whether one journal line is a complete job record.
    .DESCRIPTION
    A journal line without its terminating newline is ambiguous: it is either
    a torn write or a complete record that lost only its terminator. This
    helper distinguishes the two by parsing the line. A line that parses as a
    complete record is durable evidence and must not be discarded or
    truncated away.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)

    if ([string]::IsNullOrWhiteSpace($Line)) { return $false }
    $entry = $null
    try { $entry = $Line | ConvertFrom-Json -ErrorAction Stop } catch { return $false }
    return $null -ne $entry -and
        $null -ne $entry.PSObject.Properties['job_id'] -and
        $null -ne $entry.PSObject.Properties['job'] -and
        $null -ne $entry.job -and
        $null -ne $entry.job.PSObject.Properties['job_id']
}

function Test-AtlasDeliveryRecordText {
    <#
    .SYNOPSIS
    Reports whether one delivery-ledger line is a complete delivery record.
    .DESCRIPTION
    A ledger line without its terminating newline is either a torn write or a
    complete record that lost only its terminator. This helper distinguishes
    the two by parsing the line.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)

    if ([string]::IsNullOrWhiteSpace($Line)) { return $false }
    $entry = $null
    try { $entry = $Line | ConvertFrom-Json -ErrorAction Stop } catch { return $false }
    return $null -ne $entry -and
        $null -ne $entry.PSObject.Properties['delivery_id'] -and
        -not [string]::IsNullOrWhiteSpace([string]$entry.delivery_id)
}

function Write-AtlasDurableLine {
    <#
    .SYNOPSIS
    Appends one complete UTF-8 line with one writer at a time.
    .DESCRIPTION
    FileMode.Append alone is not an atomic multi-writer record operation.
    FileShare.Read admits readers but serializes writers, including writers
    from another process. Sharing violations are retried for a bounded time.
    Before appending, a complete JSON record lacking only its final newline
    is re-terminated; an incomplete trailing fragment is discarded so it
    cannot join to the next record.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Line
    )

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) {
        $null = New-Item -ItemType Directory -Path $directory -Force
    }

    # Runspace and process writers coordinate on one named mutex before
    # opening the file. The file-share retry below still covers a transient
    # holder that does not cooperate, such as a scanner or backup tool.
    $fullPath = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()
    $identity = [System.Security.Cryptography.SHA256]::HashData(
        [System.Text.Encoding]::UTF8.GetBytes($fullPath))
    $mutex = [System.Threading.Mutex]::new($false,
        'Local\AtlasJournal.' + [Convert]::ToHexString($identity))
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(15000)
        } catch [System.Threading.AbandonedMutexException] {
            # The previous owner exited mid-write; the torn-tail repair below
            # makes its partial record harmless.
            $acquired = $true
        }
        if (-not $acquired) {
            throw 'Timed out waiting for the job journal writer lock.'
        }

        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Line + "`n")
        for ($attempt = 1; $attempt -le 600; $attempt++) {
            $stream = $null
            try {
                $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::OpenOrCreate,
                    [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::Read)
                if ($stream.Length -gt 0) {
                    $stream.Seek(-1, [System.IO.SeekOrigin]::End) | Out-Null
                    if ($stream.ReadByte() -ne 10) {
                        $lastNewline = -1L
                        for ($position = $stream.Length - 1; $position -ge 0; $position--) {
                            $stream.Seek($position, [System.IO.SeekOrigin]::Begin) | Out-Null
                            if ($stream.ReadByte() -eq 10) { $lastNewline = $position; break }
                        }
                        # The trailing fragment is either a complete record
                        # that lost only its terminator, or a torn write. A
                        # complete record is re-terminated so the last durable
                        # state transition survives; only a torn fragment is
                        # discarded.
                        $fragmentLength = $stream.Length - ($lastNewline + 1)
                        $fragment = ''
                        if ($fragmentLength -gt 0) {
                            $stream.Seek($lastNewline + 1, [System.IO.SeekOrigin]::Begin) | Out-Null
                            $fragmentBytes = [byte[]]::new($fragmentLength)
                            $read = $stream.Read($fragmentBytes, 0, $fragmentLength)
                            if ($read -eq $fragmentLength) {
                                $fragment = [System.Text.Encoding]::UTF8.GetString($fragmentBytes)
                            }
                        }
                        if ((Test-AtlasJournalRecordText -Line $fragment) -or
                            (Test-AtlasDeliveryRecordText -Line $fragment)) {
                            $stream.Seek(0, [System.IO.SeekOrigin]::End) | Out-Null
                            $stream.WriteByte(10)
                        } else {
                            $stream.SetLength($lastNewline + 1)
                        }
                    }
                }
                $stream.Seek(0, [System.IO.SeekOrigin]::End) | Out-Null
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush($true)
                return
            } catch [System.IO.IOException] {
                $win32Code = $_.Exception.HResult -band 0xffff
                if ($win32Code -notin @(32, 33) -or $attempt -eq 600) { throw }
            } finally {
                if ($null -ne $stream) { $stream.Dispose() }
            }
            Start-Sleep -Milliseconds (10 + ($attempt % 5))
        }
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Copy-AtlasJobRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Job)

    $values = [ordered]@{}
    foreach ($property in $Job.PSObject.Properties) {
        $values[$property.Name] = $property.Value
    }
    if (-not $values.Contains('check_create_attempted')) { $values['check_create_attempted'] = $false }
    return [pscustomobject]$values
}

function Set-AtlasJobRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Target,
        [Parameter(Mandatory)][object]$Source
    )

    foreach ($property in $Source.PSObject.Properties) {
        if ($null -eq $Target.PSObject.Properties[$property.Name]) {
            $Target | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value
        } else {
            $Target.PSObject.Properties[$property.Name].Value = $property.Value
        }
    }
}

function Add-AtlasJournalEntry {
    <#
    .SYNOPSIS
    Appends one record to the durable job journal.
    .DESCRIPTION
    The record is flushed to disk before the call returns, so a crash cannot
    lose a transition that has already been acted on.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][object]$Entry
    )

    Write-AtlasDurableLine -Path $JournalPath -Line ($Entry | ConvertTo-Json -Compress -Depth 8)
}

function Enter-AtlasJournalLease {
    <#
    .SYNOPSIS
    Gives one service process exclusive ownership of a job journal.
    .DESCRIPTION
    The caller holds the returned stream until the service stops. A stale
    lock file is harmless: Windows releases the file handle when its owner
    exits. A second service cannot replay and execute the same jobs while
    the first one owns this journal, even if it uses another listener port.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$JournalPath)

    $lockPath = [System.IO.Path]::GetFullPath($JournalPath) + '.owner.lock'
    $directory = [System.IO.Path]::GetDirectoryName($lockPath)
    $null = [System.IO.Directory]::CreateDirectory($directory)
    try {
        return [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate,
            [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch [System.IO.IOException] {
        throw 'Another Atlas GitHub service owns this job journal.'
    }
}

function Read-AtlasJournal {
    <#
    .SYNOPSIS
    Reads the job journal and returns the current state of every job.
    .DESCRIPTION
    The journal is append-only. Replaying it reconstructs the job table; the
    last entry for a job wins. An incomplete final line, which a crash during
    a write can leave, is ignored. A complete JSON record without a final
    newline is replayed and validated like any other record.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$JournalPath)

    $jobs = [ordered]@{}
    if (-not (Test-Path -LiteralPath $JournalPath -PathType Leaf)) { return $jobs }

    $reader = [System.IO.File]::Open($JournalPath, [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $tailHasNewline = $reader.Length -eq 0
        if ($reader.Length -gt 0) {
            $reader.Seek(-1, [System.IO.SeekOrigin]::End) | Out-Null
            $tailHasNewline = $reader.ReadByte() -eq 10
        }
    } finally { $reader.Dispose() }

    $lines = [System.IO.File]::ReadLines($JournalPath).GetEnumerator()
    try {
        if (-not $lines.MoveNext()) { return $jobs }
        while ($true) {
            $line = [string]$lines.Current
            $hasNext = $lines.MoveNext()
            if (-not $hasNext -and -not $tailHasNewline) {
                # The last line has no terminator. It is a torn write unless
                # it parses as a complete record, in which case it is durable
                # evidence that lost only its newline and must be replayed.
                if (-not (Test-AtlasJournalRecordText -Line $line)) { break }
            }
            if ([string]::IsNullOrWhiteSpace($line)) {
                throw 'The job journal contains an empty complete record.'
            }
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $entry = $null
                try { $entry = $line | ConvertFrom-Json -ErrorAction Stop } catch { }
                $valid = $null -ne $entry -and
                    $null -ne $entry.PSObject.Properties['job_id'] -and
                    $null -ne $entry.PSObject.Properties['job'] -and
                    $null -ne $entry.job -and
                    $null -ne $entry.job.PSObject.Properties['job_id']
                if (-not $valid) {
                    throw 'The job journal contains a malformed complete record.'
                }
                $job = $entry.job
                # Core identity fields were mandatory even in the original
                # job schema. Only the optional legacy fields below have
                # defined defaults; never invent an identity for a damaged
                # record or defer its rejection to a StrictMode dereference.
                foreach ($field in @('installation_id', 'repository_id', 'repository_full_name',
                        'commit_sha', 'workload_id', 'policy_version', 'event_type')) {
                    $property = $job.PSObject.Properties[$field]
                    if ($null -eq $property -or [string]::IsNullOrWhiteSpace([string]$property.Value)) {
                        throw 'The job journal contains an incomplete job identity.'
                    }
                }
                if ([string]$entry.job_id -cne [string]$job.job_id -or
                    $script:States -cnotcontains [string]$job.state) {
                    throw 'The job journal contains a conflicting job record.'
                }
                $hasFrom = $null -ne $entry.PSObject.Properties['from']
                $hasTo = $null -ne $entry.PSObject.Properties['to']
                $from = $null
                if ($hasFrom -xor $hasTo) {
                    throw 'The job journal contains an incomplete transition.'
                }
                if ($hasFrom) {
                    $from = [string]$entry.from
                    $to = [string]$entry.to
                    if ($script:States -cnotcontains $from -or
                        $script:States -cnotcontains $to -or
                        $to -cne [string]$job.state -or
                        ($from -cne $to -and -not (Test-AtlasJobTransition -From $from -To $to))) {
                        throw 'The job journal contains an invalid state transition.'
                    }
                }
                if ($job.PSObject.Properties['delivery_ids']) {
                    $job.delivery_ids = @($job.delivery_ids)
                } else {
                    $job | Add-Member -NotePropertyName delivery_ids -NotePropertyValue @()
                }
                if (-not $job.PSObject.Properties['policy_fingerprint']) {
                    $job | Add-Member -NotePropertyName policy_fingerprint -NotePropertyValue $null
                }
                if (-not $job.PSObject.Properties['check_create_attempted']) {
                    # Older journals predate this explicit marker. A recovered
                    # CHECK_CREATING (or later) record without an ID may follow
                    # a successful POST whose response was lost. Never infer
                    # that it is safe to create another remote Check Run.
                    $storedCheckId = if ($job.PSObject.Properties['github_check_run_id']) {
                        [string]$job.github_check_run_id
                    } else { '' }
                    $mayHavePosted = [string]$job.state -notin @('RECEIVED', 'VALIDATED', 'QUEUED') -and
                        [string]::IsNullOrWhiteSpace($storedCheckId)
                    $job | Add-Member -NotePropertyName check_create_attempted -NotePropertyValue $mayHavePosted
                }
                # A journal written before durable cancellation existed has no
                # cancellation flag. A missing flag means "not cancelled".
                if (-not $job.PSObject.Properties['cancel_requested']) {
                    $job | Add-Member -NotePropertyName cancel_requested -NotePropertyValue $false
                }
                if (-not $job.PSObject.Properties['retry_count']) {
                    $job | Add-Member -NotePropertyName retry_count -NotePropertyValue 0
                }
                # ConvertFrom-Json turns ISO timestamps into DateTime. The live
                # job always carries invariant round-trip strings, so a replay
                # on a non-English locale reads the same instant.
                foreach ($field in @('created_at', 'queued_at', 'started_at', 'finished_at')) {
                    if ($null -eq $job.PSObject.Properties[$field]) { continue }
                    $value = $job.$field
                    if ($value -is [DateTimeOffset]) {
                        $job.$field = $value.ToString('o')
                    } elseif ($value -is [DateTime]) {
                        $job.$field = ([DateTimeOffset]$value).ToString('o')
                    }
                }
                if ($jobs.Contains([string]$job.job_id)) {
                    $previous = $jobs[[string]$job.job_id]
                    # Legacy first-record snapshots had no transition fields.
                    # Every later record must name the preceding state.
                    if (-not $hasFrom -or $from -cne [string]$previous.state) {
                        throw 'The job journal contains a discontinuous state transition.'
                    }
                    foreach ($field in @('installation_id', 'repository_id', 'repository_full_name',
                            'commit_sha', 'workload_id', 'policy_version', 'policy_fingerprint', 'event_type')) {
                        if ([string]$previous.$field -cne [string]$job.$field) {
                            throw 'The job journal changed an immutable job identity.'
                        }
                    }
                    foreach ($deliveryId in @($previous.delivery_ids)) {
                        if (@($job.delivery_ids) -cnotcontains [string]$deliveryId) {
                            throw 'The job journal removed an accepted delivery.'
                        }
                    }
                    $previousCheckId = if ($previous.PSObject.Properties['github_check_run_id']) {
                        [string]$previous.github_check_run_id
                    } else { '' }
                    $nextCheckId = if ($job.PSObject.Properties['github_check_run_id']) {
                        [string]$job.github_check_run_id
                    } else { '' }
                    if (-not [string]::IsNullOrWhiteSpace($previousCheckId) -and
                        $previousCheckId -cne $nextCheckId) {
                        throw 'The job journal changed an assigned Check Run identifier.'
                    }
                }
                $jobs[[string]$job.job_id] = $job
            }
            if (-not $hasNext) { break }
        }
    } finally { $lines.Dispose() }
    return $jobs
}

function Update-AtlasJobState {
    <#
    .SYNOPSIS
    Applies a state transition to a job and journals it.
    .DESCRIPTION
    The transition is refused unless the table in this module allows it. The
    journal entry is written before the caller acts on the new state, so the
    durable record never trails the observable behaviour.

    Only the values the caller supplies are written. A value that is not
    supplied stays as it was, so that a later transition cannot clear the
    check run identifier or the diagnostic reference of an earlier one.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][string]$To,
        [AllowNull()]$Result,
        [AllowNull()]$FailureStage,
        [AllowNull()]$CheckRunId,
        [AllowNull()]$DiagnosticReference,
        [AllowNull()]$Note,
        [switch]$MarkCheckCreateAttempt,
        [switch]$ClearCheckCreateAttempt,
        [switch]$ResetRetryCount
    )

    # The listener can add a delivery while a worker advances this same job.
    # Hold one lock across snapshot, append and live update so journal records
    # cannot overwrite a delivery or transition from another runspace.
    [System.Threading.Monitor]::Enter($Job)
    try {
        $from = [string]$Job.state
        if ($from -eq $To -and -not $MarkCheckCreateAttempt -and -not $ClearCheckCreateAttempt -and
            -not $ResetRetryCount -and
            $null -eq $CheckRunId) { return $Job }
        if (-not (Test-AtlasJobTransition -From $from -To $To)) {
            throw "Illegal job transition from '$from' to '$To'."
        }
        $next = Copy-AtlasJobRecord -Job $Job
        $next.state = $To
        if ($null -ne $Result) { $next.result = $Result }
        if ($null -ne $FailureStage) { $next.failure_stage = $FailureStage }
        if ($null -ne $CheckRunId) { $next.github_check_run_id = $CheckRunId }
        if ($To -eq 'CHECK_CREATING' -or $MarkCheckCreateAttempt) { $next.check_create_attempted = $true }
        if ($ClearCheckCreateAttempt) {
            if ($from -ne 'REPORT_ABANDONED' -or $To -ne 'REPORTING_FAILED' -or
                -not [string]::IsNullOrWhiteSpace([string]$Job.github_check_run_id)) {
                throw 'An uncertain Check Run create can only be cleared by manual reporting recovery.'
            }
            $next.check_create_attempted = $false
        }
        if ($ResetRetryCount) { $next.retry_count = 0 }
        if ($null -ne $DiagnosticReference) { $next.diagnostic_reference = $DiagnosticReference }
        switch ($To) {
            'QUEUED' { $next.queued_at = [DateTimeOffset]::UtcNow.ToString('o') }
            # A requeued job keeps the deadline of its first attempt. Only a
            # job that has never started gets a new start time.
            'STARTING' {
                if ([string]::IsNullOrWhiteSpace([string]$next.started_at)) {
                    $next.started_at = [DateTimeOffset]::UtcNow.ToString('o')
                }
            }
        }
        if (Test-AtlasTerminalState -State $To) { $next.finished_at = [DateTimeOffset]::UtcNow.ToString('o') }

        $entry = [ordered]@{
            at = [DateTimeOffset]::UtcNow.ToString('o')
            job_id = $Job.job_id
            from = $from
            to = $To
            note = $Note
            job = $next
        }
        Add-AtlasJournalEntry -JournalPath $JournalPath -Entry $entry
        Set-AtlasJobRecord -Target $Job -Source $next
        return $Job
    } finally {
        [System.Threading.Monitor]::Exit($Job)
    }
}

function Add-AtlasJobDelivery {
    <#
    .SYNOPSIS
    Records that a delivery was seen for a job.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][string]$DeliveryId
    )

    [System.Threading.Monitor]::Enter($Job)
    try {
        $known = @($Job.delivery_ids)
        if ($known -contains $DeliveryId) { return $false }
        $next = Copy-AtlasJobRecord -Job $Job
        $next.delivery_ids = @($known + $DeliveryId)
        $entry = [ordered]@{
            at = [DateTimeOffset]::UtcNow.ToString('o')
            job_id = $Job.job_id
            from = [string]$Job.state
            to = [string]$Job.state
            note = "delivery $DeliveryId"
            job = $next
        }
        Add-AtlasJournalEntry -JournalPath $JournalPath -Entry $entry
        $Job.delivery_ids = $next.delivery_ids
        return $true
    } finally {
        [System.Threading.Monitor]::Exit($Job)
    }
}

function Add-AtlasReportRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][object]$Job
    )
    [System.Threading.Monitor]::Enter($Job)
    try {
        if ([string]$Job.state -ne 'REPORTING_FAILED') {
            throw 'Only a reporting-failed job may be retried.'
        }
        $next = Copy-AtlasJobRecord -Job $Job
        $next.retry_count = [int]$Job.retry_count + 1
        Add-AtlasJournalEntry -JournalPath $JournalPath -Entry ([ordered]@{
            at = [DateTimeOffset]::UtcNow.ToString('o')
            job_id = $Job.job_id
            from = 'REPORTING_FAILED'
            to = 'REPORTING_FAILED'
            note = 'report retry'
            job = $next
        })
        $Job.retry_count = $next.retry_count
        return $Job
    } finally {
        [System.Threading.Monitor]::Exit($Job)
    }
}

function Test-AtlasJobDelivered {
    <#
    .SYNOPSIS
    Reports whether a delivery has already been seen for a job.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Job,
        [Parameter(Mandatory)][string]$DeliveryId
    )
    return @($Job.delivery_ids) -contains $DeliveryId
}

function Add-AtlasCancelRequest {
    <#
    .SYNOPSIS
    Records a cancellation durably against a non-terminal job.
    .DESCRIPTION
    The in-process cancellation registry is lost when the service restarts.
    A cancellation that was requested but not yet observed is therefore also
    written to the journal. Recovery and the job worker read the flag from the
    durable job record, so a restart cannot silently resume cancelled work.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$JournalPath,
        [Parameter(Mandatory)][object]$Job
    )

    [System.Threading.Monitor]::Enter($Job)
    try {
        if (Test-AtlasTerminalState -State ([string]$Job.state)) {
            throw 'The job is already terminal.'
        }
        if ([bool]$Job.cancel_requested) { return $false }
        $next = Copy-AtlasJobRecord -Job $Job
        $next.cancel_requested = $true
        Add-AtlasJournalEntry -JournalPath $JournalPath -Entry ([ordered]@{
            at = [DateTimeOffset]::UtcNow.ToString('o')
            job_id = $Job.job_id
            from = [string]$Job.state
            to = [string]$Job.state
            note = 'cancellation requested'
            job = $next
        })
        Set-AtlasJobRecord -Target $Job -Source $next
        return $true
    } finally {
        [System.Threading.Monitor]::Exit($Job)
    }
}

function Test-AtlasJobCancellationRequested {
    <#
    .SYNOPSIS
    Reports whether the durable job record carries a cancellation request.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Job)

    if ($null -eq $Job.PSObject.Properties['cancel_requested']) { return $false }
    return [bool]$Job.cancel_requested
}

function Get-AtlasRecoveredDeliveries {
    <#
    .SYNOPSIS
    Rebuilds the delivery index from the durable job records.
    .DESCRIPTION
    Every accepted workload delivery is part of a journalled job snapshot.
    Recovery uses that one durable record instead of requiring a second file
    append to make acceptance and replay agree after a crash.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Jobs)

    $owners = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    foreach ($job in $Jobs.Values) {
        foreach ($deliveryId in @($job.delivery_ids)) {
            $id = [string]$deliveryId
            if ($id -notmatch '^[0-9a-fA-F-]{8,64}$') {
                throw 'The job journal contains an invalid delivery identifier.'
            }
            if ($owners.ContainsKey($id) -and $owners[$id] -cne [string]$job.job_id) {
                throw 'The job journal assigns one delivery to conflicting jobs.'
            }
            $owners[$id] = [string]$job.job_id
        }
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($id in $owners.Keys) { $null = $seen.Add($id) }
    return , $seen
}

function Get-AtlasDeliveryLedgerPath {
    <#
    .SYNOPSIS
    Derives the delivery ledger path from the journal path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$JournalPath)
    return "$JournalPath.deliveries"
}

function Read-AtlasDeliveryLedger {
    <#
    .SYNOPSIS
    Reads the delivery ledger and returns the delivery identifiers it holds.
    .DESCRIPTION
    The ledger is append-only and records every delivery the service has
    accepted, whether or not the delivery produced a job. It is what makes
    "one delivery produces at most one job" durable across a restart, rather
    than a property of the job table alone.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LedgerPath)

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf)) { return , $seen }
    $reader = [System.IO.File]::Open($LedgerPath, [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $tailHasNewline = $reader.Length -eq 0
        if ($reader.Length -gt 0) {
            $reader.Seek(-1, [System.IO.SeekOrigin]::End) | Out-Null
            $tailHasNewline = $reader.ReadByte() -eq 10
        }
    } finally { $reader.Dispose() }

    $lines = [System.IO.File]::ReadLines($LedgerPath).GetEnumerator()
    try {
        if (-not $lines.MoveNext()) { return , $seen }
        while ($true) {
            $line = [string]$lines.Current
            $hasNext = $lines.MoveNext()
            if (-not $hasNext -and -not $tailHasNewline) {
                # The last line has no terminator. It is a torn write unless
                # it parses as a complete delivery record, in which case it is
                # durable evidence that lost only its newline. Dropping it
                # would let an already-accepted delivery run a second time.
                if (-not (Test-AtlasDeliveryRecordText -Line $line)) { break }
            }
            if ([string]::IsNullOrWhiteSpace($line)) {
                throw 'The delivery ledger contains an empty complete record.'
            }
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $entry = $null
                try { $entry = $line | ConvertFrom-Json -ErrorAction Stop } catch { }
                if ($null -eq $entry -or $null -eq $entry.PSObject.Properties['delivery_id'] -or
                    [string]::IsNullOrWhiteSpace([string]$entry.delivery_id)) {
                    throw 'The delivery ledger contains a malformed complete record.'
                }
                $null = $seen.Add([string]$entry.delivery_id)
            }
            if (-not $hasNext) { break }
        }
    } finally { $lines.Dispose() }
    # The set is returned wrapped, so that an empty ledger reaches the caller
    # as an empty set rather than as nothing.
    return , $seen
}

function Add-AtlasDeliveryRecord {
    <#
    .SYNOPSIS
    Records that a delivery has been seen.
    .DESCRIPTION
    The record is flushed before the call returns, so that a crash cannot
    lose the fact that a delivery was already accepted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LedgerPath,
        [Parameter(Mandatory)][string]$DeliveryId,
        [AllowNull()][string]$JobId
    )

    $entry = [ordered]@{
        at = [DateTimeOffset]::UtcNow.ToString('o')
        delivery_id = $DeliveryId
        job_id = $JobId
    }
    Write-AtlasDurableLine -Path $LedgerPath -Line ($entry | ConvertTo-Json -Compress -Depth 4)
}

Export-ModuleMember -Function @(
    'Get-AtlasJobStates', 'Test-AtlasTerminalState', 'Test-AtlasJobTransition', 'New-AtlasJob',
    'Add-AtlasJournalEntry', 'Enter-AtlasJournalLease', 'Read-AtlasJournal', 'Update-AtlasJobState', 'Add-AtlasJobDelivery',
    'Add-AtlasReportRetry', 'Add-AtlasCancelRequest', 'Test-AtlasJobCancellationRequested',
    'Test-AtlasJobDelivered', 'Get-AtlasRecoveredDeliveries',
    'Get-AtlasDeliveryLedgerPath', 'Read-AtlasDeliveryLedger', 'Add-AtlasDeliveryRecord'
)
