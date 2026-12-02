# RFC-0003: Provenance typing — how a memory came to be

| | |
|---|---|
| **Status** | **Implemented** (format 1.2.0, both reference SDKs; fixture `Conformance/fixtures/sample-1.2.mem`, adapters per §4) — accepted 2026-12-02 after the comment period closed 2026-10-05 with no objections; resolutions in §8 and on [issue #14](https://github.com/MacPaw/portable-memory/issues/14#issuecomment-7325913917). |
| **Discussion** | https://github.com/MacPaw/portable-memory/issues/14 |
| **Target** | format **1.2.0** (minor, backward-compatible); depends on RFC-0002 for lossless carriage on non-episode kinds |
| **Author** | MacPaw (Sergii Kryvoblotskyi) · created 2026-09-14 |
| **Affects** | spec §2 (data model — identity, time & provenance), §6 (Evidence Pack), §10 (adapters), §11 (conformance); `Schemas/`; both reference SDKs |

## 1. Problem

Provenance in the format today answers *what justifies this?* — an edge carries
`evidenceEpisodeIDs`, a fact carries `episodeID`, every record has `confidence`, updates
supersede rather than overwrite (`supersededBy`), and every mutation lands in the audit
log. It does not answer two questions a reader — or an auditor — asks first:

- **How did this memory come to be?** Was it *asserted* by a person ("I prefer metric
  units"), *observed* by the system (a message that happened), *inferred* by a model
  ("the user seems to work in fintech"), *merged* from several earlier records, or
  *imported* from another system through an adapter?
- **Who asserted it?** A person, an agent, a model (which one, which version)?

Those distinctions are exactly what separates a fact from a guess when memory crosses a
vendor boundary, and exactly what an erasure or accuracy review needs ("show me every
*inferred* claim about this person"). Sources carry them — the Engram spec has
`claim_class` (`observed | documented | structural | asserted | inferred | revised`) and
`attribution.asserted_by` / `.model`; conversation exports know the speaker's role — and
our adapters preserve them only as opaque, vendor-namespaced metadata.

## 2. Goals and non-goals

**Goals**

- **G1** A small, shared vocabulary for *how* a memory came to be, usable by every adapter
  and understood by every receiver.
- **G2** A typed *who* — the asserting principal — reusing RFC-0001's principal syntax so
  attribution and visibility speak the same language.
- **G3** Merge lineage: when records are consolidated, the result names what it replaced.
- **G4** Optional everywhere; minor bump; readers accept absence.

**Non-goals**

- A full provenance graph (W3C PROV). We align names with PROV (§6) but carry three
  fields, not a graph.
- Trust scoring or truth adjudication. `confidence` stays what it is; this RFC only makes
  the *origin* of a claim explicit.

## 3. Proposal

Three optional fields on `episode`, `fact`, `edge` and `entity` (facts and edges are
where derived knowledge lives; episodes and entities are where imported and observed
knowledge lands):

### 3.1 `claimClass`

One of:

| value | meaning | typical producer |
|---|---|---|
| `asserted` | stated directly by a person or an authoritative source, kept verbatim in spirit | user says "I use metric units"; a document states a fact |
| `observed` | recorded by the system as it happened | a conversation turn; a captured event |
| `inferred` | derived by a model or rule from other memories | "works in fintech" from several episodes |
| `merged` | the consolidation of two or more earlier records | reconciliation, dedup |
| `imported` | brought in from another system through an adapter, class unknown at source | pasted memory-transfer text; a vendor export with no origin data |

Receivers MUST preserve unknown values (the enumeration may grow) and SHOULD treat a
record without `claimClass` as `imported` when it arrived through an adapter and as
unspecified otherwise.

### 3.2 `assertedBy`

A single principal string in RFC-0001's `<type>:<id>` form naming who made the claim —
`user:alice@example.com`, `agent:claude-code`, `model:gpt-5@2026-06`, `system:mnemos`.
Opaque; never resolved by the format. For `inferred` records this is the model or agent
that inferred; for `merged` records the process that merged.

`assertedBy` is singular (§8, Q2). Model principals SHOULD use `model:<name>@<version>` so
"every inference by model X" is a prefix match; the id stays opaque to the format. RFC-0001's
recommended principal types gain `model` and `system`, so attribution and visibility share
one list.

### 3.3 `mergedFrom`

`string[]` — the ids of the records consolidated into this one, each id at most once
(`uniqueItems` in the schemas). Used with `claimClass: merged`. The merged-away records are expected to be **superseded, not
deleted** (§2 bi-temporal rule), so the lineage stays reconstructible; if a host does
delete them, the ids remain as opaque history.

### 3.4 Where existing fields stop and these start

| question | today | with RFC-0003 |
|---|---|---|
| what justifies it? | `episodeID`, `evidenceEpisodeIDs` | unchanged |
| how sure? | `confidence` | unchanged |
| what replaced what? | `supersededBy` (one-to-one, in time) | + `mergedFrom` (many-to-one, by consolidation) |
| how did it come to be? | — | `claimClass` |
| who said so? | `speaker` (the utterer of an episode), `actors` | + `assertedBy` (the *claimant* of a fact/edge/entity — often a model, not a speaker) |

`speaker` is not renamed: it answers "who was talking" on an episode; `assertedBy`
answers "who stands behind this claim" on any record.

**Age of a claim (informative).** How old a claim is — when its evidence was obtained — is a
separate axis from how it was obtained, and the format already carries it. An episode's
`eventTime` is the observation time (`mentionTime` and `ingestionTime` are the other two legs
of the bi-temporal triple); a fact or edge reaches it through `episodeID` /
`evidenceEpisodeIDs`, and facts also carry an optional `eventTime` and `lastReinforcedAt`.
`fact.createdAt`, `edge.ingestionTime` and `entity.updatedAt` say when the claim was written —
the later timestamp for `merged` and `imported` records. `tValidFrom` / `tValidTo` say how
long it held. `claimClass` is orthogonal to all of these, and staleness is the reader's
judgement against its own tolerance: the format records the timestamps, never the verdict.
(Raised on #14 by William Dubberley as an `asOf` field; resolved without a new field.)

### 3.5 Evidence Pack (§6)

The Evidence Pack SHOULD include `claimClass` and `assertedBy` on its provenance rows so a
reviewer can partition a person's memory into asserted / observed / inferred and see
which models produced the inferences — the single most useful cut in an erasure or
accuracy review.

## 4. Adapter mappings (informative)

| Source | `claimClass` | `assertedBy` |
|---|---|---|
| Engram / PLUR `claim_class` | `observed`→`observed`, `documented`/`structural`/`asserted`→`asserted`, `inferred`→`inferred`, `revised`→`merged` (with `mergedFrom` if `previous_version_ref` present) | `attribution.asserted_by` / `attribution.model.name` → `user:`/`agent:`/`model:` |
| ChatGPT `conversations.json` turns | `observed` | `user:<owner>` for user turns, `agent:chatgpt` (+ `model:<model_slug>`) for assistant turns |
| Claude memory files | `asserted` | `agent:claude` |
| Pasted memory-transfer text | `imported` | `agent:<source>` (the assistant that produced the export) |
| mem0 memories (LLM-extracted) | `inferred` | `agent:mem0` |

Adapters keep the raw source values in namespaced metadata as today.

`inferred` is reserved for claims a model or rule derived from other memories. A memory an
AI tool wrote down from what the person said is `asserted` — by the person when it is their
statement, by the agent when it is the agent's own note (the Claude row above). A source that
records only "written by an AI tool", with no sign of whether it transcribed or derived, maps
to `imported` with `assertedBy: agent:<tool>`.

An adapter MUST carry the source's evidence time into `eventTime` (episodes) or `tValidFrom`
(facts, edges) when the source has one, rather than stamping the import time: the import
boundary is where a claim's age would otherwise be destroyed. `ingestionTime` / `createdAt`
remain the import-side timestamps.

## 5. Compatibility

- **Format:** minor bump, bundled into **1.2.0** with RFC-0001/0002. All fields optional.
- **Old readers:** ignore the fields; for non-episode kinds they would drop them on
  re-export until RFC-0002 lands — hence the dependency.
- **Identity & merge (§4.1):** none of the three fields is part of record identity. On
  merge, `claimClass` follows the surviving record; `mergedFrom` lists are unioned.
- **Schemas:** a shared `$defs/claimClass` enumeration (open — `string` with documented
  values, so unknown future values validate) and `$defs/principal` reused from RFC-0001.

## 6. Alignment with W3C PROV (informative)

`assertedBy` ≈ `prov:wasAttributedTo`; `mergedFrom` ≈ `prov:wasDerivedFrom`;
`evidenceEpisodeIDs` / `episodeID` ≈ `prov:used`; `claimClass` has no direct PROV
counterpart (PROV types the *activity*, not the epistemic status of the claim) — it is the
field that makes the vocabulary useful to a reviewer without a graph query.

## 7. Conformance

- **L1** gains: the three fields round-trip verbatim (via RFC-0002 for non-episode kinds).
- **L3 / Evidence Pack** gains: provenance rows carry `claimClass` and `assertedBy` when
  the host has them.

## 8. Open questions (resolved 2026-12-02)

Comment period 2026-09-14 → 2026-10-05; resolved by lazy consensus with the input on
[#14](https://github.com/MacPaw/portable-memory/issues/14).

1. **Five classes — accepted.** `documented` (from a file) folds into `asserted`; no respondent
   needed the distinction.
2. **`assertedBy` stays singular.** A proposed `approvedBy` (an agent writes, a person signs
   off) is not added in 1.2: the case is expressible with supersession — the inferred record is
   superseded (`supersededBy`) by an `asserted` record from `user:…`, and the inference stays
   visible as history. A host that needs the flat form carries `approvedBy` as a foreign field
   under RFC-0002. Revisit if a second producer asks for a first-class field.
3. **`episode` carries `claimClass` alongside `sourceType`** — channel vs epistemic status.
4. **`model:<name>@<version>` is a SHOULD**; the id is otherwise opaque (§3.2).

A fifth question raised during the period — an `asOf` timestamp for the age of a claim — is
resolved without a new field; see *Age of a claim* in §3.4 and the adapter rule in §4.

## 9. Timeline

Comment period 2026-09-14 → 2026-10-05 alongside RFC-0001 and RFC-0002; **accepted
2026-12-02** by lazy consensus (GOVERNANCE). Implementation in both SDKs after RFC-0002, with
fixture coverage (`Conformance/fixtures/sample-1.2.mem`); format **1.2.0** once both SDKs
carry it.
