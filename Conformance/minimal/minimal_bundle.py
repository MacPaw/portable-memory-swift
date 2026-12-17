"""Write a valid Portable Memory (.mem) bundle with the Python standard library only.

    python3 minimal_bundle.py out.mem

This is the whole container: Canonical JSON lines, a manifest and CHECKSUMS — the shape
`mem validate` checks at conformance level L0 (spec §1, §3, §8). No SDK is imported, so the
file doubles as a porting guide; README.md next to it says what each part is for. Run as a
script it writes ../fixtures/minimal-1.2.mem, which both reference SDKs validate, import and
re-export byte for byte in their test suites.
"""
import hashlib, json, pathlib

SPEC = "https://github.com/MacPaw/portable-memory/blob/main/Spec/portable-memory-spec.md"


def canon(value) -> bytes:
    """Canonical JSON (spec §1.1): keys sorted by code point, no whitespace, raw UTF-8,
    a whole-valued float written as an integer. Absent optional fields are omitted, never null."""
    def norm(v):
        if isinstance(v, float):
            return int(v) if v.is_integer() else v
        if isinstance(v, dict):
            return {k: norm(x) for k, x in v.items()}
        if isinstance(v, (list, tuple)):
            return [norm(x) for x in v]
        return v
    return json.dumps(norm(value), sort_keys=True, separators=(",", ":"),
                      ensure_ascii=False, allow_nan=False).encode("utf-8")


def write_mem(root, streams, *, generator, created_at, capabilities=()):
    """`streams` maps a bundle path (items/<kind>.jsonl, audit/tombstones.jsonl) to its records."""
    sha = lambda data: hashlib.sha256(data).hexdigest()
    files = {path: b"".join(canon(r) + b"\n" for r in rows) for path, rows in streams.items() if rows}
    # CHECKSUMS lists the data files only: never manifest.json, CHECKSUMS or manifest.sig (§1.2).
    checksums = "".join(f"{sha(files[p])}  {p}\n" for p in sorted(files)).encode("utf-8")
    counts = {pathlib.PurePosixPath(p).stem: len(streams[p]) for p in files if p.startswith("items/")}
    if "audit/tombstones.jsonl" in files:
        counts["tombstone"] = len(streams["audit/tombstones.jsonl"])
    manifest = {
        "format": "1.2.0",                 # the semver of the on-disk format, not a name
        "specURL": SPEC,
        "generator": generator,            # "<your app>/<version>"
        "conformanceLevel": "L0",
        "createdAt": created_at,           # RFC 3339, UTC, whole seconds, literal Z
        "exportMode": "full",
        "schemaVersion": 1,
        "embeddingModel": "", "embeddingDim": 0, "embeddingsIncluded": False,
        "capabilities": sorted(capabilities),
        "counts": counts,
        "files": [{"path": p, "sha256": sha(files[p]), "bytes": len(files[p])} for p in sorted(files)],
        "bundleDigest": sha(checksums),    # one hash for the whole archive (§3.1)
    }
    root = pathlib.Path(root)
    for path, data in {**files, "CHECKSUMS": checksums, "manifest.json": canon(manifest)}.items():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_bytes(data)
    return manifest


if __name__ == "__main__":
    import sys
    if len(sys.argv) != 2:
        sys.exit("usage: minimal_bundle.py OUT_DIR")
    at = "2026-12-17T09:00:00Z"
    episode = {   # a native kind: every required field of Schemas/episode.schema.json
        "id": "ep_tea", "eventTime": "2026-12-01T08:30:00Z", "mentionTime": "2026-12-01T08:30:00Z",
        "ingestionTime": at, "sourceType": "text", "actors": ["user"],
        "summary": "Prefers tea in the morning", "details": "Prefers tea in the morning, coffee after lunch.",
        "sensitivity": "low", "metadata": {}, "categories": [], "importance": 0.5, "confidence": 0.9,
        "lifecycleState": "HOT", "extractionState": "done", "accessCount": 0, "pinned": False, "vaultRefs": [],
    }
    note = {"id": "n1", "title": "A record in your own shape", "body": "Readers keep it verbatim."}
    tombstone = {   # deletions travel with the bundle and are applied first on import (§5)
        "id": "tomb_1", "op": "delete", "targetKind": "episode", "targetID": "ep_old",
        "deletedAt": "2026-12-10T00:00:00Z", "actor": "user", "reason": "user erasure",
        "derived": {"sentenceIDs": [], "factIDs": [], "edgeIDs": [], "entityIDs": [], "chunkIDs": [],
                    "episodeLinkCount": 0, "embeddingCacheKeys": []},
    }
    write_mem(sys.argv[1], {
        "items/episode.jsonl": [episode],
        "items/example.note.jsonl": [note],          # a vendor kind: namespaced, opaque to other readers
        "audit/tombstones.jsonl": [tombstone],
    }, generator="minimal-bundle/1.0", created_at=at, capabilities=["tombstones"])
