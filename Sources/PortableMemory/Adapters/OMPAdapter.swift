import Crypto
import Foundation

// MARK: - Open Memory Protocol (OMP) adapter: a `.mem` bundle as an OMP export, and an OMP
// export as a `.mem` bundle.
//
// OMP (https://openmemoryprotocol.org, editors' draft v0.6.1 of 2026-11-25) is a protocol for
// moving memory between agent systems. Its unit is one generic **memory object**: a metadata
// schema plus an opaque body of any media type. Portable Memory's unit is a typed record
// (episode, entity, edge, fact, ...) with a JSON Schema per kind. The two fit together without
// loss:
//
//   • `.mem` to OMP. Every record of every kind becomes one OMP memory whose `body` is the
//     record's canonical bundle line under `media_type: application/json` and whose
//     `body_schema` names the kind's JSON Schema. A receiver that does not know the kind still
//     carries it intact, and one that does can decode it. The OMP fields are *derived* from the
//     record (identity, timestamps, tags, provenance, links), so a reader that only speaks OMP
//     still sees who stands behind a claim, what it rests on and what it supersedes. Tombstones
//     travel as OMP tombstone records (section 3.3.4), so nothing deleted comes back.
//   • OMP to `.mem`. A memory that carries a Portable Memory `body_schema` is decoded back into
//     its native record, foreign body fields included (`ext`, RFC-0002). Any other memory (a
//     markdown note, a claim, a document) becomes an **episode** whose `details` is the body,
//     with the memory's provenance mapped onto RFC-0003's `claimClass` / `assertedBy` and the
//     whole OMP object kept under `ext.omp`, so a later export restores it under its original
//     `origin`, `identifier` and `rev`. OMP tombstones become Portable Memory tombstones and
//     apply before any record. Both export forms of v0.6.1 are read (bundle and inline), and so
//     is the v0.6 layout this adapter wrote before.
//
// Shape decisions, in the order a reviewer will ask about them:
//
//   • `identifier` MUST be a lowercase UUID. A record's is the name-based UUID (RFC 9562,
//     version 5) of `<kind>:<id>` in the Portable Memory namespace (`uuidNamespace`), so it is
//     the same on every export and in both SDKs; `portablememory.id` keeps `<kind>:<id>`.
//     Id-less kinds use the RFC-0002 sidecar key (the SHA-256 of the canonical native line).
//   • `rev` is the first 16 hex digits of the memory's `checksum`: the same content always has
//     the same `rev`, and a changed record gets a new one.
//   • `checksum` follows section 1.2 (identifier, version, created_at, updated_at and
//     media_type, each followed by `0x0A`, then the body bytes; `sha256:<hex>`).
//   • `created_at` is when the Portable Memory system recorded the record (`ingestionTime`,
//     `createdAt`, `updatedAt` for entities); records with no timestamp of their own take the
//     bundle's `createdAt`. `valid_from` / `valid_until` carry the bi-temporal `eventTime` /
//     `tValidFrom` / `tValidTo`.
//   • `provenance` is one contributor built from `assertedBy` (`user:` is human, `agent:` and
//     `model:` are agents, `system:` is a system). What a fact or an edge rests on is a
//     `supported_by` link per evidence episode, with `claimClass` as the link's
//     `portablememory.relation` (asserted: stated, observed, inferred, merged: derived) and as
//     the tag `claim:<class>`. `mergedFrom` becomes `derived_from` links; `supersededBy`
//     becomes a `supersedes` link on the superseding record. A link to a record that is not in
//     the export says `dangling: true` (section 4.3).
//   • The kind travels in `tags` (`kind:<kind>`), never in `media_type`.
//   • `origin` names a store, never a product (section 4.1). Pass the store's own
//     `store:<uuid>`; without one the adapter derives one from the bundle's generator and says
//     so in the report, because two stores of one product would then share it.
//   • The export is a bundle directory: `manifest.json` listing its record files in `files`
//     (path, kind, count and checksum each), `tombstones.jsonl` first when there are any, then
//     `memories.jsonl`.
//
// Adapters in this SDK are otherwise pure functions over bytes; this one reads and writes
// directories because both formats are directories. It validates the bundle before reading it,
// and checks every listed file's count and checksum before importing an OMP export.
// Byte-identical to the Python SDK's `portable_memory.adapters.omp`
// (`Conformance/fixtures/omp/sample-1.2/` is the proof).

/// What `OMPAdapter.toOMP` wrote.
public struct OMPExportReport: Sendable {
    public var outDir: URL
    public var origin: String
    public var memories: Int
    public var tombstones: Int
    public var counts: [String: Int]
    public var warnings: [String]

    public init(outDir: URL, origin: String, memories: Int = 0, tombstones: Int = 0,
                counts: [String: Int] = [:], warnings: [String] = []) {
        self.outDir = outDir; self.origin = origin; self.memories = memories
        self.tombstones = tombstones; self.counts = counts; self.warnings = warnings
    }
}

/// What `OMPAdapter.fromOMP` read and wrote.
public struct OMPImportReport: Sendable {
    public var outDir: URL
    public var origin: String?
    /// `bundle` or `inline` (v0.6.1), or `v0.6` for the layout this adapter wrote before.
    public var form: String
    public var protocolVersion: String?
    public var native: [String: Int]      // kind → records decoded back
    public var foreign: Int               // memories mapped onto episodes
    public var passthrough: Int
    public var tombstones: Int
    public var warnings: [String]

    public init(outDir: URL, origin: String? = nil, form: String = "bundle", protocolVersion: String? = nil,
                native: [String: Int] = [:], foreign: Int = 0, passthrough: Int = 0, tombstones: Int = 0,
                warnings: [String] = []) {
        self.outDir = outDir; self.origin = origin; self.form = form; self.protocolVersion = protocolVersion
        self.native = native; self.foreign = foreign; self.passthrough = passthrough
        self.tombstones = tombstones; self.warnings = warnings
    }
}

public enum OMPAdapterError: Error, CustomStringConvertible, Sendable {
    case bundleInvalid([String])
    case manifestNotAnObject
    case notAnObject(String)
    case noMemoriesFile(URL, tried: [String])
    case notMemoryObjects(String)
    case malformedJSON(String)
    case checksumMismatch(String)
    case countMismatch(path: String, declared: Int, found: Int)
    case badFileEntry(String)
    case fileOutsideExport(String)
    case missingFile(String)
    case fileTooLarge(String)

    public var description: String {
        switch self {
        case .bundleInvalid(let issues): return "bundle fails validation: " + issues.joined(separator: "; ")
        case .manifestNotAnObject: return "\(OMPAdapter.manifestFile) is not a JSON object"
        case .notAnObject(let name): return "\(name) is not a JSON object"
        case .noMemoriesFile(let dir, let tried):
            return "no memories file found under \(dir.path) (tried \(tried.joined(separator: ", ")))"
        case .notMemoryObjects(let name): return "\(name): expected JSON objects"
        case .malformedJSON(let what): return "\(what): not valid JSON"
        case .checksumMismatch(let name): return "checksum mismatch for \(name): the OMP export is corrupt"
        case .countMismatch(let path, let declared, let found):
            return "\(path) holds \(found) records, the manifest says \(declared)"
        case .badFileEntry(let why): return "\(OMPAdapter.manifestFile): \(why)"
        case .fileOutsideExport(let path): return "the manifest names a file outside the export: \(path)"
        case .missingFile(let path): return "the manifest lists \(path), which is not in the export"
        case .fileTooLarge(let name): return "\(name) exceeds the \(MemLimits.maxFileBytes)-byte limit"
        }
    }
}

/// Two-way mapping between `.mem` bundles and OMP v0.6.1 exports. Mirrors the Python SDK's
/// `OMPAdapter` name for name and byte for byte.
public enum OMPAdapter {
    /// The OMP editors' draft this adapter writes.
    public static let protocolVersion = "0.6.1"
    /// `body_schema` prefix: the `$id` of every `Schemas/<kind>.schema.json`.
    public static let schemaBase = "https://macpaw.github.io/portable-memory/schemas/"
    /// Namespace of every name-based UUID this adapter derives (RFC 9562 version 5 of the
    /// Portable Memory home page in the URL namespace).
    public static let uuidNamespace = uuidV5(namespace: UUID(uuidString: "6ba7b811-9dad-11d1-80b4-00c04fd430c8")!,
                                             name: "https://macpaw.github.io/portable-memory/")
    public static let memoriesFile = "memories.jsonl"
    public static let tombstonesFile = "tombstones.jsonl"
    public static let manifestFile = "manifest.json"
    /// The v0.6 layout's integrity file, still read on import.
    public static let checksumsFile = "CHECKSUMS"
    /// Extension-field prefix (dot-separated, names the defining system).
    public static let extensionPrefix = "portablememory."
    /// The extension field that keeps a record's `<kind>:<id>`.
    public static let extensionID = extensionPrefix + "id"
    /// The `ext` key under which a foreign OMP memory keeps its original object on an episode.
    public static let extOMP = "omp"

    static let jsonMediaType = "application/json"
    static let schemaSuffix = ".schema.json"

    /// RFC-0003 `claimClass` → the `portablememory.relation` of a `supported_by` link.
    static let relation: [String: String] = [
        ClaimClass.asserted: "stated", ClaimClass.observed: "observed",
        ClaimClass.inferred: "inferred", ClaimClass.merged: "derived",
    ]
    /// Link relation → RFC-0003 `claimClass`.
    static let claim: [String: String] = Dictionary(uniqueKeysWithValues: relation.map { ($0.value, $0.key) })
    /// RFC-0003 principal type → OMP contributor `kind`.
    static let contributorKind = ["user": "human", "agent": "agent", "model": "agent", "system": "system"]
    /// OMP contributor `kind` → RFC-0003 principal type.
    static let principalType = ["human": "user", "agent": "agent", "system": "system"]
    /// Tombstone `reason` vocabulary (section 3.3.4; closed, no free text).
    static let tombstoneReasons: Set<String> = ["user_request", "legal", "retention_expiry", "error"]

    // MARK: - Identity

    /// The OMP `identifier` for a Portable Memory name such as `fact:fact_1`: the name itself
    /// when it already is a lowercase UUID, else its version 5 UUID in `uuidNamespace`. The same
    /// name always gives the same identifier.
    public static func ompIdentifier(_ name: String) -> String {
        isLowercaseUUID(name) ? name : uuidV5(namespace: uuidNamespace, name: name).uuidString.lowercased()
    }

    /// `store:<uuid>` derived from a bundle's generator, for a caller that names no store. Two
    /// stores of the same product get the same value, which section 4.1 forbids, so a caller
    /// with a real store id should pass that instead.
    public static func derivedOrigin(generator: String) -> String {
        "store:" + uuidV5(namespace: uuidNamespace, name: "origin:" + generator).uuidString.lowercased()
    }

    static func isLowercaseUUID(_ text: String) -> Bool {
        UUID(uuidString: text)?.uuidString.lowercased() == text
    }

    /// RFC 9562 version 5: SHA-1 of the namespace bytes and the UTF-8 name, version and variant
    /// bits set.
    static func uuidV5(namespace: UUID, name: String) -> UUID {
        var bytes = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        bytes.append(contentsOf: Array(name.utf8))
        var d = Array(Insecure.SHA1.hash(data: bytes).prefix(16))
        d[6] = (d[6] & 0x0F) | 0x50
        d[8] = (d[8] & 0x3F) | 0x80
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7],
                           d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }

    // MARK: - `.mem` → OMP

    /// Write the bundle at `bundle` — a bundle folder, or a ZIP archive of one — as an OMP
    /// export (bundle form) under `outDir`.
    ///
    /// `origin` names the exporting store, OMP's half of a memory's global key: pass the
    /// store's own `store:<uuid>`. Without one, it is derived from the bundle's generator
    /// (`derivedOrigin`) and the report carries a warning. `exportedAt` defaults to the bundle's
    /// own `createdAt`, so the same bundle always gives the same export.
    @discardableResult
    public static func toOMP(bundle: URL, outDir: URL, origin: String? = nil,
                             exportedAt: Date? = nil) throws -> OMPExportReport {
        let opened = try BundleArchive.open(bundle)
        defer { opened.close() }
        let bundle = opened.folder
        let result = BundleValidator().validate(bundle: bundle)
        guard result.ok, let manifest = result.manifest else { throw OMPAdapterError.bundleInvalid(result.issues) }
        var warnings: [String] = []
        let storeOrigin: String
        if let origin, !origin.isEmpty {
            storeOrigin = origin
        } else {
            storeOrigin = derivedOrigin(generator: manifest.generator)
            warnings.append("origin was derived from the generator name \"\(manifest.generator)\"; "
                            + "pass the store's own origin so two stores of one product do not collide")
        }
        let stamp = MemDate.format(exportedAt ?? manifest.createdAt)

        let (memories, tombstones, counts) = try memoryObjects(bundle: bundle, manifest: manifest, origin: storeOrigin)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var files: [JSONValue] = []
        // Tombstones first, so a receiver that applies files in order never restores a memory.
        if !tombstones.isEmpty {
            files.append(try writeRecords(tombstones, kind: "tombstones", to: outDir.appendingPathComponent(tombstonesFile)))
        }
        files.append(try writeRecords(memories, kind: "memories", to: outDir.appendingPathComponent(memoriesFile)))

        let mediaTypes = Set(memories.compactMap { $0["media_type"]?.stringValue }).sorted(by: codePointLess)
        var omp: [String: JSONValue] = [
            "protocol_version": .string(protocolVersion),
            "origin": .string(storeOrigin),
            "origin_name": .string(manifest.generator),
            "exported_at": .string(stamp),
            "profiles": .array([.string("minimal")]),
            "selection": .string(manifest.exportMode == .full ? "snapshot" : "selection"),
            "intent": .string("copy"),
            "media_types": .array(mediaTypes.map(JSONValue.string)),
            "files": .array(files),
            extensionPrefix + "format": .string(manifest.format),
            extensionPrefix + "generator": .string(manifest.generator),
            extensionPrefix + "conformance_level": .string(manifest.conformanceLevel.rawValue),
            extensionPrefix + "counts": .object(counts.mapValues(JSONValue.int)),
            extensionPrefix + "body_schema_base": .string(schemaBase),
        ]
        if let specURL = manifest.specURL, !specURL.isEmpty { omp[extensionPrefix + "spec_url"] = .string(specURL) }
        if let digest = manifest.bundleDigest, !digest.isEmpty { omp[extensionPrefix + "bundle_digest"] = .string(digest) }
        if let since = manifest.since { omp[extensionPrefix + "since"] = .string(MemDate.format(since)) }

        // Python writes the manifest with `json.dumps(indent=2, sort_keys=True)`; the same shape here.
        try Data((prettyJSON(.object(omp), indent: 0) + "\n").utf8).write(to: outDir.appendingPathComponent(manifestFile))
        return OMPExportReport(outDir: outDir, origin: storeOrigin, memories: memories.count,
                               tombstones: tombstones.count, counts: counts, warnings: warnings)
    }

    /// The OMP memory objects of a bundle (kinds in import order, each in bundle line order),
    /// its tombstone records (in bundle order) and a count per kind. Pure apart from reading the
    /// bundle's files; the bundle — a folder, or a ZIP archive of one — is assumed valid (see
    /// `toOMP`).
    public static func memoryObjects(bundle: URL, manifest: MemManifest? = nil, origin: String? = nil) throws
        -> (memories: [[String: JSONValue]], tombstones: [[String: JSONValue]], counts: [String: Int]) {
        let opened = try BundleArchive.open(bundle)
        defer { opened.close() }
        let bundle = opened.folder
        let manifest = try manifest ?? MemCodec.decoder.decode(
            MemManifest.self, from: Data(contentsOf: bundle.appendingPathComponent("manifest.json")))
        let origin = origin ?? derivedOrigin(generator: manifest.generator)
        let fallback = MemDate.format(manifest.createdAt)
        var counts: [String: Int] = [:]
        var out: [Draft] = []

        let bundleTombstones = try jsonLines(at: bundle.appendingPathComponent("audit/tombstones.jsonl"))
            .map { try MemCodec.decoder.decode(Tombstone.self, from: Data($0.utf8)) }
        let tombstones = bundleTombstones.map { foreignTombstone($0, exportOrigin: origin) ?? tombstoneRecord($0) }
        if !bundleTombstones.isEmpty { counts["tombstone"] = bundleTombstones.count }

        // Decode every native kind once; the cross-record indexes need the whole set.
        var records: [DecodedRecord] = []
        for kind in MemKind.importOrder {
            for line in try jsonLines(at: bundle.appendingPathComponent("items/\(kind.rawValue).jsonl")) {
                let record = try NativeRecord.decode(kind, from: Data(line.utf8))
                records.append(DecodedRecord(kind: kind, record: record, line: line,
                                             key: record.extKey(nativeLine: try record.nativeLine())))
            }
        }
        let index = Index(records)

        for r in records {
            if let restored = restoredForeign(kind: r.kind, line: r.line, origin: origin) {
                out.append(Draft(object: restored, foreign: true))
            } else {
                out.append(Draft(object: memoryObject(r, fallback: fallback, index: index), foreign: false))
            }
            counts[r.kind.rawValue, default: 0] += 1
        }

        // Foreign kinds (passthrough streams) travel as opaque JSON memories.
        let known = Set(MemKind.allCases.map { "\($0.rawValue).jsonl" })
        let itemsDir = bundle.appendingPathComponent("items")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: itemsDir.path)) ?? []).sorted(by: codePointLess)
        for name in names where name.hasSuffix(".jsonl") && !known.contains(name) {
            let kind = String(name.dropLast(".jsonl".count))
            for line in try jsonLines(at: itemsDir.appendingPathComponent(name)) {
                out.append(Draft(object: passthroughObject(kind: kind, line: line, fallback: fallback), foreign: false))
                counts[kind, default: 0] += 1
            }
        }
        return (finish(out), tombstones, counts)
    }

    // MARK: - OMP → `.mem`

    /// Read the OMP export at `omp` and write it as the `.mem` bundle `outBundle`. `omp` is a
    /// bundle directory, an inline export (one JSON file), or a directory in the v0.6 layout.
    /// Memories with a Portable Memory `body_schema` come back as their native records;
    /// everything else becomes an episode; tombstones apply first, and a memory they cover is
    /// not imported.
    @discardableResult
    public static func fromOMP(_ omp: URL, outBundle: URL, generator: String? = nil) async throws -> OMPImportReport {
        let export = try readExport(omp)
        let manifest = export.manifest
        let origin = manifest["origin"]?.stringValue
        let host = OMPImportStore(generator: generator)
        // Writes go through the protocol type, as `BundleImporter`'s do: on the concrete actor,
        // Swift binds a protocol-named call to the protocol extension's default (a no-op) rather
        // than to the actor's witness.
        let store: any PortableMemoryStore = host
        var report = OMPImportReport(outDir: outBundle, origin: origin, form: export.form,
                                     protocolVersion: manifest["protocol_version"]?.stringValue)

        // 1. Tombstones first (section 3.3.4).
        var covered: Set<Covered> = []
        for record in export.tombstones {
            guard let identifier = record["identifier"]?.stringValue, !identifier.isEmpty else {
                report.warnings.append("tombstone without a string identifier skipped")
                continue
            }
            try await store.applyTombstone(tombstoneFromRecord(record, identifier: identifier, origin: origin))
            covered.insert(Covered(origin: originOf(record, origin), identifier: identifier,
                                   rev: record["rev"]?.stringValue))
            report.tombstones += 1
        }
        let gone = try await store.tombstonedTargetIDs()

        // 2. Records: native when the body says so, otherwise an episode.
        for object in export.memories {
            guard let identifier = object["identifier"]?.stringValue, let body = object["body"]?.stringValue else {
                report.warnings.append("memory without a string identifier or body skipped")
                continue
            }
            let kind = nativeKind(object)
            if let kind, let memKind = MemKind(rawValue: kind) {
                if let record = NativeRecord.decode(memKind, body: body) {
                    if let id = record.id, gone.contains(id) { continue }
                    try await writeNative(store, memKind, record, body: body)
                    report.native[kind, default: 0] += 1
                    continue
                }
                report.warnings.append("\(identifier): body does not decode as \(kind); kept as an episode")
            } else if let kind {
                // `nativeKind` already limits the name to a plain identifier; the path check is
                // the second lock on the door before the name becomes a file.
                guard BundlePath.isSafe("items/\(kind).jsonl") else {
                    report.warnings.append("\(identifier): unsafe kind name '\(kind)' skipped")
                    continue
                }
                await host.appendPassthrough(kind: kind, line: body)
                report.passthrough += 1
                continue
            }
            let memOrigin = originOf(object, origin)
            let rev = object["rev"]?.stringValue
            if covered.contains(Covered(origin: memOrigin, identifier: identifier, rev: nil))
                || (rev != nil && covered.contains(Covered(origin: memOrigin, identifier: identifier, rev: rev))) {
                continue
            }
            let (episode, ext) = try episodeFromObject(object, identifier: identifier, body: body,
                                                       origin: origin, manifest: manifest)
            if gone.contains(episode.id) { continue }
            try await store.importEpisode(episode, ext: ext)
            report.foreign += 1
        }

        _ = try await BundleExporter().export(host, to: outBundle)
        return report
    }

    @available(*, deprecated, renamed: "fromOMP(_:outBundle:generator:)")
    @discardableResult
    public static func fromOMP(ompDir: URL, outBundle: URL, generator: String? = nil) async throws -> OMPImportReport {
        try await fromOMP(ompDir, outBundle: outBundle, generator: generator)
    }

    /// The global key a tombstone covers: one revision, or every revision when `rev` is nil.
    struct Covered: Hashable {
        let origin: String?
        let identifier: String
        let rev: String?
    }

    // MARK: - Memory objects

    /// One Portable Memory record as an OMP memory object, its identifier and link targets
    /// still `<kind>:<key>` until `finish` turns them into UUIDs.
    static func memoryObject(_ r: DecodedRecord, fallback: String, index: Index) -> [String: JSONValue] {
        let kind = r.kind.rawValue
        var m: [String: JSONValue] = [
            "identifier": .string(ident(kind, r.key)),
            "protocol_version": .string(protocolVersion),
            "path": .string("items/\(kind)/\(r.key).json"),
            "media_type": .string(jsonMediaType),
            "body_schema": .string(schemaBase + kind + schemaSuffix),
        ]
        var tags = ["portable-memory", "kind:\(kind)"]
        if let title = r.record.title { m["title"] = .string(title) }

        let ts = r.record.timestamps
        let created = ts.created.map(MemDate.format) ?? fallback
        m["created_at"] = .string(created)
        if let validFrom = ts.validFrom { m["valid_from"] = .string(MemDate.format(validFrom)) }
        if let validUntil = ts.validUntil { m["valid_until"] = .string(MemDate.format(validUntil)) }
        if let updated = ts.updated, updated != ts.created { m["updated_at"] = .string(MemDate.format(updated)) }

        tags += r.record.extraTags
        if let claimClass = r.record.claimClass, !claimClass.isEmpty { tags.append("claim:\(claimClass)") }
        m["tags"] = .array(tags.map(JSONValue.string))

        if let provenance = provenance(r.record, at: created) { m["provenance"] = .array(provenance) }
        let links = (links(r, index: index) ?? []) + (r.record.evidence ?? [])
        if !links.isEmpty { m["links"] = .array(links) }

        m["body"] = .string(r.line)
        return m
    }

    static func ident(_ kind: String, _ key: String) -> String { "\(kind):\(key)" }

    static func link(_ target: String, _ rel: String) -> JSONValue {
        .object(["target": .string(target), "rel": .string(rel)])
    }

    /// RFC-0003 `assertedBy` / `claimClass` → one OMP contributor (v0.6 §3.1.1).
    static func provenance(_ record: NativeRecord, at: String) -> [JSONValue]? {
        guard let assertedBy = record.assertedBy, !assertedBy.isEmpty else { return nil }
        let (ptype, rest) = partition(assertedBy, ":")
        var entry: [String: JSONValue] = [
            "id": .string(assertedBy),
            "kind": .string(contributorKind[ptype] ?? "system"),
            "contribution": .string(record.claimClass == ClaimClass.imported ? "imported" : "authored"),
        ]
        if ptype == "model", let rest, !rest.isEmpty { entry["name"] = .string(rest) }
        entry["at"] = .string(at)
        return [.object(entry)]
    }

    static func links(_ r: DecodedRecord, index: Index) -> [JSONValue]? {
        let kind = r.kind.rawValue
        var links: [JSONValue] = []
        for older in index.supersedes[KindKey(kind: r.kind, id: r.key)] ?? [] {
            links.append(link(ident(kind, older), "supersedes"))
        }
        for merged in r.record.mergedFrom ?? [] {
            links.append(link(ident(kind, merged), "derived_from"))
        }
        switch r.record {
        case .episode(let e):
            if let contextID = e.contextID, !contextID.isEmpty { links.append(link(ident("context", contextID), extensionPrefix + "in_context")) }
            links += index.episodeLinks[e.id] ?? []
        case .edge(let e):
            links.append(link(ident("entity", e.srcEntityID), "relates_to"))
            links.append(link(ident("entity", e.dstEntityID), "relates_to"))
        case .fact(let f):
            links += index.factLinks[f.id] ?? []
        case .chunk(let c):
            links.append(link(ident("resource", c.resourceID), "derived_from"))
        case .context(let c):
            if let parentID = c.parentID, !parentID.isEmpty { links.append(link(ident("context", parentID), extensionPrefix + "child_of")) }
        case .community(let c):
            links += c.memberEntityIDs.map { link(ident("entity", $0), "relates_to") }
        default:
            break
        }
        return links.isEmpty ? nil : links
    }

    /// A record of a kind this SDK does not model: opaque JSON, identity from its `id` when it
    /// has one, else from its bytes.
    static func passthroughObject(kind: String, line: String, fallback: String) -> [String: JSONValue] {
        let object = (try? MemCodec.decoder.decode(JSONValue.self, from: Data(line.utf8)))?.objectValue
        let rid = object?["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let key = rid ?? Hashing.sha256Hex(line)
        let m: [String: JSONValue] = [
            "identifier": .string(ident(kind, key)),
            "protocol_version": .string(protocolVersion),
            "path": .string("items/\(kind)/\(key).json"),
            "media_type": .string(jsonMediaType),
            "tags": .array([.string("portable-memory"), .string("kind:\(kind)"), .string("passthrough")]),
            "created_at": .string(fallback),
            "body": .string(line),
        ]
        return m
    }

    /// An episode that came in through `fromOMP` carries its original OMP object under
    /// `ext.omp`; it goes back out as that object (same `origin`, `identifier` and `rev`), with
    /// the body it has now.
    static func restoredForeign(kind: MemKind, line: String, origin: String) -> [String: JSONValue]? {
        guard kind == .episode,
              let object = (try? MemCodec.decoder.decode(JSONValue.self, from: Data(line.utf8)))?.objectValue,
              let kept = object[extOMP]?.objectValue, kept["identifier"]?.stringValue != nil
        else { return nil }
        var m = kept
        m["body"] = object["details"] ?? .string("")
        if m["origin"] == .string(origin) { m["origin"] = nil }
        return m
    }

    /// A memory object before `finish`: its identifier and link targets may still be
    /// `<kind>:<key>`.
    struct Draft {
        var object: [String: JSONValue]
        /// Restored from another system (`restoredForeign`), not derived from a record.
        var foreign: Bool
    }

    /// Give every memory its v0.6.1 identity: a UUID `identifier` (the Portable Memory name kept
    /// in `portablememory.id`), link targets that name the same UUIDs, a `checksum` and a `rev`.
    ///
    /// A restored foreign memory keeps its own `identifier`, `checksum` and `rev` when its
    /// identifier already is a UUID; one imported from a v0.6 export gets a UUID now (and a
    /// `rev` if it has none), its `evidence` becomes `supported_by` links, and only targets
    /// inside the export are rewritten. A native memory's link to a record outside the export
    /// says `dangling`.
    static func finish(_ drafts: [Draft]) -> [[String: JSONValue]] {
        let exported = Set(drafts.compactMap { $0.object["identifier"]?.stringValue })
        return drafts.map { draft in
            var m = draft.object
            let old = m["identifier"]?.stringValue ?? ""
            let identifier = ompIdentifier(old)
            m["identifier"] = .string(identifier)
            if identifier != old { m[extensionID] = .string(old) }

            var links = m["links"]?.arrayValue ?? []
            for entry in m["evidence"]?.arrayValue ?? [] {
                guard let e = entry.objectValue, let ref = e["ref"]?.stringValue else { continue }
                var link: [String: JSONValue] = ["rel": .string("supported_by"), "target": .string(ref)]
                for (key, value) in e where key != "ref" { link[key == "dangling" ? key : extensionPrefix + key] = value }
                links.append(.object(link))
            }
            m["evidence"] = nil
            links = links.map { entry in
                guard var link = entry.objectValue, let target = link["target"]?.stringValue else { return entry }
                let mapped = ompIdentifier(target)
                if exported.contains(target) {
                    if mapped != target { link["target"] = .string(mapped); link["type"] = .string("memory") }
                } else if !draft.foreign, MemKind(rawValue: partition(target, ":").0) != nil, target.contains(":") {
                    link["target"] = .string(mapped); link["type"] = .string("memory"); link["dangling"] = .bool(true)
                }
                return .object(link)
            }
            if !links.isEmpty { m["links"] = .array(links) }

            // A foreign memory's checksum is its exporter's claim: kept as it came, recomputed
            // only when the identifier it covers changed, never added.
            if !draft.foreign || (identifier != old && m["checksum"] != nil) {
                m["checksum"] = .string(ompChecksum(m))
            }
            if (m["rev"]?.stringValue ?? "").isEmpty {
                let checksum = m["checksum"]?.stringValue ?? ompChecksum(m)
                m["rev"] = .string(String(partition(checksum, ":").1?.prefix(16) ?? Substring(checksum.prefix(16))))
            }
            return m
        }
    }

    /// A Portable Memory tombstone as an OMP tombstone record (section 3.3.4): the target's
    /// identity, when it was forgotten and by whom. Nothing that restates content.
    static func tombstoneRecord(_ t: Tombstone) -> [String: JSONValue] {
        let name = ident(t.targetKind, t.targetID)
        let when = MemDate.format(t.deletedAt)
        var r: [String: JSONValue] = [
            "identifier": .string(ompIdentifier(name)),
            extensionID: .string(name),
            "forgotten_at": .string(when),
            "provenance": .array([forgetter(t.actor, at: when)]),
            extensionPrefix + "tombstone_id": .string(t.id),
            extensionPrefix + "op": .string(t.op.rawValue),
        ]
        putReason(&r, t.reason)
        if let data = try? MemCodec.encoder.encode(t.derived),
           let wire = try? MemCodec.decoder.decode([String: JSONValue].self, from: data) {
            let derived = wire.filter { isTruthy($0.value) }
            if !derived.isEmpty { r[extensionPrefix + "derived"] = .object(derived) }
        }
        return r
    }

    /// Another system's tombstone, restored under the identifier, origin and revision that
    /// system gave it (see `packTombstone`). Nil for a native tombstone.
    static func foreignTombstone(_ t: Tombstone, exportOrigin: String) -> [String: JSONValue]? {
        guard let packed = unpackTombstone(t.id) else { return nil }
        var r = packed.filter { packedFields.contains($0.key) }
        if r["origin"] == .string(exportOrigin) { r["origin"] = nil }
        putReason(&r, t.reason)
        return r
    }

    static func forgetter(_ actor: String, at when: String) -> JSONValue {
        let actorType = actor.contains(":") ? partition(actor, ":").0 : ((actor == "user" || actor == "owner") ? "user" : "system")
        return .object(["id": .string(actor), "kind": .string(contributorKind[actorType] ?? "system"),
                        "contribution": .string("forgot"), "at": .string(when)])
    }

    static func putReason(_ record: inout [String: JSONValue], _ reason: String?) {
        guard let reason, !reason.isEmpty else { return }
        if tombstoneReasons.contains(reason) { record["reason"] = .string(reason) } else { record[extensionPrefix + "reason"] = .string(reason) }
    }

    /// What a foreign tombstone keeps through a `.mem` bundle, exactly as it came.
    static let packedFields: Set<String> = ["identifier", "origin", "rev", "checksum", "forgotten_at", "provenance"]
    static let packMarker = "omp1."

    /// A Portable Memory tombstone names its target by a local id and has no field for foreign
    /// data, so the identifier another system knows the memory by would be lost, and a tombstone
    /// naming something nobody else has seen stops nothing there. The fields that must survive
    /// travel in the tombstone's own `id`: `omp1.` and the base64url (no padding) of their
    /// canonical JSON.
    static func packTombstone(_ record: [String: JSONValue], origin: String?) -> String {
        var payload = record.filter { packedFields.contains($0.key) && $0.key != "origin" }
        if let origin, !origin.isEmpty { payload["origin"] = .string(origin) }
        let text = (try? canonicalLine(payload)) ?? "{}"
        let base64 = Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return packMarker + base64
    }

    static func unpackTombstone(_ id: String) -> [String: JSONValue]? {
        guard id.hasPrefix(packMarker) else { return nil }
        var text = String(id.dropFirst(packMarker.count))
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text.append("=") }
        guard let data = Data(base64Encoded: text),
              let payload = (try? MemCodec.decoder.decode(JSONValue.self, from: data))?.objectValue,
              payload["identifier"]?.stringValue != nil else { return nil }
        return payload
    }

    /// The section 1.2 integrity hash: the UTF-8 bytes of `identifier`, `version` (when present:
    /// a string as it is, a number in its shortest round-trip form), `created_at`, `updated_at`
    /// (when present) and `media_type`, each followed by `0x0A`, then the body bytes;
    /// `sha256:<hex>`.
    public static func ompChecksum(_ memory: [String: JSONValue]) -> String {
        var parts: [String] = [memory["identifier"].map(scalarText) ?? ""]
        if let version = memory["version"] { parts.append(version.stringValue ?? (try? canonicalLine(version)) ?? "") }
        parts.append(memory["created_at"].map(scalarText) ?? "")
        if let updated = memory["updated_at"] { parts.append(scalarText(updated)) }
        parts.append(memory["media_type"].map(scalarText) ?? "")
        var data = Data()
        for part in parts {
            data.append(contentsOf: Array(part.utf8))
            data.append(0x0A)
        }
        data.append(contentsOf: Array((memory["body"].map(scalarText) ?? "").utf8))
        return "sha256:" + Hashing.sha256Hex(data)
    }

    // MARK: - OMP → records

    /// The Portable Memory kind a memory declares — by `body_schema` first, by the
    /// `kind:<kind>` tag otherwise — or nil for a foreign memory. The name is untrusted input
    /// that later names a file, so it must be a plain identifier (`isPlainKindName`).
    static func nativeKind(_ object: [String: JSONValue]) -> String? {
        var kind: String?
        if let schema = object["body_schema"]?.stringValue, schema.hasPrefix(schemaBase), schema.hasSuffix(schemaSuffix) {
            let tail = String(schema.dropFirst(schemaBase.count))
            kind = tail.hasSuffix(schemaSuffix) ? String(tail.dropLast(schemaSuffix.count)) : ""
        } else if let tags = object["tags"]?.arrayValue, tags.contains(.string("portable-memory")),
                  object["media_type"] == .string(jsonMediaType) {
            kind = tags.lazy.compactMap { $0.stringValue }.first { $0.hasPrefix("kind:") }.map { String($0.dropFirst("kind:".count)) }
        }
        if let kind, isPlainKindName(kind) { return kind }
        return nil
    }

    /// `^[A-Za-z][A-Za-z0-9_-]{0,63}$` — a kind name read from an OMP export becomes a stream
    /// name (`items/<kind>.jsonl`) on export, so only a plain identifier is accepted; anything
    /// else is a foreign memory.
    static func isPlainKindName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (1...64).contains(scalars.count) else { return false }
        func letter(_ s: Unicode.Scalar) -> Bool { ("A"..."Z").contains(s) || ("a"..."z").contains(s) }
        func digit(_ s: Unicode.Scalar) -> Bool { ("0"..."9").contains(s) }
        guard letter(scalars[0]) else { return false }
        return scalars.dropFirst().allSatisfy { letter($0) || digit($0) || $0 == "_" || $0 == "-" }
    }

    /// Hand a decoded record to the store the way `BundleImporter` does: the record, then the
    /// foreign remainder of its body as `ext` (RFC-0002).
    static func writeNative(_ store: any PortableMemoryStore, _ kind: MemKind, _ record: NativeRecord, body: String) async throws {
        let ext = record.foreignExt(line: Data(body.utf8))
        if case .episode(let e) = record {
            try await store.importEpisode(e, ext: ext)
            return
        }
        try await record.write(to: store)
        if let ext {
            try await store.importExt(kind: kind, key: record.extKey(nativeLine: try record.nativeLine()), ext: ext)
        }
    }

    /// The episode id for a foreign memory: deterministic in its global key, so the same memory
    /// imported twice merges (I-8 asks the receiver to keep the mapping; `metadata` keeps it).
    static func localID(origin: String?, identifier: String) -> String {
        "omp_" + Hashing.sha256Hex("\(origin ?? "")\n\(identifier)").prefix(24)
    }

    /// A foreign OMP memory as a Portable Memory episode plus the `ext` that keeps the whole
    /// object (minus the body, which is `details`) for a faithful re-export.
    static func episodeFromObject(_ object: [String: JSONValue], identifier: String, body: String,
                                  origin: String?, manifest: [String: JSONValue]) throws -> (PortableEpisode, String) {
        let memOrigin = object["origin"]?.stringValue ?? origin
        let created = timestamp(object["created_at"]) ?? timestamp(manifest["exported_at"]) ?? Date(timeIntervalSince1970: 0)
        let validFrom = timestamp(object["valid_from"])
        let validUntil = timestamp(object["valid_until"])
        let updated = timestamp(object["updated_at"])
        let title = object["title"]?.stringValue
        let tags = object["tags"]?.arrayValue?.compactMap { $0.stringValue } ?? []

        let (claimClass, assertedBy, mergedFrom) = claimOf(object, origin: memOrigin)
        var meta: [String: String] = ["omp_identifier": identifier]
        let carried: [(String, String?)] = [
            ("omp_origin", memOrigin),
            ("omp_path", object["path"]?.stringValue),
            ("omp_media_type", object["media_type"]?.stringValue),
            ("omp_protocol_version", object["protocol_version"]?.stringValue),
            ("omp_rev", object["rev"]?.stringValue),
            ("omp_checksum", object["checksum"]?.stringValue),
            ("omp_exported_at", manifest["exported_at"]?.stringValue),
        ]
        for (key, value) in carried { if let value, !value.isEmpty { meta[key] = value } }
        if let version = object["version"], version != .null {
            meta["omp_version"] = try version.stringValue ?? canonicalLine(version)
        }

        let heading = (title?.isEmpty == false) ? title! : firstLine(body)
        let episode = PortableEpisode(
            id: localID(origin: memOrigin, identifier: identifier),
            eventTime: validFrom ?? created, mentionTime: updated ?? created, ingestionTime: created,
            sourceType: "note", sourceID: identifier, actors: [], summary: clip(heading, 120), details: body,
            sensitivity: "low", deletedAt: nil, metadata: meta, contextID: nil, categories: tags,
            importance: 0.5, confidence: 0.7, lifecycleState: "HOT", extractionState: "done",
            lastAccessed: nil, accessCount: 0, pinned: false, expirationDate: validUntil, vaultRefs: [],
            speaker: nil, claimClass: claimClass, assertedBy: assertedBy, mergedFrom: mergedFrom)
        var kept = object
        kept["body"] = nil
        if let memOrigin, !memOrigin.isEmpty, kept["origin"] == nil { kept["origin"] = .string(memOrigin) }
        return (episode, try canonicalLine([extOMP: .object(kept)]))
    }

    /// RFC-0003 provenance from an OMP memory: the relation of its `supported_by` links
    /// (`portablememory.relation`, or a v0.6 evidence `relation`) picks the class, the
    /// contributor list names who stands behind it; without either, the authorship is unknown
    /// (section 3.1) and the fields stay unset.
    static func claimOf(_ object: [String: JSONValue], origin: String?) -> (String?, String?, [String]?) {
        let contributors = object["provenance"]?.arrayValue?.compactMap { $0.objectValue } ?? []
        let evidence = object["evidence"]?.arrayValue?.compactMap { $0.objectValue } ?? []
        let links = object["links"]?.arrayValue?.compactMap { $0.objectValue } ?? []

        let relations = evidence.compactMap { $0["relation"]?.stringValue }
            + links.filter { $0["rel"] == .string("supported_by") }
                .compactMap { ($0[extensionPrefix + "relation"] ?? $0["relation"])?.stringValue }
        var claimClass = relations.lazy.compactMap { claim[$0] }.first
        if claimClass == nil, links.contains(where: { $0["rel"] == .string("derived_from") }) {
            claimClass = ClaimClass.merged
        }
        let humans = contributors.filter { $0["kind"] == .string("human") }
        if claimClass == nil {
            if contributors.contains(where: { $0["contribution"] == .string("imported") }) {
                claimClass = ClaimClass.imported
            } else if !humans.isEmpty {
                claimClass = ClaimClass.asserted
            } else if !contributors.isEmpty {
                claimClass = ClaimClass.imported   // an agent or system wrote it and nothing says from what
            }
        }

        var principal: String?
        let standing = (claimClass == ClaimClass.asserted && !humans.isEmpty) ? humans[0] : contributors.first
        if let standing, let id = standing["id"]?.stringValue, !id.isEmpty {
            let (ptype, _) = partition(id, ":")
            if !id.contains(":") || contributorKind[ptype] == nil {
                principal = "\(principalType[standing["kind"]?.stringValue ?? ""] ?? "system"):\(id)"
            } else {
                principal = id
            }
        }

        var merged: [String] = []
        if claimClass == ClaimClass.merged {
            merged = links.compactMap { l in
                guard l["rel"] == .string("derived_from"), let target = l["target"]?.stringValue else { return nil }
                return localID(origin: l["origin"]?.stringValue ?? origin, identifier: target)
            }
        }
        return (claimClass, principal, merged.isEmpty ? nil : merged)
    }

    /// The origin a memory or tombstone names for itself, else the export's.
    static func originOf(_ object: [String: JSONValue], _ fallback: String?) -> String? {
        if let own = object["origin"]?.stringValue, !own.isEmpty { return own }
        return fallback
    }

    /// `(kind, id)` when a tombstone covers a Portable Memory record: by `portablememory.id`, or
    /// by a v0.6 `<kind>:<id>` identifier.
    static func nativeName(_ record: [String: JSONValue]) -> (kind: String, id: String)? {
        var name = record[extensionID]?.stringValue
        if name == nil {
            guard let identifier = record["identifier"]?.stringValue, !isLowercaseUUID(identifier) else { return nil }
            name = identifier
        }
        let (kind, rest) = partition(name!, ":")
        guard let rest, !rest.isEmpty, MemKind(rawValue: kind) != nil else { return nil }
        return (kind, rest)
    }

    /// An OMP tombstone (a v0.6.1 record, or a v0.6 object flagged `tombstone: true`) as a
    /// Portable Memory tombstone. One for a foreign memory targets the episode that memory
    /// becomes; one that names a `rev` targets that revision only, so it never deletes another
    /// revision of the same memory.
    static func tombstoneFromRecord(_ record: [String: JSONValue], identifier: String, origin: String?) -> Tombstone {
        let when = timestamp(record["forgotten_at"]) ?? timestamp(record["created_at"]) ?? Date(timeIntervalSince1970: 0)
        let contributors = record["provenance"]?.arrayValue?.compactMap { $0.objectValue } ?? []
        let actor = contributors.lazy.compactMap { $0["id"]?.stringValue }.first { !$0.isEmpty } ?? "omp"
        let op = record[extensionPrefix + "op"]?.stringValue.flatMap(TombstoneOp.init(rawValue:)) ?? .delete
        let reason = record["reason"]?.stringValue ?? record[extensionPrefix + "reason"]?.stringValue
        var derived = DerivedRefs()
        if let kept = record[extensionPrefix + "derived"]?.objectValue, let decoded = derivedRefs(kept) { derived = decoded }

        let targetKind: String, targetID: String, tid: String
        if let native = nativeName(record) {
            targetKind = native.kind; targetID = native.id
            let kept = record[extensionPrefix + "tombstone_id"]?.stringValue ?? ""
            tid = kept.isEmpty
                ? "omp_ts_" + Hashing.sha256Hex("\(origin ?? "")\n\(identifier)\n\(MemDate.format(when))").prefix(16)
                : kept
        } else {
            let ownOrigin = originOf(record, origin)
            let rev = nonEmpty(record["rev"])
            targetKind = MemKind.episode.rawValue
            targetID = localID(origin: ownOrigin, identifier: rev.map { "\(identifier)\n\($0)" } ?? identifier)
            tid = packTombstone(record, origin: ownOrigin)
        }
        return Tombstone(id: tid, op: op, targetKind: targetKind, targetID: targetID,
                         deletedAt: when, reason: reason, actor: actor, derived: derived)
    }

    /// A string value, nil when absent, not a string or empty.
    static func nonEmpty(_ value: JSONValue?) -> String? {
        guard let s = value?.stringValue, !s.isEmpty else { return nil }
        return s
    }

    /// `DerivedRefs` from a partial wire object: absent (or null) keys fall back to the field
    /// default, like the Python SDK's `from_wire`; a wrong-typed value fails the whole decode.
    static func derivedRefs(_ kept: [String: JSONValue]) -> DerivedRefs? {
        let defaults: [String: JSONValue] = [
            "sentenceIDs": .array([]), "factIDs": .array([]), "edgeIDs": .array([]), "entityIDs": .array([]),
            "chunkIDs": .array([]), "episodeLinkCount": .int(0), "embeddingCacheKeys": .array([]),
        ]
        var full = kept.filter { $0.value != .null }
        for (key, value) in defaults where full[key] == nil { full[key] = value }
        guard let data = try? MemCodec.encoder.encode(full) else { return nil }
        return try? MemCodec.decoder.decode(DerivedRefs.self, from: data)
    }

    // MARK: - Reading an OMP export

    struct Export {
        var manifest: [String: JSONValue]
        var memories: [[String: JSONValue]]
        var tombstones: [[String: JSONValue]]
        var form: String
    }

    /// An OMP export in any form this adapter reads: a v0.6.1 bundle (the manifest lists its
    /// record files in `files`), a v0.6.1 inline export (one JSON object holding `tombstones`
    /// and `memories`, as a file or as a directory's `manifest.json`), or the v0.6 layout
    /// (memory objects in one file, tombstones among them).
    static func readExport(_ url: URL) throws -> Export {
        if isFile(url) {
            let object = try jsonObject(url, name: url.lastPathComponent)
            return try inline(object)
        }
        let manifestURL = url.appendingPathComponent(manifestFile)
        let manifest = isFile(manifestURL) ? try jsonObject(manifestURL, name: manifestFile) : [:]
        if manifest["files"] != nil { return try readBundle(root: url, manifest: manifest) }
        if manifest["memories"] != nil || manifest["tombstones"] != nil { return try inline(manifest) }
        let objects = try readMemories(root: url, manifest: manifest)
        return Export(manifest: manifest, memories: objects.filter { $0["tombstone"] != .bool(true) },
                      tombstones: objects.filter { $0["tombstone"] == .bool(true) }, form: "v0.6")
    }

    static func inline(_ object: [String: JSONValue]) throws -> Export {
        Export(manifest: object, memories: try objects(object["memories"] ?? .array([]), name: "memories"),
               tombstones: try objects(object["tombstones"] ?? .array([]), name: "tombstones"), form: "inline")
    }

    /// The records of a v0.6.1 bundle, every listed file's count and checksum checked.
    static func readBundle(root: URL, manifest: [String: JSONValue]) throws -> Export {
        var export = Export(manifest: manifest, memories: [], tombstones: [], form: "bundle")
        guard let entries = manifest["files"]?.arrayValue else { throw OMPAdapterError.badFileEntry("files is not a list") }
        for entry in entries {
            guard let file = entry.objectValue, let name = file["path"]?.stringValue else {
                throw OMPAdapterError.badFileEntry("a files entry has no path")
            }
            let kind = file["kind"]?.stringValue
            guard kind == "memories" || kind == "tombstones" else { continue }   // `references` hold bodies
            guard let url = BundlePath.safeURL(name, in: root) else { throw OMPAdapterError.fileOutsideExport(name) }
            guard let data = try readBytes(url) else { throw OMPAdapterError.missingFile(name) }
            if let checksum = file["checksum"]?.stringValue, checksum.hasPrefix("sha256:"),
               checksum != "sha256:" + Hashing.sha256Hex(data) {
                throw OMPAdapterError.checksumMismatch(name)
            }
            let records = try objects(.array(jsonLines(data).map { try decodeJSON(Data($0.utf8), name: name) }), name: name)
            if case .int(let count)? = file["count"], count != records.count {
                throw OMPAdapterError.countMismatch(path: name, declared: count, found: records.count)
            }
            if kind == "memories" { export.memories += records } else { export.tombstones += records }
        }
        return export
    }

    static func jsonObject(_ url: URL, name: String) throws -> [String: JSONValue] {
        guard let data = try readBytes(url) else { throw OMPAdapterError.missingFile(name) }
        guard case .object(let object) = try decodeJSON(data, name: name) else { throw OMPAdapterError.notAnObject(name) }
        return object
    }

    static func objects(_ value: JSONValue, name: String) throws -> [[String: JSONValue]] {
        guard case .array(let values) = value else { throw OMPAdapterError.notMemoryObjects(name) }
        return try values.map {
            guard case .object(let object) = $0 else { throw OMPAdapterError.notMemoryObjects(name) }
            return object
        }
    }

    /// Write records as JSON Lines (canonical JSON) and return their `files` entry.
    static func writeRecords(_ records: [[String: JSONValue]], kind: String, to url: URL) throws -> JSONValue {
        var data = Data()
        for record in records {
            data.append(contentsOf: Array(try canonicalLine(record).utf8))
            data.append(0x0A)
        }
        try data.write(to: url)
        return .object([
            "path": .string(url.lastPathComponent), "kind": .string(kind),
            "count": .int(records.count), "checksum": .string("sha256:" + Hashing.sha256Hex(data)),
        ])
    }

    /// The memory objects of a v0.6 export: the file the manifest names, else the first of the
    /// conventional names. JSON Lines or a JSON array (bare, or under `memories`). `CHECKSUMS`,
    /// when present, must match.
    static func readMemories(root: URL, manifest: [String: JSONValue]) throws -> [[String: JSONValue]] {
        var candidates: [String] = []
        if let declared = manifest[extensionPrefix + "memories"]?.stringValue { candidates.append(declared) }
        candidates += [memoriesFile, "memories.json", "export.jsonl", "export.json"]
        guard let name = candidates.first(where: { BundlePath.isSafe($0) && isFile(root.appendingPathComponent($0)) }) else {
            throw OMPAdapterError.noMemoriesFile(root, tried: candidates)
        }
        let data = try readBytes(root.appendingPathComponent(name)) ?? Data()
        try verifyChecksums(root: root, name: name, data: data)
        let values: [JSONValue]
        if name.hasSuffix(".jsonl") {
            values = try jsonLines(data).map { try decodeJSON(Data($0.utf8), name: name) }
        } else {
            switch try decodeJSON(data, name: name) {
            case .array(let array): values = array
            case .object(let object):
                guard let memories = object["memories"] else { values = []; break }
                guard case .array(let array) = memories else { throw OMPAdapterError.notMemoryObjects(name) }
                values = array
            default: throw OMPAdapterError.notMemoryObjects(name)
            }
        }
        return try values.map {
            guard case .object(let object) = $0 else { throw OMPAdapterError.notMemoryObjects(name) }
            return object
        }
    }

    static func verifyChecksums(root: URL, name: String, data: Data) throws {
        guard let sums = try readBytes(root.appendingPathComponent(checksumsFile)) else { return }
        for raw in String(decoding: sums, as: UTF8.self).unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(String.UnicodeScalarView(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let split = line.firstIndex(where: { $0.isWhitespace }) else { continue }
            let hash = String(line[..<split])
            let path = line[split...].trimmingCharacters(in: .whitespacesAndNewlines)
            if path == name, hash != Hashing.sha256Hex(data) { throw OMPAdapterError.checksumMismatch(name) }
        }
    }

    // MARK: - Small helpers

    /// A file's bytes, nil when it does not exist, an error when it exceeds `MemLimits`.
    static func readBytes(_ url: URL) throws -> Data? {
        guard let size = MemLimits.fileSize(url) else { return nil }
        if size > MemLimits.maxFileBytes { throw OMPAdapterError.fileTooLarge(url.lastPathComponent) }
        return try Data(contentsOf: url)
    }

    static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Non-blank, trimmed lines of a JSONL file, or `[]` when it does not exist.
    static func jsonLines(at url: URL) throws -> [String] {
        guard let data = try readBytes(url) else { return [] }
        return jsonLines(data)
    }

    static func jsonLines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { String(String.UnicodeScalarView($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func decodeJSON(_ data: Data, name: String) throws -> JSONValue {
        do { return try MemCodec.decoder.decode(JSONValue.self, from: data) }
        catch { throw OMPAdapterError.malformedJSON(name) }
    }

    /// One value as a canonical JSON line (spec §1.1) through the SDK's own codec.
    static func canonicalLine(_ value: JSONValue) throws -> String {
        String(decoding: try MemCodec.encoder.encode(value), as: UTF8.self)
    }

    static func canonicalLine(_ object: [String: JSONValue]) throws -> String {
        try canonicalLine(.object(object))
    }

    /// Python's `json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=True)`, byte for byte:
    /// two-space indentation, `": "` after a key, keys in code-point order, scalars in canonical
    /// form, `{}` / `[]` for empty containers.
    static func prettyJSON(_ value: JSONValue, indent: Int) -> String {
        let inner = String(repeating: " ", count: indent + 2)
        let outer = String(repeating: " ", count: indent)
        switch value {
        case .object(let object):
            if object.isEmpty { return "{}" }
            let items = object.keys.sorted(by: codePointLess).map {
                "\(inner)\(scalarJSON(.string($0))): \(prettyJSON(object[$0]!, indent: indent + 2))"
            }
            return "{\n" + items.joined(separator: ",\n") + "\n" + outer + "}"
        case .array(let array):
            if array.isEmpty { return "[]" }
            let items = array.map { inner + prettyJSON($0, indent: indent + 2) }
            return "[\n" + items.joined(separator: ",\n") + "\n" + outer + "]"
        default:
            return scalarJSON(value)
        }
    }

    /// A scalar's JSON text through the canonical codec (same escaping and number form as every
    /// record line).
    static func scalarJSON(_ value: JSONValue) -> String {
        guard let data = try? MemCodec.encoder.encode([value]) else { return "null" }
        return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
    }

    /// Python's `str()` of a JSON scalar; containers take their canonical JSON.
    static func scalarText(_ value: JSONValue) -> String {
        switch value {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .uint(let u): return String(u)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "True" : "False"
        case .null: return "None"
        case .array, .object: return (try? canonicalLine(value)) ?? ""
        }
    }

    /// Python truthiness of a JSON value: empty containers, `0`, `""`, `false` and `null` are false.
    static func isTruthy(_ value: JSONValue) -> Bool {
        switch value {
        case .null: return false
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .uint(let u): return u != 0
        case .double(let d): return d != 0
        case .string(let s): return !s.isEmpty
        case .array(let a): return !a.isEmpty
        case .object(let o): return !o.isEmpty
        }
    }

    static func timestamp(_ value: JSONValue?) -> Date? {
        guard let s = value?.stringValue, !s.isEmpty else { return nil }
        return MemDate.parse(s)
    }

    /// `str.partition(sep)`: the text before the first `sep`, and the text after it (nil when
    /// `sep` does not occur).
    static func partition(_ s: String, _ separator: Character) -> (String, String?) {
        guard let at = s.firstIndex(of: separator) else { return (s, nil) }
        return (String(s[..<at]), String(s[s.index(after: at)...]))
    }

    /// The text before the first `\n` (code-point wise, like Python's `split("\n", 1)[0]`).
    static func firstLine(_ s: String) -> String {
        guard let at = s.unicodeScalars.firstIndex(of: "\n") else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars[..<at]))
    }

    /// The first `count` code points (Python's `s[:count]`).
    static func clip(_ s: String, _ count: Int) -> String {
        var out = ""
        out.unicodeScalars.append(contentsOf: s.unicodeScalars.prefix(count))
        return out
    }

    /// Code-point order — Python's `sorted()` over `str`, and the order `MemCodec` sorts keys in.
    static func codePointLess(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars)
    }

    // MARK: - Decoded records and the cross-record index

    struct DecodedRecord {
        let kind: MemKind
        let record: NativeRecord
        let line: String   // the bundle line, verbatim — the OMP body
        let key: String    // the RFC-0002 sidecar key: id, or the SHA-256 of the native line
    }

    struct KindKey: Hashable {
        let kind: MemKind
        let id: String
    }

    /// Cross-record facts an OMP reader wants as typed edges: which record supersedes which,
    /// and the fact / episode links, keyed so the memory that carries the edge finds them in
    /// one lookup.
    struct Index {
        var supersedes: [KindKey: [String]] = [:]
        var factLinks: [String: [JSONValue]] = [:]
        var episodeLinks: [String: [JSONValue]] = [:]

        init(_ records: [DecodedRecord]) {
            for r in records {
                if let newer = r.record.supersededBy, !newer.isEmpty, let id = r.record.id {
                    supersedes[KindKey(kind: r.kind, id: newer), default: []].append(id)
                }
                switch r.record {
                case .factLink(let l):
                    if l.linkType == "evidence_of" {
                        // src is evidence of dst → dst derives from src.
                        factLinks[l.dstFactID, default: []].append(link(ident("fact", l.srcFactID), "derived_from"))
                    } else {
                        factLinks[l.srcFactID, default: []].append(link(ident("fact", l.dstFactID), extensionPrefix + l.linkType))
                    }
                case .episodeLink(let l):
                    episodeLinks[l.srcEpisodeID, default: []].append(link(ident("episode", l.dstEpisodeID), "relates_to"))
                default:
                    break
                }
            }
        }
    }

    /// One record of any native kind, typed, so the per-kind rules read as one switch.
    enum NativeRecord {
        case episode(PortableEpisode), entity(PortableEntity), edge(PortableEdge), fact(PortableFact)
        case factLink(PortableFactLink), episodeLink(PortableEpisodeLink), resource(PortableResource)
        case chunk(PortableChunk), core(PortableCore), procedure(PortableProcedure), context(PortableContext)
        case community(PortableCommunity), category(PortableCategory), preference(PortablePreference)
        case secretRef(PortableSecretRef)

        static func decode(_ kind: MemKind, from data: Data) throws -> NativeRecord {
            let d = MemCodec.decoder
            switch kind {
            case .episode: return .episode(try d.decode(PortableEpisode.self, from: data))
            case .entity: return .entity(try d.decode(PortableEntity.self, from: data))
            case .edge: return .edge(try d.decode(PortableEdge.self, from: data))
            case .fact: return .fact(try d.decode(PortableFact.self, from: data))
            case .factLink: return .factLink(try d.decode(PortableFactLink.self, from: data))
            case .episodeLink: return .episodeLink(try d.decode(PortableEpisodeLink.self, from: data))
            case .resource: return .resource(try d.decode(PortableResource.self, from: data))
            case .chunk: return .chunk(try d.decode(PortableChunk.self, from: data))
            case .core: return .core(try d.decode(PortableCore.self, from: data))
            case .procedure: return .procedure(try d.decode(PortableProcedure.self, from: data))
            case .context: return .context(try d.decode(PortableContext.self, from: data))
            case .community: return .community(try d.decode(PortableCommunity.self, from: data))
            case .category: return .category(try d.decode(PortableCategory.self, from: data))
            case .preference: return .preference(try d.decode(PortablePreference.self, from: data))
            case .secretRef: return .secretRef(try d.decode(PortableSecretRef.self, from: data))
            }
        }

        /// A record from an OMP body, or nil when the body does not decode as `kind`.
        static func decode(_ kind: MemKind, body: String) -> NativeRecord? {
            try? decode(kind, from: Data(body.utf8))
        }

        func nativeLine() throws -> String {
            switch self {
            case .episode(let x): return try MemCodec.line(x)
            case .entity(let x): return try MemCodec.line(x)
            case .edge(let x): return try MemCodec.line(x)
            case .fact(let x): return try MemCodec.line(x)
            case .factLink(let x): return try MemCodec.line(x)
            case .episodeLink(let x): return try MemCodec.line(x)
            case .resource(let x): return try MemCodec.line(x)
            case .chunk(let x): return try MemCodec.line(x)
            case .core(let x): return try MemCodec.line(x)
            case .procedure(let x): return try MemCodec.line(x)
            case .context(let x): return try MemCodec.line(x)
            case .community(let x): return try MemCodec.line(x)
            case .category(let x): return try MemCodec.line(x)
            case .preference(let x): return try MemCodec.line(x)
            case .secretRef(let x): return try MemCodec.line(x)
            }
        }

        func extKey(nativeLine: String) -> String {
            switch self {
            case .episode(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .entity(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .edge(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .fact(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .factLink(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .episodeLink(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .resource(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .chunk(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .core(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .procedure(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .context(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .community(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .category(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .preference(let x): return Interop.extKey(x, nativeLine: nativeLine)
            case .secretRef(let x): return Interop.extKey(x, nativeLine: nativeLine)
            }
        }

        /// The foreign remainder of `line` (RFC-0002), extracted the way `BundleImporter` does.
        func foreignExt(line: Data) -> String? {
            switch self {
            case .episode: return Interop.extractEpisodeExt(line: line)
            case .entity(let x): return Interop.extractExt(line: line, record: x)
            case .edge(let x): return Interop.extractExt(line: line, record: x)
            case .fact(let x): return Interop.extractExt(line: line, record: x)
            case .factLink(let x): return Interop.extractExt(line: line, record: x)
            case .episodeLink(let x): return Interop.extractExt(line: line, record: x)
            case .resource(let x): return Interop.extractExt(line: line, record: x)
            case .chunk(let x): return Interop.extractExt(line: line, record: x)
            case .core(let x): return Interop.extractExt(line: line, record: x)
            case .procedure(let x): return Interop.extractExt(line: line, record: x)
            case .context(let x): return Interop.extractExt(line: line, record: x)
            case .community(let x): return Interop.extractExt(line: line, record: x)
            case .category(let x): return Interop.extractExt(line: line, record: x)
            case .preference(let x): return Interop.extractExt(line: line, record: x)
            case .secretRef(let x): return Interop.extractExt(line: line, record: x)
            }
        }

        func write(to store: any PortableMemoryStore) async throws {
            switch self {
            case .episode(let x): try await store.importEpisode(x, ext: nil)
            case .entity(let x): try await store.importEntity(x)
            case .edge(let x): try await store.importEdge(x)
            case .fact(let x): try await store.importFact(x)
            case .factLink(let x): try await store.importFactLink(x)
            case .episodeLink(let x): try await store.importEpisodeLink(x)
            case .resource(let x): try await store.importResource(x)
            case .chunk(let x): try await store.importChunk(x)
            case .core(let x): try await store.importCoreBlock(x)
            case .procedure(let x): try await store.importProcedure(x)
            case .context(let x): try await store.importContext(x)
            case .community(let x): try await store.importCommunity(x)
            case .category(let x): try await store.importCategory(x)
            case .preference(let x): try await store.importPreference(x)
            case .secretRef(let x): try await store.importSecretRef(x)
            }
        }

        /// The record's own id; nil for the id-less kinds.
        var id: String? {
            switch self {
            case .episode(let x): return x.id
            case .entity(let x): return x.id
            case .edge(let x): return x.id
            case .fact(let x): return x.id
            case .resource(let x): return x.id
            case .chunk(let x): return x.id
            case .core(let x): return x.id
            case .procedure(let x): return x.id
            case .context(let x): return x.id
            case .community(let x): return x.id
            case .secretRef(let x): return x.id
            case .factLink, .episodeLink, .category, .preference: return nil
            }
        }

        var claimClass: String? {
            switch self {
            case .episode(let x): return x.claimClass
            case .entity(let x): return x.claimClass
            case .edge(let x): return x.claimClass
            case .fact(let x): return x.claimClass
            default: return nil
            }
        }

        var assertedBy: String? {
            switch self {
            case .episode(let x): return x.assertedBy
            case .entity(let x): return x.assertedBy
            case .edge(let x): return x.assertedBy
            case .fact(let x): return x.assertedBy
            default: return nil
            }
        }

        var mergedFrom: [String]? {
            switch self {
            case .episode(let x): return x.mergedFrom
            case .entity(let x): return x.mergedFrom
            case .edge(let x): return x.mergedFrom
            case .fact(let x): return x.mergedFrom
            default: return nil
            }
        }

        var supersededBy: String? {
            switch self {
            case .edge(let x): return x.supersededBy
            case .fact(let x): return x.supersededBy
            default: return nil
            }
        }

        /// The memory's `title`: the record's own name or text, first line only, at most 120
        /// code points; nil when there is nothing to say.
        var title: String? {
            let raw: String
            switch self {
            case .episode(let x): raw = x.summary.isEmpty ? OMPAdapter.firstLine(x.details) : x.summary
            case .entity(let x): raw = x.canonicalName
            case .edge(let x): raw = "\(x.srcEntityID) \(x.edgeType) \(x.dstEntityID)"
            case .fact(let x): raw = x.text.isEmpty ? "\(x.subject) \(x.predicate) \(x.object)" : x.text
            case .factLink(let x): raw = "\(x.srcFactID) \(x.linkType) \(x.dstFactID)"
            case .episodeLink(let x): raw = "\(x.srcEpisodeID) \(x.linkType) \(x.dstEpisodeID)"
            case .resource(let x): raw = x.title
            case .chunk(let x): raw = "\(x.resourceID) #\(x.position)"
            case .core(let x): raw = x.id
            case .procedure(let x): raw = x.name
            case .context(let x): raw = x.label
            case .community(let x): raw = x.label
            case .category(let x): raw = x.name
            case .preference(let x): raw = x.key
            case .secretRef(let x): raw = x.label
            }
            let t = OMPAdapter.clip(raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "), 120)
            return t.isEmpty ? nil : t
        }

        /// (created_at, valid_from, valid_until, updated_at) for a record, as the OMP fields mean
        /// them: when the system recorded it, when the claim became true, when it stops.
        var timestamps: (created: Date?, validFrom: Date?, validUntil: Date?, updated: Date?) {
            switch self {
            case .episode(let x): return (x.ingestionTime, x.eventTime, x.expirationDate, nil)
            case .entity(let x): return (x.updatedAt, nil, nil, nil)
            case .edge(let x): return (x.ingestionTime, x.tValidFrom, x.tValidTo, nil)
            case .fact(let x): return (x.createdAt, x.tValidFrom, x.tValidTo, nil)
            case .factLink(let x): return (x.createdAt, nil, nil, nil)
            case .context(let x): return (x.createdAt, nil, nil, nil)
            case .secretRef(let x): return (x.createdAt, nil, nil, nil)
            case .resource(let x): return (x.created, nil, nil, x.modified)
            default: return (nil, nil, nil, nil)
            }
        }

        var extraTags: [String] {
            switch self {
            case .episode(let x):
                var tags = ["source:\(x.sourceType)"] + x.categories.filter { !$0.isEmpty }
                tags.append("sensitivity:\(x.sensitivity)")
                if let contextID = x.contextID, !contextID.isEmpty { tags.append("context:\(contextID)") }
                return tags
            case .entity(let x): return ["type:\(x.type)", "sensitivity:\(x.sensitivity)"]
            case .edge(let x): return ["edge:\(x.edgeType)"]
            case .factLink(let x): return ["link:\(x.linkType)"]
            case .episodeLink(let x): return ["link:\(x.linkType)"]
            case .chunk(let x): return ["sensitivity:\(x.sensitivity)"]
            case .secretRef(let x): return ["sensitivity:\(x.sensitivity)"]
            default: return []
            }
        }

        /// What a fact or an edge rests on: a `supported_by` link per evidence episode, with the
        /// `claimClass` relation as `portablememory.relation`.
        var evidence: [JSONValue]? {
            let refs: [String]
            switch self {
            case .fact(let x): refs = [x.episodeID]
            case .edge(let x): refs = x.evidenceEpisodeIDs
            default: refs = []
            }
            if refs.isEmpty { return nil }
            let relation = claimClass.flatMap { OMPAdapter.relation[$0] } ?? "derived"
            return refs.map {
                .object(["rel": .string("supported_by"), "target": .string(OMPAdapter.ident("episode", $0)),
                         OMPAdapter.extensionPrefix + "relation": .string(relation)])
            }
        }
    }
}

// MARK: - A store for every kind

/// The in-memory host behind `OMPAdapter.fromOMP`: every kind the format has, the `ext` sidecar
/// of each, passthrough streams and tombstones, so an OMP export that carries facts, preferences
/// or procedures comes back as a complete bundle. Mirrors the Python SDK's `_FullStore`.
actor OMPImportStore: PortableMemoryStore {
    let generator: String
    var episodes: [String: PortableEpisode] = [:]
    var episodeExt: [String: String] = [:]
    var ext: [MemKind: [String: String]] = [:]   // kind → record key → foreign-field JSON (RFC-0002)
    var entities: [String: PortableEntity] = [:]
    var edges: [String: PortableEdge] = [:]
    var facts: [String: PortableFact] = [:]
    var factLinks: [String: PortableFactLink] = [:]         // keyed by canonical line: a link is its fields
    var episodeLinks: [String: PortableEpisodeLink] = [:]
    var resources: [String: PortableResource] = [:]
    var chunks: [String: PortableChunk] = [:]
    var coreBlocks: [String: PortableCore] = [:]
    var procedures: [String: PortableProcedure] = [:]
    var contexts: [String: PortableContext] = [:]
    var communities: [String: PortableCommunity] = [:]
    var categories: [String: PortableCategory] = [:]
    var preferences: [String: PortablePreference] = [:]
    var secretRefs: [String: PortableSecretRef] = [:]
    var tombstones: [Tombstone] = []
    var tombstonedIDs: Set<String> = []
    var passthrough: [String: [String]] = [:]

    init(generator: String? = nil) {
        self.generator = generator ?? "portable-memory/\(MemFormat.version)"
    }

    func storeInfo() -> StoreInfo { StoreInfo(generator: generator) }

    // Export readers (sorted by key; the exporter re-orders by native line anyway).
    func exportEpisodes() -> [PortableEpisode] { episodes.values.sorted { $0.id < $1.id } }
    func exportEpisodeExt() -> [String: String] { episodeExt }
    func exportExt(kind: MemKind) -> [String: String] { kind == .episode ? episodeExt : (ext[kind] ?? [:]) }
    func exportEntities() -> [PortableEntity] { entities.values.sorted { $0.id < $1.id } }
    func exportEdges() -> [PortableEdge] { edges.values.sorted { $0.id < $1.id } }
    func exportFacts() -> [PortableFact] { facts.values.sorted { $0.id < $1.id } }
    func exportFactLinks() -> [PortableFactLink] { factLinks.keys.sorted().map { factLinks[$0]! } }
    func exportEpisodeLinks() -> [PortableEpisodeLink] { episodeLinks.keys.sorted().map { episodeLinks[$0]! } }
    func exportResources() -> [PortableResource] { resources.values.sorted { $0.id < $1.id } }
    func exportChunks() -> [PortableChunk] { chunks.values.sorted { $0.id < $1.id } }
    func exportCoreBlocks() -> [PortableCore] { coreBlocks.values.sorted { $0.id < $1.id } }
    func exportProcedures() -> [PortableProcedure] { procedures.values.sorted { $0.id < $1.id } }
    func exportContexts() -> [PortableContext] { contexts.values.sorted { $0.id < $1.id } }
    func exportCommunities() -> [PortableCommunity] { communities.values.sorted { $0.id < $1.id } }
    func exportCategories() -> [PortableCategory] { categories.values.sorted { $0.name < $1.name } }
    func exportPreferences() -> [PortablePreference] { preferences.values.sorted { $0.key < $1.key } }
    func exportSecretRefs() -> [PortableSecretRef] { secretRefs.values.sorted { $0.id < $1.id } }
    func exportTombstones(since: Date?) -> [Tombstone] { tombstones.filter { since == nil || $0.deletedAt >= since! } }
    func exportPassthroughKinds() -> [String] { passthrough.keys.sorted() }
    func exportPassthroughLines(kind: String) -> [String] { passthrough[kind] ?? [] }

    // Import writers
    func tombstonedTargetIDs() -> Set<String> { tombstonedIDs }
    func applyTombstone(_ t: Tombstone) {
        // Kind-agnostic: drop the target from whichever collection holds it and remember the id
        // so a later merge can never resurrect it (spec §5).
        episodes[t.targetID] = nil
        episodeExt[t.targetID] = nil
        for kind in ext.keys { ext[kind]?[t.targetID] = nil }
        entities[t.targetID] = nil
        edges[t.targetID] = nil
        facts[t.targetID] = nil
        resources[t.targetID] = nil
        chunks[t.targetID] = nil
        coreBlocks[t.targetID] = nil
        procedures[t.targetID] = nil
        contexts[t.targetID] = nil
        communities[t.targetID] = nil
        secretRefs[t.targetID] = nil
        tombstonedIDs.insert(t.targetID)
        tombstones.append(t)
    }
    func importEpisode(_ e: PortableEpisode, ext: String?) { episodes[e.id] = e; episodeExt[e.id] = ext }
    func importExt(kind: MemKind, key: String, ext value: String) { ext[kind, default: [:]][key] = value }
    func importEntity(_ e: PortableEntity) { entities[e.id] = e }
    func importEdge(_ e: PortableEdge) { edges[e.id] = e }
    func importFact(_ f: PortableFact) { facts[f.id] = f }
    func importFactLink(_ l: PortableFactLink) { if let key = try? MemCodec.line(l) { factLinks[key] = l } }
    func importEpisodeLink(_ l: PortableEpisodeLink) { if let key = try? MemCodec.line(l) { episodeLinks[key] = l } }
    func importResource(_ r: PortableResource) { resources[r.id] = r }
    func importChunk(_ c: PortableChunk) { chunks[c.id] = c }
    func importCoreBlock(_ c: PortableCore) { coreBlocks[c.id] = c }
    func importProcedure(_ p: PortableProcedure) { procedures[p.id] = p }
    func importContext(_ c: PortableContext) { contexts[c.id] = c }
    func importCommunity(_ c: PortableCommunity) { communities[c.id] = c }
    func importCategory(_ c: PortableCategory) { categories[c.name] = c }
    func importPreference(_ p: PortablePreference) { preferences[p.key] = p }
    func importSecretRef(_ r: PortableSecretRef) { secretRefs[r.id] = r }
    func storePassthrough(kind: String, lines: [String]) { passthrough[kind] = lines }
    func appendPassthrough(kind: String, line: String) { passthrough[kind, default: []].append(line) }
}

// MARK: - Conveniences

extension JSONValue {
    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}

extension MemDate {
    // ISO8601DateFormatter is a non-Sendable class but is safe for concurrent use; one shared
    // read-only instance, like the parsers above.
    nonisolated(unsafe) private static let canonical: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    /// Whole-second UTC RFC 3339 with a literal `Z` — canonical output (spec §1.1), the same
    /// bytes `MemCodec` writes for a `Date` field.
    static func format(_ date: Date) -> String { canonical.string(from: date) }
}
