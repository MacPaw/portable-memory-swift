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

## Independent implementations

None confirmed yet. Two exporters found in other open-source projects are under review with
their authors and will be listed as soon as a real export of theirs validates; an independent
implementation in any language is the contribution this project most needs — see
[`CONTRIBUTING.md`](CONTRIBUTING.md). The language-neutral [`Spec/`](Spec) and
[`Schemas/`](Schemas) are all an implementer needs; the fixtures in
[`Conformance/fixtures/`](Conformance/fixtures) are the parity test.

## Adapters shipped in the reference SDKs

One-way ingest into `.mem`: mem0 exports, the ChatGPT data export (`conversations.json` and
saved memories), Claude memory files, and the pasted memory-transfer text that ChatGPT, Claude
and Gemini exchange (`mem paste`). Each adapter keeps the source's own fields in namespaced
`metadata` so a later export stays lossless.
