import Foundation

/// Human-friendly grounding metadata for one changed file in a Diff tab, derived strictly from the diff's changed
/// files (never scanning the whole repo): human name, architectural layer, plugin/package, role, mechanical triage tag,
/// in-diff `uses` / `usedBy` links, and sibling test counterpart.
public struct DiffFileContext: Hashable, Sendable {
    public enum Layer: String, Hashable, Sendable, CaseIterable {
        case common
        case server
        case client
        case docs
        case config
        case other

        public var label: String {
            switch self {
            case .common: "Common"
            case .server: "Server"
            case .client: "Client"
            case .docs: "Docs"
            case .config: "Config"
            case .other: "Other"
            }
        }

        /// Reading order when grouping: shared schema/types first, then server, then client, then docs/config.
        public var sortOrder: Int {
            switch self {
            case .common: 0
            case .server: 1
            case .client: 2
            case .docs: 3
            case .config: 4
            case .other: 5
            }
        }
    }

    public enum Role: String, Hashable, Sendable {
        case component
        case hook
        case types
        case route
        case telemetry
        case barrel
        case utility
        case docs
        case config
        case test

        public var label: String {
            switch self {
            case .component: "Component"
            case .hook: "Hook"
            case .types: "Types"
            case .route: "Route"
            case .telemetry: "Telemetry"
            case .barrel: "Barrel"
            case .utility: "Utility"
            case .docs: "Docs"
            case .config: "Config"
            case .test: "Test"
            }
        }

        /// Within a group: types & telemetry first, then barrels/utilities, then hooks/routes, then components, then
        /// docs/tests.
        public var sortOrder: Int {
            switch self {
            case .types: 0
            case .telemetry: 1
            case .barrel: 2
            case .utility: 3
            case .route: 4
            case .hook: 5
            case .component: 6
            case .config: 7
            case .docs: 8
            case .test: 9
            }
        }
    }

    public enum Triage: String, Hashable, Sendable {
        case newFile
        case deletedFile
        case reexportsOnly
        case typesOnly
        case importsOnly

        public var label: String {
            switch self {
            case .newFile: "New file"
            case .deletedFile: "Deleted"
            case .reexportsOnly: "Re-exports only"
            case .typesOnly: "Types only"
            case .importsOnly: "Imports only"
            }
        }
    }

    public var path: String
    public var displayName: String
    public var layer: Layer
    public var plugin: String?
    public var role: Role
    public var triage: Triage?
    /// Other files in this diff that this file imports or re-exports.
    public var uses: [String]
    /// Other files in this diff that import or re-export this file.
    public var usedBy: [String]
    /// Counterpart test file in this diff (for source files), or counterpart source file (for test files).
    public var siblingTestPath: String?
    public var siblingSourcePath: String?

    public init(
        path: String,
        displayName: String,
        layer: Layer,
        plugin: String?,
        role: Role,
        triage: Triage? = nil,
        uses: [String] = [],
        usedBy: [String] = [],
        siblingTestPath: String? = nil,
        siblingSourcePath: String? = nil
    ) {
        self.path = path
        self.displayName = displayName
        self.layer = layer
        self.plugin = plugin
        self.role = role
        self.triage = triage
        self.uses = uses
        self.usedBy = usedBy
        self.siblingTestPath = siblingTestPath
        self.siblingSourcePath = siblingSourcePath
    }
}

/// A top-level / exported symbol touched in a file's diff, with its 1-based line number in the new file.
public struct DiffChangedSymbol: Hashable, Sendable, Identifiable {
    public var id: String { "\(name):\(line)" }
    public let name: String
    public let line: Int

    public init(name: String, line: Int) {
        self.name = name
        self.line = line
    }
}

/// Architectural group in the Diff sidebar (`agent_builder · Client`, `agent_builder_platform · Server`, etc.).
public struct DiffFileGroup: Hashable, Sendable, Identifiable {
    public let id: String
    public let plugin: String
    public let layer: DiffFileContext.Layer
    public let files: [FileDiff]

    public var title: String {
        layer == .other ? plugin : "\(plugin) · \(layer.label)"
    }

    public init(id: String, plugin: String, layer: DiffFileContext.Layer, files: [FileDiff]) {
        self.id = id
        self.plugin = plugin
        self.layer = layer
        self.files = files
    }
}

public enum DiffContext {
    // MARK: Full diff analysis

    /// Analyzes every file in a diff snapshot using only the changed file paths and (when available) their texts.
    /// Runs in <1ms on typical PRs; never scans the wider repository.
    public static func analyze(files: [FileDiff], texts: [String: String] = [:]) -> [String: DiffFileContext] {
        let paths = Set(files.map(\.path))
        var result: [String: DiffFileContext] = [:]
        var usesByPath: [String: [String]] = [:]
        var usedByPath: [String: [String]] = [:]

        let testPaths = Set(files.filter(\.isTestFile).map(\.path))
        // Pre-index plugins/packages for `@kbn/...` resolution inside the diff.
        var byPlugin: [String: [String]] = [:]
        for file in files {
            let plugin = extractPlugin(of: file.path)
            if let plugin {
                byPlugin[normalizePackageName(plugin), default: []].append(file.path)
            }
        }

        // First pass: per-file classification & imports.
        for file in files {
            let text = texts[file.path]
            let layer = detectLayer(of: file.path)
            let plugin = extractPlugin(of: file.path)
            let role = detectRole(of: file, text: text)
            let displayName = extractDisplayName(of: file, role: role, text: text)
            let triage = detectTriage(of: file, role: role, text: text)

            if let text, !file.binary {
                let specifiers = parseImportSpecifiers(in: text)
                var resolved: [String] = []
                for spec in specifiers {
                    if let target = resolveImport(
                        spec, from: file.path, candidates: paths, byPlugin: byPlugin, testPaths: testPaths
                    ), target != file.path, !resolved.contains(target) {
                        resolved.append(target)
                    }
                }
                usesByPath[file.path] = resolved
                for target in resolved {
                    var callers = usedByPath[target] ?? []
                    if !callers.contains(file.path) {
                        callers.append(file.path)
                        usedByPath[target] = callers
                    }
                }
            }

            result[file.path] = DiffFileContext(
                path: file.path,
                displayName: displayName,
                layer: layer,
                plugin: plugin,
                role: role,
                triage: triage
            )
        }

        // Second pass: attach uses, usedBy, and sibling test ↔ source counterparts.
        let testFiles = files.filter(\.isTestFile)
        let sourceFiles = files.filter { !$0.isTestFile }
        for file in files {
            guard var ctx = result[file.path] else { continue }
            ctx.uses = usesByPath[file.path] ?? []
            ctx.usedBy = usedByPath[file.path] ?? []
            if file.isTestFile {
                ctx.siblingSourcePath = findSiblingSource(for: file.path, in: sourceFiles)
            } else {
                ctx.siblingTestPath = findSiblingTest(for: file.path, in: testFiles)
            }
            result[file.path] = ctx
        }

        return result
    }

    // MARK: Grouping

    /// Groups files by `Plugin · Layer`, ordered in a natural reading sequence (Common → Server → Client → Docs).
    public static func groups(
        files: [FileDiff],
        contexts: [String: DiffFileContext]
    ) -> [DiffFileGroup] {
        struct Key: Hashable {
            let plugin: String
            let layer: DiffFileContext.Layer
        }
        var buckets: [Key: [FileDiff]] = [:]
        for file in files {
            let ctx = contexts[file.path] ?? fallbackContext(for: file)
            let plugin = ctx.plugin ?? topFolder(of: file.path) ?? "Root"
            buckets[Key(plugin: plugin, layer: ctx.layer), default: []].append(file)
        }
        let sortedKeys = buckets.keys.sorted { lhs, rhs in
            if lhs.layer.sortOrder != rhs.layer.sortOrder { return lhs.layer.sortOrder < rhs.layer.sortOrder }
            let cmp = lhs.plugin.localizedStandardCompare(rhs.plugin)
            return cmp == .orderedAscending
        }
        return sortedKeys.map { key in
            let ordered = (buckets[key] ?? []).sorted { lhs, rhs in
                let lc = contexts[lhs.path] ?? fallbackContext(for: lhs)
                let rc = contexts[rhs.path] ?? fallbackContext(for: rhs)
                if lc.role.sortOrder != rc.role.sortOrder { return lc.role.sortOrder < rc.role.sortOrder }
                let cmp = lc.displayName.localizedStandardCompare(rc.displayName)
                return cmp != .orderedSame ? cmp == .orderedAscending : lhs.path < rhs.path
            }
            return DiffFileGroup(
                id: "group:\(key.plugin)::\(key.layer.rawValue)",
                plugin: key.plugin,
                layer: key.layer,
                files: ordered
            )
        }
    }

    /// Quick fallback when a file hasn't been analyzed yet.
    public static func fallbackContext(for file: FileDiff) -> DiffFileContext {
        let layer = detectLayer(of: file.path)
        let plugin = extractPlugin(of: file.path)
        let role = detectRole(of: file, text: nil)
        let displayName = extractDisplayName(of: file, role: role, text: nil)
        let triage = detectTriage(of: file, role: role, text: nil)
        return DiffFileContext(
            path: file.path, displayName: displayName, layer: layer, plugin: plugin, role: role, triage: triage
        )
    }

    // MARK: Changed symbols

    /// Extracts top-level / exported declarations whose lines were added or modified in `new` relative to `old`.
    public static func changedSymbols(old: String?, new: String?, limit: Int = 8) -> [DiffChangedSymbol] {
        guard let new, !new.isEmpty else { return [] }
        let newLines = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let changedLineNumbers: Set<Int>
        if let old, !old.isEmpty {
            let oldLines = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let diff = newLines.difference(from: oldLines)
            var lines = Set<Int>()
            for change in diff {
                switch change {
                case let .insert(offset, _, _):
                    lines.insert(offset + 1)
                case let .remove(offset, _, _):
                    lines.insert(min(max(offset + 1, 1), newLines.count))
                }
            }
            changedLineNumbers = lines
        } else {
            changedLineNumbers = Set(1 ... newLines.count)
        }
        guard !changedLineNumbers.isEmpty else { return [] }

        // Find every top-level declaration and its 1-based start line.
        var declarations: [(name: String, line: Int)] = []
        for (index, line) in newLines.enumerated() {
            guard !line.hasPrefix(" "), !line.hasPrefix("\t") else { continue }
            if let name = parseDeclarationName(line) {
                declarations.append((name, index + 1))
            }
        }
        guard !declarations.isEmpty else { return [] }

        var touched: [DiffChangedSymbol] = []
        var seen = Set<String>()
        for (idx, decl) in declarations.enumerated() {
            let endLine = idx + 1 < declarations.count ? declarations[idx + 1].line - 1 : newLines.count
            let hits = changedLineNumbers.contains { $0 >= decl.line && $0 <= endLine }
            guard hits, !seen.contains(decl.name) else { continue }
            seen.insert(decl.name)
            touched.append(DiffChangedSymbol(name: decl.name, line: decl.line))
            if touched.count >= limit { break }
        }
        return touched
    }

    // MARK: Classification helpers

    static func detectLayer(of path: String) -> DiffFileContext.Layer {
        let lowered = path.lowercased()
        let ext = (lowered as NSString).pathExtension
        if ext == "md" || ext == "mdx" || lowered.hasPrefix("docs/") || lowered.contains("/docs/") {
            return .docs
        }
        let segments = lowered.split(separator: "/").map(String.init)
        if segments.contains("public") || segments.contains("components") || segments.contains("hooks")
            || ext == "tsx" || ext == "jsx" || ext == "scss" || ext == "css"
        {
            return .client
        }
        if segments.contains("server") || segments.contains("routes") {
            return .server
        }
        if segments.contains("common") || segments
            .contains(where: { $0.hasSuffix("-common") || $0.hasSuffix("_common") })
            || segments.contains("shared_types")
        {
            return .common
        }
        if ["json", "yml", "yaml", "toml", "lock"].contains(ext) {
            return .config
        }
        return .other
    }

    static func extractPlugin(of path: String) -> String? {
        let segments = path.split(separator: "/").map(String.init)
        // x-pack/platform/plugins/shared/<plugin>/...
        // x-pack/platform/packages/shared/<group>/<pkg>/... or .../<pkg>/...
        // x-pack/plugins/<plugin>/... | src/plugins/<plugin>/... | packages/<pkg>/... | Sources/<Target>/...
        if let idx = segments.firstIndex(of: "plugins") {
            let after = idx + 1
            if after < segments.count {
                if ["shared", "private", "public"].contains(segments[after]), after + 1 < segments.count {
                    return segments[after + 1]
                }
                return segments[after]
            }
        }
        if let idx = segments.firstIndex(of: "packages") {
            var cursor = idx + 1
            if cursor < segments.count, ["shared", "private", "public"].contains(segments[cursor]) {
                cursor += 1
            }
            // In Kibana `packages/shared/agent-builder/agent-builder-common/telemetry/...`, prefer the leaf package
            // segment right before `src`, `common`, `public`, `server`, `telemetry`, etc.
            if cursor + 1 < segments.count,
               segments[cursor + 1].hasPrefix(segments[cursor] + "-")
               || segments[cursor + 1].hasPrefix(segments[cursor] + "_")
            {
                return segments[cursor + 1]
            }
            if cursor < segments.count { return segments[cursor] }
        }
        if segments.first == "Sources", segments.count > 1 {
            return segments[1]
        }
        if segments.count > 1 { return segments[0] }
        return nil
    }

    static func detectRole(of file: FileDiff, text: String?) -> DiffFileContext.Role {
        if file.isTestFile { return .test }
        let lowered = file.path.lowercased()
        let filename = (lowered as NSString).lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension

        if ext == "md" || ext == "mdx" { return .docs }
        if ["json", "yml", "yaml", "toml"].contains(ext) { return .config }
        if lowered.contains("/routes/") || stem.hasSuffix("_route") || stem.hasSuffix("_routes") { return .route }
        if stem.hasPrefix("use_") || (stem.hasPrefix("use") && stem.count > 3) { return .hook }
        if lowered.contains("telemetry") || stem.hasSuffix("_events") || stem == "events" { return .telemetry }
        if stem == "types" || filename.hasSuffix(".d.ts") { return .types }

        if let text {
            if isBarrelFile(filename: filename, text: text) { return .barrel }
            if isTypesOnlyContent(text) { return .types }
        } else if stem == "index" {
            return .barrel
        }

        if ext == "tsx" || ext == "jsx" || lowered.contains("/components/") { return .component }
        return .utility
    }

    static func detectTriage(of file: FileDiff, role: DiffFileContext.Role, text: String?) -> DiffFileContext.Triage? {
        if file.status == .added { return .newFile }
        if file.status == .deleted { return .deletedFile }
        if role == .barrel { return .reexportsOnly }
        if let text {
            if isTypesOnlyContent(text) { return .typesOnly }
        }
        return nil
    }

    static func extractDisplayName(of file: FileDiff, role: DiffFileContext.Role, text: String?) -> String {
        let filename = (file.path as NSString).lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.lowercased()

        if role == .docs || role == .config || ext == "scss" || ext == "css" { return filename }

        // Barrel `index.ts`: name it after its parent folder so you never see ten anonymous `index.ts` files.
        if stem.lowercased() == "index" {
            let parent = ((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let cleanParent = parent.isEmpty ? filename : humanizeIdentifier(parent, pascal: false)
            return role == .barrel ? "\(cleanParent) (index)" : cleanParent
        }

        // Prefer the primary exported symbol from the file text when available!
        if let text, let exported = primaryExportedSymbol(in: text, stem: stem, role: role) {
            return exported
        }

        // Clean humanized fallback from filename.
        if role == .test {
            let base = stem
                .replacingOccurrences(of: ".test", with: "")
                .replacingOccurrences(of: ".spec", with: "")
            let pascal = ext == "tsx" || ext == "jsx"
            return "\(humanizeIdentifier(base, pascal: pascal)) (test)"
        }
        if role == .component {
            return humanizeIdentifier(stem, pascal: true)
        }
        if role == .hook || ["ts", "js", "mts", "cts"].contains(ext) {
            return humanizeIdentifier(stem, pascal: false)
        }
        return filename
    }

    // MARK: Symbol & import parsing (pure, fast, regex-free hot path)

    static func primaryExportedSymbol(in text: String, stem: String, role: DiffFileContext.Role) -> String? {
        var exports: [String] = []
        for rawLine in text.split(separator: "\n").prefix(250) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("export ") || line.hasPrefix("public ") else { continue }
            if let name = parseExportedName(line) {
                exports.append(name)
            }
        }
        guard !exports.isEmpty else { return nil }
        // 1. Export whose normalized name matches the file stem (e.g. `upload_image.ts` → `uploadImage`).
        let normalizedStem = stem.lowercased().replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        if let exact = exports.first(where: { $0.lowercased() == normalizedStem }) {
            return exact
        }
        if role == .component,
           let comp = exports
           .first(where: { $0.first?.isUppercase == true && !$0.allSatisfy { $0.isUppercase || $0 == "_" } })
        {
            return comp
        }
        if role == .hook, let hook = exports.first(where: { $0.hasPrefix("use") }) {
            return hook
        }
        // Prefer non-ALL_CAPS declarations over scream-case constants like `MAX_IMAGE_SIZE`.
        if let nonConstant = exports.first(where: { !$0.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "_" } }) {
            return nonConstant
        }
        return exports.first
    }

    private static func parseExportedName(_ line: String) -> String? {
        var rest = line
        for prefix in [
            "export default async function ", "export default function ", "export default class ",
            "export async function ", "export function ", "export const ", "export let ",
            "export class ", "export interface ", "export type ", "export enum ",
            "public final class ", "public class ", "public struct ", "public enum ", "public func ",
            "public protocol ", "public actor ",
        ] where rest.hasPrefix(prefix) {
            rest = String(rest.dropFirst(prefix.count))
            return identifierPrefix(rest)
        }
        return nil
    }

    private static func parseDeclarationName(_ line: String) -> String? {
        if let exported = parseExportedName(line) { return exported }
        for prefix in [
            "async function ", "function ", "const ", "let ", "class ", "interface ", "type ", "enum ",
            "final class ", "struct ", "func ", "protocol ", "actor ", "private func ", "private struct ",
            "private class ", "private enum ", "internal func ", "static func ",
        ] where line.hasPrefix(prefix) {
            let rest = String(line.dropFirst(prefix.count))
            return identifierPrefix(rest)
        }
        return nil
    }

    private static func identifierPrefix(_ text: String) -> String? {
        let chars = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
        guard !chars.isEmpty, let first = chars.first, first.isLetter || first == "_" || first == "$" else {
            return nil
        }
        return String(chars)
    }

    private static func isBarrelFile(filename: String, text: String) -> Bool {
        let stem = (filename as NSString).deletingPathExtension.lowercased()
        guard stem == "index" else { return false }
        let codeLines = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("/*") && !$0.hasPrefix("*") }
        guard !codeLines.isEmpty else { return false }
        let exportLines = codeLines.count {
            $0.hasPrefix("export ") || $0.hasPrefix("} from ") || $0.hasPrefix("type ") || !$0.contains("(")
        }
        return codeLines.contains { $0.contains(" from ") } && exportLines * 4 >= codeLines.count * 3
    }

    private static func isTypesOnlyContent(_ text: String) -> Bool {
        let codeLines = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("/*") && !$0.hasPrefix("*") }
        guard !codeLines.isEmpty else { return false }
        let hasRuntimeValue = codeLines.contains { line in
            line.hasPrefix("export function ") || line.hasPrefix("export async function ")
                || line.hasPrefix("export const ") || line.hasPrefix("export class ")
                || line.hasPrefix("function ") || line.hasPrefix("const ") || line.hasPrefix("class ")
        }
        let hasTypeDecl = codeLines.contains { line in
            line.hasPrefix("export interface ") || line.hasPrefix("export type ")
                || line.hasPrefix("interface ") || line.hasPrefix("type ")
        }
        return hasTypeDecl && !hasRuntimeValue
    }

    static func parseImportSpecifiers(in text: String) -> [String] {
        var specs: [String] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains(" from ") || line.hasPrefix("import '") || line.hasPrefix("import \"") else { continue }
            if let quote = extractQuotedString(after: " from ", in: line)
                ?? extractQuotedString(after: "import ", in: line)
            {
                specs.append(quote)
            }
        }
        return specs
    }

    private static func extractQuotedString(after marker: String, in line: String) -> String? {
        guard let range = line.range(of: marker) else { return nil }
        let tail = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let delim = tail.first, delim == "'" || delim == "\"" else { return nil }
        let rest = tail.dropFirst()
        guard let end = rest.firstIndex(of: delim) else { return nil }
        return String(rest[..<end])
    }

    private static func resolveImport(
        _ specifier: String,
        from sourcePath: String,
        candidates: Set<String>,
        byPlugin: [String: [String]],
        testPaths: Set<String>
    ) -> String? {
        let extensions = ["", ".ts", ".tsx", ".js", ".jsx", "/index.ts", "/index.tsx", "/index.js"]
        if specifier.hasPrefix(".") {
            let dir = (sourcePath as NSString).deletingLastPathComponent
            let joined = dir.isEmpty ? specifier : "\(dir)/\(specifier)"
            let normalized = normalizeRelativePath(joined)
            for ext in extensions {
                let candidate = normalized + ext
                if candidates.contains(candidate) { return candidate }
            }
            // Also handle TypeScript ESM `.js` import pointing at `.ts` / `.tsx`.
            if normalized.hasSuffix(".js") {
                let base = String(normalized.dropLast(3))
                for ext in [".ts", ".tsx"] where candidates.contains(base + ext) {
                    return base + ext
                }
            }
            return nil
        }

        // Handle Kibana workspace imports like `@kbn/agent-builder-common` or `@kbn/agent-builder-common/telemetry`.
        if specifier.hasPrefix("@kbn/") {
            let rest = String(specifier.dropFirst(5))
            let parts = rest.split(separator: "/").map(String.init)
            guard let pkgRaw = parts.first else { return nil }
            let pkg = normalizePackageName(pkgRaw)
            let subpath = parts.dropFirst().joined(separator: "/")
            guard let filesInPkg = byPlugin[pkg], !filesInPkg.isEmpty else { return nil }
            if !subpath.isEmpty {
                for ext in extensions {
                    let suffix = "/\(subpath)\(ext)"
                    if let hit = filesInPkg.first(where: { $0.hasSuffix(suffix) }) { return hit }
                }
            }
            // Prefer the package's barrel `index.ts` if it changed, else the first non-test file in that package.
            if let index = filesInPkg.first(where: { ($0 as NSString).lastPathComponent.hasPrefix("index.") }) {
                return index
            }
            return filesInPkg.first { !testPaths.contains($0) } ?? filesInPkg.first
        }

        return nil
    }

    private static func normalizeRelativePath(_ path: String) -> String {
        var stack: [String] = []
        for part in path.split(separator: "/").map(String.init) {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(part)
            }
        }
        return stack.joined(separator: "/")
    }

    private static func normalizePackageName(_ raw: String) -> String {
        var name = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        if name.hasSuffix("-plugin") { name = String(name.dropLast(7)) }
        return name
    }

    private static func findSiblingTest(for sourcePath: String, in tests: [FileDiff]) -> String? {
        let dir = (sourcePath as NSString).deletingLastPathComponent
        let stem = ((sourcePath as NSString).lastPathComponent as NSString).deletingPathExtension
        guard !stem.isEmpty else { return nil }
        for test in tests {
            let testDir = (test.path as NSString).deletingLastPathComponent
            let testName = (test.path as NSString).lastPathComponent
            let sameOrChild = testDir == dir || testDir == "\(dir)/__tests__"
            if sameOrChild, testName.hasPrefix("\(stem).test.") || testName.hasPrefix("\(stem).spec.") {
                return test.path
            }
        }
        return nil
    }

    private static func findSiblingSource(for testPath: String, in sources: [FileDiff]) -> String? {
        let testDir = (testPath as NSString).deletingLastPathComponent
        let parentDir = (testDir as NSString).lastPathComponent == "__tests__"
            ? (testDir as NSString).deletingLastPathComponent
            : testDir
        let testName = (testPath as NSString).lastPathComponent
        let base = testName
            .replacingOccurrences(of: ".test.", with: ".")
            .replacingOccurrences(of: ".spec.", with: ".")
        let stem = (base as NSString).deletingPathExtension
        for source in sources {
            let dir = (source.path as NSString).deletingLastPathComponent
            let srcStem = ((source.path as NSString).lastPathComponent as NSString).deletingPathExtension
            if dir == testDir || dir == parentDir, srcStem == stem {
                return source.path
            }
        }
        return nil
    }

    private static func topFolder(of path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        return parts.count > 1 ? parts[0] : nil
    }

    static func humanizeIdentifier(_ raw: String, pascal: Bool) -> String {
        let parts = raw.split { $0 == "_" || $0 == "-" || $0 == "." }.map(String.init).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return raw }
        return parts.enumerated().map { index, part in
            if index == 0, !pascal {
                // Keep existing camelCase like `useAttachmentUploads` intact.
                return part
            }
            return part.prefix(1).uppercased() + part.dropFirst()
        }.joined()
    }
}
