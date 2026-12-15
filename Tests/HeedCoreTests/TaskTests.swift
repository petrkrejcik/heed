import Foundation
@testable import HeedCore
import Testing

private func pane(_ id: String) -> PaneSpec { PaneSpec(id: id, role: .shell, title: id, directory: "/") }

private func task(
    _ id: String, status: TaskStatus = .inProgress, pinned: Bool = false, running: Bool = false, ago: Double = 0
) -> WorkTask {
    WorkTask(
        id: id, title: id, status: status, pinned: pinned, running: running,
        lastActivity: Date(timeIntervalSince1970: 1_000_000 - ago)
    )
}

/// A layout with one agent tab per id in `agents` (pane ids `<task>-<agent>`), plus a shell tab, in one pane.
private func layout(_ task: String, agents: [String]) -> TaskLayout {
    let tabs = agents.map { agent in
        PaneTab(title: agent, pane: PaneSpec(id: "\(task)-\(agent)", role: .agent, title: "claude", directory: "/"))
    }
    return TaskLayout(tabs: tabs + [PaneTab(title: "shell", pane: pane("\(task)-shell"))])
}

private func agent(_ state: AgentState, _ activity: String = "") -> AgentTab {
    AgentTab(state: ObservedState(state), activity: activity)
}

struct TaskListTests {
    @Test func theMostUrgentAgentTabSpeaksForTheTask() {
        let agents = ["t-a": agent(.working, "running jest"), "t-b": agent(.asking, "2 questions")]
        let rollup = TaskRollup.of(task("t", running: true), layout: layout("t", agents: ["a", "b"]), agents: agents)
        #expect(rollup.agent?.state == .asking)
        #expect(rollup.activity == "2 questions")
        #expect(rollup.agentCount == 2)
        #expect(rollup.kibanaRunning)
        #expect(rollup.needsYou)
        // An agent tab with no report yet counts as idle; a task without agent tabs has no state.
        let quiet = TaskRollup.of(task("t"), layout: layout("t", agents: ["a"]), agents: [:])
        #expect(quiet.agent?.state == .idle)
        #expect(quiet.agent?.source == .guessed)
        #expect(TaskRollup.of(task("t"), layout: nil, agents: [:]).agent == nil)
    }

    @Test func sectionsInKanbanOrder() {
        let tasks = [
            task("idle"), task("busy"), task("pin", pinned: true), task("ask"), task("stuck", status: .blocked),
            task("done", status: .done), task("todo", status: .toDo), task("old pin", status: .done, pinned: true),
            task("review", status: .readyForReview), task("dropped", status: .dropped),
            task("odd", status: TaskStatus(rawValue: "Someday")),
        ]
        let layouts = Dictionary(uniqueKeysWithValues: ["busy", "ask", "stuck"].map { ($0, layout($0, agents: ["a"])) })
        let agents = ["busy-a": agent(.working), "ask-a": agent(.asking), "stuck-a": agent(.working)]
        let list = TaskList(tasks, layouts: layouts, agents: agents)
        #expect(list.sections.map(\.group) == [
            .pinned, .toDo, .inProgress, .blocked, .readyForReview, .done, .dropped, .other,
        ])
        #expect(list.sections.filter(\.collapsed).map(\.group) == [.toDo, .done, .dropped])
        // Every task is listed; a pinned one only under Pinned, by title.
        #expect(list.all.map(\.id) == [
            "old pin", "pin", "todo", "ask", "busy", "idle", "stuck", "review", "done", "dropped", "odd",
        ])
        // Rows are the open sections' only.
        #expect(list.ordered.map(\.id) == ["old pin", "pin", "ask", "busy", "idle", "stuck", "review", "odd"])
        #expect(list.group(of: "done") == .done)
        #expect(list.isHidden("done") && list.index(of: "done") == nil)
        #expect(list.group(of: "old pin") == .pinned)
        #expect(list.pins.map(\.id) == ["old pin", "pin"])
        #expect(list.live.map(\.id) == ["old pin", "pin", "todo", "ask", "busy", "idle", "stuck", "review", "odd"])
    }

    @Test func theAgentsStateNoLongerMovesATask() {
        let list = TaskList(
            [task("t", status: .blocked)], layouts: ["t": layout("t", agents: ["a"])], agents: ["t-a": agent(.asking)]
        )
        #expect(list.group(of: "t") == .blocked)
        #expect(list.rollup(of: "t").needsYou)
    }

    @Test func newestNoteFirstInAGroupWhateverTheActivity() {
        func dated(_ id: String, _ created: String?, ago: Double) -> WorkTask {
            var task = task(id, ago: ago)
            task.created = created
            return task
        }
        let list = TaskList([
            dated("old", "2026-10-01", ago: 1), dated("b", "2026-11-02", ago: 100), dated("a", "2026-11-02", ago: 50),
            dated("undated", nil, ago: 200),
        ])
        #expect(list.ordered.map(\.id) == ["undated", "a", "b", "old"])
    }

    @Test func relativeLineNumbers() {
        let list = TaskList((0 ..< 5).map { task("t\($0)", ago: Double($0)) })
        #expect((0 ..< 5).map { list.lineNumber(of: $0, cursor: 2) } == [2, 1, 3, 1, 2])
    }

    @Test func nextNeedingYouWraps() {
        let ids = ["a", "b", "c", "d"]
        let layouts = Dictionary(uniqueKeysWithValues: ids.map { ($0, layout($0, agents: ["x"])) })
        let agents = ["a-x": agent(.working), "b-x": agent(.blocked), "c-x": agent(.working), "d-x": agent(.asking)]
        let list = TaskList(ids.enumerated().map { task($1, ago: Double($0)) }, layouts: layouts, agents: agents)
        #expect(list.ordered.map(\.id) == ["a", "b", "c", "d"])
        #expect(list.nextNeedingYou(after: "a")?.id == "b")
        #expect(list.nextNeedingYou(after: "b")?.id == "d")
        #expect(list.nextNeedingYou(after: "d")?.id == "b")
        #expect(list.nextNeedingYou(after: nil)?.id == "b")
        #expect(TaskList([task("a")]).nextNeedingYou(after: "a") == nil)
        // A collapsed section's task is reached too.
        let done = TaskList(
            [task("a"), task("z", status: .done)], layouts: ["z": layout("z", agents: ["x"])],
            agents: ["z-x": agent(.blocked)]
        )
        #expect(done.nextNeedingYou(after: "a")?.id == "z")
        // Unread finished agents also count as needing attention.
        let finished = TaskList(
            [task("a"), task("b")], layouts: ["a": layout("a", agents: ["x"]), "b": layout("b", agents: ["x"])],
            agents: ["a-x": agent(.idle), "b-x": agent(.done)]
        )
        #expect(finished.rollup(of: "b").needsYou)
        #expect(finished.nextNeedingYou(after: "a")?.id == "b")
    }

    @Test func doneSurvivesIdlePromptUntilAcknowledged() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var tab = AgentTab()
        let finished = tab.applyReport(.done, reason: nil, at: now)
        #expect(finished)
        #expect(tab.state.state == .done)
        #expect(tab.lastTurnAt == now)
        // Claude's 60s idle_prompt notification must not erase the unread checkmark.
        let idleNotice = tab.applyReport(.idle, reason: nil, at: now.addingTimeInterval(60))
        #expect(!idleNotice)
        #expect(tab.state.state == .done)
        #expect(tab.lastTurnAt == now)
        // An explicit session reset (clear/startup) still moves back to idle.
        var reset = tab
        let cleared = reset.applyReport(.idle, reason: "clear", at: now.addingTimeInterval(70))
        #expect(cleared)
        #expect(reset.state.state == .idle)
        #expect(reset.lastTurnAt == nil)
        // Acknowledging clears unread done to quiet idle while preserving the cache timestamp.
        let acked = tab.acknowledgeDone()
        #expect(acked)
        #expect(tab.state.state == .idle)
        #expect(tab.lastTurnAt == now)
        let ackedAgain = tab.acknowledgeDone()
        #expect(!ackedAgain)
    }

    @Test func aTaskWithoutAWorktreeRunsInTheMainCheckout() {
        var task = task("t")
        #expect(task.directory == Kibana.mainCheckout)
        #expect(task.worktreeName == nil)
        task.worktree = "/Users/you/www/kibana.worktrees/299433-fix-image-upload-403"
        #expect(task.worktreeName == "299433-fix-image-upload-403")
        task.pr = "https://github.com/elastic/kibana/pull/299455"
        task.issue = "https://github.com/elastic/kibana/issues/299433"
        #expect(task.pull == PullRef(repo: Kibana.repo, number: 299_455))
        #expect(task.issueRef == IssueRef(repo: Kibana.repo, number: 299_433))
    }

    @Test func theFixtureListsWhatThePlanSays() {
        let domain = Fixtures.tasks
        let list = TaskList(domain.tasks, layouts: domain.layouts, agents: domain.agents)
        #expect(list.ordered.first?.title == "Kibana main")
        #expect(list.group(of: "t1") == .pinned)
        #expect(list.group(of: "t2") == .inProgress)
        #expect(list.rollup(of: "t2").agentCount == 2)
        #expect(list.rollup(of: "t2").kibanaRunning)
        #expect(list.group(of: "t4") == .blocked)
        #expect(list.group(of: "t8") == .readyForReview)
        #expect(list.group(of: "t6") == .done)
        #expect(list.group(of: "t7") == .toDo)
        #expect(list.group(of: "t10") == .dropped)
        // The docs' shots count rows: `j` is the asking agent, `2j` the upload fix, `3j` the review, `4j` the blocked
        // one.
        #expect(list.ordered.map(\.id) == ["t1", "t5", "t2", "t3", "t4", "t8"])
        #expect(list.sections.filter(\.collapsed).map { "\($0.group.rawValue) \($0.tasks.count)" } == [
            "To Do 2", "Done 1", "Dropped 1",
        ])
    }

    @Test func hintLabelsNeverPrefixEachOther() {
        #expect(HintLabels.generate(count: 3) == ["a", "s", "d"])
        let many = HintLabels.generate(count: 40)
        #expect(many.count == 40)
        #expect(Set(many.map(\.count)) == [2])
    }

    @Test func aliases() {
        #expect(CommandAliases.resolve("pr 2841") == CommandInvocation(name: "open.reader", arguments: ["pr", "2841"]))
        #expect(CommandAliases.resolve("inbox") == CommandInvocation(name: "view", arguments: ["inbox"]))
        #expect(CommandAliases.resolve("tasks") == CommandInvocation(name: "view", arguments: ["tasks"]))
        #expect(CommandAliases.resolve("new") == CommandInvocation(name: "task.new"))
        #expect(CommandAliases.resolve("pane.zoom") == CommandInvocation(name: "pane.zoom"))
    }
}

struct TaskDomainTests {
    @Test func aNewLayoutDropsTheAgentTabsOfPanesItNoLongerHas() {
        var domain = Domain(
            tasks: [task("t")], layouts: ["t": layout("t", agents: ["a", "b"])],
            agents: ["t-a": agent(.working), "t-b": agent(.idle), "other": agent(.idle)]
        )
        domain.apply(.layoutChanged(task: "t", layout("t", agents: ["a"])))
        #expect(Set(domain.agents.keys) == ["t-a", "other"])
        #expect(domain.task(ofPane: "t-a") == "t")
        #expect(domain.task(ofPane: "t-b") == nil)
    }

    @Test func removingATaskTakesItsLayoutAndAgentTabs() {
        var domain = Domain(
            tasks: [task("t"), task("u")], layouts: ["t": layout("t", agents: ["a"])],
            agents: ["t-a": agent(.working), "u-a": agent(.idle)]
        )
        domain.apply(.taskRemoved("t"))
        #expect(domain.tasks.map(\.id) == ["u"])
        #expect(domain.layouts.isEmpty)
        #expect(Array(domain.agents.keys) == ["u-a"])
    }

    @Test func upsertingReplacesByID() {
        var domain = Domain(tasks: [task("t")])
        var renamed = task("t")
        renamed.title = "Renamed"
        domain.apply(.taskUpserted(renamed))
        domain.apply(.taskUpserted(task("u")))
        #expect(domain.tasks.map(\.title) == ["Renamed", "u"])
    }

    @Test func theTimelineIsCapped() {
        var task = task("t")
        for index in 0 ..< WorkTask.timelineLimit + 5 {
            task.record("event \(index)")
        }
        #expect(task.timeline.count == WorkTask.timelineLimit)
        #expect(task.timeline.first?.text == "event 5")
    }
}

struct NewTaskTests {
    private func type(_ text: String, into form: inout NewTaskForm) {
        for character in text {
            _ = form.handle(character == " " ? KeyStroke("Space") : KeyStroke(String(character)))
        }
    }

    @Test func theDialogTakesOnlyATitle() {
        var form = NewTaskForm()
        type("Fix image upload", into: &form)
        #expect(form.title == "Fix image upload")
        _ = form.handle(KeyStroke("w", .control))
        #expect(form.title == "Fix image ")
        _ = form.handle(KeyStroke("BS"))
        form.paste("403\nbehind a proxy")
        #expect(form.title == "Fix image403 behind a proxy")
        _ = form.handle(KeyStroke("u", .control))
        #expect(form.title.isEmpty)
        // Other chords do nothing.
        #expect(form.handle(KeyStroke("k", .command)) == .ignored)
    }

    @Test func anEmptyTitleIsNotCreated() {
        var form = NewTaskForm()
        type("  ", into: &form)
        #expect(form.handle(KeyStroke("CR")) == .handled)
        #expect(form.error == "type a title first")
        type("x", into: &form)
        #expect(form.error == nil)
        #expect(form.handle(KeyStroke("CR")) == .create(title: "x", context: ""))
        var cancelled = NewTaskForm(title: "From GitHub", context: "prompt")
        #expect(cancelled.handle(.escape) == .cancel)
        var picked = NewTaskForm(title: "From GitHub", context: "Read #299433")
        #expect(picked.handle(KeyStroke("CR", .command)) == .create(title: "From GitHub", context: "Read #299433"))
    }

    @Test func startingATaskOpensClaudeInTheMainCheckoutWithItsOwnSessionID() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let changes = NewTask.start(
            WorkTask(id: "pk-1", title: "Fix image upload 403"), context: "Read the issue.", settings: .default,
            integration: nil, now: now
        )
        let domain = Domain.empty.applying(changes)
        let task = try #require(domain.tasks.first)
        #expect(task.id == "pk-1")
        #expect(task.title == "Fix image upload 403")
        #expect(task.status == .inProgress)
        #expect(task.worktree == nil)
        #expect(task.lastActivity == now)
        #expect(task.timeline.last?.text.hasPrefix("started · claude in ") == true)
        let layout = try #require(domain.layouts[task.id])
        #expect(layout.groups.count == 1)
        #expect(layout.tabs.count == 1)
        let agentPane = try #require(layout.panes.first)
        #expect(agentPane.role == .agent)
        #expect(agentPane.directory == Kibana.mainCheckout)
        let tab = try #require(domain.agents[agentPane.id])
        let sessionID = try #require(tab.claudeSessionID)
        #expect(agentPane.command == "claude --session-id \(sessionID) 'Read the issue.'")
        #expect(tab.state.state == .idle)
    }

    @Test func aShellSplitIsAShellInAPaneBesideTheAgent() throws {
        var settings = WorkSettings.default
        settings.shellSplit = true
        let domain = Domain.empty.applying(NewTask.start(WorkTask(title: "t"), settings: settings, integration: nil))
        let layout = try #require(domain.layouts.values.first)
        #expect(layout.groups.map { $0.tabs.map(\.pane.role) } == [[.agent], [.shell]])
        #expect(layout.focusedPane?.role == .agent)
    }

    @Test func theAgentKeyGoesToTheAgentTabTheTaskHas() {
        var layout = layout("t", agents: ["a"])
        layout.add(PaneTab(title: "shell", pane: pane("t-first")), show: true)
        let opening = NewTask.openAgent(
            in: layout, task: task("t"), agent: WorkSettings.default.claude, integration: nil
        )
        #expect(opening == .existing(pane: "t-a"))
    }

    @Test func anAgentThatStoppedWithHeedResumesInItsOwnTab() throws {
        var layout = layout("t", agents: ["a"])
        layout.update(pane: "t-a") { $0.directory = "/wt/fix" }
        let opening = NewTask.openAgent(
            in: layout, task: task("t"), agent: WorkSettings.default.claude, integration: nil,
            stopped: ["t-a"], agents: ["t-a": AgentTab(state: ObservedState(.done), claudeSessionID: "s-1")]
        ) { id, directory in id == "s-1" && directory == "/wt/fix" }
        guard case let .restarted(restarted, paneID, agent, resumed) = opening else {
            Issue.record("expected the agent to start again in its tab, got \(String(describing: opening))")
            return
        }
        #expect(resumed)
        #expect(paneID == "t-a")
        // The same tabs, in the same place: only the agent's line changed.
        #expect(restarted.groups.map { $0.tabs.map(\.title) } == layout.groups.map { $0.tabs.map(\.title) })
        #expect(restarted.pane("t-a")?.command == "claude --resume s-1")
        #expect(agent.claudeSessionID == "s-1")
        #expect(agent.state.state == .idle)
    }

    @Test func aStoppedAgentWhoseSessionIsGoneStartsAfreshInItsTab() throws {
        let opening = NewTask.openAgent(
            in: layout("t", agents: ["a"]), task: task("t"), agent: WorkSettings.default.claude, integration: nil,
            stopped: ["t-a"], agents: ["t-a": AgentTab(claudeSessionID: "s-1")]
        ) { _, _ in false }
        guard case let .restarted(restarted, _, agent, resumed) = opening else {
            Issue.record("expected the agent to start again in its tab, got \(String(describing: opening))")
            return
        }
        #expect(!resumed)
        let id = try #require(agent.claudeSessionID)
        #expect(id != "s-1")
        #expect(restarted.pane("t-a")?.command == "claude --session-id \(id)")
    }

    @Test func theAgentKeyPrefersAnAgentThatStillRuns() {
        let opening = NewTask.openAgent(
            in: layout("t", agents: ["a", "b"]), task: task("t"), agent: WorkSettings.default.claude,
            integration: nil, stopped: ["t-a"]
        )
        #expect(opening == .existing(pane: "t-b"))
    }

    @Test func agentsStopWithHeedUnlessTheirZmxSessionLives() {
        let layouts = ["t": layout("t", agents: ["a", "b"]), "u": layout("u", agents: [])]
        #expect(Resume.stoppedAgents(layouts: layouts, live: ["t-b", "t-shell"]) == ["t-a"])
        #expect(Resume.stoppedAgents(layouts: layouts, live: []) == ["t-a", "t-b"])
    }

    @Test func aClosedAgentComesBackResumedWhereItWorked() throws {
        let turn = Date(timeIntervalSince1970: 1_000_000)
        var domain = Domain(
            tasks: [task("t")], layouts: ["t": layout("t", agents: ["a"])],
            agents: ["t-a": AgentTab(claudeSessionID: "s-1", lastTurnAt: turn)]
        )
        var moved = try #require(domain.layouts["t"])
        moved.update(pane: "t-a") { $0.directory = "/wt/fix" }
        domain.apply(.layoutChanged(task: "t", moved))
        var closed = try #require(domain.layouts["t"])
        closed.removePane("t-a")
        domain.apply(.layoutChanged(task: "t", closed))
        let kept = try #require(domain.layouts["t"])
        #expect(kept.closedAgent == ClosedAgent(claudeSessionID: "s-1", directory: "/wt/fix", lastTurnAt: turn))

        let opening = NewTask.openAgent(
            in: kept, task: task("t"), agent: WorkSettings.default.claude, integration: nil
        ) { id, directory in id == "s-1" && directory == "/wt/fix" }
        guard case let .opened(layout, paneID, agent, resumed) = opening else {
            Issue.record("expected a new agent tab, got \(String(describing: opening))")
            return
        }
        #expect(resumed)
        #expect(layout.closedAgent == nil)
        // The agent's pane had gone with its tab: it comes back as a pane on the left, focused.
        #expect(layout.groups.map { $0.tabs.map(\.title) } == [["agent"], ["shell"]])
        let pane = try #require(layout.focusedPane)
        #expect(pane.id == paneID)
        #expect(pane.role == .agent)
        #expect(pane.directory == "/wt/fix")
        #expect(pane.command == "claude --resume s-1")
        #expect(agent.claudeSessionID == "s-1")
        // Its prompt cache outlived the tab: the countdown goes on from the same turn.
        #expect(agent.lastTurnAt == turn)
    }

    @Test func withoutAClosedAgentClaudeHasItStartsAFreshOneWhereTheTaskWorks() throws {
        let gone = TaskLayout(closedAgent: ClosedAgent(claudeSessionID: "s-1", directory: "/wt/old"))
        var worktree = task("t")
        worktree.worktree = "/wt/fix"
        for layout in [TaskLayout(), gone] {
            let opening = NewTask.openAgent(
                in: layout, task: worktree, agent: WorkSettings.default.claude, integration: nil
            ) { _, _ in false }
            guard case let .opened(opened, _, agent, resumed) = opening else {
                Issue.record("expected a new agent tab, got \(String(describing: opening))")
                return
            }
            #expect(!resumed)
            #expect(opened.closedAgent == nil)
            let pane = try #require(opened.focusedPane)
            #expect(pane.directory == "/wt/fix")
            let id = try #require(agent.claudeSessionID)
            #expect(pane.command == "claude --session-id \(id)")
        }
        #expect(NewTask.openAgent(in: gone, task: worktree, agent: nil, integration: nil) == nil)
    }

    @Test func aLayoutCachedBeforeClosedAgentsStillLoads() throws {
        let json = #"{"tabs":[],"activeTab":0}"#
        let layout = try JSONDecoder().decode(TaskLayout.self, from: Data(json.utf8))
        #expect(layout.closedAgent == nil)
        #expect(layout.isEmpty)
    }

    @Test func withoutClaudeItOpensAShell() {
        let settings = WorkSettings(agents: [])
        let domain = Domain.empty.applying(NewTask.start(WorkTask(title: "t"), settings: settings, integration: nil))
        #expect(domain.layouts.values.first?.panes.map(\.role) == [.shell])
        #expect(domain.agents.isEmpty)
        #expect(domain.tasks.first?.timeline.last?.text.hasPrefix("started · shell") == true)
    }
}
