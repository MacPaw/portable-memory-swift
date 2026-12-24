import XCTest
@testable import PortableMemory

/// `Conformance/fixtures/minimal-1.2.mem` — written by `Conformance/minimal/minimal_bundle.py`
/// with the Python standard library alone, no SDK. It is the smallest useful bundle (one
/// episode, one record of a vendor kind, one tombstone) and the recipe for implementers, so
/// this SDK must read it as a valid bundle and write its data files back byte for byte. The
/// Python suite regenerates the fixture from the script and makes the same checks.
final class MinimalBundleTests: XCTestCase {

    private var root: URL {
        // Tests/PortableMemoryTests/<this> → repo root is three levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture: URL { root.appendingPathComponent("Conformance/fixtures/minimal-1.2.mem") }
    private let dataFiles = ["audit/tombstones.jsonl", "items/episode.jsonl", "items/example.note.jsonl"]

    func testTheFixtureIsAValidL0Bundle() {
        let result = BundleValidator().validate(bundle: fixture)
        XCTAssertTrue(result.ok, "\(result.issues)")
        XCTAssertEqual(result.manifest?.format, "1.2.0")
        XCTAssertEqual(result.manifest?.conformanceLevel.rawValue, "L0")
        XCTAssertEqual(result.manifest?.counts, ["episode": 1, "example.note": 1, "tombstone": 1])
        XCTAssertEqual(result.manifest?.capabilities, ["tombstones"])
    }

    func testChecksumsListTheDataFilesOnly() throws {
        let checksums = try String(contentsOf: fixture.appendingPathComponent("CHECKSUMS"), encoding: .utf8)
        let listed = checksums.split(separator: "\n").map { String($0.split(separator: " ").last ?? "") }
        XCTAssertEqual(listed, dataFiles)
        XCTAssertEqual(BundleValidator().validate(bundle: fixture).manifest?.files.map(\.path), dataFiles)
    }

    func testTheFixtureImportsAndReexportsItsDataFilesByteForByte() async throws {
        let store = InMemoryStore()
        _ = try await BundleImporter().importBundle(store, from: fixture)
        let episodes = await store.episodes.keys.sorted()
        XCTAssertEqual(episodes, ["ep_tea"])
        let gone = await store.tombstonedIDs
        XCTAssertEqual(gone, ["ep_old"])                       // applied first: ep_old can never arrive
        let kinds = await store.passthrough.keys.sorted()
        XCTAssertEqual(kinds, ["example.note"])                // a vendor kind, kept verbatim

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minimal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try await BundleExporter().export(store, to: dir)
        for path in dataFiles {   // the standard-library writer emitted exactly the canonical bytes
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(path)),
                           try Data(contentsOf: fixture.appendingPathComponent(path)), path)
        }
    }
}
