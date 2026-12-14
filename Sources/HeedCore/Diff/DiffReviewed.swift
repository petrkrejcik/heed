import Foundation

/// Identifies test files so the Diff tab can hide them when you only want to review production code.
public enum DiffTestFile {
    private static let directories: Set<String> = [
        "__tests__", "__mocks__", "__fixtures__", "__snapshots__", "test", "tests",
    ]

    public static func matches(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        if parts.dropLast().contains(where: directories.contains) { return true }
        if name.contains(".test.") || name.contains(".spec.") || name.hasSuffix(".snap") { return true }
        if name.hasSuffix("_test.ts") || name.hasSuffix("_test.tsx") || name.hasSuffix("_test.js")
            || name.hasSuffix("_test.jsx") || name.hasSuffix("_test.go") || name.hasSuffix("_test.py")
            || name.hasSuffix("_spec.rb")
        {
            return true
        }
        if name.hasPrefix("test_"), name.hasSuffix(".py") { return true }
        if name.hasSuffix("tests.swift") || name.hasSuffix("test.swift") { return true }
        return false
    }
}

/// Whether a file in a Diff tab has been reviewed at its current diff content.
public enum FileReviewStatus: Equatable, Sendable {
    case unreviewed
    /// Marked reviewed and the diff has not changed since.
    case reviewed
    /// Marked reviewed earlier, but the file's diff has changed since.
    case changed
}

public extension FileDiff {
    var isTestFile: Bool { DiffTestFile.matches(path) }

    /// Deterministic FNV-1a 64-bit fingerprint of this file's diff, persisted when marked reviewed so any later edit
    /// automatically invalidates the reviewed state.
    var fingerprint: String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01B3
            }
            hash ^= 0x1F
            hash &*= 0x0000_0100_0000_01B3
        }
        mix(status.rawValue)
        mix(oldPath ?? "")
        mix(binary ? "bin" : "txt")
        for hunk in hunks {
            mix(hunk.header)
            for line in hunk.lines {
                let prefix = switch line.kind {
                case .context: " "
                case .added: "+"
                case .deleted: "-"
                }
                mix(prefix + line.text)
            }
        }
        return String(format: "%016llx", hash)
    }
}

/// Per-task reviewed files: path → diff fingerprint when marked reviewed. Persisted in `Domain` cache.
public struct ReviewedFiles: Hashable, Sendable, Codable {
    public var fingerprints: [String: String]

    public init(_ fingerprints: [String: String] = [:]) {
        self.fingerprints = fingerprints
    }

    public var isEmpty: Bool { fingerprints.isEmpty }

    public func status(of file: FileDiff) -> FileReviewStatus {
        guard let stored = fingerprints[file.path] else { return .unreviewed }
        return stored == file.fingerprint ? .reviewed : .changed
    }

    public func isReviewed(_ file: FileDiff) -> Bool {
        status(of: file) == .reviewed
    }

    /// Toggles `file`: marks reviewed (at its current fingerprint) if unreviewed or changed; unmarks if already
    /// reviewed. Returns `true` when the file is now reviewed.
    @discardableResult
    public mutating func toggle(_ file: FileDiff) -> Bool {
        if isReviewed(file) {
            fingerprints.removeValue(forKey: file.path)
            return false
        }
        fingerprints[file.path] = file.fingerprint
        return true
    }

    public mutating func markReviewed(_ files: [FileDiff]) {
        for file in files {
            fingerprints[file.path] = file.fingerprint
        }
    }

    public mutating func unmark(_ paths: [String]) {
        for path in paths {
            fingerprints.removeValue(forKey: path)
        }
    }

    public mutating func clear() {
        fingerprints.removeAll()
    }
}
