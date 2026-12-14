import Foundation

/// Active Obsidian tag filters on the Tasks sidebar. Multiple tags combine with AND: a task is shown only when it
/// carries every selected tag.
public struct TagFilter: Hashable, Sendable {
    /// One tag available to filter by, with how many tasks carry it and how many would match if it is on.
    public struct Option: Hashable, Sendable {
        public let tag: String
        /// Tasks carrying this tag across the whole list.
        public let total: Int
        /// Tasks matching the active filter with this tag selected (the same as `total` when no filter is active).
        public let matching: Int
        public let selected: Bool

        public init(tag: String, total: Int, matching: Int, selected: Bool) {
            self.tag = tag
            self.total = total
            self.matching = matching
            self.selected = selected
        }
    }

    /// Selected tags in the order they were picked, trimmed with any leading `#` stripped.
    public private(set) var tags: [String] = []

    public init(_ tags: [String] = []) {
        for tag in tags {
            add(tag)
        }
    }

    public var isEmpty: Bool { tags.isEmpty }
    public var count: Int { tags.count }

    /// Canonical key for comparing tags (case-insensitive, leading `#` and spaces dropped), matching `TagColors`.
    public static func normalize(_ tag: String) -> String {
        clean(tag).lowercased()
    }

    private static func clean(_ tag: String) -> String {
        let stripped = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
        return stripped.trimmingCharacters(in: .whitespaces)
    }

    public func contains(_ tag: String) -> Bool {
        let key = Self.normalize(tag)
        guard !key.isEmpty else { return false }
        return tags.contains { Self.normalize($0) == key }
    }

    public mutating func add(_ tag: String) {
        let cleaned = Self.clean(tag)
        guard !cleaned.isEmpty, !contains(cleaned) else { return }
        tags.append(cleaned)
    }

    public mutating func remove(_ tag: String) {
        let key = Self.normalize(tag)
        tags.removeAll { Self.normalize($0) == key }
    }

    public mutating func toggle(_ tag: String) {
        if contains(tag) { remove(tag) } else { add(tag) }
    }

    public mutating func clear() {
        tags.removeAll()
    }

    /// Every selected tag must appear on `task` (AND semantics).
    public func matches(_ task: WorkTask) -> Bool {
        guard !tags.isEmpty else { return true }
        let taskKeys = Set(task.tags.map(Self.normalize))
        return tags.allSatisfy { taskKeys.contains(Self.normalize($0)) }
    }

    /// Distinct tags across `tasks` (plus any currently selected tag that has no tasks left, so it can still be
    /// removed), stably ordered by total task count descending, then alphabetically.
    public static func options(in tasks: [WorkTask], filter: TagFilter) -> [Option] {
        var displayByKey: [String: String] = [:]
        var totals: [String: Int] = [:]
        let taskTagSets: [Set<String>] = tasks.map { task in
            var seen: Set<String> = []
            for raw in task.tags {
                let cleaned = clean(raw)
                let key = cleaned.lowercased()
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                if displayByKey[key] == nil { displayByKey[key] = cleaned }
                totals[key, default: 0] += 1
            }
            return seen
        }
        for selected in filter.tags {
            let key = normalize(selected)
            if displayByKey[key] == nil { displayByKey[key] = selected }
        }
        let activeKeys = Set(filter.tags.map(normalize))
        let currentlyMatching = taskTagSets.filter { activeKeys.isSubset(of: $0) }
        return displayByKey.map { key, display in
            let isSelected = activeKeys.contains(key)
            let matching = isSelected
                ? currentlyMatching.count
                : currentlyMatching.count(where: { $0.contains(key) })
            return Option(
                tag: display,
                total: totals[key, default: 0],
                matching: matching,
                selected: isSelected
            )
        }.sorted { lhs, rhs in
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            return lhs.tag.localizedStandardCompare(rhs.tag) == .orderedAscending
        }
    }
}

/// `t` / `:tag`: modal multi-select picker for filtering the Tasks sidebar by Obsidian tags.
public struct TagPicker: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case handled
        /// `Space`: toggle this tag and keep the picker open so more tags can be picked.
        case toggle(String)
        /// `↩` on a single pick or after narrowing by query: toggle this tag and close.
        case toggleAndClose(String)
        /// `⌃x`: clear all active tag filters and stay open.
        case clear
        /// `⎋`, `⌃q`, or `↩` after toggling with Space: close keeping the active filter.
        case close
    }

    public private(set) var options: [TagFilter.Option]
    public private(set) var query: String
    public private(set) var cursor: Int
    /// Whether the user has toggled or cleared while the picker was open; controls whether plain `↩` closes or toggles.
    public private(set) var interacted: Bool

    public init(options: [TagFilter.Option], query: String = "") {
        self.options = options
        self.query = query
        cursor = 0
        interacted = false
    }

    /// Options filtered by `query` (every space-separated word fuzzy-matched); preserves stable order when empty.
    public var rows: [TagFilter.Option] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return options }
        var ranked: [(option: TagFilter.Option, score: Double, index: Int)] = []
        for (index, option) in options.enumerated() {
            var totalScore: Double = 0
            var matchedAll = true
            for word in words {
                let s = FuzzyMatcher.score(query: word, text: option.tag)
                if s <= 0 {
                    matchedAll = false
                    break
                }
                totalScore += s
            }
            if matchedAll { ranked.append((option, totalScore, index)) }
        }
        return ranked.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index
        }.map(\.option)
    }

    /// Refreshes the options after a toggle or sync while keeping the cursor on the same tag when possible.
    public mutating func update(options: [TagFilter.Option]) {
        let currentTag = rows.indices.contains(cursor) ? rows[cursor].tag : nil
        self.options = options
        if let currentTag, let next = rows.firstIndex(where: { $0.tag == currentTag }) {
            cursor = next
        } else {
            clampCursor()
        }
    }

    public mutating func markInteracted() {
        interacted = true
    }

    public mutating func handle(_ stroke: KeyStroke) -> Outcome {
        switch stroke {
        case .escape, KeyStroke("q", .control):
            return .close
        case KeyStroke("n", .control), KeyStroke("j", .control), KeyStroke("Down"):
            moveCursor(by: 1)
        case KeyStroke("p", .control), KeyStroke("k", .control), KeyStroke("Up"):
            moveCursor(by: -1)
        case KeyStroke("Space"):
            let list = rows
            guard list.indices.contains(cursor) else { return .handled }
            interacted = true
            return .toggle(list[cursor].tag)
        case KeyStroke("CR"):
            let list = rows
            if !interacted || !query.isEmpty, list.indices.contains(cursor) {
                return .toggleAndClose(list[cursor].tag)
            }
            return .close
        case KeyStroke("x", .control):
            interacted = true
            return .clear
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
