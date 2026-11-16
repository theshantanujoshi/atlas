# Atlas

Atlas is a Windows x64 virtual-machine monitor built on the Windows Hypervisor
Platform. It runs fixed, constrained guest workloads under a local supervisor and
worker lifecycle and records reproducible release evidence.

## GitHub check (in development)

Atlas has a GitHub App integration in development. When a requested check suite
arrives, Atlas runs a fixed guest workload on a host it controls and reports one
Check Run for the commit SHA.

The check does not build or test the repository's files. A green check means the
host executed the fixed Atlas workload; it is not a code-quality gate, a general
CI runner or a sandbox for arbitrary code.

Status: a private pilot completed on 2026-11-13. No public App, public webhook
endpoint, Marketplace listing or production service is available.

## Support

Contact `<shanjoshi39@gmail.com>` for questions about the integration.

## Documentation

Public documentation is not yet published. The source repository is private.

## License

MIT. See [LICENSE](../license).
