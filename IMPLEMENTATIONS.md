# Implementations

Software that reads or writes `.mem` bundles. *Conformance* is the level claimed against
[`Conformance/README.md`](Conformance/README.md) (L0 valid bundle · L1 lossless import/merge ·
L2 deletion propagation · L3 governed) and how it was shown: the reference test suite, or who
ran the reference validator and importer on the output, and when. Add yours by pull request:
link the code, the fixture it reproduces, and the validator output. This file is identical in
both reference-SDK repositories.

## Reference implementations (MacPaw)

| Implementation | Language | Role | Conformance | Notes |
|---|---|---|---|---|
| [MacPaw/portable-memory](https://github.com/MacPaw/portable-memory) | Python ≥ 3.10, standard-library core | Reference SDK and the `mem` command line; writes the cross-SDK fixtures | L0–L3, by the test suite | PyPI `portable-memory` · Homebrew `macpaw/taps/portable-memory` |
| [MacPaw/portable-memory-swift](https://github.com/MacPaw/portable-memory-swift) | Swift 6 — macOS 13+, iOS 16+, Linux | Reference SDK | L0–L3, by the test suite | Swift Package Index; re-exports the Python-written fixtures byte-identically |

## Products

| Product | Through | Role | Since |
|---|---|---|---|
| [Eney](https://eney.ai) (MacPaw) | Swift SDK 0.3.0 | import and export | Eney 0.22, October 2026 |

## Hosts built on the reference SDKs

Stores that implement the SDK's seam to read and write `.mem` through the reference code. They
are adopters of the SDK, not independent implementations of the format.

| Host | SDK | Role | Reference |
|---|---|---|---|
| **MemShift** `BundleStore` + `import_to_holdmem` (Osaka University and co-authors) | Python 0.3.0; 0.4.0 confirmed by the authors on 2 December 2026 | Exports a HoldMem store (facts, one evidence episode per fact, a vendor kind `memshift.item`, `ext` carriers) and rebuilds HoldMem from a bundle; `import_to_mem0` writes served facts into mem0 through `add(infer=False)` | [zichuanxu/memshift](https://github.com/zichuanxu/memshift) — `src/memshift/adapters/mem_export.py` |

## Independent implementations

None confirmed yet. Four exporters have been found in other open-source projects (last checked
17 December 2026). One, a .NET library, reads and writes the format from the spec: a bundle
rebuilt from its source passes the reference validator and importer, and it will be listed here
once its author confirms a real export. The other three write this layout with a manifest of
their own shape, which the reference validator rejects; the authors of the two that are
maintained have been sent the exact differences. None is named until its author agrees.

An independent implementation in any language is the contribution this project most needs — see
[`CONTRIBUTING.md`](CONTRIBUTING.md). The language-neutral [`Spec/`](Spec) and
[`Schemas/`](Schemas) are all an implementer needs; the fixtures in
[`Conformance/fixtures/`](Conformance/fixtures) are the parity test. The shortest way in is
[`Conformance/minimal/`](Conformance/minimal): a valid bundle from 50 lines of
standard-library Python.

## Adapters shipped in the reference SDKs

Two-way for mem0 (`Mem0Adapter` ingest, `Mem0Writer` / `mem push --to mem0` push, `pip install
"portable-memory[mem0]"`), and one-way ingest into `.mem` for the ChatGPT data export
(`conversations.json` and saved memories), Claude memory files, and the pasted memory-transfer
text that ChatGPT, Claude and Gemini exchange (`mem paste`). Each adapter keeps the source's own
fields in namespaced `metadata` so a later export stays lossless.

Two-way, with the [Open Memory Protocol](https://openmemoryprotocol.org) (editors' draft
v0.6.1): `mem export --to omp` (Python) and `OMPAdapter.toOMP` (Swift) write a bundle as an OMP
export in the bundle form (one OMP memory per record, the record as a JSON body with its schema
named in `body_schema`, a UUID `identifier` and a `rev`; tombstones as OMP tombstone records),
and `mem ingest --from omp` / `OMPAdapter.fromOMP` read an OMP export back, bundle or inline form
(and the v0.6 layout) — Portable Memory records to their kinds, any other memory to an episode
that keeps the whole OMP object and goes back out under its original `origin`, `identifier` and
`rev`. Both SDKs write and read the same bytes; `Conformance/fixtures/omp/sample-1.2/` is the
shared fixture.
