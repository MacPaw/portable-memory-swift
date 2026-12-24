# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). The SDK package version is
independent of the on-disk **format** version (`format` in the manifest).

## [Unreleased]

### Added

- **`Conformance/minimal/`** — a valid bundle from 50 lines of standard-library Python
  (`minimal_bundle.py`, no SDK), with a README on what a writer has to get right, native kinds
  versus a kind of your own, tombstones, and the mistakes found in other projects' exporters.
  Its output is the new fixture `Conformance/fixtures/minimal-1.2.mem` (one episode, one
  vendor-kind record, one tombstone); the suite validates it, imports it, and re-exports its
  data files byte for byte, as the Python suite does. Linked from `IMPLEMENTATIONS.md` and
  `CONTRIBUTING.md`.
- **A bundle packed as a ZIP archive is read wherever a bundle folder is.** Spec §1 lets a
  bundle be "packaged as a single archive" without naming the format, and the SDK read folders
  only: validating a `.zip` answered `manifest.json missing`. A URL that names a file is now
  read as a ZIP archive by `BundleValidator.validate(bundle:)`,
  `BundleImporter.importBundle(_:from:)`, `OMPAdapter.toOMP(bundle:outDir:)` and
  `OMPAdapter.memoryObjects(bundle:)`. The bundle may sit at the archive's top level or in its
  single top-level folder (what macOS adds beside it is ignored). The archive is unpacked into a
  private temporary folder for the length of the call and read from there by the unchanged
  readers. It is refused — a `MemArchiveError` from the importer, a single issue from the
  validator, each saying why — when it has more than `MemLimits.maxArchiveEntries` entries
  (10,000), an entry above `MemLimits.maxFileBytes`, more than `MemLimits.maxArchiveBytes` in
  total (1 GiB), a path that could leave the folder (`..`, absolute, backslash, drive letter), a
  symbolic link, the same path twice, an encrypted entry, or a compression method other than
  stored or deflate; an entry that unpacks to more than it declares is stopped there. The ZIP
  container and DEFLATE are read in Swift (`BundleArchive.swift`, `Inflate.swift`), so the
  package still depends on swift-crypto alone; the decoder is checked against streams zlib
  wrote. The Python SDK reads the same archives and refuses them in the same words. Reading
  only: exporters still write folders. The specification is unchanged — naming an archive
  format in it is a matter for an RFC.

### Changed

- **A URL that names a file is no longer reported as `manifest.json missing`.** It is read as a
  ZIP archive (above). For a file that is not one, the validator's issue is `not a bundle: the
  path is a file, and it is not a ZIP archive`, and `BundleImporter` throws `MemArchiveError`
  where it threw `MemImportError.manifestMissing`. A path that does not exist is reported as
  before.
- **The Open Memory Protocol adapter follows editors' draft v0.6.1** (was v0.6), byte-identical
  to the Python SDK. `toOMP` writes the bundle form: `manifest.json` lists its record files in
  `files` (path, kind, count, `sha256` checksum), tombstones go to their own `tombstones.jsonl`
  as tombstone records (identifier, `forgotten_at`, `reason`, `provenance`, nothing about the
  content), and the `CHECKSUMS` file and `portablememory.checksums_digest` are gone. Every memory
  has a lowercase UUID `identifier` (version 5 of `<kind>:<id>` in the Portable Memory namespace,
  the name kept in `portablememory.id`) and a `rev` (the first 16 hex digits of its checksum);
  evidence travels as `supported_by` links carrying `portablememory.relation`, and a link to a
  record outside the export says `dangling: true`. Without `origin:`, the origin is now
  `store:<uuid>` derived from the generator, with a warning in the report, since the draft
  forbids a product name as an origin. `fromOMP(_:outBundle:generator:)` reads the bundle form
  (checking each file's count and checksum and refusing a path outside the export), the inline
  form (one JSON file, or a directory's `manifest.json`), and the v0.6 layout;
  `fromOMP(ompDir:…)` stays as a deprecated alias. A tombstone from another system goes back out
  under its own identifier, origin and `rev`; one that names a `rev` covers only that revision.
  `OMPExportReport.checksumsDigest` is replaced by `warnings`; `OMPImportReport` gains `form` and
  `protocolVersion`; `memoryObjects` returns memories, tombstones and counts; `OMPAdapterError`
  gains cases for bundle files. New: `ompIdentifier(_:)`, `derivedOrigin(generator:)`,
  `uuidNamespace`. `Conformance/fixtures/omp/sample-1.2/` is regenerated.

- **`BundleValidator` names what is wrong with a manifest.** A manifest that does not parse used
  to yield the single issue `manifest.json does not parse`. It now lists every problem the
  validator can name — missing required fields, fields of the wrong JSON type, and a `format`,
  `conformanceLevel`, `exportMode` or timestamp outside what spec §3 allows — each still starting
  with `manifest.json does not parse`, so code that matches on that text keeps working. The
  Python SDK reports the same issues in the same words, pinned by the new shared vectors
  `Conformance/vectors/manifest-diagnostics.json`.

## [0.5.0] - 2026-12-08

The Open Memory Protocol adapter: a `.mem` bundle as an OMP editors'-draft-v0.6 interchange
export and back, without loss and byte-identical to the Python SDK, pinned by the shared fixture
`Conformance/fixtures/omp/sample-1.2/`. A second maintainer joins. The on-disk format stays
**1.2.0**: every 1.0, 1.1 and 1.2 bundle remains valid. RFC-0001 (scopes & visibility) stays
Draft, targeted at format 1.3.

### Added

- **Open Memory Protocol adapter** (`OMPAdapter.toOMP(bundle:outDir:origin:exportedAt:)`,
  `fromOMP(ompDir:outBundle:generator:)`, `memoryObjects(bundle:)`, `ompChecksum(_:)`; reports
  `OMPExportReport` / `OMPImportReport`, errors `OMPAdapterError`) — a `.mem` bundle as an OMP
  editors'-draft-v0.6 interchange export and back, without loss, byte-identical to the Python
  SDK's `portable_memory.adapters.omp`: every record is one OMP memory whose body is the record's
  canonical line (`application/json` + `body_schema`), with identity, timestamps, provenance,
  evidence, links and tombstones derived from the record; foreign OMP memories become episodes
  that keep the whole object under `ext.omp` and re-export under their original `origin` +
  `identifier`. The import side runs on a private in-memory store covering every kind.
- **Conformance** — `Conformance/fixtures/omp/sample-1.2/`: `sample-1.2.mem` as an Open Memory
  Protocol (editors' draft v0.6) interchange export, shared with the Python SDK. Both SDKs write
  these exact bytes from `sample-1.2.mem` and read the directory back into a bundle whose
  `items/` streams and `CHECKSUMS` equal the fixture's (`OMPAdapterTests`, mirroring the Python
  suite). Spec §12 gains the OMP prior-art entry.

### Changed

- **Governance** — Oleksii Nezhyborets ([@nezhyborets](https://github.com/nezhyborets)) joins as the second
  maintainer; see [`MAINTAINERS.md`](MAINTAINERS.md).

## [0.4.0] - 2026-12-02

Format **1.2.0**: foreign fields ride along on every record kind, and every claim can say how
it came to be and who stands behind it — RFC-0002 and RFC-0003, accepted on 2026-12-02 — in
both reference SDKs, with a shared `sample-1.2.mem` fixture. Every 1.0 and 1.1 bundle remains
valid. RFC-0001 (scopes & visibility) stays Draft, targeted at format 1.3.

### Specification

- **RFC-0002** *`ext` for all kinds* (#13) and **RFC-0003** *Provenance typing* (#14, both in
  the Python repo) are **accepted** for format 1.2.0 (2026-12-02, lazy consensus after the
  comment period closed on 2026-10-05). Resolutions recorded in each RFC: canonical-line
  sidecar keys for id-less kinds, no per-record size cap, an `ext:all-kinds` manifest
  capability; five claim classes, singular `assertedBy` (no `approvedBy`), `claimClass` on
  episodes alongside `sourceType`, `model:<name>@<version>` as a SHOULD; a claim's age is read
  from the existing bi-temporal fields, and adapters MUST carry the source's evidence time.
  RFC-0001's recommended principal types gain `model` and `system`. RFC-0002 and RFC-0003 ship
  in this release (format 1.2.0, see *Added*).
- Spec §2 and §10 pointers updated from "proposed" to "accepted" for RFC-0003 and RFC-0002.
  The `Spec/` tree stays byte-identical to the Python repo's.
- Specification **v1.2**: §3.2 *Format 1.2 additions*, §8 (L1 wording), §9 *format history*, §10
  `ext` for every kind; RFC-0002 status → Implemented. §2 *Typed provenance*, §6 Evidence Pack
  SHOULD, §10 adapter provenance row; RFC-0003 status → Implemented.

### Added

- **Format 1.2.0 — `ext` on every record kind** ([RFC-0002](Spec/rfcs/0002-ext-for-all-kinds.md),
  MacPaw/portable-memory#13). The importer hands the foreign remainder of every native record to
  the host through the new seam pair `exportExt(kind:)` / `importExt(kind:key:ext:)` — episodes
  keep `importEpisode(_:ext:)`, and the defaults delegate to the 1.0 episode pair — and the
  exporter merges it back without overriding native keys, ordering rows by their native line.
  Id-less kinds (`factLink`, `episodeLink`, `preference`, `category`) are keyed by the SHA-256 of
  their canonical native line (`Interop.extKey`; `PortableIdentified` marks the kinds with an
  id). Manifests declare `ext:all-kinds`; `format` is now `1.2.0`; every 1.0/1.1 bundle remains
  valid. New helpers: `Interop.extractExt`, `mergeExt`, `extKey`, `nativeKeys(of:)`.
- **Typed provenance — `claimClass`, `assertedBy`, `mergedFrom`** ([RFC-0003](Spec/rfcs/0003-provenance-typing.md),
  MacPaw/portable-memory#14) as optional properties with defaulted initializer parameters on
  `PortableEpisode`, `PortableEntity`, `PortableEdge` and `PortableFact` (documented values in
  `ClaimClass`); schemas gain `$defs/claimClass`, `$defs/principal`, `$defs/mergedFrom` (unique ids). Adapters
  set the RFC-0003 §4 pair: transfer text `imported` / `agent:<source>`, ChatGPT turns `observed` /
  `user:owner` or `agent:chatgpt`, ChatGPT saved memories and Claude memory files `asserted` /
  `agent:chatgpt` or `agent:claude`, mem0 `inferred` / `agent:mem0`. **Parity bytes changed:**
  `Conformance/fixtures/transfer/expected-episode.jsonl` and the manifest-test digest now include
  the pair; `sample-1.1.mem` is unchanged.
- **`Conformance/fixtures/sample-1.2.mem`** — the format-1.2 cross-SDK fixture written by the
  Python SDK: the 1.1 content plus an episode, a context, two entities, an edge, two facts, a
  fact link, an episode link, two preferences and a category, most carrying foreign fields.
  The Swift suite validates it, imports it keeping every sidecar, and re-exports it
  byte-identically (`ExtAllKindsTests`).
- **Governance** — `MAINTAINERS.md`, a maintainer-addition process in `GOVERNANCE.md`, and a
  DCO check on every pull request; `ADOPTERS.md` and `IMPLEMENTATIONS.md` list users,
  published evaluations and implementations with public references.
- README: the `mem` command line from the Python SDK can also be installed with Homebrew
  (`brew install macpaw/taps/portable-memory`, from
  [MacPaw's Homebrew tap](https://github.com/MacPaw/homebrew-taps)).

## [0.3.0] - 2026-09-14

Format **1.1.0**: the manifest now says what the archive covers, in which scopes, and
carries a single archive digest. Every 1.0 bundle remains valid.

### Specification

- Specification **v1.1**: §3.1 *Format 1.1 additions* and §9 *format history*; §2 and §10
  now state plainly which layers are not yet normative.
- **RFC-0001** *Scopes & visibility* (#11), **RFC-0002** *`ext` for all kinds* (#13) and
  **RFC-0003** *Provenance typing* (#14) opened for comment in `Spec/rfcs/` — target format
  1.2, comment period to 2026-10-05.

### Added

- **Format 1.1.0** — the manifest gains four optional fields (spec §3.1): `specURL`,
  `coverage` (`{from, to}` — earliest/latest episode `eventTime`), `scopes` (sorted
  context ids the records reference) and `bundleDigest` (sha256 of the exact `CHECKSUMS`
  bytes — one hash for the whole archive). The exporter emits them; the validator
  recomputes `bundleDigest` when present. 1.0 bundles remain valid — the shipped 1.0
  fixtures double as backward-compatibility tests. `MemCoverage` is a public type.
- **`Conformance/fixtures/sample-1.1.mem`** — a format-1.1 cross-SDK fixture written by the
  Python SDK; the suite validates it (recomputing the Python-written `bundleDigest`),
  imports it, and re-exports byte-identical streams. Tests: evidence-pack digest,
  incremental `scopes`, forward compatibility with unknown manifest keys, seeded
  coverage/scopes property tests.

## [0.2.0] - 2026-09-14

### Added

- **README "Try it in 60 seconds"** with a demo GIF of the paste → validate → render flow.
- **`TransferTextAdapter`** — parses the pasted memory-transfer text that ChatGPT, Claude,
  and Gemini exchange today (the standard export prompt's `[date saved, if available] -
  memory content` entries in a code block; tolerant of `-`/`–`/`—`/`:` separators, bullets
  and numbering, section headers, bare ISO dates, month-name dates, indented continuation
  lines, and plain prose summaries) into **deterministic, deduplicated** episodes with the
  date, section, and line preserved verbatim in `transfer_*` metadata — and renders any
  episodes back into paste-ready text (`renderText`). The parsing rules mirror the Python
  SDK line-for-line; the shared fixture `Conformance/fixtures/transfer/` pins
  byte-identical output across both reference SDKs.

## [0.1.2] - 2026-09-13

### Added

- **Paper citation** — README callout and *Citation* section (BibTeX), `CITATION.cff` for
  GitHub's "Cite this repository", and a paper link in the spec header (the spec stays
  byte-identical with the Python repository). Paper:
  <https://research.macpaw.com/publications/portable-memory>.

## [0.1.1] - 2026-07-03

### Added

- **`OpenAIAdapter`** for the ChatGPT data export (`conversations.json` + a saved-memories
  fallback) and **`ClaudeAdapter`** for Claude memory files (`MEMORY.md` + topic files with
  frontmatter). Whatever a source models that the format does not is preserved in
  namespaced metadata.
- **Conformance golden vectors** — `Conformance/vectors/canonical-json.json` pins the
  Canonical JSON rules as `input → canonical bytes → sha256` cases (reproduced by
  `ConformanceVectorsTests`), plus a **signed fixture** (`signed.mem`, TEST key only) for
  cross-implementation signature verification.
- **Coverage expansion** — all-kinds round-trip, incremental (`since`) semantics, Evidence
  Pack, redact, and adapter edge cases (graph relations ignored, multimodal parts,
  regeneration branches).

### Fixed

- **64-bit integer parity** — `ext` values above `Int64.max` keep full precision
  (`JSONValue` gained a `UInt64` tier) instead of being widened to `Double`.
- **`Mem0Adapter`** aligned with mem0's documented export shapes: `expiration_date` and
  `attributed_to` are read, unrecognized keys are swept into metadata losslessly, and a
  string-valued `categories` no longer iterates character by character.
- **`OpenAIAdapter`** — precise JSON-boolean detection when parsing timestamps on Darwin
  (`NSNumber` 0/1 was misread as `Bool`, dropping `create_time`).
- Spec unified byte-for-byte across both repositories; cross-links to the Python SDK.

## [0.1.0] - 2026-07-01

First public release of the Portable Memory format (`format` **1.0.0**) and the Swift
reference SDK.

### Added

- **Format spec** (`Spec/portable-memory-spec.md`, v1.0), including normative sections for
  Canonical JSON (§1.1), integrity files (§1.2), optional Ed25519 signatures (§1.3), the
  identity & merge algorithm (§4.1), delete/redact receiver obligations (§5), and a prior
  art comparison (§12).
- **Swift SDK** — `BundleExporter` / `BundleImporter` / `BundleValidator`, the
  `PortableMemoryStore` protocol seam, canonical `MemCodec`, and DTOs for all record
  kinds.
- **Deletion propagation (L2)** — portable tombstones with proof-of-reach, applied before
  additions; no-resurrection enforced for **every** kind (not just episodes).
- **Ed25519 signing (L3)** — detached bundle signatures (`manifest.sig`) and tombstone
  signatures, verified against caller-supplied trusted keys.
- **Cross-vendor losslessness** — foreign episode fields via `ext` and foreign kinds via
  verbatim passthrough; `Mem0Adapter` for mem0 exports.
- **JSON Schemas** for every record kind, the manifest, tombstones, and the audit log.
- **Conformance kit** — L0–L3 checklist, deletion-propagation probe, and a sample `.mem`
  fixture (validated in CI).
- **Untrusted-input hardening** — path-traversal + symlink-escape rejection, unlisted-file
  rejection, and a per-file size bound (`MemLimits`).
- **CI** — `swift build` + `swift test` on macOS and Linux, plus a fixture-checksum check.

[Unreleased]: https://github.com/MacPaw/portable-memory-swift/compare/0.5.0...HEAD
[0.5.0]: https://github.com/MacPaw/portable-memory-swift/compare/0.4.0...0.5.0
[0.4.0]: https://github.com/MacPaw/portable-memory-swift/compare/0.3.0...0.4.0
[0.3.0]: https://github.com/MacPaw/portable-memory-swift/compare/0.2.0...0.3.0
[0.2.0]: https://github.com/MacPaw/portable-memory-swift/compare/0.1.2...0.2.0
[0.1.2]: https://github.com/MacPaw/portable-memory-swift/compare/0.1.1...0.1.2
[0.1.1]: https://github.com/MacPaw/portable-memory-swift/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/MacPaw/portable-memory-swift/releases/tag/0.1.0
