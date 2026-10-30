<#
.SYNOPSIS
Queries local WHP capabilities; optionally creates and deletes one empty partition.
.DESCRIPTION
Target: this Windows machine, printed in the report. Default mode is read-only.
-ProbePartition explicitly enables a transient, one-vCPU partition probe. No guest
instructions run, files or boot settings change, or devices are attached. Resources
are released in finally; reruns create independent empty partitions. Process exit
also releases owned handles. This is target feasibility evidence, not a C++ test.
Exit 0: requested checks succeeded. Exit 1: query/setup/cleanup failed,
unsupported, or a requested partition probe was skipped by WhatIf/confirmation.
.EXAMPLE
pwsh -NoProfile -File tools/probe-whp.ps1
.EXAMPLE
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition
#>
[CmdletBinding(SupportsShouldProcess)]
param([switch]$ProbePartition)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$report = [ordered]@{
    utc = [DateTime]::UtcNow.ToString('o')
    target = 'local Windows host'
    os = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
    architecture = [System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()
    mode = if ($ProbePartition) { 'partition-probe' } else { 'capability-query' }
    partition_probe = if ($ProbePartition) { 'not-run' } else { 'not-requested' }
    checks = [System.Collections.Generic.List[object]]::new()
    success = $false
    error = $null
}

function Record-Result([string]$Operation, [int]$Result) {
    $bits = [BitConverter]::ToUInt32([BitConverter]::GetBytes($Result), 0)
    $report.checks.Add([ordered]@{ operation = $Operation; hresult = ('0x{0:X8}' -f $bits) })
    if ($Result -ne 0) { throw "$Operation failed: $('0x{0:X8}' -f $bits)" }
}

$partitionHandle = [IntPtr]::Zero
$processorCreated = $false
try {
    if ($report.architecture -ne 'X64') { throw 'This project targets a Windows x64 process.' }
    if (-not ('HybridTargetProbe.Native' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace HybridTargetProbe {
    public static class Native {
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvGetCapability(uint code, [Out] byte[] buffer, uint size, out uint written);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvCreatePartition(out IntPtr partition);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvSetPartitionProperty(IntPtr partition, uint code, ref uint value, uint size);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvSetupPartition(IntPtr partition);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvCreateVirtualProcessor(IntPtr partition, uint index, uint flags);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvDeleteVirtualProcessor(IntPtr partition, uint index);
        [DllImport("WinHvPlatform.dll", ExactSpelling=true)]
        public static extern int WHvDeletePartition(IntPtr partition);
    }
}
'@
    }
    $capabilityBuffer = [byte[]]::new(4096)
    $writtenBytes = [uint32]0
    Record-Result 'WHvGetCapability(HypervisorPresent)' ([HybridTargetProbe.Native]::WHvGetCapability(
        0, $capabilityBuffer, $capabilityBuffer.Length, [ref]$writtenBytes))
    if ($writtenBytes -lt 4) { throw 'HypervisorPresent returned fewer than four bytes.' }
    $report['hypervisor_present'] = [BitConverter]::ToInt32($capabilityBuffer, 0) -ne 0
    if (-not $report.hypervisor_present) { throw 'WHP reports no hypervisor present.' }

    if ($ProbePartition) {
        if (-not $PSCmdlet.ShouldProcess('local Windows host', 'Create and delete one empty WHP partition and vCPU')) {
            throw 'Requested partition probe was not run (WhatIf or confirmation declined).'
        }
        $report.partition_probe = 'attempted'
        Record-Result 'WHvCreatePartition' ([HybridTargetProbe.Native]::WHvCreatePartition([ref]$partitionHandle))
        $processorCount = [uint32]1
        # Microsoft WHV_PARTITION_PROPERTY_CODE: ProcessorCount = 0x1fff, UINT32.
        Record-Result 'WHvSetPartitionProperty(ProcessorCount=1)' ([HybridTargetProbe.Native]::WHvSetPartitionProperty(
            $partitionHandle, 0x1fff, [ref]$processorCount, 4))
        Record-Result 'WHvSetupPartition' ([HybridTargetProbe.Native]::WHvSetupPartition($partitionHandle))
        Record-Result 'WHvCreateVirtualProcessor(0)' ([HybridTargetProbe.Native]::WHvCreateVirtualProcessor($partitionHandle, 0, 0))
        $processorCreated = $true
    }
    $report.success = $true
} catch {
    $report.error = $_.Exception.Message
} finally {
    if ($processorCreated) {
        try { Record-Result 'WHvDeleteVirtualProcessor(0)' ([HybridTargetProbe.Native]::WHvDeleteVirtualProcessor($partitionHandle, 0)) }
        catch { $report.success = $false; $report.error = "$($report.error) Cleanup: $($_.Exception.Message)" }
    }
    if ($partitionHandle -ne [IntPtr]::Zero) {
        try { Record-Result 'WHvDeletePartition' ([HybridTargetProbe.Native]::WHvDeletePartition($partitionHandle)) }
        catch { $report.success = $false; $report.error = "$($report.error) Cleanup: $($_.Exception.Message)" }
    }
}
if ($report.partition_probe -eq 'attempted') {
    $report.partition_probe = if ($report.success) { 'passed' } else { 'failed' }
}
$report | ConvertTo-Json -Depth 5
if (-not $report.success) { exit 1 }
exit 0
