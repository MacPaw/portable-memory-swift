import XCTest
@testable import PortableMemory

/// RFC-0003 — typed provenance: `claimClass`, `assertedBy`, `mergedFrom` (format 1.2).
/// Mirrors `tests/test_provenance.py` in the Python SDK.
final class ProvenanceTests: XCTestCase {
    private let fixed = Date(timeIntervalSince1970: 1_700_000_000)
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture12: URL { root.appendingPathComponent("Conformance/fixtures/sample-1.2.mem") }

    /// Episodes, entities, edges and facts — the four kinds that carry provenance.
    actor GraphStore: PortableMemoryStore {
        var episodes: [String: PortableEpisode] = [:]
        var entities: [String: PortableEntity] = [:]
        var edges: [String: PortableEdge] = [:]
        var facts: [String: PortableFact] = [:]
        var ext: [MemKind: [String: String]] = [:]
        func storeInfo() -> StoreInfo { StoreInfo(generator: "test/1.2") }
        func exportExt(kind: MemKind) -> [String: String] { ext[kind] ?? [:] }
        func importExt(kind: MemKind, key: String, ext value: String) { ext[kind, default: [:]][key] = value }
        func exportEpisodes() -> [PortableEpisode] { episodes.values.sorted { $0.id < $1.id } }
        func exportEntities() -> [PortableEntity] { entities.values.sorted { $0.id < $1.id } }
        func exportEdges() -> [PortableEdge] { edges.values.sorted { $0.id < $1.id } }
        func exportFacts() -> [PortableFact] { facts.values.sorted { $0.id < $1.id } }
        func importEpisode(_ e: PortableEpisode, ext: String?) { episodes[e.id] = e }
        func importEntity(_ e: PortableEntity) { entities[e.id] = e }
        func importEdge(_ e: PortableEdge) { edges[e.id] = e }
        func importFact(_ f: PortableFact) { facts[f.id] = f }
        func entity(_ id: String) -> PortableEntity? { entities[id] }
        func edge(_ id: String) -> PortableEdge? { edges[id] }
        func fact(_ id: String) -> PortableFact? { facts[id] }
        func episodeClaims() -> Set<String> { Set(episodes.values.compactMap(\.claimClass)) }
        func episodeAsserters() -> Set<String> { Set(episodes.values.compactMap(\.assertedBy)) }
    }

    private func entity(_ id: String = "ent_1", claimClass: String? = nil, assertedBy: String? = nil, mergedFrom: [String]? = nil) -> PortableEntity {
        PortableEntity(id: id, type: "person", canonicalName: "Alice", aliases: [], summary: "", sensitivity: "low",
                       updatedAt: fixed, claimClass: claimClass, assertedBy: assertedBy, mergedFrom: mergedFrom)
    }

    func testFieldsDefaultToNilAndAreOmittedOnTheWire() throws {
        let line = try MemCodec.line(entity())
        XCTAssertFalse(line.contains("claimClass")); XCTAssertFalse(line.contains("assertedBy")); XCTAssertFalse(line.contains("mergedFrom"))
        XCTAssertEqual(ClaimClass.all, ["asserted", "observed", "inferred", "merged", "imported"])
    }

    func testFieldsRoundTripThroughTheCodecInCanonicalOrder() throws {
        let e = entity(claimClass: ClaimClass.merged, assertedBy: "system:reconciler", mergedFrom: ["ent_0b", "ent_0a"])
        let line = try MemCodec.line(e)
        XCTAssertTrue(line.hasPrefix("{\"aliases\":[],\"assertedBy\":\"system:reconciler\",\"canonicalName\":\"Alice\",\"claimClass\":\"merged\","))
        XCTAssertTrue(line.contains("\"mergedFrom\":[\"ent_0b\",\"ent_0a\"]"))          // producer order, not sorted
        let back = try MemCodec.decoder.decode(PortableEntity.self, from: Data(line.utf8))
        XCTAssertEqual(back.claimClass, "merged"); XCTAssertEqual(back.assertedBy, "system:reconciler"); XCTAssertEqual(back.mergedFrom, ["ent_0b", "ent_0a"])
    }

    func testUnknownClaimClassValuesArePreserved() throws {
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try MemCodec.line(entity()).utf8)) as? [String: Any])
        obj["claimClass"] = "verified"
        let back = try MemCodec.decoder.decode(PortableEntity.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(back.claimClass, "verified")
        XCTAssertTrue(try MemCodec.line(back).contains("\"claimClass\":\"verified\""))
    }

    func testProvenanceKeysAreNativeOnEpisodesNotForeign() throws {
        XCTAssertTrue(Interop.knownEpisodeKeys.isSuperset(of: ["claimClass", "assertedBy", "mergedFrom", "speaker", "contextID"]))
        let e = TransferTextAdapter.parseEpisodes("[2026-01-01] - Likes tea.", source: "gemini", now: fixed)[0]
        XCTAssertNil(Interop.extractEpisodeExt(line: Data(try MemCodec.line(e).utf8)))
    }

    // MARK: - Adapters (RFC-0003 §4)

    func testTransferTextIsImportedAndAssertedByTheExportingAssistant() {
        let e = TransferTextAdapter.parseEpisodes("[2026-01-01] - Likes tea.", source: "gemini", now: fixed)[0]
        XCTAssertEqual(e.claimClass, "imported"); XCTAssertEqual(e.assertedBy, "agent:gemini")
        let anonymous = TransferTextAdapter.parseEpisodes("[2026-01-01] - Likes tea.", now: fixed)[0]
        XCTAssertEqual(anonymous.claimClass, "imported"); XCTAssertNil(anonymous.assertedBy)
    }

    func testChatGPTTurnsAreObservedAndSavedMemoriesAsserted() throws {
        let conv: [String: Any] = ["conversation_id": "c", "mapping": [
            "u": ["message": ["id": "m_u", "author": ["role": "user"], "content": ["parts": ["q"]], "create_time": 1.0]],
            "a": ["message": ["id": "m_a", "author": ["role": "assistant"], "content": ["parts": ["a"]],
                              "metadata": ["model_slug": "gpt-4o"], "create_time": 2.0]],
        ]]
        let eps = try OpenAIAdapter.parseEpisodes(JSONSerialization.data(withJSONObject: conv))
        let byID = Dictionary(uniqueKeysWithValues: eps.map { ($0.id, $0) })
        XCTAssertEqual(Set(eps.compactMap(\.claimClass)), ["observed"])
        XCTAssertEqual(byID["m_u"]?.assertedBy, "user:owner"); XCTAssertEqual(byID["m_a"]?.assertedBy, "agent:chatgpt")
        XCTAssertEqual(byID["m_a"]?.metadata["openai_model"], "gpt-4o")          // the model stays in metadata
        let saved = try OpenAIAdapter.parseEpisodes(JSONSerialization.data(withJSONObject: ["I prefer metric units."]))[0]
        XCTAssertEqual(saved.claimClass, "asserted"); XCTAssertEqual(saved.assertedBy, "agent:chatgpt")
    }

    func testClaudeFilesAreAssertedByTheAgentAndMem0MemoriesInferred() throws {
        let claude = ClaudeAdapter.parseEpisodes(files: [(path: "memory/MEMORY.md", content: "# Notes\nPrefers tea.")])[0]
        XCTAssertEqual(claude.claimClass, "asserted"); XCTAssertEqual(claude.assertedBy, "agent:claude")
        let payload: [String: Any] = ["results": [["id": "m1", "memory": "Lives in Kyiv.", "created_at": "2024-07-01T12:00:00Z"]]]
        let mem0 = try Mem0Adapter.parseEpisodes(JSONSerialization.data(withJSONObject: payload))[0]
        XCTAssertEqual(mem0.claimClass, "inferred"); XCTAssertEqual(mem0.assertedBy, "agent:mem0")
        XCTAssertEqual(mem0.eventTime, Date(timeIntervalSince1970: 1_719_835_200))   // the source's evidence time, not the import time
    }

    // MARK: - The fixture

    func testFixture12CarriesProvenanceOnEveryKindAndImportsIt() async throws {
        let store = GraphStore()
        _ = try await BundleImporter().importBundle(store, from: fixture12)
        let claims = await store.episodeClaims(); XCTAssertEqual(claims, ["imported"])
        let asserters = await store.episodeAsserters(); XCTAssertEqual(asserters, ["agent:chatgpt"])
        let aliceOpt = await store.entity("ent_alice"); let alice = try XCTUnwrap(aliceOpt)
        XCTAssertEqual(alice.claimClass, "asserted"); XCTAssertEqual(alice.assertedBy, "user:alice@example.com")
        let macpawOpt = await store.entity("ent_macpaw"); let macpaw = try XCTUnwrap(macpawOpt); XCTAssertNil(macpaw.claimClass)
        let edgeOpt = await store.edge("edge_alice_macpaw"); let edge = try XCTUnwrap(edgeOpt); XCTAssertEqual(edge.assertedBy, "model:example-llm@2026-01")
        let mergedOpt = await store.fact("fact_2"); let merged = try XCTUnwrap(mergedOpt)
        XCTAssertEqual(merged.claimClass, "merged"); XCTAssertEqual(merged.mergedFrom, ["fact_0a", "fact_0b"])
        // Re-exporting the graph kinds reproduces the fixture bytes, provenance included.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prov-\(UUID().uuidString).mem")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        _ = try await BundleExporter().export(store, to: dir)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("items/fact.jsonl")),
                       try Data(contentsOf: fixture12.appendingPathComponent("items/fact.jsonl")))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("items/edge.jsonl")),
                       try Data(contentsOf: fixture12.appendingPathComponent("items/edge.jsonl")))
    }
}
