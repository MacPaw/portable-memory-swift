#!/usr/bin/env python3
"""Regenerate ``Conformance/fixtures/sample-1.2.mem`` — the format-1.2 cross-SDK fixture.

    python3 Conformance/fixtures/generate_sample_1_2.py

Content (deterministic): everything ``sample-1.1.mem`` carries — the eleven transfer-text
episodes parsed with ``now = 1700000000`` and three ``context`` records — plus one record of
most other kinds, each carrying **foreign fields** so RFC-0002's ``ext`` carriage is
exercised on every kind, id-less ones included:

* an episode with a nested foreign object (the 1.0 ``ext`` path, unchanged); every episode
  carries the adapter's provenance pair, ``claimClass: imported`` / ``assertedBy: agent:chatgpt``
  (RFC-0003 §4);
* a context carrying ``visibility`` (the shape RFC-0001 will give it);
* two entities (one with a foreign object), an edge and two facts (one each with foreign
  fields), a fact link, an episode link, two preferences and a category — the id-less
  kinds are keyed by the SHA-256 of their canonical native line;
* typed provenance (RFC-0003) on the graph: an ``asserted`` entity with a ``user:`` principal,
  an ``inferred`` edge and fact from a ``model:`` principal, and a ``merged`` fact whose
  ``mergedFrom`` names what it consolidated.

The manifest declares ``ext:all-kinds`` and ``format`` 1.2.0; ``createdAt`` is the
generation time and is not asserted by tests. Both reference SDKs must validate the bundle,
import it, and re-export byte-identical streams + ``CHECKSUMS``. Copy the regenerated
directory to the sibling repository so the fixtures stay byte-identical.
"""
from __future__ import annotations

import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1]))

from portable_memory import (  # noqa: E402
    BundleExporter,
    ClaimClass,
    PortableCategory,
    PortableContext,
    PortableEdge,
    PortableEntity,
    PortableEpisodeLink,
    PortableFact,
    PortableFactLink,
    PortablePreference,
    ext_key,
)
from portable_memory._codec import to_line  # noqa: E402
from portable_memory.adapters.transfer import TransferTextAdapter  # noqa: E402
from portable_memory.inmemory import InMemoryStore  # noqa: E402

FIXED_NOW = datetime.fromtimestamp(1_700_000_000, tz=timezone.utc)  # 2023-11-14T22:13:20Z
SECTION_TO_CONTEXT = {"Communication preferences": "ctx_comms", "INSTRUCTIONS": "ctx_instructions"}


class FixtureStore(InMemoryStore):
    """The public in-memory store plus every kind the fixture carries. The ``ext`` sidecar
    for all kinds comes from :class:`InMemoryStore` itself."""

    def __init__(self) -> None:
        super().__init__(generator="portable-memory-fixture/1.2")
        self.contexts: dict[str, PortableContext] = {}
        self.facts: dict[str, PortableFact] = {}
        self.fact_links: list[PortableFactLink] = []
        self.episode_links: list[PortableEpisodeLink] = []
        self.preferences: dict[str, PortablePreference] = {}
        self.categories: dict[str, PortableCategory] = {}

    def export_contexts(self):
        return [self.contexts[k] for k in sorted(self.contexts)]

    def export_facts(self):
        return [self.facts[k] for k in sorted(self.facts)]

    def export_fact_links(self):
        return list(self.fact_links)

    def export_episode_links(self):
        return list(self.episode_links)

    def export_preferences(self):
        return [self.preferences[k] for k in sorted(self.preferences)]

    def export_categories(self):
        return [self.categories[k] for k in sorted(self.categories)]

    def import_context(self, c):
        self.contexts[c.id] = c

    def import_fact(self, f):
        self.facts[f.id] = f

    def import_fact_link(self, l):
        if l not in self.fact_links:
            self.fact_links.append(l)

    def import_episode_link(self, l):
        if l not in self.episode_links:
            self.episode_links.append(l)

    def import_preference(self, p):
        self.preferences[p.key] = p

    def import_category(self, c):
        self.categories[c.name] = c


def _with_ext(store: FixtureStore, kind: str, record, ext: str) -> None:
    store.import_ext(kind, ext_key(record, to_line(record)), ext)


def build_store() -> FixtureStore:
    store = FixtureStore()
    text = (HERE / "transfer" / "sample-export.txt").read_text(encoding="utf-8")
    episodes = TransferTextAdapter.parse_episodes(text, source="chatgpt", now=FIXED_NOW)
    for e in episodes:
        e.context_id = SECTION_TO_CONTEXT.get(e.metadata.get("transfer_section", ""))
        store.import_episode(e, None)
    ep0, ep1 = sorted(e.id for e in episodes)[:2]
    # The 1.0 episode `ext` path, unchanged in 1.2.
    store.import_episode(store.episodes[ep0], '{"x-vendor":{"score":0.7,"tags":["b","a"]}}')

    for cid, label, parent in (
        ("ctx_root", "Personal", None),
        ("ctx_comms", "Communication preferences", "ctx_root"),
        ("ctx_instructions", "Instructions", "ctx_root"),
    ):
        store.import_context(PortableContext(id=cid, label=label, archived=False, created_at=FIXED_NOW, parent_id=parent))
    _with_ext(store, "context", store.contexts["ctx_comms"], '{"visibility":"team"}')

    alice = PortableEntity(id="ent_alice", entity_type="person", canonical_name="Alice", aliases=["Al"],
                           summary="The user.", sensitivity="low", updated_at=FIXED_NOW,
                           claim_class=ClaimClass.ASSERTED, asserted_by="user:alice@example.com")
    macpaw = PortableEntity(id="ent_macpaw", entity_type="organization", canonical_name="MacPaw", aliases=[],
                            summary="Where Alice works.", sensitivity="low", updated_at=FIXED_NOW)
    store.import_entity(alice)
    store.import_entity(macpaw)
    _with_ext(store, "entity", alice, '{"x-crm":{"id":4711,"tier":"gold"}}')

    edge = PortableEdge(id="edge_alice_macpaw", src_entity_id="ent_alice", dst_entity_id="ent_macpaw",
                        edge_type="works_at", t_valid_from=FIXED_NOW, ingestion_time=FIXED_NOW, confidence=0.9,
                        evidence_episode_ids=[ep0], claim_class=ClaimClass.INFERRED, asserted_by="model:example-llm@2026-01")
    store.import_edge(edge)
    _with_ext(store, "edge", edge, '{"x-weight":0.25}')

    fact1 = PortableFact(id="fact_1", episode_id=ep0, subject="Alice", predicate="works_at", obj="MacPaw",
                         text="Alice works at MacPaw.", t_valid_from=FIXED_NOW, confidence=0.8, importance=0.5,
                         created_at=FIXED_NOW, claim_class=ClaimClass.INFERRED, asserted_by="model:example-llm@2026-01")
    fact2 = PortableFact(id="fact_2", episode_id=ep1, subject="Alice", predicate="prefers", obj="short answers",
                         text="Alice prefers short answers.", t_valid_from=FIXED_NOW, confidence=0.7, importance=0.4,
                         created_at=FIXED_NOW, claim_class=ClaimClass.MERGED, asserted_by="system:reconciler",
                         merged_from=["fact_0a", "fact_0b"])
    store.import_fact(fact1)
    store.import_fact(fact2)
    _with_ext(store, "fact", fact1, '{"x-rank":3,"x-source":"crm"}')

    link = PortableFactLink(src_fact_id="fact_2", dst_fact_id="fact_1", link_type="refines", created_at=FIXED_NOW)
    store.import_fact_link(link)
    _with_ext(store, "factLink", link, '{"x-note":"derived"}')

    elink = PortableEpisodeLink(src_episode_id=ep0, dst_episode_id=ep1, link_type="follows", weight=0.5)
    store.import_episode_link(elink)
    _with_ext(store, "episodeLink", elink, '{"x-origin":"manual"}')

    theme = PortablePreference(key="theme", value="dark")
    store.import_preference(theme)
    store.import_preference(PortablePreference(key="language", value="en"))
    _with_ext(store, "preference", theme, '{"x-updated":"2026-01-01"}')

    work = PortableCategory(name="work", description="Work life")
    store.import_category(work)
    _with_ext(store, "category", work, '{"x-color":"#ff0"}')
    return store


def main() -> None:
    out = HERE / "sample-1.2.mem"
    if out.exists():
        shutil.rmtree(out)
    m = BundleExporter().export(build_store(), out)
    print(f"wrote {out.name}: format {m.format}, counts {m.counts}, capabilities {m.capabilities}, "
          f"digest {m.bundle_digest[:16]}…")


if __name__ == "__main__":
    main()
