import XCTest
@testable import PortableMemory

/// Open Memory Protocol (editors' draft v0.6.1) adapter: `.mem` to an OMP export, OMP to `.mem`,
/// and the round trips in both directions, measured byte for byte. The v0.6 layout the adapter
/// wrote before is still read. Mirrors `tests/test_adapter_omp.py` in the Python SDK (every test
/// but the command-line one) so the two SDKs' mappings stay at parity.
final class OMPAdapterTests: XCTestCase {
    private let fixed = Date(timeIntervalSince1970: 1_700_000_000)   // 2023-11-14T22:13:20Z
    private let stamp = "2023-11-14T22:13:20Z"
    private let fixtureOrigin = "store:473614d5-701a-50bb-9c0d-91b59f5b026a"   // derived from the fixture's generator
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture: URL { root.appendingPathComponent("Conformance/fixtures/sample-1.2.mem") }
    private var ompFixture: URL { root.appendingPathComponent("Conformance/fixtures/omp/sample-1.2") }

    /// The example memory of the v0.6.1 editors' draft (SPEC.md 1.3), verbatim.
    private static let specExample = object(#"""
    {"identifier": "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31", "rev": "b7e1c0a4", "ancestors": ["a41c9d02"],
     "protocol_version": "0.6", "path": "team/preferences/status-update-day.md",
     "title": "Status updates move to Friday", "media_type": "text/markdown",
     "tags": ["preference", "team-process"], "scope": ["team:platform"],
     "created_at": "2026-09-15T09:30:00Z", "valid_from": "2026-09-15T00:00:00Z", "version": 2,
     "checksum": "sha256:9f2c1e0b6d4a8f3e2b1c7d5a9e0f4b3c8d2a6e1f7b9c3d5e8a0f2b4c6d1e3a5",
     "provenance": [
       {"id": "user:jordan", "kind": "human", "contribution": "instructed", "at": "2026-09-15T09:28:00Z"},
       {"id": "agent:notes-assistant", "kind": "agent", "contribution": "authored", "name": "example-model-1"},
       {"id": "user:sam", "kind": "human", "contribution": "approved", "at": "2026-09-15T09:30:00Z"},
       {"id": "agent:review-judge", "kind": "agent", "contribution": "verified", "name": "example-judge-1", "at": "2026-10-01T12:00:00Z"}
     ],
     "links": [
       {"rel": "supersedes", "type": "memory", "target": "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31", "rev": "a41c9d02"},
       {"rel": "supported_by", "type": "transcript", "target": "transcripts/2026-09-15-standup#turn-14"},
       {"rel": "supported_by", "type": "url", "target": "https://wiki.example.com/team/process", "dangling": true},
       {"rel": "contradicts", "type": "memory", "target": "4f1a0d22-8c3b-4e91-a210-7d6e5c4b3a29"}
     ],
     "weight": 1.7,
     "body": "Status updates are due Fridays from Sep 15. They were due Tuesdays before that."}
    """#)
    private static let specID = "9b2e7c14-3f6a-4d1e-8a5b-2c7f9e0d4b31"
    /// The smallest memory a v0.6.1 receiver must take: the required fields only.
    private static let minimal = object(#"""
    {"identifier": "0c6a1f3e-2b4d-4c5e-8f70-1a2b3c4d5e6f", "rev": "1", "media_type": "text/markdown",
     "created_at": "2026-10-14T00:00:00Z", "body": "The user prefers concise answers."}
    """#)
    private static let minimalID = "0c6a1f3e-2b4d-4c5e-8f70-1a2b3c4d5e6f"
    private static let foreignOrigin = "store:6f1c2a9e-4b7d-4e2a-9c1f-3d8e5a7b0c42"
    private static let foreignManifest: [String: JSONValue] = [
        "protocol_version": .string("0.6.1"), "origin": .string(foreignOrigin),
        "exported_at": .string("2026-11-25T18:00:00Z"), "intent": .string("copy"),
    ]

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
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func records(_ dir: URL, _ name: String = "memories.jsonl") throws -> [[String: JSONValue]] {
        let url = dir.appendingPathComponent(name)
        guard exists(url) else { return [] }
        return try text(url).split(separator: "\n").map { try json(String($0)) }
    }
    /// Memories by Portable Memory name (`portablememory.id`), else by identifier.
    private func byName(_ dir: URL) throws -> [String: [String: JSONValue]] {
        Dictionary(uniqueKeysWithValues: try records(dir).map {
            (($0["portablememory.id"] ?? $0["identifier"])?.stringValue ?? "", $0)
        })
    }
    private func target(_ name: String) -> String { OMPAdapter.ompIdentifier(name) }
    /// `tags[1]`, where the adapter puts `kind:<kind>`.
    private func kindTag(_ m: [String: JSONValue]) -> String? { m["tags"]?.arrayValue?.dropFirst().first?.stringValue }
    private func tags(_ m: [String: JSONValue]) -> [JSONValue] { m["tags"]?.arrayValue ?? [] }
    private func links(_ m: [String: JSONValue]) -> [JSONValue] { m["links"]?.arrayValue ?? [] }
    private func link(_ name: String, _ rel: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var l: [String: JSONValue] = ["target": .string(target(name)), "rel": .string(rel), "type": .string("memory")]
        for (k, v) in extra { l[k] = v }
        return .object(l)
    }
    private func line(_ object: [String: JSONValue]) throws -> String { try OMPAdapter.canonicalLine(object) }
    /// A v0.6.1 inline export: one JSON object, tombstones first.
    private func inline(in parent: URL, _ memories: [[String: JSONValue]], tombstones: [[String: JSONValue]] = [],
                        name: String = "export.json") throws -> URL {
        var object = Self.foreignManifest
        object["tombstones"] = .array(tombstones.map(JSONValue.object))
        object["memories"] = .array(memories.map(JSONValue.object))
        let url = parent.appendingPathComponent(name)
        try Data(try line(object).utf8).write(to: url)
        return url
    }
    /// A v0.6.1 bundle from another system: one record file per kind, listed in `files`.
    private func bundle(in parent: URL, _ files: [(kind: String, records: [[String: JSONValue]])],
                        overrides: [String: [String: JSONValue]] = [:]) throws -> URL {
        let dir = parent.appendingPathComponent("bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var entries: [JSONValue] = []
        for (kind, records) in files {
            let data = Data(try records.map { try line($0) + "\n" }.joined().utf8)
            try data.write(to: dir.appendingPathComponent("\(kind).jsonl"))
            var entry: [String: JSONValue] = ["path": .string("\(kind).jsonl"), "kind": .string(kind),
                                              "count": .int(records.count), "checksum": .string("sha256:" + Hashing.sha256Hex(data))]
            for (k, v) in overrides[kind] ?? [:] { entry[k] = v }
            entries.append(.object(entry))
        }
        var manifest = Self.foreignManifest
        manifest["files"] = .array(entries)
        try Data(try line(manifest).utf8).write(to: dir.appendingPathComponent("manifest.json"))
        return dir
    }
    private func episodesByOMPIdentifier(_ bundle: URL) async throws -> [String: PortableEpisode] {
        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: bundle, reembed: false)
        let episodes = await store.episodes
        return Dictionary(uniqueKeysWithValues: episodes.values.map { ($0.metadata["omp_identifier"] ?? $0.id, $0) })
    }
    private func expectImportError(_ omp: URL, _ fragment: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await OMPAdapter.fromOMP(omp, outBundle: omp.deletingLastPathComponent().appendingPathComponent("x-\(UUID().uuidString).mem"))
            XCTFail("expected an error containing \(fragment)", file: file, line: line)
        } catch {
            XCTAssertTrue("\(error)".contains(fragment), "\(error)", file: file, line: line)
        }
    }

    // MARK: - .mem → OMP

    func testExportShapeManifestAndIntegrity() throws {
        let base = try tmp("shape")
        let out = base.appendingPathComponent("omp")
        let rep = try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let manifest = try json(try text(out.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest["protocol_version"], .string("0.6.1"))
        XCTAssertEqual(manifest["intent"], .string("copy"))
        XCTAssertEqual(manifest["selection"], .string("snapshot"))
        XCTAssertEqual(manifest["origin"], .string(fixtureOrigin))
        XCTAssertEqual(rep.origin, fixtureOrigin)
        XCTAssertTrue(rep.warnings.first?.contains("derived") == true)
        XCTAssertEqual(manifest["origin_name"], .string("portable-memory-fixture/1.2"))
        XCTAssertEqual(manifest["exported_at"], .string("2026-12-01T22:57:08Z"))   // the bundle's own createdAt
        XCTAssertEqual(manifest["media_types"], .array([.string("application/json")]))
        XCTAssertNil(manifest["version_comparator"])
        XCTAssertEqual(manifest["portablememory.format"], .string("1.2.0"))
        XCTAssertEqual(manifest["portablememory.body_schema_base"], .string(OMPAdapter.schemaBase))
        XCTAssertEqual(manifest["portablememory.counts"], .object([
            "category": .int(1), "context": .int(3), "edge": .int(1), "entity": .int(2), "episode": .int(11),
            "episodeLink": .int(1), "fact": .int(2), "factLink": .int(1), "preference": .int(2),
        ]))
        let data = try bytes(out.appendingPathComponent("memories.jsonl"))
        XCTAssertEqual(manifest["files"], .array([.object([
            "path": .string("memories.jsonl"), "kind": .string("memories"), "count": .int(24),
            "checksum": .string("sha256:" + Hashing.sha256Hex(data)),
        ])]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted(), ["manifest.json", "memories.jsonl"])
        let mems = try records(out)
        XCTAssertEqual(mems.count, 24)
        XCTAssertEqual(rep.memories, 24)
        XCTAssertEqual(rep.tombstones, 0)
        XCTAssertEqual(Set(mems.compactMap { $0["identifier"]?.stringValue }).count, 24)
        for m in mems {
            for key in ["identifier", "rev", "media_type", "created_at", "body", "protocol_version", "path", "tags", "checksum"] {
                XCTAssertNotNil(m[key], key)
            }
            let identifier = try XCTUnwrap(m["identifier"]?.stringValue)
            XCTAssertEqual(UUID(uuidString: identifier)?.uuidString.lowercased(), identifier)
            XCTAssertEqual(identifier, target(try XCTUnwrap(m["portablememory.id"]?.stringValue)))
            XCTAssertEqual(m["media_type"], .string("application/json"))
            XCTAssertTrue(m["body_schema"]?.stringValue?.hasPrefix(OMPAdapter.schemaBase) == true)
            let checksum = OMPAdapter.ompChecksum(m)
            XCTAssertEqual(m["checksum"], .string(checksum))
            XCTAssertEqual(m["rev"], .string(String(checksum.dropFirst("sha256:".count).prefix(16))))
            XCTAssertNil(m["evidence"])
            XCTAssertNotNil(try json(try XCTUnwrap(m["body"]?.stringValue)))
            let path = try XCTUnwrap(m["path"]?.stringValue)
            XCTAssertFalse(path.hasPrefix("/") || path.contains(".."))
        }
        // An explicit origin is used as given, with no warning.
        XCTAssertEqual(try OMPAdapter.toOMP(bundle: fixture, outDir: base.appendingPathComponent("o2"), origin: "store:x").warnings, [])
    }

    func testBodiesAreTheBundleLinesAndIdentityIsAUUIDOfTheName() throws {
        let out = try tmp("bodies").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let byName = try byName(out)
        let entityLines = try text(fixture.appendingPathComponent("items/entity.jsonl")).split(separator: "\n").map(String.init)
        let alice = try XCTUnwrap(byName["entity:ent_alice"])
        XCTAssertEqual(alice["identifier"], .string("9a085a3c-7c38-50eb-a1d9-9de8c0045d09"))   // the Python SDK's uuid5
        let body = try XCTUnwrap(alice["body"]?.stringValue)
        XCTAssertTrue(entityLines.contains(body))
        XCTAssertTrue(body.contains(#""x-crm""#))   // foreign fields ride inside the body
        XCTAssertEqual(alice["path"], .string("items/entity/ent_alice.json"))
        XCTAssertEqual(alice["title"], .string("Alice"))
        XCTAssertEqual(alice["body_schema"], .string(OMPAdapter.schemaBase + "entity.schema.json"))
        XCTAssertEqual(alice["tags"], .array(["portable-memory", "kind:entity", "type:person", "sensitivity:low", "claim:asserted"].map(JSONValue.string)))
        XCTAssertEqual(alice["created_at"], .string(stamp))
        XCTAssertEqual(alice["provenance"], .array([.object([
            "id": .string("user:alice@example.com"), "kind": .string("human"), "contribution": .string("authored"), "at": .string(stamp)])]))
        // Id-less kinds are keyed like the RFC-0002 sidecar: the SHA-256 of the canonical native line.
        let theme = try XCTUnwrap(byName.values.first { kindTag($0) == "kind:preference" && $0["title"] == .string("theme") })
        XCTAssertEqual(theme["portablememory.id"], .string("preference:" + Hashing.sha256Hex(#"{"key":"theme","value":"dark"}"#)))
        XCTAssertTrue(theme["body"]?.stringValue?.contains(#""x-updated""#) == true)
        // Episodes: the transfer adapter's provenance pair becomes an `imported` contributor.
        let ep = try XCTUnwrap(byName.values.first { kindTag($0) == "kind:episode" })
        XCTAssertEqual(ep["provenance"], .array([.object([
            "id": .string("agent:chatgpt"), "kind": .string("agent"), "contribution": .string("imported"), "at": ep["created_at"]!])]))
        XCTAssertTrue(tags(ep).contains(.string("source:note")))
        XCTAssertTrue(tags(ep).contains(.string("claim:imported")))
        XCTAssertNotNil(ep["valid_from"])
    }

    func testProvenanceEvidenceAndLinksFollowTheRecord() throws {
        let out = try tmp("links").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let byName = try byName(out)
        let edge = try XCTUnwrap(byName["edge:edge_alice_macpaw"])
        XCTAssertEqual(edge["provenance"], .array([.object([
            "id": .string("model:example-llm@2026-01"), "kind": .string("agent"), "contribution": .string("authored"),
            "name": .string("example-llm@2026-01"), "at": .string(stamp)])]))
        let edgeBody = try json(try XCTUnwrap(edge["body"]?.stringValue))
        let evidence = try XCTUnwrap(edgeBody["evidenceEpisodeIDs"]?.arrayValue?.first?.stringValue)
        XCTAssertTrue(links(edge).contains(link("episode:" + evidence, "supported_by", ["portablememory.relation": .string("inferred")])))
        XCTAssertTrue(links(edge).contains(link("entity:ent_alice", "relates_to")))
        XCTAssertTrue(links(edge).contains(link("entity:ent_macpaw", "relates_to")))
        XCTAssertEqual(edge["valid_from"], .string(stamp))
        XCTAssertNil(edge["valid_until"])
        XCTAssertTrue(tags(edge).contains(.string("edge:works_at")))

        let fact2 = try XCTUnwrap(byName["fact:fact_2"])
        XCTAssertEqual(fact2["provenance"]?.arrayValue?.first?.objectValue?["kind"], .string("system"))
        XCTAssertTrue(tags(fact2).contains(.string("claim:merged")))
        // The merged-away facts are not in the export: their links say so (section 4.3).
        XCTAssertEqual(links(fact2).filter { $0.objectValue?["rel"] == .string("derived_from") }, [
            link("fact:fact_0a", "derived_from", ["dangling": .bool(true)]),
            link("fact:fact_0b", "derived_from", ["dangling": .bool(true)]),
        ])
        XCTAssertTrue(links(fact2).contains(link("fact:fact_1", "portablememory.refines")))
        let factBody = try json(try XCTUnwrap(fact2["body"]?.stringValue))
        let episodeID = try XCTUnwrap(factBody["episodeID"]?.stringValue)
        XCTAssertTrue(links(fact2).contains(link("episode:" + episodeID, "supported_by", ["portablememory.relation": .string("derived")])))
        XCTAssertEqual(fact2["title"], .string("Alice prefers short answers."))

        let inContext = try XCTUnwrap(byName.values.first { kindTag($0) == "kind:episode" && tags($0).contains(.string("context:ctx_comms")) })
        XCTAssertTrue(links(inContext).contains(link("context:ctx_comms", "portablememory.in_context")))
        XCTAssertEqual(byName["context:ctx_comms"]?["links"], .array([link("context:ctx_root", "portablememory.child_of")]))
        XCTAssertNil(byName["context:ctx_root"]?["links"])
        let episodeLink = try XCTUnwrap(byName.values.first { kindTag($0) == "kind:episodeLink" })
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
        let rep = try OMPAdapter.toOMP(bundle: s, outDir: out, origin: "store:s")
        let manifest = try json(try text(out.appendingPathComponent("manifest.json")))
        // Tombstones are separate records in their own file, listed first (section 4.1).
        let files = try XCTUnwrap(manifest["files"]?.arrayValue).compactMap { $0.objectValue }
        XCTAssertEqual(files.map { $0["path"] }, [.string("tombstones.jsonl"), .string("memories.jsonl")])
        XCTAssertEqual(files[0]["count"], .int(2))
        XCTAssertEqual(rep.tombstones, 2)
        XCTAssertEqual(rep.memories, 2)
        let tombstones = try records(out, "tombstones.jsonl")
        let byTarget = Dictionary(uniqueKeysWithValues: tombstones.map { ($0["portablememory.id"]?.stringValue ?? "", $0) })
        // They carry the target's identity, when and by whom: nothing that restates content.
        XCTAssertEqual(byTarget["episode:ep_gone"], [
            "identifier": .string(target("episode:ep_gone")), "portablememory.id": .string("episode:ep_gone"),
            "forgotten_at": .string(stamp), "reason": .string("user_request"),
            "provenance": .array([.object(["id": .string("user:alice"), "kind": .string("human"),
                                           "contribution": .string("forgot"), "at": .string(stamp)])]),
            "portablememory.tombstone_id": .string("ts1"), "portablememory.op": .string("redact"),
        ])
        let t2 = try XCTUnwrap(byTarget["entity:ent_gone"])
        XCTAssertNil(t2["reason"])
        XCTAssertEqual(t2["portablememory.reason"], .string("older than policy"))
        XCTAssertEqual(t2["provenance"]?.arrayValue?.first?.objectValue?["kind"], .string("system"))
        XCTAssertTrue(try records(out).allSatisfy { $0["tombstone"] == nil })
        let byName = try byName(out)
        let eNew = try XCTUnwrap(byName["edge:e_new"]), eOld = try XCTUnwrap(byName["edge:e_old"])
        XCTAssertTrue(links(eNew).contains(link("edge:e_old", "supersedes")))
        XCTAssertFalse(links(eOld).contains { $0.objectValue?["rel"] == .string("supersedes") })
        XCTAssertEqual(eOld["valid_until"], .string(stamp))
        // Back: tombstones are applied first and keep their identity, op and reason.
        let back = base.appendingPathComponent("back.mem")
        let backRep = try await OMPAdapter.fromOMP(out, outBundle: back)
        XCTAssertEqual(backRep.tombstones, 2)
        XCTAssertEqual(backRep.native, ["edge": 2])
        XCTAssertEqual(backRep.foreign, 0)
        XCTAssertEqual(backRep.form, "bundle")
        XCTAssertEqual(backRep.protocolVersion, "0.6.1")
        XCTAssertEqual(try bytes(back.appendingPathComponent("audit/tombstones.jsonl")),
                       try bytes(s.appendingPathComponent("audit/tombstones.jsonl")))
        XCTAssertEqual(try bytes(back.appendingPathComponent("items/edge.jsonl")), try bytes(s.appendingPathComponent("items/edge.jsonl")))
    }

    func testRoundTripMemToOMPToMemIsByteIdentical() async throws {
        let base = try tmp("roundtrip")
        let out = base.appendingPathComponent("omp"), back = base.appendingPathComponent("back.mem")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let rep = try await OMPAdapter.fromOMP(out, outBundle: back)
        XCTAssertEqual(rep.foreign, 0)
        XCTAssertEqual(rep.passthrough, 0)
        XCTAssertEqual(rep.native.values.reduce(0, +), 24)
        XCTAssertEqual(rep.warnings, [])
        XCTAssertTrue(BundleValidator().validate(bundle: back).ok)
        for name in try FileManager.default.contentsOfDirectory(atPath: fixture.appendingPathComponent("items").path).sorted() {
            XCTAssertEqual(try bytes(back.appendingPathComponent("items/\(name)")), try bytes(fixture.appendingPathComponent("items/\(name)")), name)
        }
        XCTAssertEqual(try bytes(back.appendingPathComponent("CHECKSUMS")), try bytes(fixture.appendingPathComponent("CHECKSUMS")))
    }

    /// The OMP export of `sample-1.2.mem` is itself a fixture, written by the Python SDK: both
    /// SDKs must produce these exact bytes.
    func testExportMatchesTheConformanceFixture() throws {
        let out = try tmp("fixture").appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ompFixture.path).sorted(), ["manifest.json", "memories.jsonl"])
        for name in ["manifest.json", "memories.jsonl"] {
            XCTAssertEqual(try text(out.appendingPathComponent(name)), try text(ompFixture.appendingPathComponent(name)), name)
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
        let mems = try records(out)
        XCTAssertEqual(mems.first?["portablememory.id"], .string("vendorNote:n1"))
        XCTAssertEqual(mems.first?["identifier"], .string(target("vendorNote:n1")))
        XCTAssertTrue(mems.allSatisfy { tags($0).contains(.string("passthrough")) && $0["body_schema"] == nil })
        let back = base.appendingPathComponent("back.mem")
        let rep = try await OMPAdapter.fromOMP(out, outBundle: back)
        XCTAssertEqual(rep.passthrough, 2)
        XCTAssertEqual(try bytes(back.appendingPathComponent("items/vendorNote.jsonl")),
                       try bytes(p.appendingPathComponent("items/vendorNote.jsonl")))
    }

    // MARK: - OMP → .mem

    func testForeignMemoriesBecomeEpisodesAndGoBackOutUnchanged() async throws {
        let base = try tmp("foreign")
        let f = base.appendingPathComponent("f.mem")
        let rep = try await OMPAdapter.fromOMP(try inline(in: base, [Self.specExample, Self.minimal]), outBundle: f)
        XCTAssertEqual(rep.foreign, 2)
        XCTAssertEqual(rep.native, [:])
        XCTAssertEqual(rep.tombstones, 0)
        XCTAssertEqual(rep.origin, Self.foreignOrigin)
        XCTAssertEqual(rep.form, "inline")
        XCTAssertEqual(rep.protocolVersion, "0.6.1")
        XCTAssertTrue(BundleValidator().validate(bundle: f).ok)

        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: f, reembed: false)
        let episodes = await store.episodes
        let eps = Dictionary(uniqueKeysWithValues: episodes.values.map { ($0.metadata["omp_identifier"] ?? $0.id, $0) })
        let ex = try XCTUnwrap(eps[Self.specID])
        XCTAssertEqual(ex.details, Self.specExample["body"]?.stringValue)
        XCTAssertEqual(ex.summary, "Status updates move to Friday")
        XCTAssertEqual(ex.eventTime, date("2026-09-15T00:00:00Z"))       // valid_from
        XCTAssertEqual(ex.ingestionTime, date("2026-09-15T09:30:00Z"))   // created_at
        XCTAssertEqual(ex.claimClass, "asserted")                        // a human stands behind it
        XCTAssertEqual(ex.assertedBy, "user:jordan")
        XCTAssertEqual(ex.categories, ["preference", "team-process"])
        XCTAssertEqual(ex.sourceID, Self.specID)
        XCTAssertEqual(ex.metadata["omp_origin"], Self.foreignOrigin)
        XCTAssertEqual(ex.metadata["omp_path"], "team/preferences/status-update-day.md")
        XCTAssertEqual(ex.metadata["omp_version"], "2")
        XCTAssertEqual(ex.metadata["omp_rev"], "b7e1c0a4")
        XCTAssertTrue(ex.id.hasPrefix("omp_"))
        let mini = try XCTUnwrap(eps[Self.minimalID])
        XCTAssertNil(mini.claimClass)                                    // unknown authorship stays unknown
        XCTAssertNil(mini.assertedBy)
        XCTAssertEqual(mini.eventTime, date("2026-10-14T00:00:00Z"))
        XCTAssertEqual(mini.ingestionTime, mini.eventTime)
        let episodeExt = await store.episodeExt
        let kept = try XCTUnwrap(try json(try XCTUnwrap(episodeExt[ex.id]))["omp"]?.objectValue)
        XCTAssertEqual(kept["provenance"], Self.specExample["provenance"])
        XCTAssertEqual(kept["links"], Self.specExample["links"])
        XCTAssertNil(kept["body"])
        XCTAssertEqual(kept["origin"], .string(Self.foreignOrigin))

        // Out again under another origin: the same memory, same identifier and rev, its origin
        // carried on the memory.
        let again = base.appendingPathComponent("again")
        try OMPAdapter.toOMP(bundle: f, outDir: again, origin: "store:elsewhere")
        var restored = try XCTUnwrap(try byName(again)[Self.specID])
        XCTAssertEqual(restored.removeValue(forKey: "origin"), .string(Self.foreignOrigin))
        XCTAssertEqual(restored, Self.specExample)
        // Under the original origin the per-memory origin is redundant and dropped.
        let same = base.appendingPathComponent("same")
        try OMPAdapter.toOMP(bundle: f, outDir: same, origin: Self.foreignOrigin)
        let sameByName = try byName(same)
        XCTAssertNil(sameByName[Self.specID]?["origin"])
        XCTAssertEqual(sameByName[Self.minimalID], Self.minimal)
    }

    func testClaimClassMappingFromOMPProvenance() async throws {
        let base = try tmp("claims")
        func id(_ name: String) -> String { OMPAdapter.uuidV5(namespace: OMPAdapter.uuidNamespace, name: name).uuidString.lowercased() }
        func mem(_ name: String, _ extra: String) throws -> [String: JSONValue] {
            var m = Self.minimal
            m["identifier"] = .string(id(name))
            for (k, v) in try json(extra) { m[k] = v }
            return m
        }
        let memories: [[String: JSONValue]] = [
            Self.minimal,
            try mem("agent-authored", #"{"provenance": [{"id": "agent:notes", "kind": "agent", "contribution": "authored"}]}"#),
            try mem("imported", #"{"provenance": [{"id": "sync-bot", "kind": "system", "contribution": "imported"}]}"#),
            try mem("inferred", #"""
                {"links": [{"rel": "supported_by", "target": "\#(Self.minimalID)", "portablememory.relation": "inferred"}],
                 "provenance": [{"id": "llm-7", "kind": "agent"}]}
                """#),
            try mem("derived", #"""
                {"links": [{"target": "\#(Self.minimalID)", "rel": "derived_from"}, {"target": "\#(id("agent-authored"))", "rel": "derived_from"}],
                 "provenance": [{"id": "consolidator", "kind": "system", "contribution": "edited"}]}
                """#),
            try mem("observed", #"""
                {"links": [{"rel": "supported_by", "target": "https://example.com", "type": "url", "portablememory.relation": "observed"}],
                 "provenance": [{"id": "jordan", "kind": "human"}]}
                """#),
        ]
        let c = base.appendingPathComponent("c.mem")
        _ = try await OMPAdapter.fromOMP(try inline(in: base, memories), outBundle: c)
        let eps = try await episodesByOMPIdentifier(c)
        XCTAssertEqual(eps[id("agent-authored")]?.claimClass, "imported"); XCTAssertEqual(eps[id("agent-authored")]?.assertedBy, "agent:notes")
        XCTAssertEqual(eps[id("imported")]?.claimClass, "imported"); XCTAssertEqual(eps[id("imported")]?.assertedBy, "system:sync-bot")
        XCTAssertEqual(eps[id("inferred")]?.claimClass, "inferred"); XCTAssertEqual(eps[id("inferred")]?.assertedBy, "agent:llm-7")
        XCTAssertEqual(eps[id("derived")]?.claimClass, "merged"); XCTAssertEqual(eps[id("derived")]?.assertedBy, "system:consolidator")
        let minimalEpisode = try XCTUnwrap(eps[Self.minimalID]?.id), authoredEpisode = try XCTUnwrap(eps[id("agent-authored")]?.id)
        XCTAssertEqual(eps[id("derived")]?.mergedFrom, [minimalEpisode, authoredEpisode])
        XCTAssertEqual(eps[id("observed")]?.claimClass, "observed"); XCTAssertEqual(eps[id("observed")]?.assertedBy, "user:jordan")
    }

    func testSameForeignMemoryImportedTwiceMerges() async throws {
        let base = try tmp("twice")
        let src = try inline(in: base, [Self.minimal])
        let a = base.appendingPathComponent("a.mem"), b = base.appendingPathComponent("b.mem")
        _ = try await OMPAdapter.fromOMP(src, outBundle: a)
        _ = try await OMPAdapter.fromOMP(src, outBundle: b)
        XCTAssertEqual(try bytes(a.appendingPathComponent("items/episode.jsonl")), try bytes(b.appendingPathComponent("items/episode.jsonl")))
        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: a, reembed: false)
        _ = try await BundleImporter().importBundle(store, from: b, reembed: false)
        let count = await store.episodeCount()
        XCTAssertEqual(count, 1)
    }

    func testForeignTombstoneBlocksItsMemoryAndGoesBackOutUnchanged() async throws {
        let base = try tmp("tombstone")
        let tomb = try json(#"""
            {"identifier": "\#(Self.minimalID)", "forgotten_at": "2026-11-01T00:00:00Z", "reason": "user_request",
             "provenance": [{"id": "user:sam", "kind": "human", "contribution": "forgot", "at": "2026-11-01T00:00:00Z"}]}
            """#)
        let third = try json(#"{"identifier": "4f1a0d22-8c3b-4e91-a210-7d6e5c4b3a29", "origin": "store:third"}"#)
        let t = base.appendingPathComponent("t.mem")
        let rep = try await OMPAdapter.fromOMP(try inline(in: base, [Self.minimal], tombstones: [tomb, third]), outBundle: t)
        XCTAssertEqual(rep.tombstones, 2)
        XCTAssertEqual(rep.foreign, 0)
        let ts = Dictionary(uniqueKeysWithValues: try records(t, "audit/tombstones.jsonl").map { ($0["actor"]?.stringValue ?? "", $0) })
        let sam = try XCTUnwrap(ts["user:sam"])
        XCTAssertEqual(sam["targetKind"], .string("episode"))
        XCTAssertTrue(sam["targetID"]?.stringValue?.hasPrefix("omp_") == true)
        XCTAssertEqual(sam["reason"], .string("user_request"))
        XCTAssertEqual(sam["deletedAt"], .string("2026-11-01T00:00:00Z"))
        XCTAssertEqual(sam["op"], .string("delete"))
        XCTAssertNotEqual(ts["omp"]?["targetID"], sam["targetID"])
        XCTAssertFalse(exists(t.appendingPathComponent("items/episode.jsonl")))
        // Out again: each tombstone under the identifier and origin its own system gave it.
        let out = base.appendingPathComponent("out")
        try OMPAdapter.toOMP(bundle: t, outDir: out, origin: Self.foreignOrigin)
        let key: ([String: JSONValue]) -> String = { $0["identifier"]?.stringValue ?? "" }
        XCTAssertEqual(try records(out, "tombstones.jsonl").sorted { key($0) < key($1) }, [tomb, third].sorted { key($0) < key($1) })
    }

    func testATombstoneWithARevCoversOnlyThatRevision() async throws {
        let base = try tmp("rev")
        var current = Self.minimal
        current["rev"] = .string("2")
        let older: [String: JSONValue] = ["identifier": .string(Self.minimalID), "rev": .string("1"),
                                          "checksum": .string("sha256:" + String(repeating: "0", count: 64))]
        let r = base.appendingPathComponent("r.mem")
        let rep = try await OMPAdapter.fromOMP(try inline(in: base, [current], tombstones: [older]), outBundle: r)
        XCTAssertEqual(rep.tombstones, 1)
        XCTAssertEqual(rep.foreign, 1)
        let revs = try await episodesByOMPIdentifier(r).values.map { $0.metadata["omp_rev"] }
        XCTAssertEqual(revs, ["2"])
        let out = base.appendingPathComponent("out")
        try OMPAdapter.toOMP(bundle: r, outDir: out, origin: Self.foreignOrigin)
        XCTAssertEqual(try records(out, "tombstones.jsonl"), [older])
        XCTAssertEqual(try byName(out)[Self.minimalID], current)
        // The same tombstone for the revision the export holds removes it.
        var sameRev = older
        sameRev["rev"] = .string("2")
        let g = base.appendingPathComponent("g.mem")
        let gone = try await OMPAdapter.fromOMP(try inline(in: base, [current], tombstones: [sameRev], name: "same-rev.json"), outBundle: g)
        XCTAssertEqual(gone.foreign, 0)
        XCTAssertFalse(exists(g.appendingPathComponent("items/episode.jsonl")))
    }

    /// `body_schema` and the `kind:` tag are untrusted input that would name a stream file
    /// (`items/<kind>.jsonl`) on export: only a plain identifier passes, the rest is foreign.
    func testUnsafeKindNamesFromAnExportNeverBecomeFilePaths() async throws {
        let base = try tmp("unsafe")
        var asJSON = Self.minimal
        asJSON["media_type"] = .string("application/json"); asJSON["body"] = .string(#"{"x":1}"#)
        func variant(_ extra: [String: JSONValue]) -> [String: JSONValue] {
            var m = asJSON; m["identifier"] = .string(UUID().uuidString.lowercased())
            for (k, v) in extra { m[k] = v }
            return m
        }
        let memories = [
            variant(["tags": .array([.string("portable-memory"), .string("kind:../../evil")])]),
            variant(["body_schema": .string(OMPAdapter.schemaBase + "../../evil.schema.json")]),
            variant(["tags": .array([.string("portable-memory"), .string("kind:/etc/passwd")])]),
            variant(["tags": .array([.string("portable-memory"), .string("kind:ok_kind-1")])]),
        ]
        let e = base.appendingPathComponent("e.mem")
        let rep = try await OMPAdapter.fromOMP(try inline(in: base, memories), outBundle: e)
        XCTAssertEqual(rep.foreign, 3)
        XCTAssertEqual(rep.passthrough, 1)
        XCTAssertEqual(rep.warnings, [])
        XCTAssertFalse(exists(base.appendingPathComponent("evil.jsonl")))
        XCTAssertFalse(exists(e.appendingPathComponent("evil.jsonl")))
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

    func testInlineAndBundleFormsFromAnotherSystem() async throws {
        let base = try tmp("forms")
        let tomb: [String: JSONValue] = ["identifier": .string(Self.specID)]
        let d = try bundle(in: base, [("tombstones", [tomb]), ("memories", [Self.specExample, Self.minimal])])
        let b = base.appendingPathComponent("b.mem")
        let rep = try await OMPAdapter.fromOMP(d, outBundle: b)
        XCTAssertEqual(rep.form, "bundle")
        XCTAssertEqual(rep.tombstones, 1)
        XCTAssertEqual(rep.foreign, 1)
        // The inline form, as a directory's manifest.json, reads the same.
        let dir = base.appendingPathComponent("inline")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try inline(in: dir, [Self.specExample, Self.minimal], tombstones: [tomb], name: "manifest.json")
        let i = base.appendingPathComponent("i.mem")
        let inlineRep = try await OMPAdapter.fromOMP(dir, outBundle: i)
        XCTAssertEqual(inlineRep.form, "inline")
        XCTAssertEqual(inlineRep.tombstones, 1)
        XCTAssertEqual(inlineRep.foreign, 1)
        XCTAssertEqual(try bytes(i.appendingPathComponent("items/episode.jsonl")), try bytes(b.appendingPathComponent("items/episode.jsonl")))
    }

    func testABundleWhoseFilesDoNotMatchTheManifestIsRefused() async throws {
        let base = try tmp("mismatch")
        let zero = JSONValue.string("sha256:" + String(repeating: "0", count: 64))
        await expectImportError(try bundle(in: base, [("memories", [Self.minimal])], overrides: ["memories": ["checksum": zero]]), "checksum mismatch")
        await expectImportError(try bundle(in: base, [("memories", [Self.minimal])], overrides: ["memories": ["count": .int(2)]]), "the manifest says 2")
        await expectImportError(try bundle(in: base, [("memories", [Self.minimal])],
                                           overrides: ["memories": ["path": .string("../memories.jsonl")]]), "outside the export")
        await expectImportError(try bundle(in: base, [("memories", [Self.minimal])],
                                           overrides: ["memories": ["path": .string("missing.jsonl")]]), "not in the export")
    }

    /// What this adapter wrote before v0.6.1: memory objects in `memories.jsonl` with
    /// `<kind>:<id>` or foreign identifiers, tombstones among them, `CHECKSUMS` beside.
    func testTheV06LayoutIsStillRead() async throws {
        let base = try tmp("legacy")
        let legacyMemory = try json(#"""
            {"identifier": "MEMORY.md", "media_type": "text/markdown", "created_at": "2026-10-14T00:00:00Z",
             "evidence": [{"ref": "https://example.com", "relation": "observed", "dangling": true}],
             "provenance": [{"id": "jordan", "kind": "human"}], "body": "The user prefers concise answers."}
            """#)
        let legacyNativeTomb = try json(#"""
            {"identifier": "entity:ent_gone", "protocol_version": "0.6", "media_type": "text/plain",
             "created_at": "\#(stamp)", "tombstone": true, "forgotten_at": "\#(stamp)", "body": "",
             "portablememory.tombstone_id": "ts2", "portablememory.op": "delete"}
            """#)
        let d = base.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let data = Data(try [legacyNativeTomb, legacyMemory].map { try line($0) + "\n" }.joined().utf8)
        try data.write(to: d.appendingPathComponent("memories.jsonl"))
        try Data("\(Hashing.sha256Hex(data))  memories.jsonl\n".utf8).write(to: d.appendingPathComponent("CHECKSUMS"))
        try Data(#"{"protocol_version": "0.6", "origin": "store:6f1c2a9e"}"#.utf8).write(to: d.appendingPathComponent("manifest.json"))
        let l = base.appendingPathComponent("l.mem")
        let rep = try await OMPAdapter.fromOMP(d, outBundle: l)
        XCTAssertEqual(rep.form, "v0.6")
        XCTAssertEqual(rep.protocolVersion, "0.6")
        XCTAssertEqual(rep.tombstones, 1)
        XCTAssertEqual(rep.foreign, 1)
        let ts = try XCTUnwrap(try records(l, "audit/tombstones.jsonl").first)
        XCTAssertEqual(ts["id"], .string("ts2"))
        XCTAssertEqual(ts["targetKind"], .string("entity"))
        XCTAssertEqual(ts["targetID"], .string("ent_gone"))
        let legacyEpisodes = try await episodesByOMPIdentifier(l)
        let ep = try XCTUnwrap(legacyEpisodes["MEMORY.md"])
        XCTAssertEqual(ep.claimClass, "observed")
        XCTAssertEqual(ep.assertedBy, "user:jordan")
        // Out as v0.6.1: the identifier becomes a UUID, the evidence a supported_by link.
        let out = base.appendingPathComponent("out")
        try OMPAdapter.toOMP(bundle: l, outDir: out, origin: "store:6f1c2a9e")
        let restored = try XCTUnwrap(try byName(out)["MEMORY.md"])
        XCTAssertEqual(restored["identifier"], .string(target("MEMORY.md")))
        XCTAssertEqual(restored["rev"], .string(String(OMPAdapter.ompChecksum(restored).dropFirst("sha256:".count).prefix(16))))
        XCTAssertEqual(restored["links"], .array([.object([
            "rel": .string("supported_by"), "target": .string("https://example.com"), "dangling": .bool(true),
            "portablememory.relation": .string("observed")])]))
        XCTAssertNil(restored["checksum"])
        XCTAssertNil(restored["evidence"])
        XCTAssertEqual(try records(out, "tombstones.jsonl").first?["portablememory.id"], .string("entity:ent_gone"))
        // A tampered file is refused, as before; so is a JSON array under a declared name.
        try Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "concise", with: "verbose").utf8)
            .write(to: d.appendingPathComponent("memories.jsonl"))
        await expectImportError(d, "checksum mismatch")
        try FileManager.default.removeItem(at: d.appendingPathComponent("CHECKSUMS"))
        try Data(try line(["memories": .array([.object(legacyMemory)])]).utf8).write(to: d.appendingPathComponent("export.json"))
        try Data(#"{"portablememory.memories": "export.json"}"#.utf8).write(to: d.appendingPathComponent("manifest.json"))
        let y = try await OMPAdapter.fromOMP(d, outBundle: base.appendingPathComponent("y.mem"))
        XCTAssertEqual(y.foreign, 1)
    }

    func testCorruptOrInvalidInputIsRefused() async throws {
        let base = try tmp("corrupt")
        let out = base.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: fixture, outDir: out)
        let path = out.appendingPathComponent("memories.jsonl")
        try Data(try text(path).replacingOccurrences(of: "Alice", with: "Mallory").utf8).write(to: path)
        await expectImportError(out, "checksum mismatch")
        let empty = base.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try OMPAdapter.toOMP(bundle: empty, outDir: base.appendingPathComponent("y"))) {
            XCTAssertTrue("\($0)".contains("fails validation"), "\($0)")
        }
        await expectImportError(empty, "no memories file")
        let list = base.appendingPathComponent("list.json")
        try Data("[]".utf8).write(to: list)
        await expectImportError(list, "not a JSON object")
    }

    func testChecksumFollowsTheFieldList() throws {
        let m = try json(#"{"identifier": "a", "created_at": "2026-01-01T00:00:00Z", "media_type": "text/plain", "body": "hi"}"#)
        XCTAssertEqual(OMPAdapter.ompChecksum(m), "sha256:" + Hashing.sha256Hex("a\n2026-01-01T00:00:00Z\ntext/plain\nhi"))
        var m2 = m
        m2["version"] = .int(2); m2["updated_at"] = .string("2026-01-02T00:00:00Z")
        XCTAssertEqual(OMPAdapter.ompChecksum(m2), "sha256:" + Hashing.sha256Hex("a\n2\n2026-01-01T00:00:00Z\n2026-01-02T00:00:00Z\ntext/plain\nhi"))
        var half = m; half["version"] = .double(2.5)
        XCTAssertEqual(OMPAdapter.ompChecksum(half), "sha256:" + Hashing.sha256Hex("a\n2.5\n2026-01-01T00:00:00Z\ntext/plain\nhi"))
        var whole = m; whole["version"] = .double(2)
        var two = m; two["version"] = .int(2)
        XCTAssertEqual(OMPAdapter.ompChecksum(whole), OMPAdapter.ompChecksum(two))
        var label = m; label["version"] = .string("v2")
        XCTAssertEqual(OMPAdapter.ompChecksum(label), "sha256:" + Hashing.sha256Hex("a\nv2\n2026-01-01T00:00:00Z\ntext/plain\nhi"))
    }

    func testIdentifiersAreStableUUIDs() {
        // The same values the Python SDK derives with uuid.uuid5.
        XCTAssertEqual(OMPAdapter.ompIdentifier("entity:ent_alice"), "9a085a3c-7c38-50eb-a1d9-9de8c0045d09")
        XCTAssertEqual(OMPAdapter.derivedOrigin(generator: "portable-memory-fixture/1.2"), fixtureOrigin)
        XCTAssertNotEqual(OMPAdapter.ompIdentifier("fact:fact_1"), OMPAdapter.ompIdentifier("fact:fact_2"))
        XCTAssertEqual(OMPAdapter.ompIdentifier(Self.minimalID), Self.minimalID)   // already a UUID
        let upper = Self.minimalID.uppercased()
        XCTAssertNotEqual(OMPAdapter.ompIdentifier(upper), upper)                   // not lowercase: not a valid identifier
    }
}
