import XCTest
@testable import PortableMemory

/// `BundlePath.safeURL` and the three readers that go through it — `BundleValidator`,
/// `BundleImporter` and `OMPAdapter.fromOMP` — wherever the bundle lives.
///
/// A listed file that is not there is reported as missing, and a path that leaves the bundle
/// is refused. Neither answer may depend on how the bundle's own folder is spelled. It once
/// did: Foundation resolves the links in a path only if the path exists, so under a folder
/// whose path changes when it is resolved (below `/private/tmp` on macOS, or reached through
/// a linked folder) a missing file was reported as lying outside the bundle.
final class BundlePathTests: XCTestCase {
    private var fm: FileManager { .default }
    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var fixture: URL { repo.appendingPathComponent("Conformance/fixtures/sample.mem") }

    // MARK: - Helpers

    /// A fresh, empty folder in each kind of place a bundle is read from, removed at teardown:
    /// the temporary directory, whose path Foundation leaves as it is; `/private/tmp`, which
    /// it gives back as `/tmp` (macOS; left out where there is no such folder); and a folder
    /// reached through a link.
    private func locations() throws -> [(name: String, dir: URL)] {
        let tag = "pm-path-\(UUID().uuidString)"
        var parents: [(name: String, dir: URL)] = [("the temporary directory", fm.temporaryDirectory)]
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: "/private/tmp", isDirectory: &isDirectory), isDirectory.boolValue,
           fm.isWritableFile(atPath: "/private/tmp") {
            parents.append(("/private/tmp", URL(fileURLWithPath: "/private/tmp")))
        }
        var result: [(name: String, dir: URL)] = []
        for (name, parent) in parents {
            let dir = parent.appendingPathComponent(tag)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
            result.append((name, dir))
        }
        let base = fm.temporaryDirectory.appendingPathComponent(tag + "-linked")
        try fm.createDirectory(at: base.appendingPathComponent("real"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        try fm.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: base.appendingPathComponent("real"))
        result.append(("a linked folder", base.appendingPathComponent("link")))
        return result
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Replace the file at `url` with a link to a copy of it that lies outside the bundle. The
    /// bytes are the same, so only the path check can refuse it.
    private func replaceWithLink(_ url: URL, copyAt outside: URL) throws {
        try fm.copyItem(at: url, to: outside)
        try fm.removeItem(at: url)
        try fm.createSymbolicLink(at: url, withDestinationURL: outside)
    }

    // MARK: - BundlePath.safeURL

    func testTheLocationsIncludeFoldersWhosePathChangesWhenResolved() throws {
        let places = try locations()
        let changes = Dictionary(uniqueKeysWithValues: places.map { ($0.name, $0.dir.resolvingSymlinksInPath().path != $0.dir.path) })
        XCTAssertNotNil(changes["the temporary directory"])
        XCTAssertEqual(changes["a linked folder"], true)
        #if os(macOS)
        XCTAssertEqual(changes["/private/tmp"], true, "/private/tmp is where the wrong answer was first seen")
        #endif
    }

    func testAFileThatIsNotThereLiesInsideTheRootWhereverTheRootIs() throws {
        for (name, dir) in try locations() {
            let root = dir.appendingPathComponent("root")
            try write("x\n", to: root.appendingPathComponent("present.jsonl"))
            try write("x\n", to: root.appendingPathComponent("sub/present.jsonl"))
            let paths = ["present.jsonl", "sub/present.jsonl", "missing.jsonl", "sub/missing.jsonl", "nodir/missing.jsonl"]
            for path in paths {
                // Returned as the caller spelled it, not in resolved form.
                XCTAssertEqual(BundlePath.safeURL(path, in: root)?.path, root.appendingPathComponent(path).path,
                               "\(path) under \(name)")
            }
        }
    }

    func testAPathThatLeavesTheRootIsRefusedWhereverTheRootIs() throws {
        for (name, dir) in try locations() {
            // The folder next door has a name that begins with the root's own.
            let root = dir.appendingPathComponent("root"), outside = dir.appendingPathComponent("root-next-door")
            try write("x\n", to: root.appendingPathComponent("sub/present.jsonl"))
            try write("secret\n", to: outside.appendingPathComponent("secret.jsonl"))
            /// A link in the root, by the text it holds: a path of its own, or one relative to the root.
            func link(_ name: String, to text: String) throws {
                try fm.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: text)
            }
            try link("out", to: outside.path)                       // a folder link that leaves the root
            try link("out-relative", to: "../root-next-door")
            try link("alias", to: "sub")                            // a folder link that stays inside
            try link("entry.jsonl", to: outside.appendingPathComponent("secret.jsonl").path)
            try link("inner.jsonl", to: "sub/present.jsonl")
            try link("nowhere-out", to: "../gone")                  // leads nowhere, and that outside the root
            try link("nowhere-in", to: "gone")                      // leads nowhere, inside the root
            try link("circle", to: "circle")                        // leads back to itself
            for step in 1...45 {                                    // more links in a row than any system follows
                try link("far-\(step)", to: step < 45 ? "far-\(step + 1)" : "sub")
            }

            let refused = [
                "../root-next-door/secret.jsonl", "/etc/passwd", outside.appendingPathComponent("secret.jsonl").path,
                "entry.jsonl", "inner.jsonl", "nowhere-out", "nowhere-in", "circle",    // the entry itself is a link
                "out/secret.jsonl", "out-relative/secret.jsonl",                        // below a linked folder that leaves the root,
                "out/missing.jsonl", "out-relative/missing.jsonl",                      // there or not
                "nowhere-out/x.jsonl", "nowhere-in/x.jsonl", "circle/x.jsonl",          // below a link that cannot be followed:
                "far-1/present.jsonl",                                                  // no target, a circle, too long a chain
            ]
            for path in refused {
                XCTAssertNil(BundlePath.safeURL(path, in: root), "\(path) under \(name)")
            }
            // A link that stays inside the root is no way out of it, whether or not the file is there.
            for path in ["alias/present.jsonl", "alias/missing.jsonl"] {
                XCTAssertNotNil(BundlePath.safeURL(path, in: root), "\(path) under \(name)")
            }
        }
    }

    // MARK: - The readers

    func testAMissingRecordFileOfAnOMPExportIsReportedAsMissingWhereverTheExportIs() async throws {
        for (name, dir) in try locations() {
            let export = dir.appendingPathComponent("export")
            try OMPAdapter.toOMP(bundle: fixture, outDir: export)
            try fm.removeItem(at: export.appendingPathComponent("memories.jsonl"))
            do {
                _ = try await OMPAdapter.fromOMP(export, outBundle: dir.appendingPathComponent("out.mem"))
                XCTFail("an export without its record file was imported, under \(name)")
            } catch let error as OMPAdapterError {
                guard case .missingFile("memories.jsonl") = error else { XCTFail("\(error), under \(name)"); continue }
            }
        }
    }

    func testALinkedRecordFileOfAnOMPExportIsRefusedWhereverTheExportIs() async throws {
        for (name, dir) in try locations() {
            let export = dir.appendingPathComponent("export")
            try OMPAdapter.toOMP(bundle: fixture, outDir: export)
            try replaceWithLink(export.appendingPathComponent("memories.jsonl"), copyAt: dir.appendingPathComponent("copy.jsonl"))
            do {
                _ = try await OMPAdapter.fromOMP(export, outBundle: dir.appendingPathComponent("out.mem"))
                XCTFail("an export whose record file is a link was imported, under \(name)")
            } catch let error as OMPAdapterError {
                guard case .fileOutsideExport("memories.jsonl") = error else { XCTFail("\(error), under \(name)"); continue }
            }
        }
    }

    func testAMissingListedFileOfABundleIsReportedAsMissingWhereverTheBundleIs() async throws {
        for (name, dir) in try locations() {
            let bundle = dir.appendingPathComponent("bundle.mem")
            try fm.copyItem(at: fixture, to: bundle)
            try fm.removeItem(at: bundle.appendingPathComponent("items/episode.jsonl"))
            XCTAssertEqual(BundleValidator().validate(bundle: bundle).issues, ["listed file missing: items/episode.jsonl"],
                           "under \(name)")
            do {
                _ = try await BundleImporter().importBundle(InMemoryStore(), from: bundle, reembed: false)
                XCTFail("a bundle without a listed file was imported, under \(name)")
            } catch let error as MemImportError {
                guard case .checksumMismatch("items/episode.jsonl (missing)") = error else { XCTFail("\(error), under \(name)"); continue }
            }
        }
    }

    func testALinkedListedFileOfABundleIsRefusedWhereverTheBundleIs() async throws {
        for (name, dir) in try locations() {
            let bundle = dir.appendingPathComponent("bundle.mem")
            try fm.copyItem(at: fixture, to: bundle)
            try replaceWithLink(bundle.appendingPathComponent("items/episode.jsonl"), copyAt: dir.appendingPathComponent("copy.jsonl"))
            XCTAssertEqual(BundleValidator().validate(bundle: bundle).issues, ["path escapes the bundle: items/episode.jsonl"],
                           "under \(name)")
            do {
                _ = try await BundleImporter().importBundle(InMemoryStore(), from: bundle, reembed: false)
                XCTFail("a bundle whose listed file is a link was imported, under \(name)")
            } catch let error as MemImportError {
                guard case .checksumMismatch("items/episode.jsonl (path escapes the bundle)") = error else {
                    XCTFail("\(error), under \(name)"); continue
                }
            }
        }
    }
}
