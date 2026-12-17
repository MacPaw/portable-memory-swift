# Conformance kit

How to claim a Portable Memory conformance level, and how to check a bundle.

**Writing the format for the first time?** Start with [`minimal/`](minimal): a valid bundle
from 50 lines of standard-library Python, what each part is for, and the mistakes other
exporters have made.

## Levels

| Level | Requirement | How to demonstrate |
|---|---|---|
| **L0** | Read / Export | `BundleValidator().validate(bundle=...)` returns `ok` on your exported bundle. |
| **L1** | Import / Merge | Export → import into a fresh store reproduces counts/content; a second import is a no-op (idempotent); foreign fields on every kind and the provenance fields round-trip verbatim (format 1.2). |
| **L2** | **Deletion propagation** (badge) | Delete an item, then prove it is unreachable via **every** route your engine supports + a tombstone was written (the probe below). |
| **L3** | Governed | Full audit trail + Evidence Pack export + signed tombstones. |

## Validate a bundle (L0)

```python
from portable_memory import BundleValidator

result = BundleValidator().validate(bundle="path/to/bundle.mem")
assert result.ok, "\n".join(result.issues)
```

The validator checks: the manifest parses, every listed file matches its `sha256` and
byte count, no unlisted/injected files are present, and every known-kind stream
decodes. Unknown (vendor) kinds are intentionally opaque and pass through.

Language-neutral validation: the `Schemas/` JSON Schemas cover `manifest.json`, every
`items/<kind>.jsonl` record kind, and the `audit/` records (`tombstone`, `log`), so a
non-Python implementer can validate a bundle without the SDK. Unknown (vendor) kinds have
no schema by design — they are opaque passthrough.

## The deletion-propagation probe (L2 — the gate)

This is the guarantee the badge rests on. For each of a handful of distinctive
"needle" memories:

1. Add it; confirm it is retrievable.
2. Delete it.
3. Assert it is unreachable via **every** route your engine exposes — at minimum:
   dense vector search, lexical/full-text, any k-hop graph, any embedding/derived
   cache, the bi-temporal `as_of` historical view, and any synced replica.
4. Assert a portable tombstone was written for it (positive proof, not mere absence).

A conformant `delete` reaches every artifact derived from the content; a conformant
`import` applies tombstones **before** additions, so a bundle that still carries the
stale rows can never resurrect deleted content.

The reference SDK demonstrates the offline, bundle-level part of this probe in
`tests/` — the tombstone-first / no-resurrection cases: tombstones are applied before
additions, so a stale bundle re-import can never resurrect a deleted item of **any**
kind. The live, all-routes assertion (dense / lexical / graph / cache / replica) is
completed by an adopter against its own retrieval stack.

## Fixtures

`fixtures/sample.mem/` is a small, valid bundle exercising episodes, an entity, an
edge, an episode carrying a foreign `ext` field, a vendor-specific passthrough kind,
and a tombstone (with proof-of-reach). Use it to test your importer and validator.

`fixtures/minimal-1.2.mem/` is the smallest useful bundle: one `episode`, one record of a
vendor kind and one tombstone, written by [`minimal/minimal_bundle.py`](minimal/minimal_bundle.py)
with the standard library alone. Both SDKs validate it, import it, and re-export its data
files byte for byte; an exporter in another language can diff its own output against it.

`fixtures/transfer/` pins the **memory-transfer text** adapter: a realistic pasted
export (`sample-export.txt`, the `[date] - memory` code block assistants produce for the
standard export prompt) and the exact `items/episode.jsonl` bytes both reference SDKs
must derive from it. An implementation of the adapter in another language is parity-
complete when it reproduces that file. See [`fixtures/transfer/README.md`](fixtures/transfer/README.md).

`fixtures/sample-1.1.mem/` is a **format 1.1** bundle written by the Python SDK: every 1.1
manifest field is present (`specURL`, `coverage`, `scopes`, `bundleDigest`) and three
scoped `context` records exercise the `scopes` union. Both SDKs validate it — recomputing
the digest the other SDK wrote — import it, and re-export byte-identical streams and
`CHECKSUMS`. `fixtures/sample.mem/` stays at format 1.0 as the backward-compatibility
fixture. Regenerate with `fixtures/generate_sample_1_1.py`.

`fixtures/sample-1.2.mem/` is the **format 1.2** bundle (RFC-0002): the 1.1 content plus an
episode, a context, two entities, an edge, two facts, a fact link, an episode link, two
preferences and a category, most carrying **foreign fields** — nested objects, floats and
strings — so `ext` carriage is exercised on every kind, the id-less ones keyed by the SHA-256
of their canonical native line — and typed provenance (RFC-0003): every episode carries the
transfer adapter's `claimClass: imported` / `assertedBy: agent:chatgpt`, an entity is `asserted`
by a `user:` principal, an edge and a fact are `inferred` by a `model:` principal, and a `merged`
fact names what it consolidated in `mergedFrom`. Both SDKs validate it, import it keeping every sidecar, and
re-export byte-identical streams and `CHECKSUMS`; the manifest declares `ext:all-kinds`.

`fixtures/omp/sample-1.2/` is `sample-1.2.mem` as an **Open Memory Protocol** (editors' draft
v0.6) interchange export: `manifest.json`, `memories.jsonl` (one OMP memory per record, the
record's canonical line as an `application/json` body with its `body_schema`; tombstones
would come first) and `CHECKSUMS`. An implementation of the OMP adapter is parity-complete
when it writes these exact bytes from `sample-1.2.mem` and reads the directory back into a
bundle whose `items/` streams and `CHECKSUMS` equal `sample-1.2.mem`'s. Regenerate with
`fixtures/generate_omp_sample.py`.

## Vectors

`vectors/` holds the language-neutral conformance oracle — `canonical-json.json`
(`input → canonical bytes → sha256`), a `signed.mem` fixture with its test keypair, and
`manifest-diagnostics.json` (manifests that do not parse → the issues a validator reports).
Reproduce every vector and you are byte-interoperable with the reference SDKs. See
[`vectors/README.md`](vectors/README.md).
