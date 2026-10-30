[CmdletBinding()]
param([Parameter(Mandatory)][string]$Probe,
      [Parameter(Mandatory)][string]$PowerShellExecutable,
      [switch]$Child,
      [switch]$WhatIfChild)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Child) {
    if ($WhatIfChild) { $env:HYBRID_TEST_PROBE_CAPABILITY = 'success' }
    Add-Type -TypeDefinition @'
using System;
namespace HybridTargetProbe {
    public static class Native {
        public static int WHvGetCapability(uint code, byte[] buffer, uint size, out uint written) {
            buffer[0] = 1;
            written = 4;
            return Environment.GetEnvironmentVariable("HYBRID_TEST_PROBE_CAPABILITY") == "success"
                ? 0 : 1; // S_FALSE: not the required S_OK result.
        }
        public static int WHvCreatePartition(out IntPtr partition) { partition = new IntPtr(1); return 0; }
        public static int WHvSetPartitionProperty(IntPtr partition, uint code, ref uint value, uint size) { return 0; }
        public static int WHvSetupPartition(IntPtr partition) { return 0; }
        public static int WHvCreateVirtualProcessor(IntPtr partition, uint index, uint flags) { return 0; }
        public static int WHvDeleteVirtualProcessor(IntPtr partition, uint index) { return 0; }
        public static int WHvDeletePartition(IntPtr partition) { return 0; }
    }
}
'@
    if ($WhatIfChild) { & $Probe -ProbePartition -WhatIf }
    else { & $Probe -ProbePartition -Confirm:$false }
    exit $LASTEXITCODE
}

$output = @(& $PowerShellExecutable -NoProfile -File $PSCommandPath -Probe $Probe `
    -PowerShellExecutable $PowerShellExecutable -Child 2>&1)
$exitCode = $LASTEXITCODE
$report = ($output -join "`n") | ConvertFrom-Json
if ($exitCode -ne 1 -or $report.success -ne $false -or
    $report.error -notmatch 'WHvGetCapability.*0x00000001' -or
    $report.checks[0].hresult -ne '0x00000001') {
    throw "Non-S_OK WHP result was accepted or misreported: exit=$exitCode output=$($output -join ' ')"
}
Write-Host 'PASS positive non-S_OK WHP result rejected with exact HRESULT.'

$whatIfOutput = @(& $PowerShellExecutable -NoProfile -File $PSCommandPath -Probe $Probe `
    -PowerShellExecutable $PowerShellExecutable -Child -WhatIfChild 2>&1)
$whatIfExit = $LASTEXITCODE
$json = (($whatIfOutput -join "`n") -replace '(?s)^.*?(?=\{)', '')
$whatIfReport = $json | ConvertFrom-Json
if ($whatIfExit -ne 1 -or $whatIfReport.success -ne $false -or
    $whatIfReport.partition_probe -ne 'not-run' -or
    $whatIfReport.error -notmatch 'not run') {
    throw "Skipped partition probe was reported successful: exit=$whatIfExit output=$($whatIfOutput -join ' ')"
}
Write-Host 'PASS skipped WhatIf partition probe cannot claim success.'
