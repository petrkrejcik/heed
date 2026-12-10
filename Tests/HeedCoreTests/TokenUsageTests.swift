import Foundation
@testable import HeedCore
import Testing

private func assistant(
    _ id: String, model: String = "claude-opus-5-5", input: Int = 2, output: Int = 100, read: Int = 1000,
    write: Int = 50, oneHour: Int? = 50, speed: String = "standard"
) -> String {
    let creation = oneHour.map {
        #","cache_creation":{"ephemeral_5m_input_tokens":\#(write - $0),"ephemeral_1h_input_tokens":\#($0)}"#
    } ?? ""
    return #"{"type":"assistant","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"#
        + #""output_tokens":\#(output),"cache_read_input_tokens":\#(read),"cache_creation_input_tokens":\#(write)"#
        + #"\#(creation),"speed":"\#(speed)"}}}"#
}

struct TranscriptUsageTests {
    @Test func aResponseSplitOverLinesCountsOnce() {
        let lines = [
            assistant("msg_1"), #"{"type":"user","message":{"content":"tool result"}}"#, assistant("msg_1"),
            assistant("msg_2", output: 30),
        ].joined(separator: "\n")
        var seen = TranscriptUsage.RecentIDs()
        let usage = TranscriptUsage.usage(in: Data(lines.utf8), seen: &seen)
        #expect(usage.models["claude-opus-5-5"] == TokenCounts(
            input: 4, output: 130, cacheRead: 2000, cacheWrite5m: 0, cacheWrite1h: 100
        ))
        // Read again with the same ids seen: nothing new.
        #expect(TranscriptUsage.usage(in: Data(lines.utf8), seen: &seen).isEmpty)
    }

    @Test func syntheticRepliesAndBrokenLinesAreSkippedAndFastModeIsItsOwnModel() {
        let lines = [
            assistant("msg_1", model: "<synthetic>"), "{not json", assistant("msg_2", speed: "fast"),
            assistant("msg_3", write: 80, oneHour: nil),
        ].joined(separator: "\n")
        var seen = TranscriptUsage.RecentIDs()
        let usage = TranscriptUsage.usage(in: Data(lines.utf8), seen: &seen)
        #expect(Set(usage.models.keys) == ["claude-opus-5-5-fast", "claude-opus-5-5"])
        // Without the 5m / 1h split, a cache write is priced as a 5-minute one.
        #expect(usage.models["claude-opus-5-5"]?.cacheWrite5m == 80)
    }

    @Test func theReaderReadsOnlyWhatWasAppendedAndCountsSubagents() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("heed-usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = "/Users/me/www/kibana.worktrees/fix-upload"
        let folder = home.appendingPathComponent(".claude/projects/\(AgentIntegration.claudeProjectFolder(directory))")
        let subagents = folder.appendingPathComponent("s1/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        let main = folder.appendingPathComponent("s1.jsonl")
        try (assistant("a", output: 10) + "\n" + assistant("b", output: 20).prefix(40)).write(
            to: main, atomically: true, encoding: .utf8
        )
        try (assistant("x", model: "claude-sonnet-5-5", output: 5) + "\n").write(
            to: subagents.appendingPathComponent("agent-1.jsonl"), atomically: true, encoding: .utf8
        )
        try "{}".write(to: subagents.appendingPathComponent("agent-1.meta.json"), atomically: true, encoding: .utf8)

        let reader = TranscriptReader(home: home.path)
        let first = try #require(await reader.session("s1", directory: directory))
        // The line still being written waits.
        #expect(first.models["claude-opus-5-5"]?.output == 10)
        #expect(first.models["claude-sonnet-5-5"]?.output == 5)

        try (assistant("a", output: 10) + "\n" + assistant("b", output: 20) + "\n").write(
            to: main, atomically: true, encoding: .utf8
        )
        let second = try #require(await reader.session("s1", directory: directory))
        #expect(second.models["claude-opus-5-5"]?.output == 30)

        // A fresh reader (Heed relaunched) reads it whole and finds the same.
        #expect(await TranscriptReader(home: home.path).session("s1", directory: directory) == second)
        #expect(await reader.session("gone", directory: directory) == nil)
    }
}

struct PricesTests {
    @Test func theLongestPrefixPricesAModel() {
        let prices = Prices.builtIn
        #expect(prices.price(for: "claude-opus-5-5")?.input == 4)
        #expect(prices.price(for: "claude-opus-5-5-fast")?.input == 8)
        #expect(prices.price(for: "claude-opus-5")?.input == 5)
        #expect(prices.price(for: "claude-haiku-4-5-20251001")?.output == 5)
        #expect(prices.price(for: "gpt-6") == nil)
    }

    @Test func costAddsEveryKindOfTokenAndNamesModelsWithoutAPrice() {
        let usage = TokenUsage(models: [
            "claude-opus-5-5": TokenCounts(
                input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite5m: 1_000_000,
                cacheWrite1h: 1_000_000
            ),
            "local-model": TokenCounts(output: 10),
        ])
        let cost = Prices.builtIn.cost(of: usage)
        #expect(abs(cost.dollars - (4 + 20 + 0.2 + 5 + 8)) < 0.000_001)
        #expect(cost.unpriced == ["local-model"])
    }

    @Test func configPricesReplaceAndAdd() {
        let (config, problems) = ConfigLoader.decode("""
        [prices]
        "claude-opus-5-5" = [1, 2, 3, 4, 0.5]
        "my-model" = [1, 1, 1, 1, 1]
        "broken" = [1, 2]
        """)
        #expect(config?.prices.price(for: "claude-opus-5-5")?.cacheRead == 0.5)
        #expect(config?.prices.price(for: "my-model-v2")?.output == 1)
        #expect(config?.prices.price(for: "claude-sonnet-5-5")?.input == 2)
        #expect(problems.map(\.path) == ["prices.broken"])
    }
}

struct TaskUsageTests {
    let task = WorkTask(id: "t1", title: "Fix upload")
    let opus = TokenUsage(models: ["claude-opus-5-5": TokenCounts(input: 1000, output: 100_000, cacheRead: 2_000_000)])

    @Test func theNoteGetsTheBasePlusWhatHeedCountedInCents() {
        let usage = TaskUsage(
            sessions: ["s1": opus], pings: TokenUsage(models: ["claude-opus-5-5": TokenCounts(cacheRead: 77394)]),
            base: NoteUsage(costUSD: 1.5, tokensIn: 10, tokensOut: 20)
        )
        let note = usage.note(prices: .builtIn).usage
        // 1000 × $4 + 100k × $20 + 2.08M × $0.20 per million, plus the base.
        #expect(note == NoteUsage(costUSD: 3.92, tokensIn: 10 + 1000 + 2_000_000 + 77394, tokensOut: 100_020))
    }

    @Test func readingASessionAgainReplacesItsFigure() {
        var usage = UsageSync.updating(nil, of: task, session: "s1", to: opus)
        usage = UsageSync.updating(usage, of: task, session: "s2", to: opus)
        usage = UsageSync.updating(usage, of: task, session: "s1", to: opus)
        #expect(usage.tokens.total.output == 200_000)
    }

    @Test func aTaskHeedNeverCountedStartsFromItsNote() {
        var noted = task
        noted.noteUsage = NoteUsage(costUSD: 9, tokensIn: 5, tokensOut: 5)
        let usage = UsageSync.updating(nil, of: noted, session: "s1", to: opus)
        #expect(usage.base == noted.noteUsage)
        // Counted before: the base stays when the next session is read.
        #expect(UsageSync.updating(usage, of: noted, session: "s2", to: opus).base == noted.noteUsage)
    }

    @Test func onlyNotesThatDifferAreWritten() {
        let usage = ["t1": TaskUsage(sessions: ["s1": opus]), "t2": TaskUsage()]
        var written = task
        let stale = UsageSync.toWrite([task, WorkTask(id: "t2", title: "Nothing yet")], usage: usage, prices: .builtIn)
        #expect(stale.map(\.task) == ["t1"])
        written.noteUsage = stale.first?.usage
        #expect(UsageSync.toWrite([written], usage: usage, prices: .builtIn).isEmpty)
        // pk sends the cents back as a double.
        written.noteUsage?.costUSD += 0.000_000_1
        #expect(UsageSync.toWrite([written], usage: usage, prices: .builtIn).isEmpty)
    }

    @Test func textIsShort() {
        #expect(UsageText.tokens(950) == "950")
        #expect(UsageText.tokens(12400) == "12k")
        #expect(UsageText.tokens(280_000) == "280k")
        #expect(UsageText.tokens(4_100_000) == "4.1M")
        #expect(UsageText.tokens(4_000_000) == "4M")
        #expect(UsageText.tokens(37_415_942) == "37M")
        let line = UsageText.line(NoteUsage(costUSD: 12.4, tokensIn: 4_100_000, tokensOut: 280_000))
        #expect(line == "$12.40 · 4.1M in · 280k out")
        #expect(UsageText.line(NoteUsage(costUSD: 1, tokensIn: 0, tokensOut: 0), unpriced: ["x"]).hasPrefix("≥ $1.00"))
    }

    @Test func aDomainFromBeforeUsageStillLoads() throws {
        let data = try JSONEncoder().encode(Domain(tasks: [task]))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["usage"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(Domain.self, from: old).usage.isEmpty)
    }

    @Test func aPingsReplyHasItsTokens() throws {
        let reply = #"{"is_error":false,"result":"pong","total_cost_usd":0.04,"duration_ms":2000,"#
            + #""usage":{"input_tokens":3,"output_tokens":5,"cache_read_input_tokens":77394,"#
            + #""cache_creation_input_tokens":3238,"cache_creation":{"ephemeral_1h_input_tokens":3238}}}"#
        let result = try ClaudePing.result(fromJSON: Data(reply.utf8), model: "claude-opus-5-5")
        #expect(result.model == "claude-opus-5-5")
        #expect(result.tokens == TokenCounts(
            input: 3,
            output: 5,
            cacheRead: 77394,
            cacheWrite5m: 0,
            cacheWrite1h: 3238
        ))
    }
}
