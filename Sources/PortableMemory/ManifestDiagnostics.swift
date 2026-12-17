import Foundation

/// Why a `manifest.json` does not parse, in words an implementer can act on.
///
/// The typed decode stops at the first problem and can only say that it failed. This pass
/// runs after such a failure and names every problem it can: required fields that are
/// missing, fields of the wrong JSON type, and values outside what the spec allows (§3).
/// It never runs for a manifest that decodes.
///
/// Every issue starts with `manifest.json does not parse` — the single message both
/// reference validators returned before they named the cause — so code that matches on
/// that text keeps working. The Python SDK reports the same issues in the same words; the
/// shared vectors `Conformance/vectors/manifest-diagnostics.json` pin them.
enum ManifestDiagnostics {
    /// The start of every issue this type returns.
    static let prefix = "manifest.json does not parse"

    /// The fields every manifest carries, in the order the spec lists them (§3).
    private static let required = [
        "format", "generator", "conformanceLevel", "createdAt", "exportMode", "schemaVersion",
        "embeddingModel", "embeddingDim", "embeddingsIncluded", "capabilities", "counts", "files",
    ]
    /// The order fields are checked in, which is the order issues are reported in: the
    /// required fields as the spec lists them, then the optional ones.
    private static let checked = required + ["since", "specURL", "coverage", "scopes", "bundleDigest"]
    private static let levels = ["L0", "L1", "L2", "L3"]
    private static let modes = ["full", "incremental"]
    private static let exampleTime = "2026-06-30T00:00:00Z"
    /// Unicode scalars of an offending value that are shown.
    private static let foundLimit = 40

    /// The issues to report for manifest bytes that did not decode into a `MemManifest`:
    /// one for the missing required fields, then one per field that is present but wrong.
    /// When nothing can be named, the bare `prefix` — what the validator always said.
    static func issues(for data: Data) -> [String] {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return ["\(prefix): not valid JSON"]
        }
        guard case .object(let object) = root else {
            return ["\(prefix): the top level must be a JSON object"]
        }
        var problems: [String] = []
        let missing = required.filter { present(object[$0]) == nil }
        if !missing.isEmpty {
            problems.append("missing required field(s): " + missing.joined(separator: ", "))
        }
        for key in checked {
            guard let value = present(object[key]) else { continue }
            if let problem = problem(with: key, value) { problems.append("`\(key)` \(problem)") }
        }
        return problems.isEmpty ? [prefix] : problems.map { "\(prefix): \($0)" }
    }

    /// A null counts as absent, as it does for the decoder.
    private static func present(_ value: JSONValue?) -> JSONValue? {
        guard let value, value != .null else { return nil }
        return value
    }

    /// What is wrong with a present, non-null value, or nil when it is fine.
    private static func problem(with key: String, _ value: JSONValue) -> String? {
        switch key {
        case "format":
            guard case .string(let s) = value else { return "must be a string" }
            return isSemver(s)
                ? nil : "must be the semver of the on-disk format, for example \"1.2.0\" \(found(s))"
        case "generator", "embeddingModel", "specURL", "bundleDigest":
            if case .string = value { return nil }
            return "must be a string"
        case "conformanceLevel":
            guard case .string(let s) = value else { return "must be a string" }
            return levels.contains(s) ? nil : "must be one of L0, L1, L2, L3 \(found(s))"
        case "exportMode":
            guard case .string(let s) = value else { return "must be a string" }
            return modes.contains(s) ? nil : "must be \"full\" or \"incremental\" \(found(s))"
        case "createdAt", "since":
            if isTimestamp(value) { return nil }
            let problem = "must be an RFC 3339 timestamp, for example \"\(exampleTime)\""
            if case .string(let s) = value { return "\(problem) \(found(s))" }
            return problem
        case "schemaVersion", "embeddingDim":
            return isInteger(value) ? nil : "must be an integer"
        case "embeddingsIncluded":
            if case .bool = value { return nil }
            return "must be a boolean"
        case "capabilities", "scopes":
            if case .array(let items) = value, items.allSatisfy(isString) { return nil }
            return "must be an array of strings"
        case "counts":
            if case .object(let counts) = value, counts.values.allSatisfy(isInteger) { return nil }
            return "must be an object of integer counts"
        case "files":
            if case .array(let entries) = value, entries.allSatisfy(isFileEntry) { return nil }
            return "must be an array of {path, sha256, bytes} entries"
        case "coverage":
            if case .object(let span) = value, isTimestamp(span["from"]), isTimestamp(span["to"]) { return nil }
            return "must be an object with RFC 3339 `from` and `to`"
        default:
            return nil
        }
    }

    private static func found(_ value: String) -> String {
        let scalars = value.unicodeScalars
        guard scalars.count > foundLimit else { return "(found \"\(value)\")" }
        var shown = String.UnicodeScalarView()
        shown.append(contentsOf: scalars.prefix(foundLimit))
        return "(found \"\(String(shown))…\")"
    }

    /// Exactly three dot-separated runs of ASCII digits.
    private static func isSemver(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        }
    }

    private static func isString(_ value: JSONValue) -> Bool {
        if case .string = value { return true }
        return false
    }

    private static func isInteger(_ value: JSONValue) -> Bool {
        switch value {
        case .int, .uint: return true
        case .double(let d): return d.isFinite && d.rounded(.towardZero) == d
        default: return false
        }
    }

    private static func isTimestamp(_ value: JSONValue?) -> Bool {
        guard case .string(let s)? = value else { return false }
        return MemDate.parse(s) != nil
    }

    private static func isFileEntry(_ value: JSONValue) -> Bool {
        guard case .object(let entry) = value,
              let path = entry["path"], isString(path),
              let sha256 = entry["sha256"], isString(sha256),
              let bytes = entry["bytes"], isInteger(bytes) else { return false }
        return true
    }
}
