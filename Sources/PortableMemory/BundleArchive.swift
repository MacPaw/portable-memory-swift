import Foundation

/// A ZIP archive that is not a readable, safe copy of a bundle. `description` says why.
public struct MemArchiveError: Error, CustomStringConvertible, Equatable, Sendable {
    public let description: String

    init(_ description: String) { self.description = description }

    static func damaged(_ detail: String) -> MemArchiveError { MemArchiveError("damaged ZIP archive: \(detail)") }
    static func unsupported(_ detail: String) -> MemArchiveError { MemArchiveError("unsupported ZIP archive: \(detail)") }
}

// MARK: - A bundle packed as a ZIP archive
//
// Spec §1 lets a bundle be "packaged as a single archive" without naming the format; ZIP is
// what implementations ship. So wherever the SDK takes a bundle folder, a URL that names a
// *file* is read as a ZIP archive: `BundleArchive.open` unpacks it into a private temporary
// folder, the unchanged readers read the bundle from there, and `close()` removes it.
//
// An archive is untrusted input, and what a ZIP header says about an entry is a claim. So
// this reader
//
// * walks the archive's directory one entry at a time and stops at
//   `MemLimits.maxArchiveEntries` — nothing proportional to a crafted archive is held in memory;
// * refuses, before it writes anything, an entry above `MemLimits.maxFileBytes` and an archive
//   above `MemLimits.maxArchiveBytes` in total, and while unpacking stops at the size an entry
//   declares;
// * refuses a path that could leave the folder (`..`, absolute, backslash, drive letter), a
//   symbolic link, and the same path twice;
// * reads what every ZIP tool writes — entries stored or deflated, not encrypted, named in
//   UTF-8, ZIP64 included — and says so about anything else.
//
// This file is the twin of `portable_memory/_archive.py` in the Python SDK: the same rules in
// the same order, so both SDKs accept and refuse the same archives in the same words. Paths
// are compared as bytes, not as `String`s — two spellings of one name that Unicode calls
// equivalent are two names in an archive.

enum BundleArchive {
    /// The bundle folder behind a URL, until `close()`.
    struct Opened {
        /// The folder to read the bundle from.
        let folder: URL
        /// The temporary folder an archive was unpacked into; nil when the URL was a folder.
        fileprivate let scratch: URL?

        func close() {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
        }
    }

    /// The bundle folder behind `url`.
    ///
    /// A folder — anything that is not a file — is handed back as it is. A file is read as a
    /// ZIP archive of a bundle: it is unpacked into a private temporary folder, which the
    /// caller removes with `close()`. The bundle may sit at the archive's top level or in its
    /// single top-level folder.
    ///
    /// Throws `MemArchiveError` when the file is not such an archive, or cannot be unpacked
    /// safely within `MemLimits`.
    static func open(_ url: URL) throws -> Opened {
        let path = url.resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular
        else { return Opened(folder: url, scratch: nil) }

        var scratch: URL?
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            let archive = Reader(handle: handle, size: try handle.seekToEnd())
            let listed = try entries(of: archive)
            let root = try bundleRoot(of: listed)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
                "portable-memory-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            scratch = folder
            try unpack(listed, under: root, of: archive, into: folder)
            return Opened(folder: folder, scratch: folder)
        } catch {
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
            if let refusal = error as? MemArchiveError { throw refusal }
            throw MemArchiveError("cannot read archive: \(error.localizedDescription)")
        }
    }

    // MARK: Records

    // Record signatures (PKWARE APPNOTE 4.3).
    private static let localSignature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let centralSignature: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
    private static let endSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    private static let end64Signature: [UInt8] = [0x50, 0x4B, 0x06, 0x06]
    private static let end64LocatorSignature: [UInt8] = [0x50, 0x4B, 0x06, 0x07]

    private static let stored: UInt64 = 0
    private static let deflated: UInt64 = 8
    /// General-purpose flag bits that mean an entry cannot be read without a key: traditional
    /// encryption, strong encryption, masked header values.
    private static let encrypted: UInt64 = 0x0001 | 0x0040 | 0x2000
    /// Longest entry path, in bytes. No file system takes more in one path, and together with
    /// the entry limit it bounds what the directory of a crafted archive can make this reader hold.
    private static let maxPathBytes = 1024
    /// The folder macOS adds beside the content of an archive, and the file Finder leaves around.
    private static let macFolder = Array("__MACOSX".utf8)
    private static let macFile = Array(".DS_Store".utf8)
    private static let manifestName = Array("manifest.json".utf8)
    private static let slash = UInt8(ascii: "/")

    /// One line of the archive's directory.
    private struct Entry {
        let name: [UInt8]       // as the archive spells it; a folder's ends with "/"
        let method: UInt64
        let crc: UInt32
        let packed: UInt64      // bytes the entry takes in the archive
        let size: UInt64        // bytes it unpacks to — as declared
        let offset: UInt64      // of its local header

        /// The name, fit to print: an archive may put control characters in one.
        var shown: String {
            var text = ""
            for scalar in String(decoding: name, as: UTF8.self).unicodeScalars {
                text.unicodeScalars.append(scalar.value < 0x20 || scalar.value == 0x7F ? "?" : scalar)
            }
            return text
        }
    }

    /// Reads of the archive file by position; one that reaches past its end is a damaged archive.
    private struct Reader {
        let handle: FileHandle
        let size: UInt64

        func at(_ offset: UInt64, _ count: Int) throws -> [UInt8] {
            let outside = MemArchiveError.damaged("a record points outside the file")
            guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw outside }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(count)
            try handle.seek(toOffset: offset)
            while bytes.count < count {
                guard let block = try handle.read(upToCount: count - bytes.count), !block.isEmpty else { throw outside }
                bytes.append(contentsOf: block)
            }
            return bytes
        }
    }

    /// Little-endian fields.
    private static func u16(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        UInt64(bytes[at]) | UInt64(bytes[at + 1]) << 8
    }
    private static func u32(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        u16(bytes, at) | u16(bytes, at + 2) << 16
    }
    private static func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        u32(bytes, at) | u32(bytes, at + 4) << 32
    }

    // MARK: The directory

    /// Where the archive's directory is and how many entries it declares.
    ///
    /// Read from the end record — the last thing in the file but for a comment of at most
    /// 65,535 bytes — or from its ZIP64 form when the archive has one.
    private static func directory(of z: Reader) throws -> (offset: UInt64, size: UInt64, count: UInt64) {
        let tailSize = Int(min(z.size, UInt64(22 + 0xFFFF)))
        let tailAt = z.size - UInt64(tailSize)
        let tail = try z.at(tailAt, tailSize)
        // The end record is the last signature whose comment length runs exactly to the end.
        var at = tail.count - 22
        while at >= 0 {
            if tail[at..<at + 4].elementsEqual(endSignature), at + 22 + Int(u16(tail, at + 20)) == tail.count { break }
            at -= 1
        }
        guard at >= 0 else {
            if z.size >= 4, try z.at(0, 4) == localSignature {
                throw MemArchiveError.damaged("no end record (is the file complete?)")
            }
            throw MemArchiveError("not a bundle: the path is a file, and it is not a ZIP archive")
        }

        var disk = u16(tail, at + 4), directoryDisk = u16(tail, at + 6)
        var here = u16(tail, at + 8), count = u16(tail, at + 10)
        var size = u32(tail, at + 12), offset = u32(tail, at + 16)
        var endAt = tailAt + UInt64(at)
        if endAt >= 20, try z.at(endAt - 20, 4) == end64LocatorSignature {
            let locator = try z.at(endAt - 20, 20)
            let end64Disk = u32(locator, 4), end64At = u64(locator, 8), disks = u32(locator, 16)
            let record = try z.at(end64At, 56)
            guard record[0..<4].elementsEqual(end64Signature) else { throw MemArchiveError.damaged("bad ZIP64 end record") }
            disk = u32(record, 16)
            directoryDisk = u32(record, 20)
            here = u64(record, 24)
            count = u64(record, 32)
            size = u64(record, 40)
            offset = u64(record, 48)
            guard end64Disk == 0, disks <= 1 else { throw MemArchiveError.unsupported("it spans several disks") }
            endAt = end64At
        }
        guard disk == 0, directoryDisk == 0, here == count else {
            throw MemArchiveError.unsupported("it spans several disks")
        }
        guard offset <= endAt, size <= endAt - offset else {
            throw MemArchiveError.damaged("its directory is out of range")
        }
        return (offset, size, count)
    }

    /// ZIP64 (APPNOTE 4.5.3): a directory field that holds all ones has its real value in the
    /// entry's extra field — sizes, then offset, then disk, only the ones that did not fit.
    private static func zip64(_ extra: [UInt8], size: inout UInt64, packed: inout UInt64,
                              offset: inout UInt64, disk: inout UInt64) throws {
        guard size == 0xFFFF_FFFF || packed == 0xFFFF_FFFF || offset == 0xFFFF_FFFF || disk == 0xFFFF else { return }
        var at = 0
        while at + 4 <= extra.count {
            let header = u16(extra, at)
            let length = Int(u16(extra, at + 2))
            var cursor = at + 4
            let bodyEnd = min(cursor + length, extra.count)
            at += 4 + length
            guard header == 0x0001 else { continue }
            let need = (size == 0xFFFF_FFFF ? 8 : 0) + (packed == 0xFFFF_FFFF ? 8 : 0)
                + (offset == 0xFFFF_FFFF ? 8 : 0) + (disk == 0xFFFF ? 4 : 0)
            guard bodyEnd - cursor >= need else { break }
            if size == 0xFFFF_FFFF {
                size = u64(extra, cursor)
                cursor += 8
            }
            if packed == 0xFFFF_FFFF {
                packed = u64(extra, cursor)
                cursor += 8
            }
            if offset == 0xFFFF_FFFF {
                offset = u64(extra, cursor)
                cursor += 8
            }
            if disk == 0xFFFF { disk = u32(extra, cursor) }
            return
        }
        throw MemArchiveError.damaged("bad ZIP64 field in a directory entry")
    }

    /// Whether an entry's path stays inside the folder it is unpacked into.
    private static func isSafe(_ name: [UInt8]) -> Bool {
        let path = name.last == slash ? name.dropLast() : name[...]
        guard !path.isEmpty, path.first != slash, path.first != UInt8(ascii: "~") else { return false }
        for byte in path where byte < 0x20 || byte == 0x7F || byte == UInt8(ascii: "\\") || byte == UInt8(ascii: ":") {
            return false
        }
        for part in path.split(separator: slash, omittingEmptySubsequences: false) {
            if part.isEmpty || part.elementsEqual([0x2E]) || part.elementsEqual([0x2E, 0x2E]) { return false }
        }
        return true
    }

    /// The archive's entries, each one checked against the limits and the rules above.
    ///
    /// Nothing has been written when this throws: an archive is accepted or refused on its
    /// directory alone, and only then unpacked.
    private static func entries(of z: Reader) throws -> [Entry] {
        let (offset, directorySize, declared) = try directory(of: z)
        let limit = max(0, MemLimits.maxArchiveEntries)
        let fileLimit = UInt64(max(0, MemLimits.maxFileBytes))
        let archiveLimit = UInt64(max(0, MemLimits.maxArchiveBytes))
        let tooMany = MemArchiveError("too many entries in archive (limit \(limit))")
        guard declared <= UInt64(limit) else { throw tooMany }

        var entries: [Entry] = []
        var seen = Set<[UInt8]>()
        var packedTotal: UInt64 = 0, sizeTotal: UInt64 = 0
        var at = offset
        let end = offset + directorySize
        while at < end {
            // The count in the end record is a claim as well; the walk itself keeps the limit.
            guard entries.count < limit else { throw tooMany }
            guard end - at >= 46 else { throw MemArchiveError.damaged("bad directory entry") }
            let head = try z.at(at, 46)
            let flags = u16(head, 8), method = u16(head, 10), external = u32(head, 38)
            let nameLength = Int(u16(head, 28)), extraLength = Int(u16(head, 30)), commentLength = Int(u16(head, 32))
            let length = UInt64(46 + nameLength + extraLength + commentLength)
            guard head[0..<4].elementsEqual(centralSignature), length <= end - at else {
                throw MemArchiveError.damaged("bad directory entry")
            }
            guard nameLength <= maxPathBytes else {
                throw MemArchiveError("path too long in archive (limit \(maxPathBytes) bytes)")
            }
            let name = try z.at(at + 46, nameLength)
            let extra = try z.at(at + 46 + UInt64(nameLength), extraLength)
            at += length
            // Valid UTF-8 survives decoding and encoding again; anything else does not.
            guard Array(String(decoding: name, as: UTF8.self).utf8) == name else {
                throw MemArchiveError("archive entry name is not UTF-8")
            }
            var size = u32(head, 24), packed = u32(head, 20), localAt = u32(head, 42), disk = u16(head, 34)
            try zip64(extra, size: &size, packed: &packed, offset: &localAt, disk: &disk)

            let entry = Entry(name: name, method: method, crc: UInt32(u32(head, 16)), packed: packed, size: size, offset: localAt)
            let shown = entry.shown
            guard isSafe(name) else { throw MemArchiveError("unsafe path in archive: \(shown)") }
            guard (external >> 16) & 0xF000 != 0xA000 else { throw MemArchiveError("symbolic link in archive: \(shown)") }
            guard disk == 0 else { throw MemArchiveError.unsupported("it spans several disks") }
            guard flags & encrypted == 0 else { throw MemArchiveError.unsupported("encrypted entry: \(shown)") }
            guard method == stored || method == deflated else {
                throw MemArchiveError.unsupported("compression method \(method): \(shown)")
            }
            guard max(packed, size) <= fileLimit else {
                throw MemArchiveError("archive entry exceeds size limit: \(shown) (limit \(fileLimit) bytes)")
            }
            // Both totals count: the unpacked one bounds the disk this takes, the packed one the
            // reading — entries may share their bytes, so the file's own size bounds neither.
            packedTotal += packed
            sizeTotal += size
            guard max(packedTotal, sizeTotal) <= archiveLimit else {
                throw MemArchiveError("archive exceeds size limit (limit \(archiveLimit) bytes)")
            }
            guard seen.insert(name.last == slash ? Array(name.dropLast()) : name).inserted else {
                throw MemArchiveError("duplicate path in archive: \(shown)")
            }
            entries.append(entry)
        }
        guard UInt64(entries.count) == declared else {
            throw MemArchiveError.damaged("its directory does not match its end record")
        }
        return entries
    }

    /// The prefix of the bundle's files inside the archive: empty when `manifest.json` is at the
    /// top level, `<folder>/` when the archive holds one top-level folder with the manifest in
    /// it. What macOS adds at the top level does not count as content.
    private static func bundleRoot(of entries: [Entry]) throws -> [UInt8] {
        let names = Set(entries.map(\.name))
        if names.contains(manifestName) { return [] }
        var folders = Set<[UInt8]>()
        var fileAtTopLevel = false
        for entry in entries {
            if let end = entry.name.firstIndex(of: slash) {
                let first = Array(entry.name[..<end])
                if first != macFolder { folders.insert(first) }
            } else if entry.name != macFile {
                fileAtTopLevel = true
            }
        }
        if folders.count == 1, !fileAtTopLevel, let folder = folders.first {
            let root = folder + [slash]
            if names.contains(root + manifestName) { return root }
        }
        throw MemArchiveError(
            "no bundle in archive: manifest.json must be at its top level or in its single top-level folder")
    }

    // MARK: Unpacking

    /// Write one entry's bytes to `target`, which must not exist yet.
    ///
    /// An entry can be wrong in two ways at once. What is reported is what a reader that
    /// streams the bytes into the file meets first — the Python SDK is one: the entry's own
    /// header, then what the file system says to making the file, then the bytes.
    private static func unpack(_ entry: Entry, of z: Reader, to target: URL) throws {
        let shown = entry.shown
        let head = try z.at(entry.offset, 30)
        let nameLength = Int(u16(head, 26)), extraLength = Int(u16(head, 28))
        guard head[0..<4].elementsEqual(localSignature), u16(head, 8) == entry.method, u16(head, 6) & encrypted == 0,
              try z.at(entry.offset + 30, nameLength) == entry.name
        else { throw MemArchiveError.damaged("entry does not match the directory: \(shown)") }
        let start = entry.offset + 30 + UInt64(nameLength + extraLength)
        guard start <= z.size, entry.packed <= z.size - start else {
            throw MemArchiveError.damaged("entry data out of range: \(shown)")
        }
        guard entry.method == deflated || entry.packed == entry.size else {
            throw MemArchiveError.damaged("stored entry declares two sizes: \(shown)")
        }

        // The bytes are decoded and checked here, in memory; what is wrong with them is kept
        // until the file has been made.
        var data = try z.at(start, Int(entry.packed))
        var fault: MemArchiveError?
        if entry.method == deflated {
            // The declared size is the budget the limits were checked against: stop at it.
            do {
                data = try Inflate.decode(data, limit: Int(entry.size))
            } catch Inflate.Failure.tooLarge {
                fault = MemArchiveError("archive entry is larger than it declares: \(shown)")
            } catch {
                fault = MemArchiveError.damaged("compressed data is corrupt: \(shown)")
            }
        }
        if fault == nil, UInt64(data.count) != entry.size {
            fault = MemArchiveError.damaged("entry is shorter than it declares: \(shown)")
        }
        if fault == nil, CRC32.checksum(data) != entry.crc {
            fault = MemArchiveError.damaged("CRC-32 mismatch: \(shown)")
        }
        // Two entries that differ only in case, or in Unicode form, on a file system that folds
        // them — or a folder where the file should go.
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw MemArchiveError("duplicate path in archive: \(shown)")
        }
        try Data(fault == nil ? data : []).write(to: target, options: .withoutOverwriting)
        if let fault { throw fault }
    }

    /// Where `relative` lands in the folder `scratch` — nil if, on this file system, that is
    /// anywhere else. The names were checked when the directory was read; this asks the file
    /// system the same question: no link in the way, and the resolved path still under the
    /// folder. Bytes are compared, as everywhere in this file.
    private static func location(of relative: [UInt8], in scratch: URL) -> URL? {
        let url = scratch.appendingPathComponent(String(decoding: relative, as: UTF8.self))
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        let folder = Array(scratch.resolvingSymlinksInPath().standardizedFileURL.path.utf8) + [slash]
        return url.resolvingSymlinksInPath().standardizedFileURL.path.utf8.starts(with: folder) ? url : nil
    }

    /// Unpack the bundle's entries — those under `root` — into the folder `scratch`.
    private static func unpack(_ entries: [Entry], under root: [UInt8], of z: Reader, into scratch: URL) throws {
        let files = FileManager.default
        func isFile(_ url: URL) -> Bool {
            var isFolder: ObjCBool = false
            return files.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
        }
        for entry in entries {
            if let end = entry.name.firstIndex(of: slash), entry.name[..<end].elementsEqual(macFolder) { continue }
            guard entry.name.starts(with: root), entry.name != root else { continue }
            var relative = Array(entry.name[root.count...])
            let isFolder = relative.last == slash
            if isFolder { relative.removeLast() }
            let shown = entry.shown
            guard let target = location(of: relative, in: scratch) else {
                throw MemArchiveError("unsafe path in archive: \(shown)")
            }
            // A file where a folder is needed.
            let duplicate = MemArchiveError("duplicate path in archive: \(shown)")
            do {
                if isFolder {
                    guard !isFile(target) else { throw duplicate }
                    try files.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    let parent = target.deletingLastPathComponent()
                    guard !isFile(parent) else { throw duplicate }
                    try files.createDirectory(at: parent, withIntermediateDirectories: true)
                    try unpack(entry, of: z, to: target)
                }
            } catch let refusal as MemArchiveError {
                throw refusal
            } catch {
                throw MemArchiveError("cannot unpack archive entry: \(shown)")
            }
        }
    }
}
