import Foundation

/// The tokens of one model's responses, by how Anthropic prices them.
public struct TokenCounts: Hashable, Sendable, Codable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
    }

    /// Everything sent to the model: fresh input, cache writes and cache reads.
    public var sent: Int { input + cacheRead + cacheWrite5m + cacheWrite1h }
    public var isEmpty: Bool { sent == 0 && output == 0 }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input, output: lhs.output + rhs.output, cacheRead: lhs.cacheRead + rhs.cacheRead,
            cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m, cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h
        )
    }
}

/// Tokens by model (`claude-opus-5-5`; fast mode as `claude-opus-5-5-fast`, which costs more).
public struct TokenUsage: Hashable, Sendable, Codable {
    public var models: [String: TokenCounts]

    public init(models: [String: TokenCounts] = [:]) {
        self.models = models
    }

    public static let none = TokenUsage()

    public var total: TokenCounts { models.values.reduce(TokenCounts(), +) }
    public var isEmpty: Bool { total.isEmpty }

    public mutating func add(_ counts: TokenCounts, model: String) {
        models[model] = (models[model] ?? TokenCounts()) + counts
    }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(models: lhs.models.merging(rhs.models, uniquingKeysWith: +))
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs = lhs + rhs
    }
}

/// $ per million tokens for one model.
public struct ModelPrice: Hashable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheWrite5m: Double, cacheWrite1h: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    /// `[input, output, 5m write, 1h write, cache read]`, as `[prices]` in config.toml writes it.
    public init?(_ list: [Double]) {
        guard list.count == 5, list.allSatisfy({ $0 >= 0 }) else { return nil }
        self.init(input: list[0], output: list[1], cacheWrite5m: list[2], cacheWrite1h: list[3], cacheRead: list[4])
    }

    public func cost(_ counts: TokenCounts) -> Double {
        let perToken = [
            (counts.input, input), (counts.output, output), (counts.cacheRead, cacheRead),
            (counts.cacheWrite5m, cacheWrite5m), (counts.cacheWrite1h, cacheWrite1h),
        ]
        return perToken.reduce(0) { $0 + Double($1.0) * $1.1 } / 1_000_000
    }
}

/// What tokens cost, by model id prefix: the longest prefix of a model's id that has a price prices it, so
/// `claude-haiku-4-5-20251001` is `claude-haiku-4-5`'s.
public struct Prices: Hashable, Sendable {
    public var models: [String: ModelPrice]

    public init(models: [String: ModelPrice]) {
        self.models = models
    }

    public func price(for model: String) -> ModelPrice? {
        models.keys.filter { model.hasPrefix($0) }.max { $0.count < $1.count }.flatMap { models[$0] }
    }

    /// The $ price of `usage`, and the models it has no price for (their tokens cost nothing in it).
    public func cost(of usage: TokenUsage) -> (dollars: Double, unpriced: [String]) {
        var dollars = 0.0
        var unpriced: [String] = []
        for (model, counts) in usage.models.sorted(by: { $0.key < $1.key }) where !counts.isEmpty {
            if let price = price(for: model) {
                dollars += price.cost(counts)
            } else {
                unpriced.append(model)
            }
        }
        return (dollars, unpriced)
    }

    /// Anthropic's API prices (platform.claude.com pricing, read 2026-12-10). Fast mode is 2× on Opus 5.5 with the
    /// same cache multipliers. Haiku 5.5's prompts over 100k tokens cost 5× this; Heed prices them as short ones.
    public static let builtIn = Prices(models: [
        "claude-fable-5-2": ModelPrice(input: 8, output: 40, cacheWrite5m: 10, cacheWrite1h: 16, cacheRead: 0.2),
        "claude-mythos-5-2": ModelPrice(input: 8, output: 40, cacheWrite5m: 10, cacheWrite1h: 16, cacheRead: 0.2),
        "claude-fable-5-1": ModelPrice(input: 10, output: 50, cacheWrite5m: 12.5, cacheWrite1h: 20, cacheRead: 0.25),
        "claude-mythos-5-1": ModelPrice(input: 10, output: 50, cacheWrite5m: 12.5, cacheWrite1h: 20, cacheRead: 0.25),
        "claude-fable-5": ModelPrice(input: 10, output: 50, cacheWrite5m: 12.5, cacheWrite1h: 20, cacheRead: 1),
        "claude-mythos-5": ModelPrice(input: 10, output: 50, cacheWrite5m: 12.5, cacheWrite1h: 20, cacheRead: 1),
        "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheWrite5m: 5, cacheWrite1h: 8, cacheRead: 0.2),
        "claude-opus-5-5-fast": ModelPrice(input: 8, output: 40, cacheWrite5m: 10, cacheWrite1h: 16, cacheRead: 0.4),
        "claude-opus-5": ModelPrice(input: 5, output: 25, cacheWrite5m: 6.25, cacheWrite1h: 10, cacheRead: 0.5),
        "claude-opus-5-fast": ModelPrice(input: 10, output: 50, cacheWrite5m: 12.5, cacheWrite1h: 20, cacheRead: 1),
        "claude-opus-4-5": ModelPrice(input: 5, output: 25, cacheWrite5m: 6.25, cacheWrite1h: 10, cacheRead: 0.5),
        "claude-opus-4-6": ModelPrice(input: 5, output: 25, cacheWrite5m: 6.25, cacheWrite1h: 10, cacheRead: 0.5),
        "claude-opus-4-7": ModelPrice(input: 5, output: 25, cacheWrite5m: 6.25, cacheWrite1h: 10, cacheRead: 0.5),
        "claude-opus-4-8": ModelPrice(input: 5, output: 25, cacheWrite5m: 6.25, cacheWrite1h: 10, cacheRead: 0.5),
        "claude-opus-4": ModelPrice(input: 15, output: 75, cacheWrite5m: 18.75, cacheWrite1h: 30, cacheRead: 1.5),
        "claude-sonnet-5-5": ModelPrice(input: 2, output: 10, cacheWrite5m: 2.5, cacheWrite1h: 4, cacheRead: 0.1),
        "claude-sonnet-5": ModelPrice(input: 2, output: 10, cacheWrite5m: 2.5, cacheWrite1h: 4, cacheRead: 0.2),
        "claude-sonnet-4": ModelPrice(input: 3, output: 15, cacheWrite5m: 3.75, cacheWrite1h: 6, cacheRead: 0.3),
        "claude-haiku-5-5": ModelPrice(
            input: 0.1,
            output: 0.5,
            cacheWrite5m: 0.125,
            cacheWrite1h: 0.2,
            cacheRead: 0.01
        ),
        "claude-haiku-4-5": ModelPrice(input: 1, output: 5, cacheWrite5m: 1.25, cacheWrite1h: 2, cacheRead: 0.1),
    ])

    /// The built-in prices with `[prices]` from config.toml laid over them.
    public func overriding(_ entries: [String: ModelPrice]) -> Prices {
        Prices(models: models.merging(entries) { _, new in new })
    }
}

/// What a task's note says it cost (`cost_usd`, `tokens_in`, `tokens_out`), written by pk.
public struct NoteUsage: Hashable, Sendable, Codable {
    public var costUSD: Double
    public var tokensIn: Int
    public var tokensOut: Int

    public init(costUSD: Double, tokensIn: Int, tokensOut: Int) {
        self.costUSD = costUSD
        self.tokensIn = tokensIn
        self.tokensOut = tokensOut
    }

    /// As the note keeps it: cents.
    public var rounded: NoteUsage {
        NoteUsage(costUSD: (costUSD * 100).rounded() / 100, tokensIn: tokensIn, tokensOut: tokensOut)
    }
}

/// What a task's agents used, as Heed counted it. Each Claude session's figure is the whole of its transcript and its
/// subagents', as last read, so reading a session again replaces its figure and never adds to it.
public struct TaskUsage: Hashable, Sendable, Codable {
    /// By Claude session id.
    public var sessions: [String: TokenUsage]
    /// Keep-warm pings, which never reach a transcript.
    public var pings: TokenUsage
    /// What the note already said when Heed started counting the task with nothing of its own (its cache was lost,
    /// or another Mac counted): kept, so the note never goes down.
    public var base: NoteUsage?

    public init(sessions: [String: TokenUsage] = [:], pings: TokenUsage = .none, base: NoteUsage? = nil) {
        self.sessions = sessions
        self.pings = pings
        self.base = base
    }

    public var tokens: TokenUsage { sessions.values.reduce(pings, +) }

    /// The figures for the note: the base plus what Heed counted, priced with `prices`.
    public func note(prices: Prices) -> (usage: NoteUsage, unpriced: [String]) {
        let tokens = tokens
        let cost = prices.cost(of: tokens)
        let total = tokens.total
        let usage = NoteUsage(
            costUSD: (base?.costUSD ?? 0) + cost.dollars, tokensIn: (base?.tokensIn ?? 0) + total.sent,
            tokensOut: (base?.tokensOut ?? 0) + total.output
        )
        return (usage.rounded, cost.unpriced)
    }

    /// The usage Heed starts a task with: none of its own, the note's figures as the base.
    public static func starting(from note: NoteUsage?) -> TaskUsage { TaskUsage(base: note) }
}

public enum UsageText {
    /// `$12.40 · 4.1M in · 280k out`; `≥ $12.40` when a model had no price.
    public static func line(_ usage: NoteUsage, unpriced: [String] = []) -> String {
        "\(dollars(usage.costUSD, atLeast: !unpriced.isEmpty)) · \(tokens(usage.tokensIn)) in · "
            + "\(tokens(usage.tokensOut)) out"
    }

    public static func dollars(_ value: Double, atLeast: Bool = false) -> String {
        (atLeast ? "≥ " : "") + String(format: "$%.2f", value)
    }

    /// `950`, `12k`, `280k`, `4.1M`, `37M`.
    public static func tokens(_ count: Int) -> String {
        func short(_ value: Double, _ unit: String) -> String {
            value < 10 ? String(format: "%.1f%@", value, unit).replacingOccurrences(of: ".0", with: "")
                : "\(Int(value.rounded()))\(unit)"
        }
        switch count {
        case ..<1000: return "\(count)"
        case ..<1_000_000: return short(Double(count) / 1000, "k")
        default: return short(Double(count) / 1_000_000, "M")
        }
    }

    /// One line per model, most expensive first: `claude-opus-5-5  $9.80  140k out · 37M cache read · 359k cache
    /// write`.
    public static func breakdown(_ usage: TokenUsage, prices: Prices) -> [String] {
        let rows = usage.models.filter { !$0.value.isEmpty }.map { model, counts in
            (model, counts, prices.price(for: model)?.cost(counts))
        }
        return rows.sorted { ($0.2 ?? 0, $1.0) > ($1.2 ?? 0, $0.0) }.map { model, counts, cost in
            let price = cost.map { dollars($0) } ?? "no price"
            let writes = counts.cacheWrite5m + counts.cacheWrite1h
            return "\(model)  \(price)  \(tokens(counts.output)) out · \(tokens(counts.input)) in · "
                + "\(tokens(counts.cacheRead)) cache read · \(tokens(writes)) cache write"
        }
    }
}

/// Keeping notes' figures in step with Heed's count. Pure, so every rule is tested without pk.
public enum UsageSync {
    /// A task's usage after session `id` was read again: its figure replaced, everything else kept. A task Heed has
    /// not counted yet starts from its note's figures.
    public static func updating(
        _ usage: TaskUsage?, of task: WorkTask, session id: String, to tokens: TokenUsage
    ) -> TaskUsage {
        var usage = usage ?? .starting(from: task.noteUsage)
        usage.sessions[id] = tokens
        return usage
    }

    /// The notes to write: tasks whose note does not say what Heed counted (a turn ended, prices changed, the last
    /// write never happened).
    public static func toWrite(
        _ tasks: [WorkTask], usage: [String: TaskUsage], prices: Prices
    ) -> [(task: String, usage: NoteUsage)] {
        tasks.compactMap { task in
            guard !task.isScratch, let counted = usage[task.id], !counted.tokens.isEmpty else {
                return nil
            }
            let figures = counted.note(prices: prices).usage
            return figures == task.noteUsage?.rounded ? nil : (task.id, figures)
        }
    }
}
