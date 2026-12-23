import XCTest
@testable import PortableMemory

/// RFC-0004 (Draft) — digest-addressed tombstones. The draft adds no field: a tombstone names
/// its target by a digest token inside the existing `targetID`. Its compatibility claim (§5)
/// is that a format 1.2 reader — this SDK today — decodes such a tombstone, stores it, and
/// re-exports it byte for byte, signed or not. These tests pin that claim; the Python suite
/// pins the same one and recomputes the draft's test vectors.
final class Rfc0004DraftTests: XCTestCase {

    /// Vector V1 of the RFC: `scope` id, `alg` sha256, kind `episode`, value `ep_01J9X2K7`.
    private let token =
        "digest:id:sha256:000102030405060708090a0b0c0d0e0f:2e4590eb64f0f653ac5286ba56eb70bd922276c1647288c5444b071b1e89ae9b"

    private var rfc: URL {
        // Tests/PortableMemoryTests/<this> → repo root is three levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Spec/rfcs/0004-digest-addressed-tombstones.md")
    }

    private func tmp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rfc4-\(name)-\(UUID().uuidString)")
    }

    private func tombstone() -> Tombstone {
        Tombstone(id: "tomb_d1", op: .delete, targetKind: "episode", targetID: token,
                  deletedAt: Date(timeIntervalSince1970: 1_800_000_000), reason: nil,
                  actor: "actor_7c3f", derived: DerivedRefs())
    }

    private func decoded(_ file: Data) throws -> Tombstone {
        let line = try XCTUnwrap(String(data: file, encoding: .utf8)?.split(separator: "\n").first)
        return try MemCodec.decoder.decode(Tombstone.self, from: Data(line.utf8))
    }

    /// Export a store holding one episode and `tombstone`; import that bundle into a second
    /// store, as an intermediary would; export again.
    private func hop(_ tombstone: Tombstone) async throws -> (before: Data, after: Data, kept: [String]) {
        let first = InMemoryStore()
        await first.seed(ep("ep_keep", "kept"), tombstone)
        let a = tmp("a"), b = tmp("b")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        _ = try await BundleExporter().export(first, to: a)
        XCTAssertTrue(BundleValidator().validate(bundle: a).ok)
        let second = InMemoryStore()
        _ = try await BundleImporter().importBundle(second, from: a)
        _ = try await BundleExporter().export(second, to: b)
        let kept = await second.episodes.keys.sorted()
        return (try Data(contentsOf: a.appendingPathComponent("audit/tombstones.jsonl")),
                try Data(contentsOf: b.appendingPathComponent("audit/tombstones.jsonl")), kept)
    }

    func testTheRfcQuotesTheVectorTheseTestsUse() throws {
        XCTAssertTrue(try String(contentsOf: rfc, encoding: .utf8).contains(token))
    }

    func testA12ReaderStoresAndForwardsADigestAddressedTombstoneByteForByte() async throws {
        let (before, after, kept) = try await hop(tombstone())
        XCTAssertEqual(before, after)
        XCTAssertEqual(kept, ["ep_keep"])   // to a 1.2 reader the token is an id that matches nothing
        XCTAssertEqual(try decoded(after).targetID, token)
    }

    func testASignedDigestAddressedTombstoneStillVerifiesAfterTheHop() async throws {
        let key = PortableSigningKey(rawRepresentation: Data((0..<32).map { UInt8($0) }))
        let (before, after, _) = try await hop(try tombstone().signed(by: key))
        XCTAssertEqual(before, after)
        XCTAssertTrue(try decoded(after).signatureIsValid(trusted: [key.verifyingKey]))
    }
}

private extension InMemoryStore {
    /// Put an episode and a tombstone straight into the store. Calling the protocol's own
    /// `importEpisode` / `applyTombstone` on the concrete actor from async code would pick the
    /// protocol extension's default no-op overload, not the actor's method.
    func seed(_ episode: PortableEpisode, _ tombstone: Tombstone) {
        episodes[episode.id] = episode
        tombstones.append(tombstone)
        tombstonedIDs.insert(tombstone.targetID)
    }
}
