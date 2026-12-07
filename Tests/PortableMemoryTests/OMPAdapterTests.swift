import XCTest
@testable import PortableMemory

/// Open Memory Protocol (v0.6) adapter — `.mem` → OMP interchange, OMP → `.mem`, and the round
/// trips in both directions, measured byte for byte. Mirrors `tests/test_adapter_omp.py` in the
/// Python SDK (every test but the command-line one) so the two SDKs' mappings stay at parity.
final class OMPAdapterTests: XCTestCase {
    private let fixed = Date(timeIntervalSince1970: 1_700_000_000)   // 2023-11-14T22:13:20Z
    private let stamp = "2023-11-14T22:13:20Z"
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture: URL { root.appendingPathComponent("Conformance/fixtures/sample-1.2.mem") }
    private var ompFixture: URL { root.appendingPathComponent("Conformance/fixtures/omp/sample-1.2") }

    /// The example memory of the v0.6 editors' draft (SPEC.md "Example"), verbatim.
    private static let specExample = object(#"""
    {"identifier": "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31", "protocol_version": "0.6",
     "path": "team/preferences/status-update-day.md", "title": "Status updates move to Friday",
     "media_type": "text/markdown", "tags": ["preference", "team-process"], "scope": ["team:platform"],
     "created_at": "2026-09-15T09:30:00Z", "valid_from": "2026-09-15T00:00:00Z",
     "version": {"value": 2, "comparator": "integer"},
     "checksum": "sha256:9f2c1e0b6d4a8f3e2b1c7d5a9e0f4b3c8d2a6e1f7b9c3d5e8a0f2b4c6d1e3a5",
     "provenance": [
       {"id": "user:jordan", "kind": "human", "contribution": "instructed", "at": "2026-09-15T09:28:00Z"},
       {"id": "agent:notes-assistant", "kind": "agent", "contribution": "authored", "name": "example-model-1"},
       {"id": "user:sam", "kind": "human", "contribution": "approved", "at": "2026-09-15T09:30:00Z"},
       {"id": "agent:review-judge", "kind": "agent", "contribution": "verified", "name": "example-judge-1", "at": "2026-10-01T12:00:00Z"}
     ],
     "evidence": [
       {"ref": "transcripts/2026-09-15-standup#turn-14", "relation": "stated"},
       {"ref": "https://wiki.example.com/team/process", "relation": "observed", "dangling": true}
     ],
     "links": [{"target": "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31", "version": 1, "rel": "supersedes"}],
     "weight": 1.7,
     "body": "Status updates are due Fridays from Sep 15. They were due Tuesdays before that."}
    """#)
    private static let specID = "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31"
    /// Appendix B: the smallest conforming memory (minimal profile), as a JSON object.
    private static let minimal = object(#"""
    {"identifier": "MEMORY.md", "media_type": "text/markdown", "created_at": "2026-10-14T00:00:00Z",
     "body": "The user prefers concise answers."}
    """#)
    private static let foreignManifest = object(#"""
    {"protocol_version": "0.6", "origin": "store:6f1c2a9e", "exported_at": "2026-11-25T18:00:00Z",
     "profiles": ["minimal"], "selection": "snapshot", "intent": "copy"}
    """#)

    // MARK: - Helpers

    private static func object(_ json: String) -> [String: JSONValue] {
        (try? MemCodec.decoder.decode([String: JSONValue].self, from: Data(json.utf8))) ?? [:]
    }
    private func json(_ text: String) throws -> [String: JSONValue] {
        try MemCodec.decoder.decode([String: JSONValue].self, from: Data(text.utf8))
    }
    /// A fresh, empty working directory, removed at teardown.
    private func tmp(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omp-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }
    private func text(_ url: URL) throws -> String { String(decoding: try bytes(url), as: UTF8.self) }
    private func date(_ s: String) -> Date { MemDate.parse(s)! }
    private func memories(_ dir: URL) throws -> [[String: JSONValue]] {
        try text(dir.appendingPathComponent("memories.jsonl")).split(separator: "\n").map { try json(String($0)) }
    }
    private func byID(_ dir: URL) throws -> [String: [String: JSONValue]] {
        Dictionary(uniqueKeysWithValues: try memories(dir).map { ($0["identifier"]?.stringValue ?? "", $0) })
    }
    /// `tags[1]` — where the adapter puts `kind:<kind>`.
    private func kindTag(_ m: [String: JSONValue]) -> String? { m["tags"]?.arrayValue?.dropFirst().first?.stringValue }
    private func tags(_ m: [String: JSONValue]) -> [JSONValue] { m["tags"]?.arrayValue ?? [] }
    private func links(_ m: [String: JSONValue]) -> [JSONValue] { m["links"]?.arrayValue ?? [] }
    private func link(_ target: String, _ rel: String) -> JSONValue { .object(["target": .string(target), "rel": .string(rel)]) }
    /// `MINIMAL` with another identifier and extra fields, like the Python suite's `mem()`.
    private func mem(_ identifier: String, _ extra: String = "{}") throws -> [String: JSONValue] {
        var m = Self.minimal
        m["identifier"] = .string(identifier)
        for (k, v) in try json(extra) { m[k] = v }
        return m
    }
    /// A foreign OMP export directory `parent/foreign`: `memories.jsonl` and, unless nil, a manifest.
    private func ompDir(in parent: URL, _ memories: [[String: JSONValue]],
                        manifest: [String: JSONValue]? = foreignManifest) throws -> URL {
        let dir = parent.appendingPathComponent("foreign")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines = try memories.map { try OMPAdapter.canonicalLine($0) + "\n" }.joined()
        try Data(lines.utf8).write(to: dir.appendingPathComponent("memories.jsonl"))
        if let manifest {
            try Data(try OMPAdapter.canonicalLine(manifest).utf8).write(to: dir.appendingPathComponent("manifest.json"))
        }
        return dir
    }
    private func episodesByOMPIdentifier(_ store: InMemoryStore) async -> [String: PortableEpisode] {
        let episodes = await store.episodes
        return Dictionary(uniqueKeysWithValues: episodes.values.map { ($0.metadata["omp_identifier"] ?? $0.id, $0) })
    }

    // MARK: - .mem → OMP

    func testExportShapeManifestAndIntegrity() throws {
        let out = try tmp("shape").appendingPathComponent("omp")
        let rep = try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let manifest = try json(try text(out.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest["protocol_version"], .string("0.6"))
        XCTAssertEqual(manifest["intent"], .string("copy"))
        XCTAssertEqual(manifest["selection"], .string("snapshot"))
        XCTAssertEqual(manifest["origin"], .string("portable-memory:portable-memory-fixture/1.2"))
        XCTAssertEqual(rep.origin, "portable-memory:portable-memory-fixture/1.2")
        XCTAssertEqual(manifest["exported_at"], .string("2026-12-01T22:57:08Z"))           // the bundle's own createdAt
        XCTAssertEqual(manifest["media_types"], .array([.string("application/json")]))
        XCTAssertEqual(manifest["version_comparator"], .string("integer"))
        XCTAssertEqual(manifest["portablememory.format"], .string("1.2.0"))
        XCTAssertEqual(manifest["portablememory.body_schema_base"], .string(OMPAdapter.schemaBase))
        XCTAssertEqual(manifest["portablememory.counts"], .object([
            "category": .int(1), "context": .int(3), "edge": .int(1), "entity": .int(2), "episode": .int(11),
            "episodeLink": .int(1), "fact": .int(2), "factLink": .int(1), "preference": .int(2)]))
        let mems = try memories(out)
        XCTAssertEqual(mems.count, 24)
        XCTAssertEqual(rep.memories, 24)
        XCTAssertEqual(rep.tombstones, 0)
        XCTAssertEqual(Set(mems.compactMap { $0["identifier"]?.stringValue }).count, 24)
        for m in mems {
            for key in ["identifier", "media_type", "created_at", "body", "protocol_version", "path", "tags", "checksum"] {
                XCTAssertNotNil(m[key], key)
            }
            XCTAssertEqual(m["media_type"], .string("application/json"))
            XCTAssertTrue(m["body_schema"]?.stringValue?.hasPrefix(OMPAdapter.schemaBase) == true)
            XCTAssertEqual(m["checksum"]?.stringValue, OMPAdapter.ompChecksum(m))
            let body = try XCTUnwrap(m["body"]?.stringValue)
            XCTAssertFalse(try json(body).isEmpty)
            let path = try XCTUnwrap(m["path"]?.stringValue)
            XCTAssertFalse(path.hasPrefix("/")); XCTAssertFalse(path.contains(".."))
        }
        let sums = try bytes(out.appendingPathComponent("CHECKSUMS"))
        XCTAssertEqual(sums, Data((Hashing.sha256Hex(try bytes(out.appendingPathComponent("memories.jsonl"))) + "  memories.jsonl\n").utf8))
        XCTAssertEqual(manifest["portablememory.checksums_digest"], .string(Hashing.sha256Hex(sums)))
        XCTAssertEqual(rep.checksumsDigest, Hashing.sha256Hex(sums))
    }

    func testBodiesAreTheBundleLinesAndIdentityIsKindColonKey() throws {
        let out = try tmp("bodies").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let byID = try byID(out)
        let entityLines = try text(fixture.appendingPathComponent("items/entity.jsonl")).split(separator: "\n").map(String.init)
        let alice = try XCTUnwrap(byID["entity:ent_alice"])
        let aliceBody = try XCTUnwrap(alice["body"]?.stringValue)
        XCTAssertTrue(entityLines.contains(aliceBody))
        XCTAssertTrue(aliceBody.contains("\"x-crm\""))                      // foreign fields ride inside the body
        XCTAssertEqual(alice["path"], .string("items/entity/ent_alice.json"))
        XCTAssertEqual(alice["title"], .string("Alice"))
        XCTAssertEqual(alice["body_schema"], .string(OMPAdapter.schemaBase + "entity.schema.json"))
        XCTAssertEqual(alice["tags"], .array(["portable-memory", "kind:entity", "type:person", "sensitivity:low", "claim:asserted"].map(JSONValue.string)))
        XCTAssertEqual(alice["created_at"], .string(stamp))
        XCTAssertEqual(alice["provenance"], .array([.object([
            "id": .string("user:alice@example.com"), "kind": .string("human"), "contribution": .string("authored"), "at": .string(stamp)])]))
        // Id-less kinds are keyed like the RFC-0002 sidecar: the SHA-256 of the canonical native line.
        let theme = try XCTUnwrap(byID.values.first { kindTag($0) == "kind:preference" && $0["title"] == .string("theme") })
        XCTAssertEqual(theme["identifier"], .string("preference:" + Hashing.sha256Hex(#"{"key":"theme","value":"dark"}"#)))
        XCTAssertTrue(theme["body"]?.stringValue?.contains("\"x-updated\"") == true)
        // Episodes: the transfer adapter's provenance pair becomes an `imported` contributor.
        let ep = try XCTUnwrap(try memories(out).first { kindTag($0) == "kind:episode" })
        let created = try XCTUnwrap(ep["created_at"])
        XCTAssertEqual(ep["provenance"], .array([.object([
            "id": .string("agent:chatgpt"), "kind": .string("agent"), "contribution": .string("imported"), "at": created])]))
        XCTAssertTrue(tags(ep).contains(.string("source:note")))
        XCTAssertTrue(tags(ep).contains(.string("claim:imported")))
        XCTAssertNotNil(ep["valid_from"])
    }

    func testProvenanceEvidenceAndLinksFollowTheRecord() throws {
        let out = try tmp("links").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let byID = try byID(out)
        let edge = try XCTUnwrap(byID["edge:edge_alice_macpaw"])
        XCTAssertEqual(edge["provenance"], .array([.object([
            "id": .string("model:example-llm@2026-01"), "kind": .string("agent"), "contribution": .string("authored"),
            "name": .string("example-llm@2026-01"), "at": .string(stamp)])]))
        let edgeBody = try json(try XCTUnwrap(edge["body"]?.stringValue))
        let evidenceID = try XCTUnwrap(edgeBody["evidenceEpisodeIDs"]?.arrayValue?.first?.stringValue)
        XCTAssertEqual(edge["evidence"], .array([.object(["ref": .string("episode:" + evidenceID), "relation": .string("inferred")])]))
        XCTAssertTrue(links(edge).contains(link("entity:ent_alice", "relates_to")))
        XCTAssertTrue(links(edge).contains(link("entity:ent_macpaw", "relates_to")))
        XCTAssertEqual(edge["valid_from"], .string(stamp))
        XCTAssertNil(edge["valid_until"])
        XCTAssertTrue(tags(edge).contains(.string("edge:works_at")))

        let fact2 = try XCTUnwrap(byID["fact:fact_2"])
        XCTAssertEqual(fact2["provenance"]?.arrayValue?.first?.objectValue?["kind"], .string("system"))
        XCTAssertTrue(tags(fact2).contains(.string("claim:merged")))
        XCTAssertEqual(links(fact2).filter { $0.objectValue?["rel"] == .string("derived_from") },
                       [link("fact:fact_0a", "derived_from"), link("fact:fact_0b", "derived_from")])
        XCTAssertTrue(links(fact2).contains(link("fact:fact_1", "portablememory.refines")))   // the factLink, as an edge
        let factBody = try json(try XCTUnwrap(fact2["body"]?.stringValue))
        let episodeID = try XCTUnwrap(factBody["episodeID"]?.stringValue)
        XCTAssertEqual(fact2["evidence"], .array([.object(["ref": .string("episode:" + episodeID), "relation": .string("derived")])]))
        XCTAssertEqual(fact2["title"], .string("Alice prefers short answers."))

        let inContext = try XCTUnwrap(byID.values.first { kindTag($0) == "kind:episode" && tags($0).contains(.string("context:ctx_comms")) })
        XCTAssertTrue(links(inContext).contains(link("context:ctx_comms", "portablememory.in_context")))
        XCTAssertEqual(byID["context:ctx_comms"]?["links"], .array([link("context:ctx_root", "portablememory.child_of")]))
        XCTAssertNil(byID["context:ctx_root"]?["links"])
        let episodeLink = try XCTUnwrap(byID.values.first { kindTag($0) == "kind:episodeLink" })
        XCTAssertTrue(tags(episodeLink).contains(.string("link:follows")))
        let linkBody = try json(try XCTUnwrap(episodeLink["body"]?.stringValue))
        let dst = try XCTUnwrap(linkBody["dstEpisodeID"]?.stringValue)
        XCTAssertTrue(episodeLink["title"]?.stringValue?.hasSuffix("follows " + dst) == true)
    }

    func testSupersedesAndTombstonesBothWays() async throws {
        let base = try tmp("supersedes")
        let store = InMemoryStore()
        let old = PortableEdge(id: "e_old", srcEntityID: "a", dstEntityID: "b", edgeType: "knows", tValidFrom: fixed,
                               tValidTo: fixed, ingestionTime: fixed, confidence: 0.5, evidenceEpisodeIDs: [], supersededBy: "e_new")
        let new = PortableEdge(id: "e_new", srcEntityID: "a", dstEntityID: "b", edgeType: "knows", tValidFrom: fixed,
                               tValidTo: nil, ingestionTime: fixed, confidence: 0.9, evidenceEpisodeIDs: ["ep1"], supersededBy: nil)
        await store.seedEdge(old)
        await store.seedEdge(new)
        await store.seedTombstone(Tombstone(id: "ts1", op: .redact, targetKind: "episode", targetID: "ep_gone",
                                            deletedAt: fixed, reason: "user_request", actor: "user:alice", derived: DerivedRefs()))
        await store.seedTombstone(Tombstone(id: "ts2", op: .delete, targetKind: "entity", targetID: "ent_gone",
                                            deletedAt: fixed, reason: "older than policy", actor: "retention-job", derived: DerivedRefs()))
        let s = base.appendingPathComponent("s.mem")
        _ = try await BundleExporter().export(store, to: s)
        let out = base.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: s, outDir: out)
        let mems = try memories(out)
        XCTAssertEqual(mems.count, 4)
        // Tombstones come first (in the bundle's own order) and carry nothing that restates the
        // forgotten content.
        XCTAssertTrue(mems[0..<2].allSatisfy { $0["tombstone"] == .bool(true) })
        XCTAssertNil(mems[2]["tombstone"])
        let t1 = try XCTUnwrap(mems.first { $0["identifier"] == .string("episode:ep_gone") })
        let t2 = try XCTUnwrap(mems.first { $0["identifier"] == .string("entity:ent_gone") })
        XCTAssertEqual(t1["tombstone"], .bool(true))
        XCTAssertEqual(t1["body"], .string(""))
        XCTAssertEqual(t1["media_type"], .string("text/plain"))
        XCTAssertEqual(t1["forgotten_at"], .string(stamp))
        XCTAssertEqual(t1["reason"], .string("user_request"))
        XCTAssertEqual(t1["portablememory.op"], .string("redact"))
        XCTAssertEqual(t1["provenance"], .array([.object([
            "id": .string("user:alice"), "kind": .string("human"), "contribution": .string("forgot"), "at": .string(stamp)])]))
        for key in ["title", "tags", "evidence", "links", "body_schema"] { XCTAssertNil(t1[key], key) }
        XCTAssertEqual(t1["checksum"]?.stringValue, OMPAdapter.ompChecksum(t1))
        XCTAssertNil(t2["reason"])
        XCTAssertEqual(t2["portablememory.reason"], .string("older than policy"))
        XCTAssertEqual(t2["provenance"]?.arrayValue?.first?.objectValue?["kind"], .string("system"))
        let byID = try byID(out)
        let eNew = try XCTUnwrap(byID["edge:e_new"]), eOld = try XCTUnwrap(byID["edge:e_old"])
        XCTAssertTrue(links(eNew).contains(link("edge:e_old", "supersedes")))
        XCTAssertNotNil(eOld["links"])
        XCTAssertFalse(links(eOld).contains { $0.objectValue?["rel"] == .string("supersedes") })
        XCTAssertEqual(eOld["valid_until"], .string(stamp))
        // Back: tombstones are applied first and keep their identity, op and reason.
        let back = base.appendingPathComponent("back.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: out, outBundle: back)
        XCTAssertEqual(rep.tombstones, 2)
        XCTAssertEqual(rep.native, ["edge": 2])
        XCTAssertEqual(rep.foreign, 0)
        XCTAssertEqual(try bytes(back.appendingPathComponent("audit/tombstones.jsonl")),
                       try bytes(s.appendingPathComponent("audit/tombstones.jsonl")))
        XCTAssertEqual(try bytes(back.appendingPathComponent("items/edge.jsonl")),
                       try bytes(s.appendingPathComponent("items/edge.jsonl")))
    }

    func testRoundTripMemToOMPToMemIsByteIdentical() async throws {
        let base = try tmp("roundtrip")
        let out = base.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let back = base.appendingPathComponent("back.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: out, outBundle: back)
        XCTAssertEqual(rep.foreign, 0)
        XCTAssertEqual(rep.passthrough, 0)
        XCTAssertEqual(rep.native.values.reduce(0, +), 24)
        XCTAssertEqual(rep.warnings, [])
        XCTAssertTrue(BundleValidator().validate(bundle: back).ok)
        let items = try FileManager.default.contentsOfDirectory(atPath: fixture.appendingPathComponent("items").path).sorted()
        XCTAssertEqual(items.count, 9)
        for name in items {
            XCTAssertEqual(try bytes(back.appendingPathComponent("items/\(name)")),
                           try bytes(fixture.appendingPathComponent("items/\(name)")), name)
        }
        XCTAssertEqual(try bytes(back.appendingPathComponent("CHECKSUMS")), try bytes(fixture.appendingPathComponent("CHECKSUMS")))
    }

    /// The OMP export of `sample-1.2.mem` is itself a fixture (written by the Python SDK), so
    /// this SDK asserts the same bytes.
    func testExportMatchesTheConformanceFixture() throws {
        let out = try tmp("fixture").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        for name in ["manifest.json", "memories.jsonl", "CHECKSUMS"] {
            XCTAssertEqual(try bytes(out.appendingPathComponent(name)), try bytes(ompFixture.appendingPathComponent(name)), name)
        }
    }

    func testPassthroughKindsTravelAsOpaqueJSON() async throws {
        let base = try tmp("passthrough")
        let store = InMemoryStore()
        await store.seedPassthrough("vendorNote", [#"{"id":"n1","text":"hello"}"#, #"{"text":"no id"}"#])
        let p = base.appendingPathComponent("p.mem")
        _ = try await BundleExporter().export(store, to: p)
        let out = base.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: p, outDir: out)
        let mems = try memories(out)
        XCTAssertEqual(mems.first?["identifier"], .string("vendorNote:n1"))
        XCTAssertTrue(mems.allSatisfy { tags($0).contains(.string("passthrough")) && $0["body_schema"] == nil })
        let back = base.appendingPathComponent("back.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: out, outBundle: back)
        XCTAssertEqual(rep.passthrough, 2)
        XCTAssertEqual(try bytes(back.appendingPathComponent("items/vendorNote.jsonl")),
                       try bytes(p.appendingPathComponent("items/vendorNote.jsonl")))
    }

    // MARK: - OMP → .mem

    func testForeignMemoriesBecomeEpisodesAndGoBackOutUnchanged() async throws {
        let base = try tmp("foreign")
        let src = try ompDir(in: base, [Self.specExample, Self.minimal])
        let f = base.appendingPathComponent("f.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: src, outBundle: f)
        XCTAssertEqual(rep.foreign, 2)
        XCTAssertEqual(rep.native, [:])
        XCTAssertEqual(rep.tombstones, 0)
        XCTAssertEqual(rep.origin, "store:6f1c2a9e")
        XCTAssertTrue(BundleValidator().validate(bundle: f).ok)

        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: f, reembed: false)
        let eps = await episodesByOMPIdentifier(store)
        let ex = try XCTUnwrap(eps[Self.specID])
        XCTAssertEqual(ex.details, Self.specExample["body"]?.stringValue)
        XCTAssertEqual(ex.summary, "Status updates move to Friday")
        XCTAssertEqual(ex.eventTime, date("2026-09-15T00:00:00Z"))       // valid_from
        XCTAssertEqual(ex.ingestionTime, date("2026-09-15T09:30:00Z"))   // created_at
        XCTAssertEqual(ex.claimClass, "asserted")                        // evidence "stated" + a human
        XCTAssertEqual(ex.assertedBy, "user:jordan")
        XCTAssertEqual(ex.categories, ["preference", "team-process"])
        XCTAssertEqual(ex.sourceID, Self.specID)
        XCTAssertEqual(ex.metadata["omp_origin"], "store:6f1c2a9e")
        XCTAssertEqual(ex.metadata["omp_path"], "team/preferences/status-update-day.md")
        XCTAssertEqual(ex.metadata["omp_version"], #"{"comparator":"integer","value":2}"#)
        XCTAssertTrue(ex.id.hasPrefix("omp_"))
        let mini = try XCTUnwrap(eps["MEMORY.md"])
        XCTAssertNil(mini.claimClass)                                    // unknown authorship stays unknown
        XCTAssertNil(mini.assertedBy)
        XCTAssertEqual(mini.eventTime, date("2026-10-14T00:00:00Z"))
        XCTAssertEqual(mini.ingestionTime, mini.eventTime)
        let episodeExt = await store.episodeExt
        let keptJSON = try XCTUnwrap(episodeExt[ex.id])
        let kept = try XCTUnwrap(try json(keptJSON)["omp"]?.objectValue)
        XCTAssertEqual(kept["provenance"], Self.specExample["provenance"])
        XCTAssertEqual(kept["links"], Self.specExample["links"])
        XCTAssertNil(kept["body"])
        XCTAssertEqual(kept["origin"], .string("store:6f1c2a9e"))

        // Out again under another origin: the same memory, same identifier, origin carried per memory (I-8).
        let again = base.appendingPathComponent("again")
        try OMPAdapter.toOMP(bundle: f, outDir: again, origin: "store:elsewhere")
        var restored = try XCTUnwrap(try byID(again)[Self.specID])
        XCTAssertEqual(restored.removeValue(forKey: "origin"), .string("store:6f1c2a9e"))
        XCTAssertEqual(restored, Self.specExample)
        // Under the original origin the per-memory origin is redundant and dropped.
        let same = base.appendingPathComponent("same")
        try OMPAdapter.toOMP(bundle: f, outDir: same, origin: "store:6f1c2a9e")
        let sameByID = try byID(same)
        XCTAssertNil(sameByID[Self.specID]?["origin"])
        XCTAssertEqual(sameByID["MEMORY.md"], Self.minimal)
    }

    func testClaimClassMappingFromOMPProvenance() async throws {
        let base = try tmp("claims")
        let memories: [[String: JSONValue]] = [
            Self.minimal,
            try mem("agent-authored", #"{"provenance": [{"id": "agent:notes", "kind": "agent", "contribution": "authored"}]}"#),
            try mem("imported", #"{"provenance": [{"id": "sync-bot", "kind": "system", "contribution": "imported"}]}"#),
            try mem("inferred", #"{"evidence": [{"ref": "MEMORY.md", "relation": "inferred"}], "provenance": [{"id": "llm-7", "kind": "agent"}]}"#),
            try mem("derived", #"""
                {"links": [{"target": "MEMORY.md", "rel": "derived_from"}, {"target": "agent-authored", "rel": "derived_from"}],
                 "provenance": [{"id": "consolidator", "kind": "system", "contribution": "edited"}]}
                """#),
            try mem("observed", #"{"evidence": [{"ref": "https://example.com", "relation": "observed"}], "provenance": [{"id": "jordan", "kind": "human"}]}"#),
        ]
        let c = base.appendingPathComponent("c.mem")
        _ = try await OMPAdapter.fromOMP(ompDir: try ompDir(in: base, memories), outBundle: c)
        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: c, reembed: false)
        let eps = await episodesByOMPIdentifier(store)
        XCTAssertEqual(eps["agent-authored"]?.claimClass, "imported"); XCTAssertEqual(eps["agent-authored"]?.assertedBy, "agent:notes")
        XCTAssertEqual(eps["imported"]?.claimClass, "imported"); XCTAssertEqual(eps["imported"]?.assertedBy, "system:sync-bot")
        XCTAssertEqual(eps["inferred"]?.claimClass, "inferred"); XCTAssertEqual(eps["inferred"]?.assertedBy, "agent:llm-7")
        XCTAssertEqual(eps["derived"]?.claimClass, "merged"); XCTAssertEqual(eps["derived"]?.assertedBy, "system:consolidator")
        let minimalID = try XCTUnwrap(eps["MEMORY.md"]?.id), authoredID = try XCTUnwrap(eps["agent-authored"]?.id)
        XCTAssertEqual(eps["derived"]?.mergedFrom, [minimalID, authoredID])
        XCTAssertEqual(eps["observed"]?.claimClass, "observed"); XCTAssertEqual(eps["observed"]?.assertedBy, "user:jordan")
    }

    func testSameForeignMemoryImportedTwiceMerges() async throws {
        let base = try tmp("twice")
        let src = try ompDir(in: base, [Self.minimal])
        let a = base.appendingPathComponent("a.mem"), b = base.appendingPathComponent("b.mem")
        _ = try await OMPAdapter.fromOMP(ompDir: src, outBundle: a)
        _ = try await OMPAdapter.fromOMP(ompDir: src, outBundle: b)
        XCTAssertEqual(try bytes(a.appendingPathComponent("items/episode.jsonl")), try bytes(b.appendingPathComponent("items/episode.jsonl")))
        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: a, reembed: false)
        _ = try await BundleImporter().importBundle(store, from: b, reembed: false)
        let count = await store.episodeCount()
        XCTAssertEqual(count, 1)
    }

    func testForeignTombstoneBlocksItsMemory() async throws {
        let base = try tmp("tombstone")
        let tomb = try json(#"""
            {"identifier": "MEMORY.md", "media_type": "text/plain", "created_at": "2026-10-14T00:00:00Z",
             "tombstone": true, "forgotten_at": "2026-11-01T00:00:00Z", "reason": "user_request",
             "provenance": [{"id": "user:sam", "kind": "human", "contribution": "forgot"}], "body": ""}
            """#)
        let t = base.appendingPathComponent("t.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: try ompDir(in: base, [Self.minimal, tomb]), outBundle: t)
        XCTAssertEqual(rep.tombstones, 1)
        XCTAssertEqual(rep.foreign, 0)
        let firstLine = try XCTUnwrap(try text(t.appendingPathComponent("audit/tombstones.jsonl")).split(separator: "\n").first)
        let ts = try json(String(firstLine))
        XCTAssertEqual(ts["targetKind"], .string("episode"))
        XCTAssertTrue(ts["targetID"]?.stringValue?.hasPrefix("omp_") == true)
        XCTAssertEqual(ts["actor"], .string("user:sam"))
        XCTAssertEqual(ts["reason"], .string("user_request"))
        XCTAssertEqual(ts["deletedAt"], .string("2026-11-01T00:00:00Z"))
        XCTAssertEqual(ts["op"], .string("delete"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.appendingPathComponent("items/episode.jsonl").path))
    }

    /// `body_schema` and the `kind:` tag are untrusted input that would name a stream file
    /// (`items/<kind>.jsonl`) on export: only a plain identifier passes, the rest is foreign.
    func testUnsafeKindNamesFromAnExportNeverBecomeFilePaths() async throws {
        let base = try tmp("unsafe")
        var asJSON = Self.minimal
        asJSON["media_type"] = .string("application/json"); asJSON["body"] = .string(#"{"x":1}"#)
        func variant(_ identifier: String, _ extra: [String: JSONValue]) -> [String: JSONValue] {
            var m = asJSON; m["identifier"] = .string(identifier)
            for (k, v) in extra { m[k] = v }
            return m
        }
        let memories = [
            variant("t1", ["tags": .array([.string("portable-memory"), .string("kind:../../evil")])]),
            variant("t2", ["body_schema": .string(OMPAdapter.schemaBase + "../../evil.schema.json")]),
            variant("t3", ["tags": .array([.string("portable-memory"), .string("kind:/etc/passwd")])]),
            variant("t4", ["tags": .array([.string("portable-memory"), .string("kind:ok_kind-1")])]),
        ]
        let e = base.appendingPathComponent("e.mem")
        let rep = try await OMPAdapter.fromOMP(ompDir: try ompDir(in: base, memories), outBundle: e)
        XCTAssertEqual(rep.foreign, 3)
        XCTAssertEqual(rep.passthrough, 1)
        XCTAssertEqual(rep.warnings, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("evil.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.appendingPathComponent("evil.jsonl").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: e.appendingPathComponent("items").path).sorted(),
                       ["episode.jsonl", "ok_kind-1.jsonl"])
        XCTAssertTrue(BundleValidator().validate(bundle: e).ok)
    }

    /// The hand-rolled port of the Python pattern `^[A-Za-z][A-Za-z0-9_-]{0,63}$`.
    func testKindNameRuleMatchesThePythonPattern() {
        for ok in ["a", "A", "ok_kind-1", "vendorNote", "Z9", String(repeating: "a", count: 64)] {
            XCTAssertTrue(OMPAdapter.isPlainKindName(ok), ok)
        }
        for bad in ["", "1a", "_a", "-a", "a b", "a.b", "a/b", "a:b", "é", "aé", "../evil", String(repeating: "a", count: 65)] {
            XCTAssertFalse(OMPAdapter.isPlainKindName(bad), bad)
        }
    }

    func testMemoriesJSONArrayAndDeclaredFileNames() async throws {
        let base = try tmp("array")
        let d = base.appendingPathComponent("arr")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(try OMPAdapter.canonicalLine(["memories": .array([.object(Self.minimal)])]).utf8).write(to: d.appendingPathComponent("export.json"))
        var manifest = Self.foreignManifest
        manifest["portablememory.memories"] = .string("export.json")
        try Data(try OMPAdapter.canonicalLine(manifest).utf8).write(to: d.appendingPathComponent("manifest.json"))
        let declared = try await OMPAdapter.fromOMP(ompDir: d, outBundle: base.appendingPathComponent("x.mem"))
        XCTAssertEqual(declared.foreign, 1)
        try FileManager.default.removeItem(at: d.appendingPathComponent("manifest.json"))
        let conventional = try await OMPAdapter.fromOMP(ompDir: d, outBundle: base.appendingPathComponent("y.mem"))
        XCTAssertEqual(conventional.foreign, 1)   // found by its conventional name
    }

    func testCorruptOrInvalidInputIsRefused() async throws {
        let base = try tmp("corrupt")
        let out = base.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let path = out.appendingPathComponent("memories.jsonl")
        try Data(try text(path).replacingOccurrences(of: "Alice", with: "Mallory").utf8).write(to: path)
        do {
            _ = try await OMPAdapter.fromOMP(ompDir: out, outBundle: base.appendingPathComponent("x.mem"))
            XCTFail("a corrupt OMP export must be refused")
        } catch {
            XCTAssertTrue("\(error)".contains("checksum mismatch"), "\(error)")
        }
        let empty = base.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try OMPAdapter.toOMP(bundle: empty, outDir: base.appendingPathComponent("y"))) {
            XCTAssertTrue("\($0)".contains("fails validation"), "\($0)")
        }
        do {
            _ = try await OMPAdapter.fromOMP(ompDir: empty, outBundle: base.appendingPathComponent("z.mem"))
            XCTFail("a directory without a memories file must be refused")
        } catch {
            XCTAssertTrue("\(error)".contains("no memories file"), "\(error)")
        }
    }

    func testChecksumFollowsTheU1FieldList() throws {
        let m = try json(#"{"identifier": "a", "created_at": "2026-01-01T00:00:00Z", "media_type": "text/plain", "body": "hi"}"#)
        XCTAssertEqual(OMPAdapter.ompChecksum(m), "sha256:" + Hashing.sha256Hex("a\n2026-01-01T00:00:00Z\ntext/plain\nhi"))
        var m2 = m
        m2["version"] = .int(2); m2["updated_at"] = .string("2026-01-02T00:00:00Z")
        XCTAssertEqual(OMPAdapter.ompChecksum(m2), "sha256:" + Hashing.sha256Hex("a\n2\n2026-01-01T00:00:00Z\n2026-01-02T00:00:00Z\ntext/plain\nhi"))
    }
}
