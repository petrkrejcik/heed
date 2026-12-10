import Foundation

/// The tokens in Claude Code's transcripts. Every assistant response carries its `message.usage`; one response is
/// written as several lines (one per content block) with the same `message.id` and the same usage, so each id counts
/// once.
public enum TranscriptUsage {
    /// The ids seen last, so a response split over lines counts once. Its lines are close together; a few hundred is
    /// plenty.
    public struct RecentIDs: Hashable, Sendable {
        private var order: [String] = []
        private var set: Set<String> = []
        static let limit = 512

        public init() {}

        /// True when `id` is new.
        mutating func insert(_ id: String) -> Bool {
            guard set.insert(id).inserted else { return false }
            order.append(id)
            if order.count > Self.limit { set.remove(order.removeFirst()) }
            return true
        }
    }

    private struct Line: Decodable {
        struct Message: Decodable {
            struct Usage: Decodable {
                struct Creation: Decodable {
                    let fiveMinutes: Int?
                    let oneHour: Int?
                    enum CodingKeys: String, CodingKey {
                        case fiveMinutes = "ephemeral_5m_input_tokens", oneHour = "ephemeral_1h_input_tokens"
                    }
                }

                let input: Int?
                let output: Int?
                let cacheRead: Int?
                let cacheWrite: Int?
                let creation: Creation?
                let speed: String?
                enum CodingKeys: String, CodingKey {
                    case input = "input_tokens", output = "output_tokens", cacheRead = "cache_read_input_tokens"
                    case cacheWrite = "cache_creation_input_tokens", creation = "cache_creation", speed
                }
            }

            let id: String?
            let model: String?
            let usage: Usage?
        }

        let type: String?
        let message: Message?
    }

    private static let usageKey = Data(#""usage""#.utf8)

    /// The usage of the responses in `data` (whole JSONL lines) whose ids are not in `seen`; adds them to `seen`.
    public static func usage(in data: Data, seen: inout RecentIDs) -> TokenUsage {
        var usage = TokenUsage()
        let decoder = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: usageKey) != nil {
            guard let entry = try? decoder.decode(Line.self, from: Data(line)), entry.type == "assistant",
                  let message = entry.message, let id = message.id, let model = message.model,
                  !model.hasPrefix("<"), let raw = message.usage, seen.insert(id)
            else { continue }
            let write = raw.cacheWrite ?? 0
            let oneHour = raw.creation?.oneHour ?? 0
            let counts = TokenCounts(
                input: raw.input ?? 0, output: raw.output ?? 0, cacheRead: raw.cacheRead ?? 0,
                cacheWrite5m: raw.creation == nil ? write : raw.creation?.fiveMinutes ?? 0, cacheWrite1h: oneHour
            )
            guard !counts.isEmpty else { continue }
            usage.add(counts, model: raw.speed == "fast" ? "\(model)-fast" : model)
        }
        return usage
    }

    /// A session's transcript, `~/.claude/projects/<folder>/<id>.jsonl`, and its subagents',
    /// `<id>/subagents/agent-*.jsonl`, the main one first.
    public static func files(session id: String, directory: String, home: String = NSHomeDirectory()) -> [String] {
        let folder = "\(home)/.claude/projects/\(AgentIntegration.claudeProjectFolder(directory))"
        let main = "\(folder)/\(id).jsonl"
        guard FileManager.default.fileExists(atPath: main) else { return [] }
        let subagents = "\(folder)/\(id)/subagents"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: subagents)) ?? []
        return [main] + names.filter { $0.hasSuffix(".jsonl") }.sorted().map { "\(subagents)/\($0)" }
    }
}

/// Reads sessions' usage from their transcripts, each file from where the last read stopped (they grow to tens of
/// MB). Off the main actor. The first read of a session after launch reads it whole, which gives the same figure as
/// before: a session's usage is always all of it.
public actor TranscriptReader {
    private struct Cursor {
        var offset: UInt64 = 0
        var usage = TokenUsage()
        var seen = TranscriptUsage.RecentIDs()
    }

    private var cursors: [String: Cursor] = [:]
    private let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    /// All of session `id`'s usage, its subagents' included; nil when Claude has no transcript for it.
    public func session(_ id: String, directory: String) -> TokenUsage? {
        let files = TranscriptUsage.files(session: id, directory: directory, home: home)
        guard !files.isEmpty else { return nil }
        return files.reduce(TokenUsage()) { $0 + read($1) }
    }

    private func read(_ path: String) -> TokenUsage {
        var cursor = cursors[path] ?? Cursor()
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        if size < cursor.offset { cursor = Cursor() }
        if size > cursor.offset, let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            try? handle.seek(toOffset: cursor.offset)
            let data = (try? handle.readToEnd()) ?? Data()
            // A line still being written is left for the next read.
            if let end = data.lastIndex(of: UInt8(ascii: "\n")) {
                let complete = data[data.startIndex ... end]
                cursor.usage += TranscriptUsage.usage(in: Data(complete), seen: &cursor.seen)
                cursor.offset += UInt64(complete.count)
            }
        }
        cursors[path] = cursor
        return cursor.usage
    }
}
