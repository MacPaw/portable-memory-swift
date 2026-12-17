# RFC-0004: Digest-addressed tombstones — deleting a record without naming it

| | |
|---|---|
| **Status** | Draft — open for comment until **2027-01-18** on the tracking issue; decision by lazy consensus (GOVERNANCE) |
| **Discussion** | https://github.com/MacPaw/portable-memory/issues/46 |
| **Target** | format **1.3.0** (minor, backward-compatible: no field added, no schema change, no existing bundle affected) |
| **Author** | MacPaw (Sergii Kryvoblotskyi) · created 2026-12-17 |
| **Affects** | spec §5 (deletion & redaction), §2 (identity: one reserved id prefix), §3 (capabilities), §8 (conformance); `Schemas/tombstone.schema.json` (description only); both reference SDKs |

## 1. Problem

A tombstone names what it deletes by record identity: `targetKind` and `targetID` (§5). That is
exact, cheap to honor and easy to prove. It also means the erasure record keeps publishing an
identifier of the thing that was erased, to everyone the tombstone reaches, for good — the trail
is monotonic and "cannot be un-seen".

§5 already warns about this for two fields: use opaque actor ids and keep personal data out of
`reason`, *so the erasure record does not itself accumulate the data the erasure was meant to
remove*. It is silent on the field that matters most. Three cases where `targetID` is, or
stands for, the erased data:

- **Content-derived ids.** The memory-transfer adapter in both reference SDKs derives an
  episode's id from its text — `tx_` plus the first 24 hex digits of
  `sha256(date ‖ "\n" ‖ content)` — so that pasting the same export twice merges instead of
  duplicating. A tombstone for that episode therefore carries a 96-bit fingerprint of the
  deleted sentence: anyone who can guess the sentence can confirm that it was stored and then
  erased. `derived.embeddingCacheKeys` are content hashes as well.
- **Meaningful ids.** An id that is a key, a name or an address — a preference key, an entity
  named after a person, a foreign system's id that embeds an email — says what was erased all
  by itself.
- **No id at all.** A source that forgets *content* ("forget this sentence wherever it is") has
  no record id to give, and an id tombstone cannot stop the same sentence coming back later
  under another id, from another export.

Two implementers met this independently in the same month, from opposite directions:

- **ampack** (agent-memory-dotnet), the first `.mem` exporter written outside the reference
  SDKs, exports a pack's erasures as tombstones. A pack may name an erased record only by a
  salted hash of its key; the exporter cannot turn that into a `targetID`, so it leaves the
  erasure out and says so
  ([`PackExportsMem.cs`](https://github.com/joslat/agent-memory-dotnet/blob/64674bfd2af31ab28e12b5fe314bea22b2e1250f/src/AgentMemory.Extensibility.Ampack/PackExportsMem.cs#L65-L72)).
  The erasure does not travel.
- A local-first notes vault keeps a ledger of **keyed hashes of forgotten phrases** —
  deliberately never the text — and has nowhere to put it in a bundle.

Both are doing right by their users, and the format gives neither a way to say so.

## 2. Goals and non-goals

**Goals**

- **G1** A tombstone can name its target by a digest instead of an identifier — a digest of the
  record's identity, or of the record's text.
- **G2** Every format 1.0–1.2 reader keeps working: it decodes the tombstone, stores it and
  re-exports it unchanged, signed or not, so the erasure reaches a reader that can honor it even
  through intermediaries that cannot.
- **G3** No new mechanism: the same tombstone, the same file, the same "tombstones first", the
  same signature (§1.3).
- **G4** Say plainly what each algorithm hides, and from whom.

**Non-goals**

- Erasing *part* of a record — a phrase inside a longer text. This RFC matches whole records;
  §9 asks whether it should go further.
- Fuzzy or semantic matching. A digest matches the exact bytes or nothing.
- Key management. A keyed digest names its key; how parties come to share that key is out of
  band, as it is for vault secrets (§7).
- Hiding that *something* was erased, when, or by whom. The tombstone stays visible; only its
  target is blinded.

## 3. Proposal

### 3.1 The digest token

A tombstone's `targetID` is either a record identity, as today, or a **digest token**:

```
digest:<scope>:<alg>:<param>:<hex>
```

| part | values |
|---|---|
| `scope` | `id` — the digest is over the record's identity · `text` — over the record's text (§3.2) |
| `alg` | `sha256` — a salted hash · `hmac-sha256` — a keyed hash (§3.3) |
| `param` | for `sha256`: the salt, exactly 16 bytes as 32 lowercase hex digits · for `hmac-sha256`: a key id, 1–64 characters of `A–Z a–z 0–9 . _ -` |
| `hex` | the digest, 64 lowercase hex digits |

A string is a digest token if and only if it matches

```
^digest:(id|text):(sha256:[0-9a-f]{32}|hmac-sha256:[A-Za-z0-9._-]{1,64}):[0-9a-f]{64}$
```

Everything else about the tombstone is unchanged — `id`, `op`, `targetKind`, `deletedAt`,
`actor`, `reason`, `derived`, `signature`. No field is added, so the tombstone schema and the
signature rule are untouched. The token has the shape the format already uses for
self-describing values: the signature token `ed25519:<pubHex>:<sigHex>` (§1.3) and principals
`<type>:<id>`.

```jsonc
// audit/tombstones.jsonl
{ "id": "tomb_01JF…", "op": "delete", "targetKind": "episode",
  "targetID": "digest:id:sha256:000102030405060708090a0b0c0d0e0f:2e4590eb…1e89ae9b",
  "deletedAt": "2026-12-17T00:00:00Z", "actor": "actor_7c3f", "derived": { … } }
```

### 3.2 What is digested

The message is the kind and the value, joined by one line feed:

```
M = UTF-8(targetKind) ‖ 0x0A ‖ UTF-8(value)
```

Binding the kind means a token computed for one kind never matches a record of another.

- **`scope` `id`** — `value` is the record's identity as spec §3.2 defines it: the record `id`,
  or, for the id-less kinds (`factLink`, `episodeLink`, `preference`, `category`), the
  lowercase-hex SHA-256 of the record's canonical native line.
- **`scope` `text`** — `value` is the record's text, exactly as stored, with no normalization:

  | kind | text field |
  |---|---|
  | `episode` | `details` |
  | `fact` | `text` |
  | `chunk` | `text` |
  | `core` | `content` |

  Other kinds have no text in this sense and cannot be the `targetKind` of a `text` token.

A `text` token can match several records, and it matches a record whatever its id is. That is
the point: the same sentence arriving later from another export, under another id, is refused.

### 3.3 The two algorithms, and what each hides

| `alg` | digest | who can tell which record is meant |
|---|---|---|
| `sha256` | `SHA-256(salt ‖ M)`, where `salt` is the 16 bytes in `param` | anyone who holds the record, **and anyone who can guess its id or text** — one hash per guess |
| `hmac-sha256` | `HMAC-SHA-256(K, M)`, where `K` is the secret that `param` names | only holders of `K` |

The salted form is for erasures that must be honored by parties who share no secret: every
holder of a published pack, any future importer. It defeats lookup tables, and it keeps two
stores that erased the same thing from showing the same token. It does not stop a guess being
confirmed. Use it when the value is hard to guess (a random id), or when not printing the
identifier is all that is wanted.

The keyed form is for erasures among parties that share a key: one person's devices and tools,
the licensees of a pack. Without the key the token says nothing. The bundle never carries `K`;
`param` only names it.

A producer draws the salt at random when it creates the tombstone and MUST NOT derive it from
the value. It SHOULD use one salt for the tombstones it creates together, so that a receiver
hashes each record once per erasure batch rather than once per tombstone.

### 3.4 Receiver obligations (normative in 1.3)

A reader at format 1.3 or later:

1. **Recognizes** a digest token wherever a tombstone's `targetID` matches §3.1, and MUST NOT
   treat it as a record id.
2. **Evaluates** every token it can. A `sha256` token can always be evaluated. An
   `hmac-sha256` token can be evaluated when the host supplies the key that `param` names.
3. **Applies** an evaluated tombstone to every record of `targetKind` whose digest equals the
   token's, exactly as if the tombstone had named that record by id: `delete` or `redact`, the
   derived artifacts, and no resurrection (§5). Every matching record is affected.
4. **Keeps applying it.** A tombstone is monotonic. The reader MUST test every record of that
   kind that arrives later — further down the same bundle, or in any later one — against the
   digest tombstones it holds, and refuse a match. Tombstones are still applied before additions.
5. **Carries what it cannot evaluate.** A token whose key the reader does not hold is kept and
   re-exported unchanged. The reader MUST tell its host how many tombstones it holds
   unevaluated — the erasure is not complete here — and MUST evaluate them once the key is
   available.
6. **Never unblinds on export.** A reader that matched a token re-exports the token, not the id
   it resolved to.

A reader below 1.3 does none of this and has to do none of it: to that reader the token is an
id that matches nothing. It stores the tombstone and re-exports it byte for byte (§5).

### 3.5 Derived artifacts

`derived` lists what the producer removed along with the target. In a tombstone whose target is
a digest token, each entry of `sentenceIDs`, `factIDs`, `edgeIDs`, `entityIDs`, `chunkIDs` and
`embeddingCacheKeys` is either a plain identifier, as today, or a digest token with `scope`
`id`, computed with the kind its list names: `sentence`, `fact`, `edge`, `entity`, `chunk`,
`embeddingCache`. A producer SHOULD NOT blind the target and then name it through `derived`:
entries that reveal what the token hides — `embeddingCacheKeys` are content hashes — SHOULD be
tokens or be left out. `episodeLinkCount` stays a number.

A receiver's duty does not depend on these lists. It removes what *it* derived from a matched
record (§5), which it finds through its own provenance links (`fact.episodeID`,
`edge.evidenceEpisodeIDs`).

### 3.6 Capability and reserved identifiers

- A bundle that holds at least one digest-addressed tombstone lists the capability
  **`tombstones:digest`** next to `tombstones`. A reader that does not know the capability can
  still import the bundle; a host can use it to warn that some erasures will only be carried.
- **Reserved prefix.** From format 1.3 a writer MUST NOT assign a record `id` that begins with
  `digest:`. An adapter that meets such an id in a source MUST give the record another id and
  keep the original in namespaced `metadata`. No id written by the reference SDKs or their
  adapters begins with it.
- A validator SHOULD report a `targetID` or `derived` entry that begins with `digest:` and
  does not match §3.1.

## 4. Test vectors

`salt` is `000102030405060708090a0b0c0d0e0f`. `K` is the 32 bytes `00 01 … 1f`, under the key
id `vault-2026`.

```text
V1  id    sha256       episode     "ep_01J9X2K7"
    digest:id:sha256:000102030405060708090a0b0c0d0e0f:2e4590eb64f0f653ac5286ba56eb70bd922276c1647288c5444b071b1e89ae9b
V2  id    hmac-sha256  episode     "ep_01J9X2K7"
    digest:id:hmac-sha256:vault-2026:b7ab667f91061fcf171a258a137045a46d8e2cea682622c69123b1cab036f49d
V3  text  sha256       fact        "Prefers tea in the morning"
    digest:text:sha256:000102030405060708090a0b0c0d0e0f:15461837e9d3fdbd22b5b2d478861365dd9564535a9d9231b16ce3777e49257d
V4  text  hmac-sha256  episode     "Café at nine — bring the blue folder"
    digest:text:hmac-sha256:vault-2026:2d4f0db9108a55d1f3343dd19d088cd9f1fbf501105e5b14d9966e6506adb74d
V5  id    sha256       preference  the identity of {"key":"units","value":"metric"}, which is
                                   9d40a059ba11458f1ba1c826666bde90ab397e88110650ed4dcebbc86e3d2c58
    digest:id:sha256:000102030405060708090a0b0c0d0e0f:1771b9944398de3c8a7512b364f7574a97f5c9444e309497a49f482e81408977
```

The reference computation, with the Python standard library:

```python
import hashlib, hmac

def message(kind: str, value: str) -> bytes:
    return kind.encode("utf-8") + b"\n" + value.encode("utf-8")

def salted(scope: str, kind: str, value: str, salt_hex: str) -> str:      # alg sha256
    digest = hashlib.sha256(bytes.fromhex(salt_hex) + message(kind, value)).hexdigest()
    return f"digest:{scope}:sha256:{salt_hex}:{digest}"

def keyed(scope: str, kind: str, value: str, key_id: str, key: bytes) -> str:   # alg hmac-sha256
    digest = hmac.new(key, message(kind, value), hashlib.sha256).hexdigest()
    return f"digest:{scope}:hmac-sha256:{key_id}:{digest}"
```

On acceptance these become `Conformance/vectors/tombstone-digests.json`.

## 5. Compatibility

- **Format:** minor bump to **1.3.0**. No field is added or removed, and
  `Schemas/tombstone.schema.json` validates a digest-addressed tombstone as it stands
  (`targetID` is a string). Every 1.0–1.2 bundle is a valid 1.3 bundle.
- **Old readers decode, store and forward.** Checked on both reference SDKs at 0.5.0, which
  are 1.2 readers: a bundle whose tombstone carries a digest token validates, imports without
  error, deletes nothing, and comes out of a re-export byte for byte. A signed one still
  verifies after the hop.
- **Old readers do not enforce.** Between a producer and a 1.3 reader, an older intermediary
  keeps the records the tombstone was meant to remove. It is in that position for any feature
  it predates; `tombstones:digest` makes it visible.
- **Signatures (§1.3):** unchanged. The signed bytes are the canonical tombstone without
  `signature`, and the token is part of `targetID`.
- **Identity & merge (§4.1):** unchanged. A digest-addressed tombstone has its own `id` and
  merges like any other.
- **Evidence Pack (§6):** lists digest-addressed tombstones as held. An L3 host SHOULD record,
  for each, whether it was evaluated and how many records it matched — not which.

## 6. Conformance

- **L0** (validator): reports malformed tokens (§3.6).
- **L1**: digest-addressed tombstones round-trip verbatim, evaluated or not.
- **L2** gains, at format 1.3: the §5 probe runs once more with the delete issued as a
  `sha256` token of `scope` `id`, and once with `scope` `text`; and a record that matches a
  held token is refused when it arrives in a later bundle under a different id. An
  `hmac-sha256` token whose key the host holds is honored the same way. One whose key it does
  not hold is carried and reported.
- A reader that claims 1.3 and cannot evaluate `sha256` tokens does not pass L2.

## 7. Alternatives considered

1. **New fields on the tombstone** (`targetBy`, `targetDigest`). The obvious design, and it
   fails G2. Tombstones are decoded into a fixed structure and are not covered by `ext`
   (RFC-0002 is about `items/`), so a 1.0–1.2 reader drops the new fields when it re-exports.
   Tried on both reference SDKs at 0.5.0: after one hop the tombstone has lost its target, and
   a signed one no longer verifies. The erasure dies at the first old intermediary, silently.
2. **A second file**, `audit/erasures.jsonl`. Old readers do not read it and do not write it
   back; unknown files under `audit/` are not passthrough. Same failure as 1, plus two deletion
   mechanisms to keep in step.
3. **Extend `ext` to audit records.** Right in the long run, and it would make 1 viable for
   readers at 1.3 and later. It does nothing for the readers already deployed.
4. **Encrypt `targetID`.** Needs the same shared key as `hmac-sha256`, hands the receiver the
   plain id rather than a standing filter, and cannot say "this text, under any id".
5. **A Bloom filter of erased digests.** Compact for large erasures, but a false positive
   deletes a memory nobody asked to delete.
6. **Recommend random ids and stop there.** That does not help ids already issued (the
   transfer adapter's are content-derived on purpose, for idempotent merge), a source that has
   no id to give, or the same text returning under a new id.

## 8. Security and privacy considerations

- **A salted digest is not a secret.** It resists precomputation and nothing else. For a
  low-entropy value — a short preference key, a common sentence — treat a `sha256` token as
  disclosing the value to anyone motivated to guess it.
- **A keyed digest is as private as its key**, and linkable by design: the same value under the
  same key gives the same token wherever it appears. That is what lets it work as a standing
  filter.
- **No truncation.** A token carries the full 256 bits, and an implementation MUST compare the
  whole digest.
- **Deletion by tombstone is a capability.** A `text` token can remove several records at
  once. A reader configured with trusted keys (§1.3) SHOULD require digest-addressed tombstones
  to be signed by one of them, as it may for any tombstone.
- **What stays visible:** that an erasure happened, and its time, kind, actor and reason. §5's
  advice on `actor` and `reason` applies unchanged.

## 9. Open questions

1. **Is the whole record the right unit for `text`?** A vault that forgets a *phrase* wants it
   gone from inside longer notes. Matching a substring by digest means hashing every candidate
   span, which needs an agreed segmentation. Should 1.3 stop at whole-record text, or define
   sentence-level matching (hosts already keep `sentenceIDs`)?
2. **No normalization** — exact bytes — is deterministic in every language, and misses a copy
   that differs by a trailing space. Is NFC plus trimmed whitespace worth the
   cross-implementation risk?
3. **Which kinds have text?** Four are listed. Should `entity` (`canonicalName`), `preference`
   (`value`) or an episode's `summary` be addressable?
4. **Should the salted form exist?** It is the only form that works between strangers, and the
   weaker one. Is "keyed by default, salted for publisher-to-holder erasures" the better rule?
5. **Foreign digests.** A source whose erasure is already a salted hash under its own
   construction (ampack) cannot recompute this one without the plain value. Should such a
   digest travel as an opaque vendor token (`digest:id:x-<vendor>:…`) that only that vendor's
   readers evaluate?
6. **Id-less kinds.** `scope` `id` over the §3.2 identity would make `preference` and
   `category` addressable by a tombstone (vector V5). The reference importer merges those kinds
   unconditionally today. Is this RFC the place to close that gap, or is it a separate change?
7. **Key ids.** Is an opaque label enough, or should a token say how its key is derived
   (rotation, one key per vault)?
8. **Large erasures.** One tombstone per digest is simple and verbose. Is a batch form needed?

## 10. Timeline

Comment period 2026-12-17 → **2027-01-18** on the discussion issue — longer than the
three-week minimum (GOVERNANCE) because it spans the winter holidays — with the authors of
ampack and of the notes vault invited; a decision by lazy consensus; then implementation in
both SDKs, with `Conformance/vectors/tombstone-digests.json` and a 1.3 fixture; format
**1.3.0** once both SDKs carry it — alongside RFC-0001 if that is accepted by then.
