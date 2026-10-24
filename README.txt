ATLAS - Windows Hypervisor Platform VMM prototype
=================================================

Atlas is a C++20 virtual-machine monitor for Windows x64. It runs small,
freestanding x86 guests through Windows Hypervisor Platform (WHP). Windows
provides the privileged hypervisor; Atlas manages guest memory, execution,
lifecycle, and bounded console output.

This is a research prototype for its included guests and workloads. It does
not boot a general-purpose operating system or implement a full device model.

REQUIREMENTS
------------

* Windows x64 with WHP available and enabled.
* Visual Studio 2022 C++ Build Tools, including the MSVC x64 toolchain and a
  Windows SDK containing WinHvPlatform.h and WinHvPlatform.lib.
* CMake and an x64 Developer PowerShell or Native Tools Command Prompt.

The setup guide is docs/build-and-test.md. To check WHP capability on the
target machine, run: pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition

BUILD, TEST, AND RUN
--------------------

From the project root in Developer PowerShell:

  cmake -S . -B build -G "Visual Studio 17 2022" -A x64
  cmake --build build --config Release
  ctest --test-dir build -C Release --output-on-failure
  .\build\Release\hybrid_vmm.exe

At the interactive prompt, enter these commands in order:

  create demo
  configure demo
  start demo
  wait demo
  inspect demo
  quit

The demo guest computes 42, emits "*", and halts. See docs/cli.md for the
complete command syntax, scripts, limits, outputs, and exit codes.

ARCHITECTURE AND EVIDENCE
-------------------------

Each VM runs in an owned worker process with its own WHP partition and vCPU.
The supervisor manages workers through bounded private pipes and jobs. Guest
code, data, and stack have separate memory permissions. Console output is
bounded, and malformed worker messages are rejected.

The recorded Release run passed 12 of 12 CTest entries, including real WHP
execution, 1/2/4/8-VM isolation, process failure cases, and CLI checks. A
30-sample benchmark covers guest CPU/native work, cold start, and console I/O:

  .\build\Release\hybrid_benchmark.exe --samples 30 --warmups 3

See docs/results/functional-results.md, docs/results/benchmark-report.md,
and docs/results/acceptance-audit.md for the target, methods, results, and
limits of that evidence. docs/architecture-design.md records the approved
design and its security assumptions. README.md is the GitHub-formatted entry
point; this file provides a plain-text overview.
