import XCTest
@testable import PortableMemory

/// RFC-0002 — foreign-field carriage (`ext`) for every record kind (format 1.2). Mirrors
/// `tests/test_ext_all_kinds.py` and `tests/test_fixture_1_2.py` in the Python SDK.
final class ExtAllKindsTests: XCTestCase {
    private let fixed = Date(timeIntervalSince1970: 1_700_000_000)
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture12: URL { root.appendingPathComponent("Conformance/fixtures/sample-1.2.mem") }
    private let expectedCounts = ["category": 1, "context": 3, "edge": 1, "entity": 2, "episode": 11,
                                  "episodeLink": 1, "fact": 2, "factLink": 1, "preference": 2]
    private var itemFiles: [String] { expectedCounts.keys.sorted().map { "items/\($0).jsonl" } }
    private let expectedExt: [MemKind: [String: Any]] = [
        .episode: ["x-vendor": ["score": 0.7, "tags": ["b", "a"]]],
        .context: ["visibility": "team"],
        .entity: ["x-crm": ["id": 4711, "tier": "gold"]],
        .edge: ["x-weight": 0.25],
        .fact: ["x-rank": 3, "x-source": "crm"],
        .factLink: ["x-note": "derived"],
        .episodeLink: ["x-origin": "manual"],
        .preference: ["x-updated": "2026-01-01"],
        .category: ["x-color": "#ff0"],
    ]

    private func tmp(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ext12-\(name)-\(UUID().uuidString).mem")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
    private func json(_ s: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? NSDictionary)
    }
    private func entity(_ id: String, aliases: [String]) -> PortableEntity {
        PortableEntity(id: id, type: "person", canonicalName: id, aliases: aliases, summary: "", sensitivity: "low", updatedAt: fixed)
    }

    /// Every kind the fixture carries, plus the `ext` sidecar for all of them.
    actor ExtStore: PortableMemoryStore {
        var episodes: [String: PortableEpisode] = [:]
        var episodeExt: [String: String] = [:]
        var entities: [String: PortableEntity] = [:]
        var edges: [String: PortableEdge] = [:]
        var facts: [String: PortableFact] = [:]
        var factLinks: [PortableFactLink] = []
        var episodeLinks: [PortableEpisodeLink] = []
        var contexts: [String: PortableContext] = [:]
        var preferences: [String: PortablePreference] = [:]
        var categories: [String: PortableCategory] = [:]
        var ext: [MemKind: [String: String]] = [:]

        func storeInfo() -> StoreInfo { StoreInfo(generator: "test/1.2") }
        func exportEpisodes() -> [PortableEpisode] { episodes.values.sorted { $0.id < $1.id } }
        func exportEpisodeExt() -> [String: String] { episodeExt }
        func exportExt(kind: MemKind) -> [String: String] { kind == .episode ? episodeExt : (ext[kind] ?? [:]) }
        func exportEntities() -> [PortableEntity] { entities.values.sorted { $0.id < $1.id } }
        func exportEdges() -> [PortableEdge] { edges.values.sorted { $0.id < $1.id } }
        func exportFacts() -> [PortableFact] { facts.values.sorted { $0.id < $1.id } }
        func exportFactLinks() -> [PortableFactLink] { factLinks }
        func exportEpisodeLinks() -> [PortableEpisodeLink] { episodeLinks }
        func exportContexts() -> [PortableContext] { contexts.values.sorted { $0.id < $1.id } }
        func exportPreferences() -> [PortablePreference] { preferences.values.sorted { $0.key < $1.key } }
        func exportCategories() -> [PortableCategory] { categories.values.sorted { $0.name < $1.name } }

        func importEpisode(_ e: PortableEpisode, ext: String?) { episodes[e.id] = e; episodeExt[e.id] = ext }
        func importExt(kind: MemKind, key: String, ext value: String) { ext[kind, default: [:]][key] = value }
        func importEntity(_ e: PortableEntity) { entities[e.id] = e }
        func importEdge(_ e: PortableEdge) { edges[e.id] = e }
        func importFact(_ f: PortableFact) { facts[f.id] = f }
        func importFactLink(_ l: PortableFactLink) { factLinks.append(l) }
        func importEpisodeLink(_ l: PortableEpisodeLink) { episodeLinks.append(l) }
        func importContext(_ c: PortableContext) { contexts[c.id] = c }
        func importPreference(_ p: PortablePreference) { preferences[p.key] = p }
        func importCategory(_ c: PortableCategory) { categories[c.name] = c }

        func sidecar(_ kind: MemKind) -> [String: String] { exportExt(kind: kind) }
        func firstFactLink() -> PortableFactLink? { factLinks.first }
        func seed(_ e: PortableEntity, ext value: String? = nil) {
            entities[e.id] = e
            if let value { ext[.entity, default: [:]][e.id] = value }
        }
    }

    /// A 1.0-era adopter: episodes with ext, entities without, no generic seam.
    actor EpisodeOnlyStore: PortableMemoryStore {
        var episodes: [String: PortableEpisode] = [:]
        var episodeExt: [String: String] = [:]
        var entities: [String: PortableEntity] = [:]
        func storeInfo() -> StoreInfo { StoreInfo(generator: "legacy/1.0") }
        func exportEpisodes() -> [PortableEpisode] { episodes.values.sorted { $0.id < $1.id } }
        func exportEpisodeExt() -> [String: String] { episodeExt }
        func exportEntities() -> [PortableEntity] { entities.values.sorted { $0.id < $1.id } }
        func importEpisode(_ e: PortableEpisode, ext: String?) { episodes[e.id] = e; if let ext { episodeExt[e.id] = ext } }
        func importEntity(_ e: PortableEntity) { entities[e.id] = e }
        func counts() -> (Int, Int, Int) { (episodes.count, episodeExt.count, entities.count) }
    }

    // MARK: - Interop helpers

    func testExtKeyIsTheIDOrTheSHA256OfTheCanonicalNativeLine() throws {
        let e = entity("ent_1", aliases: [])
        XCTAssertEqual(Interop.extKey(e, nativeLine: try MemCodec.line(e)), "ent_1")
        let link = PortableFactLink(srcFactID: "f1", dstFactID: "f2", linkType: "refines", createdAt: fixed)
        let native = try MemCodec.line(link)
        XCTAssertEqual(Interop.extKey(link, nativeLine: native), Hashing.sha256Hex(native))
        let pref = PortablePreference(key: "theme", value: "dark")
        XCTAssertEqual(Interop.extKey(pref, nativeLine: try MemCodec.line(pref)), Hashing.sha256Hex("{\"key\":\"theme\",\"value\":\"dark\"}"))
        XCTAssertEqual(Interop.extKey(PortableCategory(name: "work", description: ""), nativeLine: "x").count, 64)
    }

    func testExtractExtIsNilForNativeOnlyLinesAndCanonicalOtherwise() throws {
        let e = entity("ent_1", aliases: ["A"])
        let line = Data(try MemCodec.line(e).utf8)
        XCTAssertNil(Interop.extractExt(line: line, record: e))
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        obj["x-vendor"] = ["score": 0.7, "tags": ["b", "a"]]; obj["x-rank"] = 3
        let foreign = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertEqual(Interop.extractExt(line: foreign, record: e), "{\"x-rank\":3,\"x-vendor\":{\"score\":0.7,\"tags\":[\"b\",\"a\"]}}")
        let merged = try json(String(decoding: Interop.mergeExt(nativeJSON: line, extJSON: "{\"id\":\"HIJACK\",\"x-a\":1}"), as: UTF8.self))
        XCTAssertEqual(merged["id"] as? String, "ent_1"); XCTAssertEqual(merged["x-a"] as? Int, 1)
    }

    // MARK: - The format-1.2 cross-SDK fixture (written by the Python SDK)

    func testFixture12ValidatesAndDeclaresExtAllKinds() throws {
        let res = BundleValidator().validate(bundle: fixture12)
        XCTAssertTrue(res.ok, "\(res.issues)")
        let m = try XCTUnwrap(res.manifest)
        XCTAssertEqual(m.format, "1.2.0"); XCTAssertEqual(MemFormat.version, "1.2.0")
        XCTAssertTrue(m.capabilities.contains("ext:all-kinds")); XCTAssertTrue(m.capabilities.contains("ext"))
        XCTAssertEqual(m.counts, expectedCounts)
        XCTAssertEqual(m.bundleDigest, Hashing.sha256Hex(try Data(contentsOf: fixture12.appendingPathComponent("CHECKSUMS"))))
        XCTAssertEqual(Set(m.files.map(\.path)), Set(itemFiles))
        for f in m.files {
            let data = try Data(contentsOf: fixture12.appendingPathComponent(f.path))
            XCTAssertEqual(Hashing.sha256Hex(data), f.sha256, f.path); XCTAssertEqual(data.count, f.bytes, f.path)
        }
    }

    func testFixture12ImportsKeepingEveryKindsExtAndReexportsByteIdentically() async throws {
        let store = ExtStore()
        let report = try await BundleImporter().importBundle(store, from: fixture12)
        XCTAssertEqual(report.applied, expectedCounts)
        for (kind, expected) in expectedExt {
            let sidecar = await store.sidecar(kind)
            XCTAssertEqual(sidecar.count, 1, kind.rawValue)
            XCTAssertEqual(try json(try XCTUnwrap(sidecar.values.first)), expected as NSDictionary, kind.rawValue)
        }
        // Id-less kinds are keyed by the SHA-256 of their canonical native line.
        let maybeLink = await store.firstFactLink()
        let link = try XCTUnwrap(maybeLink)
        let linkKeys = await store.sidecar(.factLink).keys
        XCTAssertEqual(Array(linkKeys), [Hashing.sha256Hex(try MemCodec.line(link))])
        let prefKeys = await store.sidecar(.preference).keys
        XCTAssertEqual(Array(prefKeys), [Hashing.sha256Hex("{\"key\":\"theme\",\"value\":\"dark\"}")])
        let entityKeys = await store.sidecar(.entity).keys
        XCTAssertEqual(Array(entityKeys), ["ent_alice"])

        let dir = tmp("re12")
        let m = try await BundleExporter().export(store, to: dir)
        for name in itemFiles + ["CHECKSUMS"] {
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(name)),
                           try Data(contentsOf: fixture12.appendingPathComponent(name)), name)
        }
        let original = try MemCodec.decoder.decode(MemManifest.self, from: Data(contentsOf: fixture12.appendingPathComponent("manifest.json")))
        XCTAssertEqual(m.bundleDigest, original.bundleDigest)
    }

    // MARK: - Exporter rules

    func testRowsAreOrderedByNativeLineNotByMergedLine() async throws {
        let store = ExtStore()
        await store.seed(entity("ent_first", aliases: ["n"]), ext: "{\"aaa\":1}")   // native sorts SECOND
        await store.seed(entity("ent_second", aliases: ["m"]))                     // native sorts FIRST
        let dir = tmp("order")
        _ = try await BundleExporter().export(store, to: dir)
        let lines = String(decoding: try Data(contentsOf: dir.appendingPathComponent("items/entity.jsonl")), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(try json(lines[0])["id"] as? String, "ent_second")
        XCTAssertTrue(lines[1].hasPrefix("{\"aaa\":1,\"aliases\":[\"n\"]"))
    }

    func testEpisodeOnlyStoreKeepsWorkingAndDropsOtherKindsExtSilently() async throws {
        let legacy = EpisodeOnlyStore()
        _ = try await BundleImporter().importBundle(legacy, from: fixture12)        // importExt default: no-op
        let (episodes, withExt, entities) = await legacy.counts()
        XCTAssertEqual(episodes, 11); XCTAssertEqual(withExt, 1); XCTAssertEqual(entities, 2)
        let dir = tmp("legacy")
        let m = try await BundleExporter().export(legacy, to: dir)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("items/episode.jsonl")),
                       try Data(contentsOf: fixture12.appendingPathComponent("items/episode.jsonl")))
        let entityLines = String(decoding: try Data(contentsOf: dir.appendingPathComponent("items/entity.jsonl")), as: UTF8.self)
        XCTAssertFalse(entityLines.contains("x-crm"))                               // documented: not L1-lossless for that kind
        XCTAssertTrue(m.capabilities.contains("ext:all-kinds"))                     // the SDK's claim; the host decides what it keeps
    }
}
