import Foundation

// MARK: - Portable Memory format (.mem bundle)
//
// An open, vendor-neutral container for carrying AI memory across apps, devices, and
// vendors — losslessly, locally, and verifiably governed. A bundle is a plain
// directory of JSONL streams plus a manifest and a checksum file; no server is needed
// to read, verify, or transfer it. The format is a lossless SUPERSET container:
// foreign FIELDS on every native record survive via `ext`, and entire foreign KINDS
// round-trip verbatim, so a newer or other-vendor bundle never loses data in any
// conformant reader.
//
// Full specification: Spec/portable-memory-spec.md.

public enum MemFormat {
    /// Semantic version of the on-disk format. Importers negotiate by this + capabilities.
    /// 1.1.0 added the optional manifest fields `specURL`, `coverage`, `scopes` and
    /// `bundleDigest`. 1.2.0 generalizes the `ext` foreign-field carrier to every record kind
    /// (RFC-0002) and declares it with the `ext:all-kinds` capability. 1.0 and 1.1 bundles
    /// remain valid (same major).
    public static let version = "1.2.0"
    /// Where the specification this bundle follows lives (`manifest.specURL`).
    public static let specURL = "https://github.com/MacPaw/portable-memory/blob/main/Spec/portable-memory-spec.md"
    /// Conventional bundle directory suffix.
    public static let bundleSuffix = "mem"
}

/// The portable type tag for a record in `items/<kind>.jsonl`. The seven-component
/// memory model (Working / Core / Episodic / Semantic / Procedural / Resource /
/// Vault) maps onto these kinds; adopters may add kinds, and kinds not in this enum
/// round-trip verbatim via passthrough (see `BundleImporter`/`BundleExporter`).
public enum MemKind: String, Codable, CaseIterable, Sendable {
    case episode        // a timestamped event — the atomic, cross-vendor memory unit
    case entity         // a semantic graph node
    case edge           // a bi-temporal relation
    case fact           // a derived subject–predicate–object triple
    case factLink       // evidence_of / refines link between facts
    case episodeLink    // cross-link between episodes
    case resource       // a file/doc reference, parent of chunks
    case chunk          // a resource fragment
    case core           // an always-injected profile block
    case procedure      // a user-defined routine
    case context        // a scoping/tag node
    case community      // a graph community
    case category       // a memory category
    case preference     // a durable user key/value setting
    case secretRef      // a reference to a vault secret — NEVER plaintext/ciphertext

    /// Stable import order: parents before children so references resolve.
    public static let importOrder: [MemKind] = [
        .context, .category, .preference, .core,
        .entity, .episode, .resource, .chunk,
        .edge, .fact, .factLink, .episodeLink,
        .procedure, .community, .secretRef,
    ]
}

public enum ExportMode: String, Codable, Sendable {
    case full
    case incremental
}

/// Conformance levels (spec §8). The badge requires **L2** — deletion-propagation
/// correctness is the single hardest guarantee a memory layer makes.
public enum ConformanceLevel: String, Codable, Sendable, CaseIterable {
    case L0   // Read / Export — a valid, checksum-clean bundle
    case L1   // Import / Merge — lossless, idempotent, bi-temporal merge
    case L2   // Deletion propagation — honors tombstones across all derived artifacts (BADGE)
    case L3   // Governed — full audit trail, Evidence Pack, signed tombstones
}

/// One file's integrity record, mirrored in `manifest.files` and `CHECKSUMS`.
public struct MemFileEntry: Codable, Sendable {
    public var path: String      // bundle-relative, e.g. "items/episode.jsonl"
    public var sha256: String    // lowercase hex
    public var bytes: Int
    public init(path: String, sha256: String, bytes: Int) {
        self.path = path; self.sha256 = sha256; self.bytes = bytes
    }
}

/// Declares everything an importer needs to negotiate capabilities and verify integrity.
/// The time span of the memories in a bundle — the earliest and latest episode
/// `eventTime` (format 1.1). Lets a reader answer "what period does this archive
/// cover?" without opening a stream.
public struct MemCoverage: Codable, Sendable, Equatable {
    public var from: Date
    public var to: Date
    public init(from: Date, to: Date) { self.from = from; self.to = to }
}

public struct MemManifest: Codable, Sendable {
    public var format: String                 // MemFormat.version
    public var generator: String              // "<vendor>/<version>"
    public var conformanceLevel: ConformanceLevel
    public var createdAt: Date
    public var exportMode: ExportMode
    public var since: Date?                   // present for incremental exports
    public var schemaVersion: Int             // source store's schema version at export time
    public var embeddingModel: String         // model tag for embeddings/*.vec (engine-agnostic)
    public var embeddingDim: Int
    public var embeddingsIncluded: Bool       // false ⇒ receiver must re-embed from source text
    public var capabilities: [String]         // e.g. bitemporal, tombstones, redaction, embeddings:<model>
    public var counts: [String: Int]          // MemKind.rawValue (or vendor kind) → row count
    public var files: [MemFileEntry]          // integrity (excludes manifest.json + CHECKSUMS)
    // ── Format 1.1 additions. Optional on read: a 1.0 bundle has none of them. ──
    public var specURL: String?               // URL of the specification the bundle follows
    public var coverage: MemCoverage?         // earliest/latest episode eventTime; nil when no episodes
    public var scopes: [String]?              // sorted, unique context ids the records reference; nil when none
    public var bundleDigest: String?          // sha256 of the exact CHECKSUMS bytes — one hash for the archive

    public init(format: String, generator: String, conformanceLevel: ConformanceLevel,
                createdAt: Date, exportMode: ExportMode, since: Date?, schemaVersion: Int,
                embeddingModel: String, embeddingDim: Int, embeddingsIncluded: Bool,
                capabilities: [String], counts: [String: Int], files: [MemFileEntry],
                specURL: String? = nil, coverage: MemCoverage? = nil, scopes: [String]? = nil,
                bundleDigest: String? = nil) {
        self.specURL = specURL
        self.coverage = coverage
        self.scopes = scopes
        self.bundleDigest = bundleDigest
        self.format = format
        self.generator = generator
        self.conformanceLevel = conformanceLevel
        self.createdAt = createdAt
        self.exportMode = exportMode
        self.since = since
        self.schemaVersion = schemaVersion
        self.embeddingModel = embeddingModel
        self.embeddingDim = embeddingDim
        self.embeddingsIncluded = embeddingsIncluded
        self.capabilities = capabilities
        self.counts = counts
        self.files = files
    }
}

// MARK: - Bundle path safety

/// A `.mem` is untrusted input: a crafted `manifest.json` could list a `path` with an
/// absolute root or `..` segments to make a reader hash/ingest files OUTSIDE the bundle
/// directory. Every manifest-declared path must be validated bundle-relative before it
/// is resolved against the bundle root.
public enum BundlePath {
    public static func isSafe(_ relativePath: String) -> Bool {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.hasPrefix("~") else { return false }
        // Reject Windows-style roots / drive letters and backslash separators too.
        if relativePath.contains("\\") || relativePath.contains(":") { return false }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        for c in components where c == ".." || c == "." { return false }
        return true
    }

    /// Resolve `relativePath` against the bundle `root`, returning the URL only if it is
    /// string-safe AND does not, after **symlink resolution**, escape the bundle. A
    /// string-only check (`isSafe`) is not enough: a crafted bundle can place a symlink at
    /// a string-safe path whose target is `/etc/passwd` or `../outside`. Returns nil if
    /// the entry is itself a symlink or resolves outside the root.
    ///
    /// The entry need not exist. A path inside the root that names nothing is returned like
    /// any other, however `root` is spelled or reached, and the caller finds the file missing
    /// when it reads it. A path through a link that cannot be followed (its target is
    /// missing, it leads back to itself, or the chain of links is longer than the system
    /// follows) is refused: where it would end cannot be told.
    public static func safeURL(_ relativePath: String, in root: URL) -> URL? {
        guard isSafe(relativePath) else { return nil }
        let url = root.appendingPathComponent(relativePath)
        // Reject a symlinked entry outright (defense in depth).
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        guard let rootPath = resolvedPath(root), let resolved = resolvedPath(url),
              resolved == rootPath || resolved.hasPrefix(rootPath + "/") else { return nil }
        return url
    }

    /// The path `url` names once the links in it are resolved, whether or not `url` exists;
    /// nil if a link in it cannot be followed.
    ///
    /// Foundation resolves the links in a path only if the path exists (on macOS it then
    /// also drops a leading `/private` and spells each name as it is on disk). A path that
    /// does not exist comes back unresolved: only `.` and `..` are taken out of it, as text.
    /// `safeURL` compares a root, which exists, with an entry, which may not. Resolved by
    /// Foundation alone, a missing file under a root whose own path changes when resolved
    /// (`/private/tmp/…`, a folder reached through a link) looked as if it lay outside that
    /// root.
    ///
    /// So Foundation is asked only about what exists: the whole path, or else the longest
    /// leading part of it that is there. The rest is added as written. If the first name that
    /// is not there is a link (its target is missing, it leads back to itself, or it starts
    /// a chain of links longer than the system follows), there is no telling where the path
    /// would end, and nil is returned. `os.path.realpath`, which the Python SDK uses, resolves
    /// what exists in the same way; it goes on to follow such a link by its text.
    private static func resolvedPath(_ url: URL) -> String? {
        let fm = FileManager.default
        let path = url.path
        let slash = UInt8(ascii: "/")
        // What exists is resolved by Foundation, as it always was here. (So is a path that
        // is not absolute: there is no root to walk it from.)
        guard !fm.fileExists(atPath: path), path.utf8.first == slash else {
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let parts = path.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
        var existing = ""       // the leading part that exists; "" is the file system's root
        var index = 0           // parts[index...] is what is left
        while index < parts.count {
            let next = existing + "/" + parts[index]
            guard fm.fileExists(atPath: next) else {
                if (try? fm.destinationOfSymbolicLink(atPath: next)) != nil { return nil }
                break
            }
            existing = next
            index += 1
        }
        let folder = URL(fileURLWithPath: existing.isEmpty ? "/" : existing).resolvingSymlinksInPath().standardizedFileURL
        guard index < parts.count else { return folder.path }
        // The rest in one piece: it can be long, and there is nothing on disk to ask about it.
        return folder.appendingPathComponent(parts[index...].joined(separator: "/")).standardizedFileURL.path
    }
}

// MARK: - Deterministic canonical codec

/// Lenient RFC 3339 / ISO-8601 parsing. Canonical OUTPUT is whole-second UTC `Z`
/// (spec §1.1), but a reader accepts fractional seconds and numeric offsets too, so a
/// foreign bundle that emits `…20.123Z` or `…+02:00` still imports (and is re-emitted in
/// canonical form on the next export).
enum MemDate {
    // ISO8601DateFormatter is a non-Sendable class but is safe for concurrent parsing;
    // shared read-only instances avoid per-record allocation.
    nonisolated(unsafe) private static let whole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static func parse(_ s: String) -> Date? { whole.date(from: s) ?? fractional.date(from: s) }
}

/// The single JSON configuration used for every portable record, so serialization is
/// byte-deterministic (diffable bundles) and `content_hash` is computed over the
/// identical bytes a reader sees. `.sortedKeys` fixes field order; timestamps are emitted
/// as whole-second UTC ISO-8601 and parsed leniently on the way in.
public enum MemCodec {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            guard let date = MemDate.parse(s) else {
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "not a valid RFC 3339 timestamp: \(s)")
            }
            return date
        }
        return d
    }()

    /// Encode one record to a single canonical JSON line (no trailing newline).
    public static func line<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

// MARK: - Resource limits (untrusted-input safety)

/// Bounds for reading untrusted bundles. A `.mem` may come from anywhere; the reference
/// reader loads files into memory, so a size cap prevents a hostile or accidental
/// multi-gigabyte file from exhausting memory. Adopters exposing an import endpoint to
/// untrusted input should keep or lower this.
public enum MemLimits {
    /// Maximum bytes for any single bundle file (default 256 MiB). Tunable by adopters.
    nonisolated(unsafe) public static var maxFileBytes = 256 * 1024 * 1024

    /// The file's size in bytes, or nil if it can't be determined.
    static func fileSize(_ url: URL) -> Int? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    }
}
