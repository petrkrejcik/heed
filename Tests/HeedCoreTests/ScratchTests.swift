import Foundation
@testable import HeedCore
import Testing

struct ScratchTests {
    private let settings = WorkSettings.default

    @Test func startScratchCreatesEphemeralRowWithAgent() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let started = NewTask.startScratch(settings: settings, integration: nil, now: now)
        let domain = Domain.empty.applying(started.changes)

        let task = domain.task(started.id)
        #expect(task?.isScratch == true)
        #expect(task?.title == NewTask.defaultScratchTitle)
        #expect(task?.notePath == nil)
        #expect(task?.worktree == nil)
        #expect(task?.directory == Kibana.mainCheckout)
        #expect(domain.layouts[started.id]?.panes.first?.role == PaneSpec.Role.agent)
        #expect(domain.agents.count == 1)

        // A custom directory records itself without disturbing Kibana main.
        let custom = NewTask.startScratch(directory: "/Users/you/www/heed", settings: settings, integration: nil)
        let customDomain = Domain.empty.applying(custom.changes)
        #expect(customDomain.task(custom.id)?.directory == "/Users/you/www/heed")
        #expect(customDomain.task(custom.id)?.worktree == "/Users/you/www/heed")
    }

    @Test func scratchSectionSitsBelowPinnedAndNeverJumpsOnRename() {
        let base = Date(timeIntervalSince1970: 1_765_000_000)
        var older = WorkTask(id: "s1", title: "New chat", kind: WorkTask.scratchKind, lastActivity: base)
        older.record("started", at: base)
        var newer = WorkTask(id: "s2", title: "New chat", kind: WorkTask.scratchKind, lastActivity: base + 60)
        newer.record("started", at: base + 60)
        let pinned = WorkTask(id: "p1", title: "Kibana main", pinned: true, notePath: "/notes/Kibana main.md")
        let active = WorkTask(id: "t1", title: "Real task", status: .inProgress, notePath: "/notes/Real task.md")

        let before = TaskList([older, newer, pinned, active])
        #expect(before.sections.map(\.group) == [.pinned, .scratch, .inProgress])
        #expect(before.sections[1].collapsed == false)
        #expect(before.sections[1].tasks.map(\.id) == ["s2", "s1"])
        #expect(TaskGroup.named("scratch") == .scratch)
        #expect(TaskGroup.named("chat") == .scratch)

        // Auto-titling `older` to a title that sorts before `newer` keeps creation order.
        older.title = "AAA early alphabetically"
        older.lastActivity = base + 300
        let after = TaskList([older, newer, pinned, active])
        #expect(after.sections[1].tasks.map(\.id) == ["s2", "s1"])
    }

    @Test func reconcileKeepsScratchesAndPromotesInPlaceOnMatchingID() {
        let started = NewTask.startScratch(settings: settings, integration: nil)
        var domain = Domain.empty.applying(started.changes)
        let noteTask = PkTask(
            id: "t1", title: "Existing task", status: "In Progress", notePath: "/notes/Existing task.md"
        )

        // Full pk list without the scratch keeps the scratch and its layout/agent untouched.
        domain = domain.applying(TaskSync.reconcile([noteTask], into: domain.tasks))
        #expect(domain.task(started.id)?.isScratch == true)
        #expect(domain.layouts[started.id]?.panes.count == 1)

        // Once pk creates a note with the scratch's task_id, reconcile promotes it in place.
        let promotedPk = PkTask(
            id: started.id, title: "Fix Safari paste focus", status: "In Progress",
            notePath: "/notes/Fix Safari paste focus.md"
        )
        domain = domain.applying(TaskSync.reconcile([noteTask, promotedPk], into: domain.tasks))
        let promoted = domain.task(started.id)
        #expect(promoted?.isScratch == false)
        #expect(promoted?.title == "Fix Safari paste focus")
        #expect(promoted?.notePath == "/notes/Fix Safari paste focus.md")
        #expect(domain.layouts[started.id]?.panes.count == 1)
        #expect(domain.agents.count == 1)
    }

    @Test func usageSkipsScratchesUntilPromoted() {
        let scratch = WorkTask(id: "s1", title: "New chat", kind: WorkTask.scratchKind)
        let usage = ["s1": TaskUsage(sessions: [
            "sess": TokenUsage(models: ["claude-opus-5-5": TokenCounts(input: 1000, output: 500)]),
        ])]
        #expect(UsageSync.toWrite([scratch], usage: usage, prices: .builtIn).isEmpty)

        let promoted = WorkTask(id: "s1", title: "Real task", notePath: "/notes/Real task.md")
        let pending = UsageSync.toWrite([promoted], usage: usage, prices: .builtIn)
        #expect(pending.count == 1)
        #expect(pending[0].task == "s1")
        #expect(pending[0].usage.tokensIn == 1000)
        #expect(pending[0].usage.tokensOut == 500)
    }

    @Test func fakePkReusesExplicitIDOnPromote() async throws {
        let fake = FakePk(tasks: Fixtures.scratch.tasks)
        let created = try await fake.bridge.new(title: "Fix Safari paste", id: "s1")
        #expect(created.id == "s1")
        #expect(created.title == "Fix Safari paste")
        #expect(created.notePath == "/Users/you/notes/Projects/Fix Safari paste.md")

        // A second create with the same id fails.
        await #expect(throws: PkError.self) {
            _ = try await fake.bridge.new(title: "Duplicate", id: "s1")
        }
    }

    @Test func transcriptTitlePriorityAndFiltering() throws {
        var title = TranscriptTitle()
        let meta = #"{"type":"user","isMeta":true,"message":{"role":"user","content":"ignored meta"}}"#
        let command = #"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"}}"#
        let first = #"{"type":"user","message":{"role":"user","content":"Why does\n  chat input   lose focus?"}}"#
        let second = #"{"type":"user","message":{"role":"user","content":"follow up question"}}"#
        title.absorb(Data([meta, command, first, second].joined(separator: "\n").utf8))
        #expect(title.best() == "Why does chat input lose focus?")

        // Claude's ai-title wins over the first user prompt.
        let ai = #"{"type":"ai-title","aiTitle":"Safari paste focus bug"}"#
        title.absorb(Data((ai + "\n").utf8))
        #expect(title.best() == "Safari paste focus bug")

        // Explicit /rename (custom-title) wins over ai-title.
        let custom = #"{"type":"custom-title","customTitle":"Chat input Safari fix"}"#
        title.absorb(Data((custom + "\n").utf8))
        #expect(title.best() == "Chat input Safari fix")

        // Long titles truncate with an ellipsis.
        var long = TranscriptTitle(firstPrompt: String(repeating: "a", count: 80))
        #expect(long.best(limit: 20) == String(repeating: "a", count: 19) + "…")
        long.customTitle = "   \n  "
        #expect(long.best(limit: 20) == nil)
    }

    @Test func transcriptReaderReadsTitleIncrementally() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heed-title-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let dir = "/Users/you/www/kibana"
        let folder = tmp.appendingPathComponent(
            ".claude/projects/\(AgentIntegration.claudeProjectFolder(dir))"
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("sess-1.jsonl")
        let line1 =
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Check SSE batching"}]}}"# + "\n"
        try line1.write(to: file, atomically: true, encoding: .utf8)

        let reader = TranscriptReader(home: tmp.path)
        #expect(await reader.title(of: "sess-1", directory: dir) == "Check SSE batching")

        let line2 = #"{"type":"custom-title","customTitle":"SSE batching investigation"}"# + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line2.utf8))
        try handle.close()

        #expect(await reader.title(of: "sess-1", directory: dir) == "SSE batching investigation")
    }

    @Test func scratchContextMenuOffersPromoteWorktreeAndClose() {
        let scratch = WorkTask(id: "s1", title: "New chat", kind: WorkTask.scratchKind)
        let menu = ContextMenus.task(scratch, keepWarm: .init(on: false, cacheLive: true))
        let titles = menu.compactMap { entry -> String? in
            if case let .item(item) = entry { return item.title }
            return nil
        }
        #expect(titles == ["Promote to task…", "Add worktree…", "Keep cache warm", "Close…"])
        if case let .item(promote) = menu[1] {
            #expect(promote.typed == ":promote")
        }
    }

    @Test func scratchFixtureLoadsCleanly() {
        let domain = Fixtures.named("scratch")
        #expect(domain != nil)
        let list = TaskList(domain?.tasks ?? [])
        #expect(list.sections.first(where: { $0.group == .scratch })?.tasks.count == 2)
    }
}
