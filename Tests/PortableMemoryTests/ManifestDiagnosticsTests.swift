import XCTest
@testable import PortableMemory

/// A manifest that does not parse is reported in words an implementer can act on. The cases
/// live in `Conformance/vectors/manifest-diagnostics.json` — byte-identical in the Python
/// repository, whose suite asserts the same issues — so both reference validators say the
/// same thing about the same manifest.
final class ManifestDiagnosticsTests: XCTestCase {

    private struct Case: Decodable { let name: String; let manifest: String; let issues: [String] }
    private struct Doc: Decodable { let cases: [Case] }

    private var repoRoot: URL {
        // Tests/PortableMemoryTests/<this> → repo root is three levels up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func cases() throws -> [Case] {
        let url = repoRoot.appendingPathComponent("Conformance/vectors/manifest-diagnostics.json")
        return try JSONDecoder().decode(Doc.self, from: Data(contentsOf: url)).cases
    }

    /// A bundle that holds only this manifest.
    private func bundle(holding manifest: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        return dir
    }

    func testValidatorReportsTheIssuesTheVectorsPin() throws {
        let all = try cases()
        XCTAssertFalse(all.isEmpty, "no vectors loaded")
        for c in all {
            let dir = try bundle(holding: c.manifest)
            defer { try? FileManager.default.removeItem(at: dir) }
            let result = BundleValidator().validate(bundle: dir)
            XCTAssertNil(result.manifest, "case: \(c.name)")
            XCTAssertEqual(result.issues, c.issues, "case: \(c.name)")
            XCTAssertTrue(result.issues.allSatisfy { $0.hasPrefix(ManifestDiagnostics.prefix) },
                          "every issue keeps the message callers match on — case: \(c.name)")
        }
    }

    func testAManifestWithNothingToNameGetsTheBareMessage() throws {
        // The pass only runs after the typed decode failed; when it finds nothing it says what
        // the validator always said rather than nothing at all.
        let url = repoRoot.appendingPathComponent("Conformance/fixtures/sample-1.2.mem/manifest.json")
        XCTAssertEqual(ManifestDiagnostics.issues(for: try Data(contentsOf: url)), [ManifestDiagnostics.prefix])
    }

    func testShippedFixturesAreUnaffected() {
        for name in ["sample.mem", "sample-1.1.mem", "sample-1.2.mem"] {
            let dir = repoRoot.appendingPathComponent("Conformance/fixtures/\(name)")
            let result = BundleValidator().validate(bundle: dir)
            XCTAssertTrue(result.ok, "\(name): \(result.issues)")
            XCTAssertNotNil(result.manifest, name)
        }
    }
}
