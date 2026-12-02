# Copilot instructions

Guidance for GitHub Copilot code review and chat in this repository. The conventions people
follow are in [`CONTRIBUTING.md`](../CONTRIBUTING.md) and [`GOVERNANCE.md`](../GOVERNANCE.md);
this file restates what a review needs and records what an automated reviewer has got wrong
here before.

## What this repository is

The Swift reference SDK for Portable Memory, an open `.mem` bundle format for personal AI
memory. The format is defined by `Spec/portable-memory-spec.md` and the JSON Schemas in
`Schemas/`. The Python reference SDK ([MacPaw/portable-memory](https://github.com/MacPaw/portable-memory))
must write byte-identical bundles, so `Spec/`, `Schemas/` and `Conformance/` are kept in step
across the two repositories.

## What to check

- A wire-format change touches the spec, `Schemas/`, the DTOs in
  `Sources/PortableMemory/Records.swift`, the sample fixture under `Conformance/fixtures/` (with
  its `CHECKSUMS`) and `CHANGELOG.md` together, and lands in both SDKs before the manifest
  `format` version is bumped.
- Serialization and hashing go through `MemCodec`; new encoding or digests that bypass it are a
  finding.
- The package stays dependency-light (swift-crypto only) and Linux-clean: Foundation and Crypto,
  nothing Apple-only in the library.
- A behaviour change comes with a test. CI runs macOS and Linux (Swift 6.1 and latest).
- Every commit carries a DCO `Signed-off-by:` line.

## Do not report

- **Markdown tables with leading pipes.** Tables are GitHub-flavored Markdown with a leading and
  a trailing pipe on every row and a `|---|---|` delimiter row. That is standard syntax, renders
  correctly on GitHub, and is not a double pipe or an empty first column. Report a table only
  when a row literally contains `||` or its pipe count differs from the header row's.
- **Text that mirrors the Python repository.** `Spec/`, `Schemas/`, `Conformance/` and the shared
  docs (`MAINTAINERS.md`, `ADOPTERS.md`, `IMPLEMENTATIONS.md`) are kept the same in both
  repositories on purpose. A wording suggestion is welcome; "this duplicates the other
  repository" is not a finding.
