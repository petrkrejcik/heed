import Foundation

/// Where you are in a file's diff, as the web view reports it: the hunk on screen or the line you clicked.
public struct DiffCursor: Hashable, Sendable {
    public enum Side: String, Hashable, Sendable {
        /// The old file (left in side-by-side).
        case old = "a"
        /// The new file.
        case new = "b"
    }

    public var path: String
    public var line: Int
    public var side: Side
    /// 1-based; 0 when no hunk is on screen.
    public var hunk: Int
    public var hunks: Int

    public init(path: String, line: Int, side: Side = .new, hunk: Int = 0, hunks: Int = 0) {
        self.path = path
        self.line = line
        self.side = side
        self.hunk = hunk
        self.hunks = hunks
    }
}

/// One Diff tab: the scope it shows, the files git listed, the file you are on and its two sides. Lives as long as
/// the tab (not persisted: a relaunch reads it again, on the default scope).
public struct DiffReview: Hashable, Sendable {
    public var scope: DiffScope
    /// In the tree's order, so `]f` walks the files as the list shows them.
    public private(set) var files: [FileDiff] = []
    public private(set) var commits: [CommitSummary] = []
    public private(set) var mergeBase = "HEAD"
    /// The base branch `All` and `Committed` were diffed against.
    public private(set) var base: DiffBase = .main
    /// Explicit base branch override for this tab; nil resolves automatically (PR base → git upstream → `main`).
    public var baseOverride: String?
    /// Hide files marked reviewed in the tree (per-tab toggle, `H`).
    public var hideReviewed = false
    /// The file shown, by path.
    public private(set) var selected: String?
    /// Folders closed in the tree, by folder path.
    public var collapsed: Set<String> = []
    /// Architectural groups closed in grouped mode, by group id.
    public var collapsedGroups: Set<String> = []
    /// Grounding metadata per file (human name, layer, plugin, role, in-diff graph, sibling test).
    public var contexts: [String: DiffFileContext] = [:]
    /// The selected file's sides, once read.
    public var contents: FileContents?
    public var cursor: DiffCursor?
    /// A read in flight, and when the last one landed (nil: never, or stale and due again when shown).
    public var loading = false
    public var loadedAt: Date?

    public init(scope: DiffScope = .default) {
        self.scope = scope
    }

    public var selectedFile: FileDiff? { selected.flatMap { path in files.first { $0.path == path } } }
    public var selectedIndex: Int? { selected.flatMap { path in files.firstIndex { $0.path == path } } }
    public var tree: DiffTree { DiffTree(files) }

    public func context(for file: FileDiff) -> DiffFileContext {
        contexts[file.path] ?? DiffContext.fallbackContext(for: file)
    }

    /// A fresh read. The file you were on stays selected (and its contents, until they are read again) when it is
    /// still changed; else the first file in the active order. Folders and groups it sits in open.
    public mutating func apply(_ snapshot: DiffSnapshot, grouped: Bool = false) {
        scope = snapshot.scope
        files = DiffTree(snapshot.files).files
        commits = snapshot.commits
        mergeBase = snapshot.mergeBase
        base = snapshot.base
        // Immediate path-based grounding so labels/groups are ready on frame 1; full text analysis replaces it async.
        let fresh = DiffContext.analyze(files: files)
        if contexts.isEmpty {
            contexts = fresh
        } else {
            // Preserve previously analyzed graph/exports for files still in the snapshot until async refresh lands.
            var merged = fresh
            for file in files {
                if let existing = contexts[file.path] { merged[file.path] = existing }
            }
            contexts = merged
        }
        let keep = selected.flatMap { path in files.contains { $0.path == path } ? path : nil }
        let first = grouped
            ? DiffContext.groups(files: files, contexts: contexts).first?.files.first?.path
            : files.first?.path
        select(keep ?? first)
    }

    /// Shows the file at `path` (nil: none), opening the folders and architectural group it sits in.
    public mutating func select(_ path: String?) {
        if path != selected {
            contents = nil
            cursor = nil
        }
        selected = path
        if let path {
            collapsed.subtract(DiffTree.folders(containing: path, in: tree))
            if let file = files.first(where: { $0.path == path }) {
                let ctx = context(for: file)
                let plugin = ctx.plugin ?? path.split(separator: "/").first.map(String.init) ?? "Root"
                collapsedGroups.remove("group:\(plugin)::\(ctx.layer.rawValue)")
            }
        }
    }

    /// `]f` / `[f`: the next or previous file, stopping at either end. False when there is none to go to.
    @discardableResult
    public mutating func moveFile(by delta: Int) -> Bool {
        moveVisibleFile(by: delta, reviewed: ReviewedFiles(), hideTests: false)
    }

    /// Files matching the test-file filter (used for the `reviewed / total` progress counter).
    public func relevantFiles(hideTests: Bool) -> [FileDiff] {
        hideTests ? files.filter { !$0.isTestFile } : files
    }

    /// Files shown in the tree after applying `hideTests` and `hideReviewed`.
    public func visibleFiles(reviewed: ReviewedFiles, hideTests: Bool) -> [FileDiff] {
        files.filter { file in
            if hideTests, file.isTestFile { return false }
            if hideReviewed, reviewed.isReviewed(file) { return false }
            return true
        }
    }

    public func visibleTree(reviewed: ReviewedFiles, hideTests: Bool) -> DiffTree {
        DiffTree(visibleFiles(reviewed: reviewed, hideTests: hideTests))
    }

    public func visibleGroups(reviewed: ReviewedFiles, hideTests: Bool) -> [DiffFileGroup] {
        DiffContext.groups(files: visibleFiles(reviewed: reviewed, hideTests: hideTests), contexts: contexts)
    }

    /// Files in the exact visual order currently displayed (`j`/`k` and `x` advance along this order).
    public func orderedVisibleFiles(reviewed: ReviewedFiles, hideTests: Bool, grouped: Bool) -> [FileDiff] {
        if grouped {
            return visibleGroups(reviewed: reviewed, hideTests: hideTests).flatMap(\.files)
        }
        return visibleFiles(reviewed: reviewed, hideTests: hideTests)
    }

    public func testFileCount() -> Int {
        files.count(where: \.isTestFile)
    }

    public func reviewedCount(reviewed: ReviewedFiles, hideTests: Bool) -> Int {
        relevantFiles(hideTests: hideTests).count { reviewed.isReviewed($0) }
    }

    public func visibleIndex(
        of path: String?, reviewed: ReviewedFiles, hideTests: Bool, grouped: Bool = false
    ) -> Int? {
        guard let path else { return nil }
        return orderedVisibleFiles(reviewed: reviewed, hideTests: hideTests, grouped: grouped)
            .firstIndex { $0.path == path }
    }

    /// Every file inside `folder` (a tree folder id like `"x-pack/plugins/chat/public"`).
    public func files(inFolder folder: String) -> [FileDiff] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return files.filter { $0.path.hasPrefix(prefix) }
    }

    /// Moves selection along visible files in the active display order, stopping at either end.
    @discardableResult
    public mutating func moveVisibleFile(
        by delta: Int, reviewed: ReviewedFiles, hideTests: Bool, grouped: Bool = false
    ) -> Bool {
        let list = orderedVisibleFiles(reviewed: reviewed, hideTests: hideTests, grouped: grouped)
        guard !list.isEmpty else { return false }
        let from = selected.flatMap { path in list.firstIndex { $0.path == path } } ?? (delta > 0 ? -1 : list.count)
        let to = from + delta
        guard list.indices.contains(to) else { return false }
        select(list[to].path)
        return true
    }

    /// Ensures `selected` is still visible after a filter toggle or snapshot reload.
    public mutating func ensureVisibleSelection(reviewed: ReviewedFiles, hideTests: Bool, grouped: Bool = false) {
        let list = orderedVisibleFiles(reviewed: reviewed, hideTests: hideTests, grouped: grouped)
        if let selected, list.contains(where: { $0.path == selected }) { return }
        select(list.first?.path)
    }

    /// The next unreviewed file after `path` (wrapping around), skipping hidden test files.
    public func nextUnreviewed(
        after path: String, reviewed: ReviewedFiles, hideTests: Bool, grouped: Bool = false
    ) -> String? {
        let raw = relevantFiles(hideTests: hideTests)
        let list = grouped ? DiffContext.groups(files: raw, contexts: contexts).flatMap(\.files) : raw
        guard !list.isEmpty else { return nil }
        let start = list.firstIndex { $0.path == path } ?? -1
        for step in 1 ..< list.count {
            let candidate = list[(start + step) % list.count]
            if !reviewed.isReviewed(candidate) { return candidate.path }
        }
        return nil
    }

    /// `⇥` / `⇧⇥`: the next scope; the files are read again.
    public mutating func cycleScope(by delta: Int) {
        scope = scope.cycled(by: delta)
        loadedAt = nil
    }

    /// `c`: the branch's commits one at a time, newest first, then back to the default scope. False when there are
    /// none.
    @discardableResult
    public mutating func cycleCommit() -> Bool {
        guard !commits.isEmpty else { return false }
        if case let .commit(sha) = scope, let index = commits.firstIndex(where: { $0.sha == sha }) {
            scope = index + 1 < commits.count ? .commit(commits[index + 1].sha) : .default
        } else {
            scope = .commit(commits[0].sha)
        }
        loadedAt = nil
        return true
    }

    /// The line `a`, `y` and `e` act on: what the web view reported for this file, else its first hunk.
    public var location: (path: String, line: Int)? {
        guard let file = selectedFile else { return nil }
        if let cursor, cursor.path == file.path { return (file.path, max(cursor.line, 1)) }
        return (file.path, max(file.hunks.first?.newStart ?? 1, 1))
    }
}

/// `b` / `:diff.base`: fuzzy picker for the Diff tab's base branch.
public struct DiffBasePicker: Equatable, Sendable {
    public struct Choice: Equatable, Sendable, Identifiable {
        public var id: String { branch ?? "__auto__" }
        /// Nil resets to automatic base detection (PR base → git upstream → `main`).
        public let branch: String?
        public let label: String
        public let detail: String?

        public init(branch: String?, label: String, detail: String? = nil) {
            self.branch = branch
            self.label = label
            self.detail = detail
        }
    }

    public enum Outcome: Equatable, Sendable {
        case handled
        case pick(String?)
        case cancel
    }

    public let paneID: String
    public let current: DiffBase
    public let hasOverride: Bool
    public let autoBase: String
    public private(set) var branches: [String]
    public private(set) var loading: Bool
    public private(set) var query: String
    public private(set) var cursor: Int

    public init(
        paneID: String, current: DiffBase, hasOverride: Bool, autoBase: String, branches: [String] = [],
        loading: Bool = false
    ) {
        self.paneID = paneID
        self.current = current
        self.hasOverride = hasOverride
        self.autoBase = autoBase
        self.branches = branches
        self.loading = loading
        query = ""
        cursor = 0
    }

    public mutating func setBranches(_ branches: [String]) {
        self.branches = branches
        loading = false
        clampCursor()
    }

    public var rows: [Choice] {
        var base: [Choice] = []
        if hasOverride {
            base.append(Choice(branch: nil, label: "Auto (\(autoBase))", detail: "follow PR / upstream"))
        }
        base += branches.map { branch in
            let detail: String? = branch == current.branch ? "current" : (branch == autoBase ? "auto" : nil)
            return Choice(branch: branch, label: branch, detail: detail)
        }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return base }
        var ranked: [(choice: Choice, score: Double, index: Int)] = []
        for (index, choice) in base.enumerated() {
            var totalScore: Double = 0
            var matched = true
            for word in words {
                let s = FuzzyMatcher.score(query: word, text: choice.label)
                if s <= 0 {
                    matched = false
                    break
                }
                totalScore += s
            }
            if matched { ranked.append((choice, totalScore, index)) }
        }
        return ranked.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index
        }.map(\.choice)
    }

    public mutating func handle(_ stroke: KeyStroke) -> Outcome {
        switch stroke {
        case .escape, KeyStroke("q", .control):
            return .cancel
        case KeyStroke("n", .control), KeyStroke("j", .control), KeyStroke("Down"):
            moveCursor(by: 1)
        case KeyStroke("p", .control), KeyStroke("k", .control), KeyStroke("Up"):
            moveCursor(by: -1)
        case KeyStroke("CR"):
            let list = rows
            if list.indices.contains(cursor) { return .pick(list[cursor].branch) }
            let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? .cancel : .pick(typed)
        case KeyStroke("u", .control):
            query = ""
            clampCursor()
        case KeyStroke("w", .control):
            query = FilterQuery.droppingLastWord(query)
            clampCursor()
        case KeyStroke("BS"):
            if !query.isEmpty { query.removeLast() }
            clampCursor()
        default:
            if !stroke.isNamed, stroke.modifiers.isEmpty {
                query += stroke.key
                clampCursor()
            }
        }
        return .handled
    }

    private mutating func moveCursor(by delta: Int) {
        let count = rows.count
        guard count > 0 else { return }
        cursor = max(0, min(cursor + delta, count - 1))
    }

    private mutating func clampCursor() {
        let count = rows.count
        cursor = count > 0 ? max(0, min(cursor, count - 1)) : 0
    }
}

public extension DiffReview {
    /// Allowed dragged widths for the Diff tab's file tree sidebar.
    static let fileListWidths: ClosedRange<Double> = 140 ... 640
    /// Allowed dragged widths for the Files tab's tree sidebar.
    static let filesTreeWidths: ClosedRange<Double> = 160 ... 640

    /// Maximum width the file tree sidebar may take in a pane of `paneWidth` while keeping `minContent` for the editor.
    static func fileListCeiling(
        paneWidth: Double,
        limits: ClosedRange<Double> = fileListWidths,
        minContent: Double = 180
    ) -> Double {
        max(limits.lowerBound, min(limits.upperBound, paneWidth - minContent))
    }

    /// Resolves the visible width of a tab's file tree sidebar for a pane of `paneWidth`:
    /// uses the user's dragged width when set, otherwise `30%` of the pane (up to `defaultMax`),
    /// always clamped to `limits` and leaving at least `minContent` points for the editor.
    static func fileListWidth(
        stored: Double?,
        paneWidth: Double,
        limits: ClosedRange<Double> = fileListWidths,
        defaultMax: Double = 300,
        minContent: Double = 180
    ) -> Double {
        let preferred = stored ?? min(defaultMax, max(limits.lowerBound, paneWidth * 0.3))
        let ceiling = fileListCeiling(paneWidth: paneWidth, limits: limits, minContent: minContent)
        return min(ceiling, max(limits.lowerBound, preferred))
    }
}
