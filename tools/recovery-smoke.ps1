[CmdletBinding()]
param([Parameter(Mandatory)][string]$Executable)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$resolved = (Resolve-Path -LiteralPath $Executable).Path
$script = Join-Path ([System.IO.Path]::GetTempPath()) ("atlas-recovery-" + [guid]::NewGuid().ToString('N') + '.txt')
try {
    Set-Content -LiteralPath $script -Encoding ascii -Value @(
        'create recovery smoke', 'configure recovery', 'start recovery',
        'wait recovery', 'delete recovery', 'quit'
    )
    $start = [System.Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $resolved
    $start.ArgumentList.Add('--script')
    $start.ArgumentList.Add($script)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = $start
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        if (-not $process.Start()) { throw 'Could not start Atlas smoke check' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) { throw 'Atlas smoke check exceeded 30 seconds' }
        [System.Threading.Tasks.Task]::WaitAll(@($stdout, $stderr))
        $watch.Stop()
        if ($process.ExitCode -ne 0) { throw "Atlas smoke check exited $($process.ExitCode): $($stdout.Result) $($stderr.Result)" }
        $events = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
        $verified = @($events | Where-Object {
            $_.event -eq 'wait' -and $_.name -eq 'recovery' -and $_.state -eq 'stopped' -and
            $_.outcome -eq 'halted' -and
            $_.rax -eq 42 -and $_.output_hex -eq '2a'
        })
        if ($verified.Count -ne 1) { throw "Atlas smoke result was not verified: $($stdout.Result)" }
        [pscustomobject]@{
            event = 'recovery_smoke'
            outcome = 'passed'
            elapsed_ms = [math]::Round($watch.Elapsed.TotalMilliseconds)
            executable_sha256 = (Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash.ToLowerInvariant()
        } | ConvertTo-Json -Compress
    } finally {
        if ($process.Id -and -not $process.HasExited) {
            $process.Kill()
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
    }
} finally {
    Remove-Item -LiteralPath $script -ErrorAction SilentlyContinue
}
