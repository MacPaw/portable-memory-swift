import XCTest
@testable import PortableMemory

/// A bundle packed as a ZIP archive (`BundleArchive.swift`, `Inflate.swift`).
///
/// Wherever the SDK takes a bundle folder it takes a ZIP archive of one. These tests zip the
/// shared fixtures and expect the answers the folders give; then they hand the reader archives
/// no honest tool writes, built field by field, and expect each one refused in so many words,
/// before anything is unpacked. The cases and the messages are those of the Python suite
/// (`tests/test_archive.py`). The decoder is checked against streams zlib wrote.
final class BundleArchiveTests: XCTestCase {
    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var sample: URL { repo.appendingPathComponent("Conformance/fixtures/sample-1.2.mem") }
    private var small: URL { repo.appendingPathComponent("Conformance/fixtures/sample.mem") }
    private var signed: URL { repo.appendingPathComponent("Conformance/vectors/signed.mem") }
    private var bundles: [URL] { [small, repo.appendingPathComponent("Conformance/fixtures/sample-1.1.mem"), sample, signed] }
    private let noBundle = "no bundle in archive: manifest.json must be at its top level or in its single top-level folder"

    /// A folder of the test's own, removed afterwards.
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("archive-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
        // Whatever a test did — validate, import, convert, be refused half way — the folder
        // an archive was unpacked into is gone.
        XCTAssertEqual(scratchFolders(), [], "a temporary folder was left behind")
    }

    /// The temporary folders this process has unpacked archives into and not removed.
    private func scratchFolders() -> [String] {
        let prefix = "portable-memory-\(ProcessInfo.processInfo.processIdentifier)-"
        let all = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return all.filter { $0.hasPrefix(prefix) }
    }

    // MARK: - Writing archives

    /// Every file under `folder` by its relative path.
    private func filesOf(_ folder: URL) throws -> [String: [UInt8]] {
        let base = folder.resolvingSymlinksInPath().path
        var files: [String: [UInt8]] = [:]
        let walker = FileManager.default.enumerator(atPath: base)
        while let relative = walker?.nextObject() as? String {
            var isFolder: ObjCBool = false
            let path = base + "/" + relative
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            files[relative] = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        }
        return files
    }

    /// One entry of an archive written by hand: every header field a test may want to lie in.
    private struct Raw {
        var name: [UInt8]
        var data: [UInt8]
        var method: Int                 // 0 stored, 8 deflated; anything else is written as it is
        var flags: Int                  // 0x0800: the name is UTF-8
        var external: UInt32            // a regular file, unless a test says otherwise
        var size: Int?                  // the unpacked size the headers declare
        var localName: [UInt8]?         // the name in the entry's own header, when it differs
        var packed: [UInt8]?            // the bytes in the archive, when a test brings its own

        init(_ name: String, _ data: [UInt8] = [], method: Int = 0, flags: Int = 0x0800,
             external: UInt32 = 0o100644 << 16, size: Int? = nil, localName: String? = nil, packed: [UInt8]? = nil) {
            self.init(bytes: Array(name.utf8), data, method: method, flags: flags, external: external,
                      size: size, localName: localName, packed: packed)
        }

        init(bytes name: [UInt8], _ data: [UInt8] = [], method: Int = 0, flags: Int = 0x0800,
             external: UInt32 = 0o100644 << 16, size: Int? = nil, localName: String? = nil, packed: [UInt8]? = nil) {
            self.name = name
            self.data = data
            self.method = method
            self.flags = flags
            self.external = external
            self.size = size
            self.localName = localName.map { Array($0.utf8) }
            self.packed = packed
        }
    }

    /// Bits for a DEFLATE stream: numbers least significant bit first, code words most.
    private struct BitWriter {
        private(set) var bytes: [UInt8] = []
        private var buffer: UInt64 = 0
        private var count = 0

        mutating func put(_ value: Int, _ bits: Int) {
            buffer |= UInt64(value) << UInt64(count)
            count += bits
            while count >= 8 {
                bytes.append(UInt8(buffer & 0xFF))
                buffer >>= 8
                count -= 8
            }
        }

        mutating func code(_ value: Int, _ bits: Int) {
            for bit in stride(from: bits - 1, through: 0, by: -1) { put((value >> bit) & 1, 1) }
        }

        /// One block of literals in the fixed code (RFC 1951 §3.2.6).
        mutating func literals(_ data: [UInt8], isLast: Bool) {
            put(isLast ? 1 : 0, 1)
            put(1, 2)
            for byte in data {
                if byte < 144 { code(0x30 + Int(byte), 8) } else { code(0x190 + Int(byte) - 144, 9) }
            }
            code(0, 7)
        }

        mutating func finish() -> [UInt8] {
            if count > 0 { put(0, 8 - count) }
            return bytes
        }
    }

    /// DEFLATE without the compression: literals in the fixed code. Real code words for the
    /// decoder to read, from any bytes, without a compressor in the test target.
    private func deflated(_ data: [UInt8]) -> [UInt8] {
        var writer = BitWriter()
        writer.literals(data, isLast: true)
        return writer.finish()
    }

    /// DEFLATE as stored blocks (§3.2.4) of at most 65,535 bytes — for data too long to spell
    /// out bit by bit.
    private func storedBlocks(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var at = 0
        repeat {
            let count = min(65_535, data.count - at)
            out.append(at + count == data.count ? 1 : 0)
            out += [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)]
            out += data[at..<at + count]
            at += count
        } while at < data.count
        return out
    }

    private func le(_ value: UInt64, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) }
    }

    /// A ZIP archive, field by field (PKWARE APPNOTE 4.3). A record's signature is appended on
    /// its own: Swift 6.1 gives up on a chain of five `+` that begins with an array literal.
    private func rawZip(_ entries: [Raw], comment: [UInt8] = [], count: Int? = nil, disk: Int = 0,
                        zip64: Bool = false, streamed: Bool = false) -> [UInt8] {
        var body: [UInt8] = [], directory: [UInt8] = []
        for entry in entries {
            let local = entry.localName ?? entry.name
            let packed = entry.packed ?? (entry.method == 8 ? deflated(entry.data) : entry.data)
            let crc = UInt64(CRC32.checksum(entry.data))
            let size = UInt64(entry.size ?? entry.data.count)
            let offset = UInt64(body.count)
            let flags = UInt64(entry.flags | (streamed ? 0x0008 : 0))
            body += [0x50, 0x4B, 0x03, 0x04]
            body += le(20, 2) + le(flags, 2) + le(UInt64(entry.method), 2) + le(0, 2) + le(0x21, 2)
            // Written to a pipe, an entry's sizes come after its data.
            body += streamed ? le(0, 12) : le(crc, 4) + le(UInt64(packed.count), 4) + le(size, 4)
            body += le(UInt64(local.count), 2) + le(0, 2) + local + packed
            if streamed {
                body += [0x50, 0x4B, 0x07, 0x08]
                body += le(crc, 4) + le(UInt64(packed.count), 4) + le(size, 4)
            }
            // In ZIP64 every field that can move to the extra field does.
            let extra = zip64 ? le(1, 2) + le(24, 2) + le(size, 8) + le(UInt64(packed.count), 8) + le(offset, 8) : []
            directory += [0x50, 0x4B, 0x01, 0x02]
            directory += le(0x031E, 2) + le(zip64 ? 45 : 20, 2) + le(flags, 2)
            directory += le(UInt64(entry.method), 2) + le(0, 2) + le(0x21, 2) + le(crc, 4)
            directory += le(zip64 ? 0xFFFF_FFFF : UInt64(packed.count), 4) + le(zip64 ? 0xFFFF_FFFF : size, 4)
            directory += le(UInt64(entry.name.count), 2) + le(UInt64(extra.count), 2) + le(0, 2) + le(0, 2) + le(0, 2)
            directory += le(UInt64(entry.external), 4) + le(zip64 ? 0xFFFF_FFFF : offset, 4) + entry.name + extra
        }
        let total = UInt64(count ?? entries.count)
        var end: [UInt8] = []
        if zip64 {
            end += [0x50, 0x4B, 0x06, 0x06]
            end += le(44, 8) + le(0x031E, 2) + le(45, 2) + le(0, 4) + le(0, 4)
            end += le(total, 8) + le(total, 8) + le(UInt64(directory.count), 8) + le(UInt64(body.count), 8)
            end += [0x50, 0x4B, 0x06, 0x07]
            end += le(0, 4) + le(UInt64(body.count + directory.count), 8) + le(1, 4)
            end += [0x50, 0x4B, 0x05, 0x06]
            end += le(0, 2) + le(0, 2) + le(0xFFFF, 2) + le(0xFFFF, 2)
            end += le(0xFFFF_FFFF, 4) + le(0xFFFF_FFFF, 4)
        } else {
            end += [0x50, 0x4B, 0x05, 0x06]
            end += le(UInt64(disk), 2) + le(UInt64(disk), 2) + le(total, 2) + le(total, 2)
            end += le(UInt64(directory.count), 4) + le(UInt64(body.count), 4)
        }
        return body + directory + end + le(UInt64(comment.count), 2) + comment
    }

    /// A bundle folder as hand-written entries, for a test to add its own to.
    private func entries(of folder: URL? = nil, top: String = "", method: Int = 8) throws -> [Raw] {
        try filesOf(folder ?? small).sorted { $0.key < $1.key }.map { Raw(top + $0.key, $0.value, method: method) }
    }

    private func write(_ bytes: [UInt8], _ name: String = "bundle.zip") throws -> URL {
        let url = work.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    /// Why the reader refuses the archive. The test fails if it does not.
    private func refusal(_ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let url = try write(bytes)
        do {
            try BundleArchive.open(url).close()
        } catch let refused as MemArchiveError {
            return refused.description
        }
        XCTFail("the archive was not refused", file: file, line: line)
        return ""
    }

    private func validate(_ bytes: [UInt8]) throws -> BundleValidator.Result {
        BundleValidator().validate(bundle: try write(bytes))
    }

    /// Runs `body` with other limits, and puts the old ones back.
    private func withLimits(file: Int? = nil, entries: Int? = nil, total: Int? = nil, _ body: () throws -> Void) rethrows {
        let old = (MemLimits.maxFileBytes, MemLimits.maxArchiveEntries, MemLimits.maxArchiveBytes)
        defer { (MemLimits.maxFileBytes, MemLimits.maxArchiveEntries, MemLimits.maxArchiveBytes) = old }
        MemLimits.maxFileBytes = file ?? old.0
        MemLimits.maxArchiveEntries = entries ?? old.1
        MemLimits.maxArchiveBytes = total ?? old.2
        try body()
    }

    private func hex(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }

    /// SplitMix64: a small generator with a seed, so that a failure can be had again.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: - An archive of a bundle reads like the bundle

    func testZippedFixtureValidatesLikeItsFolder() throws {
        for folder in bundles {
            for top in ["", "my-memory.mem/"] {
                for method in [8, 0] {
                    let fromFolder = BundleValidator().validate(bundle: folder)
                    let fromArchive = try validate(rawZip(try entries(of: folder, top: top, method: method)))
                    let what = "\(folder.lastPathComponent) \(top.isEmpty ? "at top level" : "in one folder") method \(method)"
                    XCTAssertTrue(fromFolder.ok && fromArchive.ok, "\(what): \(fromArchive.issues)")
                    XCTAssertEqual(try fromArchive.manifest.map(MemCodec.line), try fromFolder.manifest.map(MemCodec.line), what)
                }
            }
        }
    }

    /// `sample.mem` as Python's `zipfile` writes it — deflated by zlib, the bundle at the
    /// archive's top level. The reader shares no code with either.
    func testAnArchiveWrittenByZipfileUnpacksToTheBundleSOwnFiles() throws {
        let archive = try write([UInt8](Data(base64Encoded: Self.sampleMemFromZipfile, options: .ignoreUnknownCharacters)!))
        XCTAssertTrue(BundleValidator().validate(bundle: archive).ok)

        let opened = try BundleArchive.open(archive)
        XCTAssertEqual(try filesOf(opened.folder), try filesOf(small))
        // The permissions come back as an NSNumber on Apple platforms and as a plain integer elsewhere.
        let raw = try FileManager.default.attributesOfItem(atPath: opened.folder.path)[.posixPermissions]
        let mode = (raw as? NSNumber)?.intValue ?? (raw as? any BinaryInteger).map { Int($0) }
        XCTAssertEqual(mode.map { $0 & 0o077 }, 0, "private to this user")
        XCTAssertEqual(scratchFolders().count, 1)
        opened.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.folder.path))

        // A folder is handed back as it is, and a path that does not exist is still a missing manifest.
        XCTAssertEqual(try BundleArchive.open(small).folder, small)
        XCTAssertEqual(BundleValidator().validate(bundle: work.appendingPathComponent("nowhere.zip")).issues, ["manifest.json missing"])
    }

    func testSignatureIsCheckedThroughAnArchive() throws {
        struct Key: Decodable { let publicKeyHex: String }
        let key = try JSONDecoder().decode(Key.self, from: Data(contentsOf: signed.deletingLastPathComponent().appendingPathComponent("signing-test-key.json")))
        let trusted = PortableVerifyingKey(rawRepresentation: Data(hex(key.publicKeyHex)))
        let archive = try write(rawZip(try entries(of: signed, top: "signed.mem/")))
        XCTAssertTrue(BundleValidator().validate(bundle: archive, trustedKeys: [trusted]).ok)
        XCTAssertEqual(BundleValidator().validate(bundle: archive, trustedKeys: [PortableSigningKey().verifyingKey]).issues,
                       ["manifest signature invalid or not signed by a trusted key"])
    }

    func testImportFromAnArchiveIsTheImportFromItsFolder() async throws {
        let archive = try write(rawZip(try entries(of: sample, top: "sample-1.2.mem/")))
        let fromFolder = InMemoryStore(), fromArchive = InMemoryStore()
        let report = try await BundleImporter().importBundle(fromFolder, from: sample)
        let sameReport = try await BundleImporter().importBundle(fromArchive, from: archive)
        XCTAssertEqual(try MemCodec.line(sameReport), try MemCodec.line(report))
        XCTAssertEqual(report.applied["episode"], 11)

        func streams(_ store: InMemoryStore, _ name: String) async throws -> [String: [UInt8]] {
            let out = work.appendingPathComponent(name)
            _ = try await BundleExporter().export(store, to: out)
            return try filesOf(out).filter { $0.key != "manifest.json" }
        }
        let a = try await streams(fromArchive, "a.mem"), f = try await streams(fromFolder, "f.mem")
        XCTAssertEqual(a, f)
        XCTAssertFalse(a.isEmpty)
    }

    func testWhatToolsPutInAnArchiveBesidesTheBundle() throws {
        // macOS: a __MACOSX folder beside the content, and .DS_Store.
        let fork: [UInt8] = [0x00, 0x05, 0x16, 0x07]
        let mac = try entries(of: sample, top: "my.mem/")
            + [Raw("__MACOSX/._my.mem", fork), Raw("__MACOSX/my.mem/._manifest.json", fork), Raw(".DS_Store", Array("Bud1".utf8))]
        XCTAssertTrue(try validate(rawZip(mac)).ok)
        let opened = try BundleArchive.open(try write(rawZip(try entries(of: sample) + [Raw("__MACOSX/._manifest.json", fork)])))
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.folder.appendingPathComponent("__MACOSX").path))
        opened.close()
        // Files of the exporter's own beside the manifest — as in a folder, they are not the validator's business.
        let more = try entries(of: sample) + [Raw("README.txt", Array("hello".utf8)), Raw("memories.json", Array("[]".utf8))]
        XCTAssertTrue(try validate(rawZip(more)).ok)
        // Entries for the folders themselves, as `zip -r` writes them.
        let folders = [Raw("my.mem/"), Raw("my.mem/items/"), Raw("my.mem/audit/")] + (try entries(top: "my.mem/"))
        XCTAssertTrue(try validate(rawZip(folders)).ok)
        // A comment after the end record — even one that holds the bytes of an end record: the
        // real one is the one whose comment runs to the end of the file.
        let comment: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18) + Array(" exported for you".utf8)
        XCTAssertTrue(try validate(rawZip(try entries(of: sample), comment: comment)).ok)
        // Written to a pipe, an entry's sizes come after its data; the directory still has them.
        XCTAssertTrue(try validate(rawZip(try entries(of: sample), streamed: true)).ok)
        // The records an archive past 4 GiB or 65,535 entries has.
        XCTAssertTrue(try validate(rawZip(try entries(of: sample, top: "my.mem/"), zip64: true)).ok)
    }

    func testConvertingAnArchiveIsConvertingItsFolder() throws {
        let archive = try write(rawZip(try entries(of: sample, top: "sample-1.2.mem/")))
        let out = work.appendingPathComponent("omp")
        try OMPAdapter.toOMP(bundle: archive, outDir: out)
        XCTAssertEqual(try filesOf(out), try filesOf(repo.appendingPathComponent("Conformance/fixtures/omp/sample-1.2")))
        XCTAssertEqual(try OMPAdapter.memoryObjects(bundle: archive).memories.count, 24)
    }

    // MARK: - Paths

    func testAPathThatCouldLeaveTheFolderIsRefused() throws {
        let cases: [(name: String, shown: String)] = [
            ("../evil.txt", "../evil.txt"),
            ("items/../../evil.txt", "items/../../evil.txt"),
            ("/tmp/evil.txt", "/tmp/evil.txt"),
            ("C:/evil.txt", "C:/evil.txt"),
            ("items\\..\\evil.txt", "items\\..\\evil.txt"),
            ("./evil.txt", "./evil.txt"),
            ("items//evil.txt", "items//evil.txt"),
            ("~/evil.txt", "~/evil.txt"),
            ("items/evil\n\u{1B}[2J.txt", "items/evil??[2J.txt"),
            // To `String`, a slash and the accent after it are one character; to the file system
            // they are a slash and a name.
            ("../\u{301}evil.txt", "../\u{301}evil.txt"),
            ("..", ".."),
            ("", ""),
        ]
        let inbox = work.appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        for (name, shown) in cases {
            let archive = inbox.appendingPathComponent("bundle.zip")
            try Data(rawZip(try entries() + [Raw(name, Array("gotcha".utf8))])).write(to: archive)
            XCTAssertThrowsError(try BundleArchive.open(archive), shown) {
                XCTAssertEqual(($0 as? MemArchiveError)?.description, "unsafe path in archive: \(shown)")
            }
            // Refused on its directory: nothing was unpacked, here or anywhere near.
            XCTAssertEqual(scratchFolders(), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["inbox"])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), ["bundle.zip"])
        }
    }

    func testATraversalArchiveIsRefusedEverywhere() async throws {
        let archive = try write(rawZip(try entries() + [Raw("../evil.txt", Array("gotcha".utf8))]))
        let message = "unsafe path in archive: ../evil.txt"

        let result = BundleValidator().validate(bundle: archive)
        XCTAssertFalse(result.ok)
        XCTAssertNil(result.manifest)
        XCTAssertEqual(result.issues, [message])

        let store = InMemoryStore()
        do {
            _ = try await BundleImporter().importBundle(store, from: archive)
            XCTFail("the archive was imported")
        } catch {
            XCTAssertEqual(error as? MemArchiveError, MemArchiveError(message))
            XCTAssertEqual("\(error)", message)
        }
        let episodes = await store.episodeCount(), tombstones = await store.tombstones.count
        XCTAssertEqual([episodes, tombstones], [0, 0])

        XCTAssertThrowsError(try OMPAdapter.toOMP(bundle: archive, outDir: work.appendingPathComponent("omp"))) {
            XCTAssertEqual("\($0)", message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }

    func testOtherThingsAPathMayNotBe() throws {
        let link = Raw("latest", Array("items/episode.jsonl".utf8), external: 0o120777 << 16)
        XCTAssertEqual(try refusal(rawZip(try entries() + [link])), "symbolic link in archive: latest")
        XCTAssertEqual(try refusal(rawZip(try entries() + [Raw("manifest.json", Array("{}".utf8))])),
                       "duplicate path in archive: manifest.json")
        XCTAssertEqual(try refusal(rawZip(try entries() + [Raw("manifest.json/")])), "duplicate path in archive: manifest.json/")
        let notUTF8 = Raw(bytes: Array("items/".utf8) + [0xFF, 0xFE] + Array(".jsonl".utf8), Array("{}".utf8))
        XCTAssertEqual(try refusal(rawZip(try entries() + [notUTF8])), "archive entry name is not UTF-8")
        let long = Raw("items/" + String(repeating: "a", count: 1019), Array("{}".utf8))
        XCTAssertEqual(try refusal(rawZip(try entries() + [long])), "path too long in archive (limit 1024 bytes)")
        // A file where the bundle needs a folder is found while unpacking.
        XCTAssertEqual(try refusal(rawZip(try entries() + [Raw("items", Array("not a folder".utf8))])),
                       "duplicate path in archive: items")
    }

    /// Unusual, but a name like any other to a file system — and so to both SDKs.
    func testANameMayStartWithACombiningCharacter() throws {
        for name in ["\u{301}x.txt", "notes/\u{301}x.txt", "\u{200D}x.txt"] {
            XCTAssertTrue(try validate(rawZip(try entries() + [Raw(name, [0x78])])).ok, name)
        }
        let inside = try entries(top: "my.mem/") + [Raw("my.mem/\u{301}x.txt", [0x78])]
        XCTAssertTrue(try validate(rawZip(inside)).ok)
    }

    /// An entry's own header is read, then its file is made, then its bytes are read — in both
    /// SDKs, so both describe an entry that is wrong twice over in the same words.
    func testAnEntryWrongInTwoWaysIsNamedForTheFirstOneMet() throws {
        let inTheWay = [Raw("x/y.txt", [0x31]), Raw("x", [0x32], localName: "z")]
        XCTAssertEqual(try refusal(rawZip(try entries() + inTheWay)),
                       "damaged ZIP archive: entry does not match the directory: x")
        let name = "items/" + String(repeating: "n", count: 300)        // no file system takes a name this long
        let lying = Raw(name, [UInt8](repeating: 0, count: 100), method: 8, size: 1)
        XCTAssertEqual(try refusal(rawZip(try entries() + [lying])), "cannot unpack archive entry: \(name)")
    }

    /// Folders inside folders, two hundred deep: the temporary folder still goes (`tearDown`
    /// looks for what is left).
    func testADeeplyNestedArchiveIsRemovedAllTheSame() throws {
        let deep = Raw(String(repeating: "d/", count: 200) + "f.txt", [0x78])
        XCTAssertTrue(try validate(rawZip(try entries() + [deep])).ok)
    }

    // MARK: - Limits

    func testAnEntryOverTheFileLimitIsRefused() throws {
        let bundle = try entries(method: 0)     // stored: packed and unpacked sizes are one number
        let limit = bundle.map(\.data.count).max()!
        try withLimits(file: limit) {
            XCTAssertTrue(try validate(rawZip(bundle)).ok, "at the limit")
            let message = "archive entry exceeds size limit: embeddings/big.vec (limit \(limit) bytes)"
            let big = Raw("embeddings/big.vec", [UInt8](repeating: 0, count: limit + 1), method: 8)
            XCTAssertEqual(try refusal(rawZip(bundle + [big])), message)
            // The packed size counts as well: it is what the reader would have to read.
            let packed = Raw("embeddings/big.vec", [UInt8](repeating: 7, count: limit + 1), size: 1)
            XCTAssertEqual(try refusal(rawZip(bundle + [packed])), message)
            XCTAssertEqual(try validate(rawZip(bundle + [big])).issues, [message])
        }
    }

    /// The size in a header is a claim; the limits were checked against it, so it is enforced.
    func testAnEntryThatUnpacksToMoreThanItDeclaresIsStopped() throws {
        let zeros = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        let bomb = Raw("items/zeros.jsonl", zeros, method: 8, size: 64, packed: storedBlocks(zeros))
        XCTAssertEqual(try refusal(rawZip(try entries() + [bomb])), "archive entry is larger than it declares: items/zeros.jsonl")
        let short = Raw("items/zeros.jsonl", [UInt8](repeating: 0, count: 64), method: 8, size: 4096)
        XCTAssertEqual(try refusal(rawZip(try entries() + [short])),
                       "damaged ZIP archive: entry is shorter than it declares: items/zeros.jsonl")
        let stored = Raw("items/zeros.jsonl", [UInt8](repeating: 0, count: 64), size: 4096)
        XCTAssertEqual(try refusal(rawZip(try entries() + [stored])),
                       "damaged ZIP archive: stored entry declares two sizes: items/zeros.jsonl")
    }

    func testTooManyEntriesAreRefused() throws {
        let many = [Raw("manifest.json", Array("{}".utf8))] + (0..<MemLimits.maxArchiveEntries).map { Raw("items/kind\($0).jsonl") }
        XCTAssertEqual(try refusal(rawZip(many)), "too many entries in archive (limit 10000)")

        let bundle = try entries()
        try withLimits(entries: bundle.count) {
            XCTAssertTrue(try validate(rawZip(bundle)).ok, "at the limit")
            let message = "too many entries in archive (limit \(bundle.count))"
            let oneMore = bundle + [Raw("items/one-more.jsonl")]
            XCTAssertEqual(try refusal(rawZip(oneMore)), message)
            // The count in the end record is a claim as well: the directory itself is walked.
            XCTAssertEqual(try refusal(rawZip(oneMore, count: 1)), message)
            XCTAssertEqual(try validate(rawZip(oneMore)).issues, [message])
        }
        XCTAssertEqual(try refusal(rawZip(bundle, count: 1)), "damaged ZIP archive: its directory does not match its end record")
    }

    func testAnArchiveOverTheTotalLimitIsRefused() throws {
        let bundle = try entries()
        let total = bundle.map(\.data.count).reduce(0, +)
        try withLimits(total: total) {
            XCTAssertTrue(try validate(rawZip(try entries(method: 0))).ok, "at the limit")
            let message = "archive exceeds size limit (limit \(total) bytes)"
            XCTAssertEqual(try refusal(rawZip(bundle + [Raw("items/one-more.jsonl", Array("{".utf8), method: 8)])), message)
            // Packed bytes add up too: a thousand entries that unpack to nothing are still a thousand to read.
            let hollow = (0..<1000).map { Raw("items/kind\($0).jsonl", [UInt8](repeating: 0, count: total / 500), size: 0) }
            XCTAssertEqual(try refusal(rawZip(try entries(method: 0) + hollow)), message)
        }
    }

    func testALimitBelowZeroIsALimitOfZero() throws {
        try withLimits(entries: -1) {
            XCTAssertEqual(try refusal(rawZip([])), noBundle)
            XCTAssertEqual(try refusal(rawZip(try entries())), "too many entries in archive (limit 0)")
        }
        try withLimits(file: -1) {
            XCTAssertEqual(try refusal(rawZip(try entries())), "archive entry exceeds size limit: CHECKSUMS (limit 0 bytes)")
        }
        try withLimits(total: -1) {
            XCTAssertEqual(try refusal(rawZip(try entries())), "archive exceeds size limit (limit 0 bytes)")
        }
    }

    // MARK: - Not an archive of a bundle

    func testAFileThatIsNoArchive() throws {
        let notAZip = "not a bundle: the path is a file, and it is not a ZIP archive"
        XCTAssertEqual(try refusal(Array("[2026-01-01] - a note\n".utf8)), notAZip)
        XCTAssertEqual(try refusal([]), notAZip)
        XCTAssertEqual(try validate(Array("[2026-01-01] - a note\n".utf8)).issues, [notAZip])
        let whole = rawZip(try entries())
        XCTAssertEqual(try refusal(Array(whole[..<(whole.count / 2)])), "damaged ZIP archive: no end record (is the file complete?)")
    }

    func testAnArchiveWithoutABundleInTheExpectedPlace() throws {
        let twoFolders = try entries(top: "a.mem/") + entries(top: "b.mem/")
        let besideAFile = try entries(top: "a.mem/") + [Raw("notes.txt", Array("hello".utf8))]
        let tooDeep = try entries(top: "exports/a.mem/")
        let noManifest = try entries(top: "a.mem/").filter { $0.name != Array("a.mem/manifest.json".utf8) }
        for archive in [twoFolders, besideAFile, tooDeep, noManifest, []] {
            XCTAssertEqual(try refusal(rawZip(archive)), noBundle)
        }
    }

    func testWhatThisReaderDoesNotRead() throws {
        let secret = Raw("items/secret.jsonl", [UInt8](repeating: 0, count: 24), flags: 0x0801)
        XCTAssertEqual(try refusal(rawZip(try entries() + [secret])), "unsupported ZIP archive: encrypted entry: items/secret.jsonl")
        let packed = Raw("items/packed.jsonl", Array("BZh9".utf8), method: 12)
        XCTAssertEqual(try refusal(rawZip(try entries() + [packed])), "unsupported ZIP archive: compression method 12: items/packed.jsonl")
        XCTAssertEqual(try refusal(rawZip(try entries(), disk: 1)), "unsupported ZIP archive: it spans several disks")
    }

    func testDamageIsReportedAsDamage() throws {
        var stored = rawZip(try entries(method: 0))
        let format = Array("\"format\"".utf8)
        let at = stored.indices.first { stored[$0...].starts(with: format) }!
        stored[at] = UInt8(ascii: "X")
        XCTAssertEqual(try refusal(stored), "damaged ZIP archive: CRC-32 mismatch: manifest.json")

        // No DEFLATE block starts with a block type of 3.
        let garbage = Raw("items/garbage.jsonl", [1, 2, 3], method: 8, packed: [0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(try refusal(rawZip(try entries() + [garbage])), "damaged ZIP archive: compressed data is corrupt: items/garbage.jsonl")

        let renamed = Raw("items/a.jsonl", Array("{}".utf8), localName: "items/b.jsonl")
        XCTAssertEqual(try refusal(rawZip(try entries() + [renamed])), "damaged ZIP archive: entry does not match the directory: items/a.jsonl")

        // A directory that says an entry starts where the file has already ended.
        var whole = rawZip(try entries())
        let last = whole.indices.last { whole[$0...].starts(with: [0x50, 0x4B, 0x01, 0x02]) }!
        whole.replaceSubrange(last + 42..<last + 46, with: le(UInt64(whole.count), 4))
        XCTAssertEqual(try refusal(whole), "damaged ZIP archive: a record points outside the file")
    }

    /// Whatever is done to an archive, the reader unpacks it or refuses it — the importer and
    /// the validator rely on `MemArchiveError` being the only way out.
    func testNoArchiveMakesTheReaderFailAnyOtherWay() throws {
        var random = Seeded(state: 20261218)
        let whole = [rawZip(try entries(top: "m.mem/")), rawZip(try entries(), zip64: true),
                     [UInt8](Data(base64Encoded: Self.sampleMemFromZipfile, options: .ignoreUnknownCharacters)!)]
        var refused = 0
        for round in 0..<600 {
            var data = whole[round % whole.count]
            switch Int.random(in: 0..<4, using: &random) {
            case 0:     // flip a few bits
                for _ in 0..<Int.random(in: 1...6, using: &random) {
                    data[Int.random(in: 0..<data.count, using: &random)] ^= 1 << UInt8.random(in: 0..<8, using: &random)
                }
            case 1:     // cut it short
                data.removeSubrange(Int.random(in: 0..<data.count, using: &random)...)
            case 2:     // all ones in a field
                let at = Int.random(in: 0..<data.count - 4, using: &random)
                for index in at..<at + (Bool.random(using: &random) ? 2 : 4) { data[index] = 0xFF }
            default:    // noise where the records are
                let at = Int.random(in: 0..<data.count, using: &random)
                for index in at..<min(at + 16, data.count) { data[index] = UInt8.random(in: 0...255, using: &random) }
            }
            do {
                let opened = try BundleArchive.open(try write(data, "fuzz.zip"))
                _ = BundleValidator().validate(bundle: opened.folder)
                opened.close()
            } catch is MemArchiveError {
                refused += 1
            }
        }
        XCTAssertTrue(300 < refused && refused < 600, "\(refused)")     // most damage is caught here; the rest is the validator's
    }

    // MARK: - The decoder

    /// Streams written by zlib 1.2.12 (`zlib.compressobj(level, DEFLATED, -15, 9, strategy)`),
    /// one for each thing a DEFLATE stream can do.
    func testInflateDecodesWhatZlibWrote() throws {
        func noise(_ count: Int) -> [UInt8] {      // eight letters, in an order no pattern explains
            var x = 20261218
            return (0..<count).map { _ in
                x = (x &* 1103515245 &+ 12345) & 0x7FFF_FFFF
                return Array("abcdefgh".utf8)[(x >> 16) % 8]
            }
        }
        let block = (0..<64).map { UInt8(($0 * 7 + 3) & 0xFF) }
        let zeros = { (count: Int) in [UInt8](repeating: 0, count: count) }
        let memory = Array("portable memory ".utf8)
        let vectors: [(name: String, plain: [UInt8], crc: UInt32, packed: String)] = [
            ("an empty stream", [], 0x0000_0000, "0300"),
            ("a stored block", Array("plain bytes".utf8), 0x715C_AFCB, "010b00f4ff706c61696e206279746573"),
            ("the fixed code, with matches", Array(repeating: Array("abc".utf8), count: 100).flatMap { $0 }, 0xD0C4_B884,
             "4b4c4a4e1c45c42100"),
            ("a match that overlaps what it writes", zeros(1000), 0x060B_1780, "63601805a360140c770000"),
            ("a match 32,768 bytes back", block + zeros(32768 - 64) + block, 0x421B_9FD9,
             "edc1b18a01000000d02b6550066550066550066550066550066550862b83322883ba4119944119944119944119944119d40dca60"
             + "b3d96c369bcd6673ff71bdf702a1482c91cae40aa54aedbbd9eef606a3c96cb1daec0ec7f3e57abb3f9eaff727188ec693e96c"
             + "be58aed61badce4f7f389ece97ebedfef7f40500000000000000000000000000000000000000000000000000000000000000ff"
             + "402014892552995ca154a97d37dbddde6034992d569bdde178be5c6ff7c7f3f5fe04c3d178329dcd17cbd57aa3d5f9e90fc7d3"
             + "f972bdddff9efe00"),
            ("blocks cut by flushes", Array(repeating: memory, count: 40).flatMap { $0 }, 0x5C32_4156,
             "2ac82f2a494cca4955c84dcdcd2faa5428a0011f000000ffff1a317c00000000ffff2baa5428c82f2a494cca4955c84dcdcd2f1a"
             + "e513e20300"),
            ("a dynamic code, literals only", noise(400), 0xFBB3_EE37,
             "05c1070100000c02a0ac3a5fff04831320ab1dafbcba34abac4b91e05a77d16c752a8a433c11025ca16e2f53b39ee1ab61e640f0"
             + "0ec09936427be9a4f0629dbb6d4b3a88a4e7932c16064ba7f6b1223c992b6ac125ab655086245605557708a772027ac6198760"
             + "ba0cc79c8a85b75d27f8aeb922b44f2577149363dc837250a5ba9e241b09e15bdd46b96be743c9123cd43e726a065d24b5f128"
             + "33828dba6d03504c6038a6a62c1e38b70f"),
            ("a dynamic code, with matches", Array(repeating: noise(64), count: 9).flatMap { $0 } + Array(repeating: memory, count: 7).flatMap { $0 },
             0x6B85_E2BA,
             "edcbc10d80300c03c055ba9a9338ce83aaa8e2c3f664095e20f963cbe70104432a737528a329b2542964c2d55b6514fb5521088e"
             + "6485a129fdf79ff6e7da17ece0989c6bdfe3edfe00"),
        ]
        for vector in vectors {
            XCTAssertEqual(CRC32.checksum(vector.plain), vector.crc, vector.name)
            let packed = hex(vector.packed)
            XCTAssertEqual(try Inflate.decode(packed, limit: vector.plain.count), vector.plain, vector.name)
            XCTAssertEqual(try Inflate.decode(packed + [0xDE, 0xAD], limit: 1 << 20), vector.plain, "\(vector.name): bytes after the stream")
            guard !vector.plain.isEmpty else { continue }
            XCTAssertThrowsError(try Inflate.decode(packed, limit: vector.plain.count - 1), vector.name) {
                XCTAssertEqual($0 as? Inflate.Failure, .tooLarge)
            }
            XCTAssertThrowsError(try Inflate.decode(Array(packed.dropLast(2)), limit: 1 << 20), "\(vector.name): cut short") {
                XCTAssertEqual($0 as? Inflate.Failure, .corrupt)
            }
        }
        XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)       // the check value of CRC-32
        // And the test's own writers, which the archives above were made with.
        let everyByte = (0..<600).map { UInt8($0 % 256) }
        XCTAssertEqual(try Inflate.decode(deflated(everyByte), limit: 600), everyByte)
        let long = (0..<140_000).map { UInt8($0 % 251) }
        XCTAssertEqual(try Inflate.decode(storedBlocks(long), limit: 140_000), long)
    }

    func testInflateRefusesWhatIsNotAStream() {
        let corrupt: [(String, String)] = [
            ("no input", ""),
            ("block type 3", "07"),
            ("a stored block whose length and its complement disagree", "010100fdff41"),
            ("a stored block longer than the input", "010500faff4142"),
            ("a match that reaches back before the start", "030200"),
            ("a dynamic block and nothing after", "05"),
        ]
        for (what, stream) in corrupt {
            XCTAssertThrowsError(try Inflate.decode(hex(stream), limit: 1 << 20), what) {
                XCTAssertEqual($0 as? Inflate.Failure, .corrupt, what)
            }
        }
    }

    /// A stream can be longer than the limit and invalid further on. Which is reported is what
    /// zlib reports when asked for one byte more than the limit — the Python SDK's answer.
    func testAStreamThatIsTooLargeAndCorruptHasOneReason() {
        func stream(_ build: (inout BitWriter) -> Void) -> [UInt8] {
            var writer = BitWriter()
            build(&writer)
            return writer.finish()
        }
        func reason(_ stream: [UInt8], limit: Int) -> Inflate.Failure? {
            do { _ = try Inflate.decode(stream, limit: limit) } catch { return error as? Inflate.Failure }
            return nil
        }
        let ab = Array("ab".utf8)
        // Two bytes where one was declared, and then a block of a type there is not: the bad
        // block needs no room, so it is seen.
        let thenBadBlock = stream { $0.literals(ab, isLast: false); $0.put(1, 1); $0.put(3, 2) }
        XCTAssertEqual(reason(thenBadBlock, limit: 1), .corrupt)
        XCTAssertEqual(reason(thenBadBlock, limit: 0), .tooLarge)      // the second byte already needed room
        // Three bytes where one was declared: the third needs room there is not, and nothing after it is looked at.
        let thenMore = stream { $0.literals(Array("abc".utf8), isLast: false); $0.put(1, 1); $0.put(3, 2) }
        XCTAssertEqual(reason(thenMore, limit: 1), .tooLarge)
        // Two bytes, and then the input ends in the middle of a block.
        let thenNothing = stream { $0.literals(ab, isLast: false); $0.put(0, 1); $0.put(2, 2) }
        XCTAssertEqual(reason(thenNothing, limit: 1), .tooLarge)
        XCTAssertEqual(reason(thenNothing, limit: 2), .corrupt)
        // A match that reaches back too far counts when there is room to copy any of it.
        let thenBadMatch = stream {
            $0.put(1, 1); $0.put(1, 2)
            $0.code(0x30 + 0x61, 8)         // "a"
            $0.code(1, 7); $0.code(4, 5)    // length 3, distance 5: four bytes too far
            $0.put(0, 1)
            $0.code(0, 7)
        }
        XCTAssertEqual(reason(thenBadMatch, limit: 1), .corrupt)
        XCTAssertEqual(reason(thenBadMatch, limit: 0), .tooLarge)
        XCTAssertEqual(reason(thenBadMatch, limit: 9), .corrupt)
        // A distance code the fixed code does not have is known for one when its five bits
        // are read — here the last five the input has.
        let thenBadDistance = stream {
            $0.put(1, 1); $0.put(1, 2)
            $0.code(0x30 + 0x61, 8); $0.code(0x30 + 0x62, 8)    // "ab"
            $0.code(1, 7); $0.code(30, 5)                        // length 3, distance code 30
        }
        XCTAssertEqual(reason(thenBadDistance, limit: 1), .corrupt)
        // A dynamic block whose code-length code has no codes is an error only when the whole
        // list of lengths has been read: before that, the input has merely ended.
        let thenEmptyCode = stream {
            $0.literals(ab, isLast: false)
            $0.put(1, 1); $0.put(2, 2); $0.put(0, 5); $0.put(0, 5); $0.put(0, 4); $0.put(0, 12)
        }
        XCTAssertEqual(reason(thenEmptyCode, limit: 1), .tooLarge)
        XCTAssertEqual(reason(thenEmptyCode + [UInt8](repeating: 0, count: 40), limit: 1), .corrupt)
    }

    func testNoBytesMakeTheDecoderFailAnyOtherWay() {
        var random = Seeded(state: 1951)
        let streams = [
            "4b4c4a4e1c45c42100", "63601805a360140c770000",
            "2ac82f2a494cca4955c84dcdcd2faa5428a0011f000000ffff1a317c00000000ffff2baa5428c82f2a494cca4955c84dcdcd2f1ae513e20300",
            "edcbc10d80300c03c055ba9a9338ce83aaa8e2c3f664095e20f963cbe70104432a737528a329b2542964c2d55b6514fb5521088e"
            + "6485a129fdf79ff6e7da17ece0989c6bdfe3edfe00",
        ].map(hex)
        var decoded = 0
        for round in 0..<4000 {
            var stream = round % 5 == 4
                ? (0..<Int.random(in: 0...40, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) }
                : streams[round % streams.count]
            if round % 5 != 4 {
                for _ in 0..<Int.random(in: 1...3, using: &random) {
                    stream[Int.random(in: 0..<stream.count, using: &random)] ^= 1 << UInt8.random(in: 0..<8, using: &random)
                }
            }
            let limit = Int.random(in: 0...2000, using: &random)
            do {
                let plain = try Inflate.decode(stream, limit: limit)
                XCTAssertLessThanOrEqual(plain.count, limit)
                decoded += 1
            } catch {
                XCTAssertNotNil(error as? Inflate.Failure)
            }
        }
        XCTAssertTrue(0 < decoded && decoded < 4000, "\(decoded)")
    }

    // MARK: - Fixture

    /// `Conformance/fixtures/sample.mem` zipped by Python 3.11's `zipfile` (zlib 1.2.12):
    ///
    ///     with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    ///         for name in sorted(files): zf.writestr(name, files[name])
    private static let sampleMemFromZipfile = """
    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
    """
}
