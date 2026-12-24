import Foundation

public enum MemImportError: Error, CustomStringConvertible {
    case manifestMissing(String)
    case checksumMismatch(String)
    case dimensionMismatch(expected: Int, got: Int)
    case signatureInvalid(String)

    public var description: String {
        switch self {
        case .manifestMissing(let p): return "manifest not found at \(p)"
        case .checksumMismatch(let f): return "checksum mismatch for \(f) — bundle is corrupt (integrity failure)"
        case .dimensionMismatch(let e, let g):
            return "embedding dimension mismatch: bundle=\(g), store=\(e)."
        case .signatureInvalid(let m): return "bundle signature verification failed: \(m)"
        }
    }
}

/// Reads a `.mem` bundle into any `PortableMemoryStore` (spec §4). Idempotent and
/// merge-by-id; tombstones applied FIRST (no resurrection); integrity verified before
/// any write; foreign fields (`ext`, on every kind) and foreign kinds preserved; the host re-derives
/// its own artifacts in `finalizeImport`.
public struct BundleImporter: Sendable {
    public init() {}

    /// Import a bundle. When `trustedKeys` is non-empty the bundle MUST carry a valid
    /// `manifest.sig` signed by one of those keys (authenticity, spec §1.2); otherwise
    /// import throws. An empty set skips signature checking (integrity via checksums
    /// still always runs).
    ///
    /// `dir` is a bundle folder, or a ZIP archive of one. An archive is unpacked into a
    /// private temporary folder for the length of the call (see `BundleArchive`); one that
    /// cannot be unpacked safely throws `MemArchiveError` before the store is touched.
    public func importBundle(_ store: PortableMemoryStore, from dir: URL,
                             reembed: Bool = true, dryRun: Bool = false,
                             trustedKeys: [PortableVerifyingKey] = []) async throws -> MemImportReport {
        let opened = try BundleArchive.open(dir)
        defer { opened.close() }
        let dir = opened.folder
        // 1. Manifest + authenticity + integrity.
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let manifestData = try? Data(contentsOf: manifestURL) else {
            throw MemImportError.manifestMissing(manifestURL.path)
        }
        let manifest = try MemCodec.decoder.decode(MemManifest.self, from: manifestData)
        if !trustedKeys.isEmpty {
            try verifyManifestSignature(dir: dir, manifestData: manifestData, trusted: trustedKeys)
        }
        try verifyChecksums(dir: dir, manifest: manifest)
        let info = try await store.storeInfo()
        if manifest.embeddingsIncluded, info.embeddingDim > 0, manifest.embeddingDim != info.embeddingDim {
            throw MemImportError.dimensionMismatch(expected: info.embeddingDim, got: manifest.embeddingDim)
        }

        var report = MemImportReport()
        if dryRun {
            report.applied = manifest.counts.filter { MemKind(rawValue: $0.key) != nil }
            report.tombstonesApplied = manifest.counts["tombstone"] ?? 0
            return report
        }

        // 2. Tombstones FIRST (§5).
        for t in try readJSONL(dir, "audit/tombstones.jsonl", Tombstone.self) {
            try await store.applyTombstone(t)
            report.tombstonesApplied += 1
        }
        let tombstoned = try await store.tombstonedTargetIDs()
        func bump(_ k: MemKind, _ n: Int = 1) { report.applied[k.rawValue, default: 0] += n }
        // A tombstoned id must NEVER be resurrected by a later merge, for ANY kind — this
        // is the L2 guarantee (spec §5): even when a (stale) bundle still ships the row,
        // the earlier-applied tombstone wins. `gone` guards every merge-by-id call; a row
        // is refused when its own id — or a parent it cannot exist without — is
        // tombstoned. Guarding here (not per-kind, ad hoc) is what keeps the guarantee
        // complete as kinds are added.
        func gone(_ ids: String...) -> Bool {
            guard ids.contains(where: { tombstoned.contains($0) }) else { return false }
            report.skippedTombstoned += 1
            return true
        }

        // 3. Merge items by id, dependency order. Every native kind is read as
        //    (raw line, record): the decoder drops keys it does not model, so the foreign
        //    remainder is pulled from the raw line and handed to the host as `ext`, keyed
        //    by record identity (RFC-0002; spec §10).
        func merge<T: Codable>(_ kind: MemKind, _ type: T.Type, _ relPath: String,
                               refused: (T) -> Bool, write: (T) async throws -> Void) async throws {
            for (line, rec) in try readRecords(dir, relPath, type) {
                if refused(rec) { continue }
                try await write(rec)
                if let ext = Interop.extractExt(line: line, record: rec) {
                    try await store.importExt(kind: kind, key: Interop.extKey(rec, nativeLine: try MemCodec.line(rec)), ext: ext)
                }
                bump(kind)
            }
        }

        try await merge(.context, PortableContext.self, "items/context.jsonl", refused: { gone($0.id) }) { try await store.importContext($0) }
        // category (keyed by name) and preference (keyed by key) carry no id and are not
        // id-targetable by a tombstone, so they merge unconditionally.
        try await merge(.category, PortableCategory.self, "items/category.jsonl", refused: { _ in false }) { try await store.importCategory($0) }
        try await merge(.preference, PortablePreference.self, "items/preference.jsonl", refused: { _ in false }) { try await store.importPreference($0) }
        try await merge(.core, PortableCore.self, "items/core.jsonl", refused: { gone($0.id) }) { try await store.importCoreBlock($0) }
        try await merge(.entity, PortableEntity.self, "items/entity.jsonl", refused: { gone($0.id) }) { try await store.importEntity($0) }

        var importedEpisodeIDs: [String] = []
        for (lineData, e) in try readRecords(dir, "items/episode.jsonl", PortableEpisode.self) {
            if gone(e.id) { continue }
            // Episodes keep their 1.0 seam: the foreign remainder travels with the record.
            try await store.importEpisode(e, ext: Interop.extractEpisodeExt(line: lineData))
            importedEpisodeIDs.append(e.id); bump(.episode)
        }
        try await merge(.resource, PortableResource.self, "items/resource.jsonl", refused: { gone($0.id) }) { try await store.importResource($0) }
        try await merge(.chunk, PortableChunk.self, "items/chunk.jsonl", refused: { gone($0.id, $0.resourceID) }) { try await store.importChunk($0) }
        try await merge(.edge, PortableEdge.self, "items/edge.jsonl", refused: { gone($0.id, $0.srcEntityID, $0.dstEntityID) }) { try await store.importEdge($0) }
        try await merge(.fact, PortableFact.self, "items/fact.jsonl", refused: { gone($0.id, $0.episodeID) }) { try await store.importFact($0) }
        try await merge(.factLink, PortableFactLink.self, "items/factLink.jsonl", refused: { gone($0.srcFactID, $0.dstFactID) }) { try await store.importFactLink($0) }
        try await merge(.episodeLink, PortableEpisodeLink.self, "items/episodeLink.jsonl", refused: { gone($0.srcEpisodeID, $0.dstEpisodeID) }) { try await store.importEpisodeLink($0) }
        try await merge(.procedure, PortableProcedure.self, "items/procedure.jsonl", refused: { gone($0.id) }) { try await store.importProcedure($0) }
        try await merge(.community, PortableCommunity.self, "items/community.jsonl", refused: { gone($0.id) }) { try await store.importCommunity($0) }
        var restoredRefs = 0
        try await merge(.secretRef, PortableSecretRef.self, "items/secretRef.jsonl", refused: { gone($0.id) }) {
            try await store.importSecretRef($0); restoredRefs += 1
        }
        if restoredRefs > 0 {
            report.warnings.append(
                "\(restoredRefs) secret reference(s): metadata skeleton restored, but the encrypted " +
                "VALUE is not in the bundle — transfer it via an authorized encrypted channel (spec §7).")
        }

        // 4. Unknown-kind passthrough — store foreign kinds verbatim (§10). Already
        //    integrity-checked (listed in the manifest). Foreign records are opaque to
        //    this engine, so a tombstone targeting one cannot be enforced here; a store
        //    that natively models the kind is responsible for honoring it.
        let knownFiles = Set(MemKind.allCases.map { "\($0.rawValue).jsonl" })
        let itemsDir = dir.appendingPathComponent("items")
        if let entries = try? FileManager.default.contentsOfDirectory(at: itemsDir, includingPropertiesForKeys: nil) {
            for u in entries where u.pathExtension == "jsonl" && !knownFiles.contains(u.lastPathComponent) {
                let kind = String(u.lastPathComponent.dropLast(6))
                let lines = rawLines(u)
                guard !lines.isEmpty else { continue }
                try await store.storePassthrough(kind: kind, lines: lines)
                report.applied[kind, default: 0] += lines.count
            }
        }

        // 5. Host re-derives FTS/sentences/embeddings; then converge the replica.
        report.reembedded = try await store.finalizeImport(reembedEpisodeIDs: importedEpisodeIDs, reembed: reembed)
        try await store.sync()
        return report
    }

    // MARK: - Internals

    private func verifyManifestSignature(dir: URL, manifestData: Data, trusted: [PortableVerifyingKey]) throws {
        let sigURL = dir.appendingPathComponent("manifest.sig")
        guard let sigData = try? Data(contentsOf: sigURL),
              let token = String(data: sigData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw MemImportError.signatureInvalid("manifest.sig missing") }
        guard PortableSigning.verify(token: token, for: manifestData, trusted: trusted) else {
            throw MemImportError.signatureInvalid("manifest.sig invalid or not signed by a trusted key")
        }
    }

    private func verifyChecksums(dir: URL, manifest: MemManifest) throws {
        let listed = Set(manifest.files.map { $0.path })
        for f in manifest.files {
            // A crafted manifest must not escape the bundle — via absolute/.. paths OR a
            // planted symlink whose target lies outside the bundle.
            guard let fileURL = BundlePath.safeURL(f.path, in: dir) else {
                throw MemImportError.checksumMismatch("\(f.path) (path escapes the bundle)")
            }
            if let size = MemLimits.fileSize(fileURL), size > MemLimits.maxFileBytes {
                throw MemImportError.checksumMismatch("\(f.path) (exceeds \(MemLimits.maxFileBytes)-byte limit)")
            }
            guard let data = try? Data(contentsOf: fileURL) else {
                throw MemImportError.checksumMismatch("\(f.path) (missing)")
            }
            if Hashing.sha256Hex(data) != f.sha256 { throw MemImportError.checksumMismatch(f.path) }
        }
        // No UNLISTED data file may be present — the importer reads items/ and audit/ by
        // fixed path, so an injected file would otherwise be ingested unverified.
        let fm = FileManager.default
        for sub in ["items", "audit", "embeddings"] {
            guard let entries = try? fm.contentsOfDirectory(
                at: dir.appendingPathComponent(sub), includingPropertiesForKeys: nil) else { continue }
            for u in entries {
                let rel = "\(sub)/\(u.lastPathComponent)"
                if !listed.contains(rel) {
                    throw MemImportError.checksumMismatch("\(rel) (present but not listed in manifest)")
                }
            }
        }
    }

    /// Read a native kind's JSONL as (raw line bytes, decoded record) pairs. The raw bytes are
    /// kept so foreign fields can be extracted into `ext` after decoding (the decoder drops
    /// any key not on the record type). Missing file → empty, like the Python reader.
    private func readRecords<T: Decodable>(_ dir: URL, _ relPath: String, _ type: T.Type) throws -> [(line: Data, record: T)] {
        let url = dir.appendingPathComponent(relPath)
        guard let data = try? Data(contentsOf: url) else { return [] }
        var out: [(Data, T)] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, let d = s.data(using: .utf8) else { continue }
            out.append((d, try MemCodec.decoder.decode(T.self, from: d)))
        }
        return out
    }

    /// Verbatim line content for unknown-kind passthrough — does NOT trim, so each
    /// record's bytes survive a round-trip unchanged (only the `\n` framing, inherent to
    /// JSONL, is normalized; empty lines carry no record and are dropped).
    private func rawLines(_ url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    private func readJSONL<T: Decodable>(_ dir: URL, _ relPath: String, _ type: T.Type) throws -> [T] {
        let url = dir.appendingPathComponent(relPath)
        guard let data = try? Data(contentsOf: url) else { return [] }
        var out: [T] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, let d = s.data(using: .utf8) else { continue }
            out.append(try MemCodec.decoder.decode(T.self, from: d))
        }
        return out
    }
}
