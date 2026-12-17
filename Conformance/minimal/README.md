# A valid bundle in 50 lines

The smallest thing that is a Portable Memory bundle: Canonical JSON lines, a manifest and
`CHECKSUMS`. [`minimal_bundle.py`](minimal_bundle.py) writes one with the Python standard
library alone — no SDK — and is short enough to port to another language in an afternoon.

```bash
python3 Conformance/minimal/minimal_bundle.py out.mem
pip install portable-memory && mem validate out.mem
# OK  out.mem — 3 files verified, format 1.2.0
```

Its output is committed as [`../fixtures/minimal-1.2.mem`](../fixtures/minimal-1.2.mem). Both
reference SDKs validate that fixture, import it, and re-export its data files byte for byte in
their test suites, so the script cannot drift from the format. This is conformance level **L0**
— a valid, checksum-clean bundle (spec §8); the levels above it are about what a *reader* does.

## What a writer has to get right

1. **The manifest** (spec §3, [`Schemas/manifest.schema.json`](../../Schemas/manifest.schema.json)).
   Twelve fields are required: `format`, `generator`, `conformanceLevel`, `createdAt`,
   `exportMode`, `schemaVersion`, `embeddingModel`, `embeddingDim`, `embeddingsIncluded`,
   `capabilities`, `counts`, `files`. `format` is the **semver of the on-disk format**
   (`"1.2.0"`), not a name. Extra keys of your own are allowed.
2. **Canonical JSON** (§1.1) for the manifest and every native record: keys sorted by code
   point at every level, no whitespace, raw UTF-8, a whole-valued float written as an integer,
   absent optional fields omitted rather than `null`, timestamps in UTC with a literal `Z` and
   whole seconds. One record per line, each line ending in `\n`.
3. **`CHECKSUMS`** (§1.2): `<sha256 hex><two spaces><path>` per data file, sorted by path. It
   lists the data files only — never `manifest.json`, `CHECKSUMS` or `manifest.sig`.
4. **`files` and `bundleDigest`** in the manifest: each data file's `path`, `sha256` and byte
   count, and the SHA-256 of the `CHECKSUMS` bytes (§3.1).

The script's `canon()` covers the common cases. Floats with an exponent and integers past 2^53
need the full rule; [`../vectors/canonical-json.json`](../vectors/canonical-json.json) is the
oracle for those.

## Your records: a native kind, or your own

The file name under `items/` is the kind.

- **A native kind** (`episode`, `fact`, `entity`, … — spec §2, one schema each in
  [`Schemas/`](../../Schemas)) is what other tools can *use*. A record carries the required
  fields of its schema; anything else you add rides along as a foreign field, which format 1.2
  readers preserve. The script writes one `episode`.
- **A kind of your own** (`items/example.note.jsonl`) is carried verbatim by every reader and
  understood by none. It is the quickest way to make an existing export valid: keep your rows,
  put them under a name with your project in it, and they round-trip byte for byte. Do not
  reuse a native kind's name for rows in another shape — `items/episode.jsonl` holds episodes.

## Deletions

`audit/tombstones.jsonl` holds one tombstone per deleted or redacted record: `id`, `op`
(`delete` or `redact`), `targetKind`, `targetID`, `deletedAt`, `actor`, and `derived` — what
was derived from the record and removed with it. Importers apply tombstones before anything
else, so a deleted memory cannot come back from an older bundle (§5). Declare the `tombstones`
capability and count them under `counts.tombstone`.

## Mistakes found in the wild

Each of these comes from an exporter in another project, and each fails `mem validate`:

| What was written | What the format needs |
|---|---|
| `"format": "portable-memory"`, or `"format": "mem"` with the version in another field | `"format": "1.2.0"` |
| A manifest with a name, a date and counts | The twelve required fields |
| `manifest.json` listed in `CHECKSUMS` | Data files only |
| A pretty-printed manifest; `", "` and `": "` separators in records | Canonical JSON |
| The exporter's own rows in `items/episode.jsonl` or `items/preference.jsonl` | A kind of its own, or the native schema |
| Tombstones as `{id, forgotten_at}` | `op`, `targetKind`, `targetID`, `deletedAt`, `actor`, `derived` |

## From here

- Read back what you wrote: [`../README.md`](../README.md) describes L1 (lossless import and
  merge) and L2 (deletion propagation), and `../fixtures/sample-1.2.mem` is the bundle to
  import, with a foreign field on every kind.
- Tell us. An implementation in another language is the contribution this project most needs:
  open a pull request adding it to [`IMPLEMENTATIONS.md`](../../IMPLEMENTATIONS.md) with a
  real export and the validator's output.
