# AGENTS.md

Guidance for AI coding agents and the SkyNet PR reviewer working in
**MacPaw/portable-memory-swift**.

## What this repository is

Portable Memory is an open, vendor-neutral format for carrying personal AI memory between
apps, devices and vendors. A `.mem` bundle is a plain folder of JSONL streams
(`items/<kind>.jsonl`), a `manifest.json` and a `CHECKSUMS` file, canonical to the byte,
with portable deletion tombstones and optional Ed25519 signatures. This repository is the
**Swift reference SDK**: the `PortableMemory` package that apps embed to export, import,
validate and verify bundles. The specification, the JSON Schemas and the conformance kit
live here too, mirrored from the Python repository.

Its sibling, [MacPaw/portable-memory](https://github.com/MacPaw/portable-memory), is the
Python reference SDK and ships the `mem` command line; both write byte-identical bundles.
`Spec/`, `Schemas/`, `Conformance/` and the shared docs (`MAINTAINERS.md`, `ADOPTERS.md`,
`IMPLEMENTATIONS.md`) are kept identical in both repositories on purpose.

Current state: spec v1.2, on-disk format `1.2.0`, SDK 0.4.0. Format changes arrive as RFCs
under `Spec/rfcs/`: RFC-0002 (`ext` for every kind) and RFC-0003 (provenance typing)
shipped in 1.2; RFC-0001 (scopes & visibility) is still a draft.

## Layout

```
Package.swift                     swift-tools 6.0, macOS 13+ / iOS 16+, one dependency: swift-crypto
Spec/portable-memory-spec.md      the normative specification (v1.2)
Spec/rfcs/                        format-change proposals and their resolutions
Schemas/*.schema.json             one JSON Schema per record kind, plus manifest, log, tombstone
Conformance/README.md             the L0–L3 checklist and the deletion-propagation probe
Conformance/vectors/              canonical-JSON vectors, a signed bundle, the published test signing key
Conformance/fixtures/             sample.mem (1.0), sample-1.1.mem, sample-1.2.mem (written by the Python SDK,
                                  verified here byte for byte); transfer/ is the paste-text parity fixture
Sources/PortableMemory/
  Format.swift                    the format version and spec URL, record kinds, import order, limits, path safety
  Records.swift                   the record DTOs, one Codable type per kind
  Hashing.swift                   canonical SHA-256 content hashing and CHECKSUMS (swift-crypto)
  PortableMemoryStore.swift       the store seam a host implements over its own persistence
  BundleExporter.swift            full / incremental bundles and the Evidence Pack
  BundleImporter.swift            validate, then idempotent import with bi-temporal merge
  BundleValidator.swift           the L0 check: layout, checksums, digest, decodability, signatures
  Tombstone.swift                 tombstones and proof of deletion (spec §5)
  Signing.swift                   Ed25519 signing of bundles and tombstones
  Interop.swift                   ext capture/merge for every kind (RFC-0002) and passthrough of unknown kinds
  Adapters/                       ingest adapters: transfer text, OpenAI/ChatGPT export, Claude memory files, mem0
Tests/PortableMemoryTests/        fixture round-trips against the shared bundles, canonical parity, adapters
ai-rules/pr-review.md             review priorities for the SkyNet reviewer
.github/copilot-instructions.md   pointer for GitHub Copilot, which reads this file as well
```

## How it works

- **Export.** `BundleExporter` pulls records from a `PortableMemoryStore`, serializes each
  kind through the canonical codec (`MemCodec`), merges any foreign `ext` fields back onto
  the native JSON without overriding a native key, writes `items/<kind>.jsonl`, the audit
  and tombstone streams, `CHECKSUMS` and a manifest with coverage, scopes and a
  `bundleDigest`, and optionally signs the manifest.
- **Import.** `BundleImporter` validates first, then imports kinds in import order (parents
  before children). Bi-temporal kinds (`edge`, `fact`) are superseded, never overwritten;
  tombstones delete; ids are stable, so importing the same bundle twice changes nothing.
  Unknown kinds and foreign fields go to the store's `ext` and passthrough seams so a
  re-export is byte-identical.
- **Validation.** `BundleValidator` is the L0 conformance check any adopter can run on an
  untrusted bundle: file layout and path safety, size limits, checksums, manifest digest,
  record decodability, signatures when present.
- **Adapters** map a vendor's export onto the model and keep everything else in namespaced
  `metadata` or `ext`; ids are content-derived, so the same input imports idempotently.

## Conventions

- Default branch `main`; every change by pull request, with signed commits (org ruleset)
  and a DCO sign-off on each commit (`git commit -s`; CI checks every commit).
- Canonical JSON (spec §1.1) is normative: serialize and hash only through `MemCodec` and
  `Hashing.swift`. Never hand-edit fixtures or vectors; they are regenerated in the Python
  repository and mirrored here. CI verifies the fixture `CHECKSUMS`.
- Dependency-light and Linux-clean: Foundation and swift-crypto only, nothing Apple-only in
  `Sources/PortableMemory`. Swift 6 language mode with strict concurrency.
- The spec, `Schemas/`, the DTOs and the fixture change together; a format-affecting change
  lands in both SDKs before the format version in `Format.swift` moves. A format change
  starts as a *Spec change* issue (an RFC), decided per `GOVERNANCE.md`.
- `CHANGELOG.md` under *Unreleased* for every notable change; releases follow the Python
  repository's `RELEASING.md`: same version, same day, in both repositories.
- Verify with `swift build` and `swift test`. CI runs on macOS and on Linux (Swift 6.1 and
  latest) on GitHub-hosted runners. The repository is public: nothing in it is a secret,
  and the signing key under `Conformance/vectors/` is a published test vector.

## Notes for automated reviewers

- Markdown tables here use a leading and a trailing pipe on every row and a `|---|---|`
  delimiter row. That is standard GitHub-flavored Markdown, not a double pipe or an empty
  first column; report a table only when a row literally contains `||` or its pipe count
  differs from the header row's.
- Files mirrored from the Python repository are identical on purpose. A wording suggestion
  is welcome; "this duplicates the other repository" is not a finding.

## AI PR review

`.github/workflows/ai-pr-review.yaml` runs MacPaw's SkyNet reviewer. It reads this file for
context and `ai-rules/pr-review.md` for priorities, both from the default branch. Trigger it
with the `✨ AI Review ✨` label on a pull request from a branch of this repository, or with
a `/skynet review` comment from a maintainer, which also works for pull requests from
forks. Remove and re-add the label to review again.
