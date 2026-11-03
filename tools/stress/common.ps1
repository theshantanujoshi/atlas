# Common Utilities for Atlas Stress Testing Series
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-PowerShellExecutable {
    # Check for pwsh in PATH
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($null -ne $pwsh) { return $pwsh.Source }

    # Check common install locations for PowerShell 7
    $candidates = @(
        "C:\Program Files\PowerShell\7-preview\pwsh.exe",
        "C:\Program Files\PowerShell\7\pwsh.exe",
        "$env:LOCALAPPDATA\Microsoft\PowerShell\pwsh.exe"
    )
    foreach ($cand in $candidates) {
        if (Test-Path -LiteralPath $cand) { return $cand }
    }

    # Fallback to current PowerShell executable
    return (Get-Process -Id $PID).Path
}

function Find-BinaryDirectory([string]$PreferredDir = "") {
    if (-not [string]::IsNullOrWhiteSpace($PreferredDir) -and (Test-Path -LiteralPath $PreferredDir)) {
        $resolved = (Resolve-Path -LiteralPath $PreferredDir).Path
        if (Test-Path -LiteralPath (Join-Path $resolved 'hybrid_vmm.exe')) {
            return $resolved
        }
    }

    $repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
    $searchPaths = @(
        (Join-Path $repoRoot 'build\Release'),
        (Join-Path $repoRoot 'build\Debug'),
        (Join-Path $repoRoot 'build')
    )

    foreach ($path in $searchPaths) {
        if (Test-Path -LiteralPath (Join-Path $path 'hybrid_vmm.exe')) {
            return $path
        }
    }

    throw "Could not locate Atlas binary directory containing hybrid_vmm.exe. Checked: $($searchPaths -join ', ')"
}

function Get-AtlasBinary([string]$BinaryDirectory, [string]$Name) {
    $exeName = if ($Name.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) { $Name } else { "$Name.exe" }
    $path = Join-Path $BinaryDirectory $exeName
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Atlas binary not found: $path"
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Ensure-EvidenceDirectory([string]$Path) {
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $resolved)) {
        New-Item -ItemType Directory -Path $resolved -Force | Out-Null
    }
    return $resolved
}

function Invoke-AtlasScript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string[]]$Commands,
        [Parameter(Mandatory)][string]$EvidenceDirectory,
        [Parameter(Mandatory)][string]$Label,
        [int]$TimeoutSeconds = 60
    )

    $evidence = Ensure-EvidenceDirectory $EvidenceDirectory
    $scriptFile = Join-Path $evidence "$Label.commands.txt"
    $stdoutFile = Join-Path $evidence "$Label.stdout.jsonl"
    $stderrFile = Join-Path $evidence "$Label.stderr.txt"

    [System.IO.File]::WriteAllLines($scriptFile, $Commands, [System.Text.Encoding]::ASCII)

    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.WorkingDirectory = Split-Path -Parent $Executable
    $start.Arguments = '--script "' + $scriptFile + '"'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if (-not $process.Start()) {
            throw "Failed to start $Executable for test $Label"
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $completed = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $completed) {
            $process.Kill()
            throw "Test '$Label' timed out after $TimeoutSeconds seconds"
        }

        [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask))
        $stopwatch.Stop()

        [System.IO.File]::WriteAllText($stdoutFile, $stdoutTask.Result, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($stderrFile, $stderrTask.Result, [System.Text.UTF8Encoding]::new($false))

        $events = [System.Collections.Generic.List[object]]::new()
        foreach ($line in ($stdoutTask.Result -split "`r?`n")) {
            $trimmed = $line.Trim()
            if ($trimmed.StartsWith('{') -and $trimmed.EndsWith('}')) {
                try {
                    $events.Add(($trimmed | ConvertFrom-Json))
                } catch {
                    # Non-JSON or broken line
                }
            }
        }

        $diagnostics = [System.Collections.Generic.List[object]]::new()
        foreach ($line in ($stderrTask.Result -split "`r?`n")) {
            $trimmed = $line.Trim()
            if ($trimmed.StartsWith('{') -and $trimmed.EndsWith('}')) {
                try {
                    $diagnostics.Add(($trimmed | ConvertFrom-Json))
                } catch {
                    # Non-JSON diagnostic line
                }
            }
        }

        return [PSCustomObject]@{
            Label         = $Label
            ExitCode      = $process.ExitCode
            ElapsedMs     = $stopwatch.ElapsedMilliseconds
            Events        = $events
            Diagnostics   = $diagnostics
            StdoutPath    = $stdoutFile
            StderrPath    = $stderrFile
            ScriptPath    = $scriptFile
            Success       = ($process.ExitCode -eq 0)
        }
    } finally {
        $process.Dispose()
    }
}

function Invoke-TestBinary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BinaryPath,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory)][string]$EvidenceDirectory,
        [Parameter(Mandatory)][string]$Label,
        [int]$TimeoutSeconds = 60
    )

    $evidence = Ensure-EvidenceDirectory $EvidenceDirectory
    $stdoutFile = Join-Path $evidence "$Label.stdout.txt"
    $stderrFile = Join-Path $evidence "$Label.stderr.txt"

    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $BinaryPath
    $start.WorkingDirectory = Split-Path -Parent $BinaryPath
    foreach ($arg in $Arguments) {
        $start.ArgumentList.Add($arg)
    }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if (-not $process.Start()) {
            throw "Failed to start $BinaryPath"
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $completed = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $completed) {
            $process.Kill()
            throw "Test binary '$Label' timed out after $TimeoutSeconds seconds"
        }

        [System.Threading.Tasks.Task]::WaitAll(@($stdoutTask, $stderrTask))
        $stopwatch.Stop()

        [System.IO.File]::WriteAllText($stdoutFile, $stdoutTask.Result, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($stderrFile, $stderrTask.Result, [System.Text.UTF8Encoding]::new($false))

        return [PSCustomObject]@{
            Label      = $Label
            ExitCode   = $process.ExitCode
            ElapsedMs  = $stopwatch.ElapsedMilliseconds
            Stdout     = $stdoutTask.Result
            Stderr     = $stderrTask.Result
            StdoutPath = $stdoutFile
            StderrPath = $stderrFile
            Success    = ($process.ExitCode -eq 0)
        }
    } finally {
        $process.Dispose()
    }
}

function Assert-NoOrphanWorkers([string]$BinaryDirectory) {
    $workerExe = Join-Path $BinaryDirectory 'hybrid_vmm.exe'
    $candidates = Get-Process -Name 'hybrid_vmm' -ErrorAction SilentlyContinue
    $orphans = @()
    if ($null -ne $candidates) {
        foreach ($proc in $candidates) {
            try {
                if ([string]::Equals($proc.Path, $workerExe, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $orphans += $proc.Id
                }
            } catch {
                # Access denied or exited
            }
        }
    }
    if ($orphans.Count -gt 0) {
        throw "Detected $($orphans.Count) orphan worker process(es): $($orphans -join ', ')"
    }
}
