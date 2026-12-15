import AppKit
import HeedCore
import Observation

/// The app's views, switched with `g` keys (`gs`, `gm`, `gi`, `gp`).
enum AppView: String, CaseIterable, Identifiable {
    case tasks, inbox, issues, prs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: "Tasks"
        case .inbox: "Inbox"
        case .issues: "Issues"
        case .prs: "PRs"
        }
    }

    /// The command that switches to this view; its key comes from the live keymap.
    var command: String { "view.\(rawValue)" }
}

enum Overlay: Equatable {
    case help
    case pr
    /// The task's PR as GitHub shows it, in the panel (`AppModel.pullPage`).
    case pullPage

    var name: String {
        switch self {
        case .help: "help"
        case .pr: "pr"
        case .pullPage: "pull page"
        }
    }
}

/// Everything the window draws, on the main actor.
///
/// The domain arrives as separate stored properties (tasks, layouts, agents) so Observation redraws only what reads
/// the one that changed. Every edit, from the UI or an adapter, is a `DomainChange` that goes through
/// `commit`: applied here, then to the store off the main actor, which persists it. Nothing here waits on a process,
/// the network or the disk.
@MainActor
@Observable
final class AppModel {
    static let mainWindowID = NSUserInterfaceItemIdentifier("heed.main")
    // Domain
    private(set) var tasks: [WorkTask] = [] {
        didSet {
            rebuildList()
            updateOutsideWindow()
        }
    }

    /// Tabs and panes per task id.
    private(set) var layouts: [String: TaskLayout] = [:] {
        didSet {
            rebuildList()
            updateScope()
        }
    }

    /// What each agent tab is doing, by pane id.
    private(set) var agents: [String: AgentTab] = [:] {
        didSet {
            rebuildList()
            updateOutsideWindow()
        }
    }

    /// The sidebar sections shown closed.
    private(set) var collapsed = TaskGroup.collapsedByDefault { didSet { rebuildList() } }
    private(set) var github = GitHubState()
    private(set) var pullDetails: [String: PullDetail] = [:]
    /// The vault's tag colours, for the tags on the sidebar rows.
    private(set) var tagColors = TagColors.none
    /// What each task's agents used, by task id (the inspector's cost line).
    private(set) var usage: [String: TaskUsage] = [:]
    /// Reviewed Diff tab files per task: task id → (file path → diff fingerprint when marked reviewed).
    private(set) var diffReviewed: [String: [String: String]] = [:]
    /// Last time each PR (`org/name#n`) was viewed, so newer reviewer responses show as unread.
    private(set) var pullSeenAt: [String: Date] = [:]
    private(set) var list = TaskList([])
    private(set) var settings: WorkSettings
    private(set) var config = HeedConfig.default
    /// What is wrong with config.toml, if anything; the last good config stays in use.
    private(set) var configProblems: [ConfigProblem] = []
    let configFile = ConfigLoader.defaultFile()
    private var configWatcher: ConfigWatcher?
    /// Results of pinned commands by pane: the exit code of the last run.
    private(set) var commandResults: [String: Int] = [:]
    /// The first-run screen, while shown.
    private(set) var firstRun: FirstRunReport?
    /// Where git and gh were found, and the search path every command and pane runs with.
    private(set) var tools: ToolReport?
    /// zmx on this Mac, as last checked (Settings › General shows it); nil until tools are detected.
    private(set) var zmxHealth: ZmxHealth?
    /// Opens the Settings window (set by the view, which has the SwiftUI action).
    var openSettings: (() -> Void)?
    /// Nil for fixtures: nothing is persisted and no adapter runs.
    private var store: DomainStore?
    let isFixture: Bool
    private var hookServer: HookServer?
    /// Where the per-run hook files live. Screenshots show a made-up home, never the real one.
    let integration = ShotMode.active
        ? IntegrationFiles(directory: URL(fileURLWithPath: "/Users/you/Library/Application Support/Heed"))
        : IntegrationFiles.default()
    /// The latest hook events per task, newest first: shown in the inspector, not persisted (agents own history).
    private(set) var events: [String: [AgentEvent]] = [:]

    // Filtering (`/`): typed in the status bar while `filtering`, one filter per view; each view shows its own as a
    // pill.
    private(set) var filtering = false
    private(set) var filters: [AppView: String] = [:] {
        didSet {
            if filters[.tasks] != oldValue[.tasks] { rebuildList() }
        }
    }

    func filter(for view: AppView) -> String { filters[view] ?? "" }
    var taskFilter: String { filter(for: .tasks) }
    /// Active Obsidian tag filters on the Tasks sidebar (AND: every selected tag must match).
    private(set) var tagFilter = TagFilter() {
        didSet {
            guard tagFilter != oldValue else { return }
            rebuildList()
        }
    }

    /// Modal tag picker (`t` / `:tag` / header tag button).
    private(set) var tagPicker: TagPicker?
    /// Modal Diff base-branch picker (`b` / `:diff.base` / toolbar `vs <branch>` pill).
    private(set) var diffBasePicker: DiffBasePicker?
    var tagOptions: [TagFilter.Option] { TagFilter.options(in: tasks, filter: tagFilter) }
    var hasTaskTags: Bool { !tagFilter.isEmpty || tasks.contains { !$0.tags.isEmpty } }

    // GitHub lists: cursor and picked ids per view
    private(set) var itemCursor: [AppView: Int] = [:]
    private(set) var picked: [AppView: Set<String>] = [:]
    private(set) var inboxFilter: InboxFilter = .unread
    private(set) var issueFilter: IssueFilter = .all
    /// The repo picked in the Issues repo column; nil is all of them.
    private(set) var issueRepo: Repo?

    // pk
    /// pk's bridge: the real pk, or in fixtures a fake one that answers from memory (no process, no disk).
    private var pk: PkBridge
    private var pkSync: PkSync?
    /// Where pk keeps things (vault, main checkout, ports file); nil until pk answered.
    private(set) var pkPaths: PkPaths?
    /// Panes draw their terminals once tool detection (zmx sessions to reattach) and pk's paths (the main checkout)
    /// are in; until then the window shows the cached tasks with empty panes.
    private(set) var terminalsReady: Bool
    /// Add worktree, step 2: agent tabs asked to update their task's note, by task id. The worktree follows on that
    /// tab's next idle after it started working, after three minutes, or on the key again.
    private var worktreeWaits: [String: WorktreeWait] = [:]
    /// When each task last asked pk for its PR (on an agent going idle), so gh is not asked every turn.
    private var prSyncedAt: [String: Date] = [:]
    private var kibanaProbe: Task<Void, Never>?

    struct WorktreeWait {
        var pane: String
        var sawWorking = false
        var timer: Task<Void, Never>
    }

    // Resume on launch
    private(set) var resume: ResumeForm?
    /// What Heed would tell a new or resumed agent (by pane id): typed into its input once it reports idle, never sent.
    /// Agents only start working when you press Return.
    private var pendingDrafts: [String: String] = [:]

    // Cursors
    private(set) var cursor = 0
    private var previousTaskID: String?
    /// Where VISUAL started in a GitHub list: the range from here to the cursor is picked.
    private var visualAnchor: Int?

    // Keys and modes
    private(set) var engine: ModeEngine
    private(set) var keyProblems: [Keymaps.Problem]
    var mode: Mode { engine.mode }
    var pendingKeys: String { engine.pendingDisplay }

    // Chrome
    private(set) var view: AppView = .tasks {
        didSet {
            if view != .tasks, overlay == .pullPage { overlay = nil }
            updateScope()
            if view != oldValue { viewChangedForSync() }
        }
    }

    private(set) var overlay: Overlay? {
        didSet {
            if overlay != .pullPage { pullPage = nil }
            updateScope()
        }
    }

    /// The PR the panel shows: always the task on screen's.
    private(set) var pullPage: PullRef?
    /// The panel's pages kept loaded.
    @ObservationIgnored private var pullPages = PullPages()
    /// The PR open in the reader, over whatever view it was opened from.
    private(set) var reader: PullRef? { didSet { updateScope() } }
    /// The issue being read (`go` or ↩ on an issue).
    private(set) var issueReader: Issue? { didSet { updateScope() } }
    /// The PR the overlay shows (the current task's).
    private(set) var overlayPull: PullRef?

    /// Scoped key bindings follow what has focus: the PR overlay or reader, a Diff tab, a Note tab, else the view.
    private func updateScope() {
        let scope = issueReader != nil ? "issue" : (overlay == .pr || reader != nil) ? "pr"
            : focusedDiffPane != nil ? "diff" : focusedFilesPane != nil ? "files"
            : focusedNotePane != nil ? "note" : focusedViewerPane != nil ? "viewer" : view.rawValue
        if engine.scope != scope { engine.scope = scope }
    }

    // Diff tabs
    /// Each Diff tab's review, by pane id. Not persisted: a relaunch reads the diff again when the tab is shown.
    private(set) var diffReviews: [String: DiffReview] = [:]
    private var diffLoads: [String: Task<Void, Never>] = [:]

    // Files tabs
    /// Each Files tab's browser (its tree, search and open file), by pane id. Only the open file is saved, as the
    /// pane's `path`; the rest starts over after a relaunch.
    private(set) var filesBrowsers: [String: FilesBrowser] = [:]
    /// Each checkout's file list, by directory, shared by its Files tab and the finder. In memory only: listing takes
    /// half a second on Kibana, and a relaunch lists again when a tab or the finder first needs it.
    private(set) var fileLists: [String: FileList] = [:]
    private var fileListReadAt: [String: Date] = [:]
    private var fileListLoads: [String: Task<Void, Never>] = [:]
    private var fileTextLoads: [String: Task<Void, Never>] = [:]
    /// The line each Files tab's viewer says you are on, for `a` and `y`.
    @ObservationIgnored private var fileCursors: [String: (path: String, line: Int)] = [:]
    /// Each Files tab's tree rows, kept while its list and its open folders stay the same.
    @ObservationIgnored private var fileRowCache: [String: (revision: UUID, open: Set<String>, rows: [FileTree.Row])] =
        [:]
    /// Each Files tab's running find in files (ripgrep), and the query it runs.
    @ObservationIgnored private var fileSearches: [String: (query: String, task: Task<Void, Never>?)] = [:]
    /// Tabs where `↩` asked for the first match before the results came.
    @ObservationIgnored private var searchOpensFirst: Set<String> = []
    /// `gf` / `p`: the finder, while it is open, and the task it opens files in.
    private(set) var fileFinder: FileFinder?
    @ObservationIgnored private var finderTaskID: String?
    /// `↩` came before the rows for the query: the first one opens when they do.
    @ObservationIgnored private var finderOpensFirst = false
    @ObservationIgnored private var finderMatching: Task<Void, Never>?
    @ObservationIgnored private var finderNarrowing: FileFinder.Narrowing?

    // Note tabs
    /// In-flight note load tasks, by pane id.
    private var noteLoads: [String: Task<Void, Never>] = [:]
    /// The vault's note index (names, aliases, paths); built at startup, updated from vault watcher events.
    private(set) var noteIndex: [NoteEntry] = []
    /// The active note picker, when `gN` or `:note` is in progress.
    private(set) var notePicker: NotePicker?

    // Viewer tabs
    /// What each Viewer tab read, by pane id. Not persisted: the path is, and a relaunch reads it when shown.
    private(set) var viewerFiles: [String: FileViewer.Read] = [:]
    @ObservationIgnored private var viewerReadAt: [String: Date] = [:]
    @ObservationIgnored private var viewerLoads: [String: Task<Void, Never>] = [:]
    /// Side by side (else unified), for every Diff tab; a UI preference, kept in UserDefaults.
    private(set) var diffSplit = UserDefaults.standard.object(forKey: "diffSideBySide") as? Bool ?? true {
        didSet { if !isFixture { UserDefaults.standard.set(diffSplit, forKey: "diffSideBySide") } }
    }

    /// Hide test files in every Diff tab (`T`); remembered across sessions in UserDefaults.
    private(set) var diffHideTests = UserDefaults.standard.bool(forKey: "diffHideTests") {
        didSet { if !isFixture { UserDefaults.standard.set(diffHideTests, forKey: "diffHideTests") } }
    }

    /// Group files by `plugin · Layer` (else folder tree) in every Diff tab (`zg`); remembered in UserDefaults.
    private(set) var diffGrouped = UserDefaults.standard.object(forKey: "diffGrouped") as? Bool ?? true {
        didSet { if !isFixture { UserDefaults.standard.set(diffGrouped, forKey: "diffGrouped") } }
    }

    @ObservationIgnored private var diffContextLoads: [String: Task<Void, Never>] = [:]

    /// Light or dark (`theme.toggle`); a UI preference, kept in UserDefaults. A fixture takes `HEED_THEME` instead.
    private(set) var colorTheme = UserDefaults.standard.string(forKey: "colorTheme").flatMap(ColorTheme.init)
        ?? .default
    {
        didSet {
            colorTheme.apply()
            if !isFixture { UserDefaults.standard.set(colorTheme.rawValue, forKey: "colorTheme") }
        }
    }

    /// Pane collapse state is a UI preference, not domain: kept in UserDefaults.
    private(set) var inspectorVisible = UserDefaults.standard.object(forKey: "inspectorVisible") as? Bool ?? true {
        didSet { if !isFixture { UserDefaults.standard.set(inspectorVisible, forKey: "inspectorVisible") } }
    }

    private(set) var sidebarCollapsed = UserDefaults.standard.bool(forKey: "sidebarCollapsed") {
        didSet { if !isFixture { UserDefaults.standard.set(sidebarCollapsed, forKey: "sidebarCollapsed") } }
    }

    /// Widths of the side columns, dragged by their edge; kept in UserDefaults once a drag ends.
    static let sidebarWidths: ClosedRange<Double> = 200 ... 560
    static let inspectorWidths: ClosedRange<Double> = 240 ... 600
    private(set) var sidebarWidth = UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 330
    private(set) var inspectorWidth = UserDefaults.standard.object(forKey: "inspectorWidth") as? Double ?? 320
    /// Width of the Diff and Files tabs' file-tree sidebars; `nil` until dragged, then kept in UserDefaults.
    private(set) var diffFilesWidth = UserDefaults.standard.object(forKey: "diffFilesWidth") as? Double
    private(set) var filesTreeWidth = UserDefaults.standard.object(forKey: "filesTreeWidth") as? Double

    private(set) var commandText = ""
    private(set) var flash: String?
    private(set) var hintText = ""
    private var hintThenInsert = false
    /// The new task dialog, while open.
    private(set) var newTask: NewTaskForm?
    /// Bumped when the focused terminal should take keyboard focus (entering INSERT, moving panes).
    private(set) var terminalFocusRequest = 0
    /// Agent panes whose agent stopped with Heed (`Resume.stoppedAgents`): they show that, not an empty shell, until
    /// the resume dialog or `gc` starts them again.
    private(set) var stoppedAgents: Set<String> = []
    /// Keep cache warm: each agent's timer for its next check, by pane, and the agents whose ping is on its way.
    private var keepWarmTimers: [String: Task<Void, Never>] = [:]
    private var pinging: Set<String> = []
    private var wakeObserver: NSObjectProtocol?
    /// Reads agents' transcripts for their usage; each task's note write waiting to go, at most one at a time.
    private let transcripts = TranscriptReader()
    private var usageWrites: [String: Task<Void, Never>] = [:]

    init(domain: Domain, settings: WorkSettings = .default, isFixture: Bool) {
        self.settings = settings
        self.isFixture = isFixture
        pk = isFixture ? FakePk(tasks: domain.tasks).bridge : Self.livePk(python: HeedConfig.defaultPkPython)
        terminalsReady = isFixture
        let built = Keymaps.build()
        engine = ModeEngine(keymaps: built.keymaps, scoped: built.scoped)
        keyProblems = built.problems
        if isFixture {
            // UserDefaults reads the real Mac's preferences even with HOME pointed elsewhere.
            inspectorVisible = true
            sidebarCollapsed = false
            sidebarWidth = 330
            inspectorWidth = 320
            diffFilesWidth = nil
            filesTreeWidth = nil
            diffSplit = true
            diffHideTests = false
            diffGrouped = true
            colorTheme = ProcessInfo.processInfo.environment["HEED_THEME"].flatMap(ColorTheme.init) ?? .default
            zmxHealth = ZmxHealth(path: "/opt/homebrew/bin/zmx", version: "0.8.1")
            issueInfo = Fixtures.issueInfo
            TerminalSurfaces.shared.socketPath = NSTemporaryDirectory() + "heed-fixture-\(getpid()).sock"
        }
        replace(with: domain)
        updateScope()
        if isFixture {
            // Whenever you try it: the fixture's keep-warm never meets the day's cut-off.
            self.settings.keepWarmUntil = ClockTime(hour: 23, minute: 59)
            startKeepWarm()
        }
    }

    /// Keep cache warm's timers for the agents that have it on, and a check again whenever the Mac wakes: a window
    /// slept through turns it off rather than pinging late.
    private func startKeepWarm() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.planAllKeepWarm() }
        }
        planAllKeepWarm()
    }

    // MARK: Domain

    /// Draws the cache first, then tasks come from pk. Panes get their terminals once tools are detected and pk said
    /// where the main checkout is.
    func start(cache file: URL) async {
        startConfig()
        startHooks()
        let integration = integration
        Task.detached(priority: .utility) {
            do { try integration.write() } catch { NSLog("heed: could not write hook files: \(error)") }
        }
        let cached = await DomainStore.load(from: file)
        replace(with: cached)
        store = DomainStore(domain: cached, file: file)
        startKeepWarm()
        await detectTools()
        await startPk()
        // Before any terminal is made: which panes still have a live zmx session to reattach to.
        await TerminalSurfaces.shared.refreshLivePanes()
        stoppedAgents = Resume.stoppedAgents(layouts: layouts, live: TerminalSurfaces.shared.livePanes)
        terminalsReady = true
        loadAvatars()
        startKibanaProbe()
        await offerResume(domain: currentDomain)
        startGitHubSync()
    }

    // MARK: pk

    /// The real pk, run with the detected PATH so it finds git and gh even when Heed was opened from Finder.
    private static func livePk(python: String) -> PkBridge {
        PkBridge.live(python: Paths.expand(python)) {
            await ["PATH": ToolLocator.shared.report().pathVariable]
        }
    }

    /// Asks pk where things are, then keeps the tasks in step with its notes (and the ports file) from there on.
    private func startPk() async {
        guard !isFixture else { return }
        await pkSync?.stop()
        let sync = PkSync(
            bridge: pk,
            tasks: { [weak self] in await MainActor.run { self?.tasks ?? [] } },
            apply: { [weak self] changes in await MainActor.run { self?.applyFromPk(changes) } },
            report: { [weak self] message in await MainActor.run { self?.flash = message } },
            onVaultChange: { [weak self] events in await MainActor.run { self?.vaultChanged(events) } }
        )
        pkSync = sync
        if let paths = await sync.start() {
            pkPaths = paths
            Kibana.configuredMain = paths.kibanaMain
            // Build the note index from the whole vault.
            let vault = paths.vault
            Task {
                let entries = await NoteIndex.scan(vault: vault)
                noteIndex = entries
            }
            readTagColors(vault: vault)
        }
    }

    /// Vault file events from the watcher: update the note index and live-reload any affected open note tabs.
    /// The Tag Colors plugin's file, read off the main actor; only a change redraws the tags.
    private func readTagColors(vault: String) {
        Task {
            let colors = await TagColors.read(vault: vault)
            if colors != tagColors { commit(.tagColorsRead(colors)) }
        }
    }

    private func vaultChanged(_ events: [FileEvent]) {
        guard let vault = pkPaths?.vault else { return }
        if events.contains(where: { TagColors.isFile($0.path, vault: vault) }) { readTagColors(vault: vault) }
        let before = noteIndex
        Task {
            let after = await Task.detached(priority: .utility) {
                NoteIndex.applying(events, to: before, vault: vault)
            }.value
            noteIndex = after
            for event in events where !event.isDirectory && event.path.hasSuffix(".md") {
                noteFileChanged(event.path)
            }
        }
    }

    /// What pk found. A task that went (its note deleted, or no longer a task) takes its terminals with it.
    private func applyFromPk(_ changes: [DomainChange]) {
        for case let .taskRemoved(id) in changes {
            worktreeWaits.removeValue(forKey: id)?.timer.cancel()
            for pane in layouts[id]?.panes ?? [] {
                PaneSurfaces.close(paneID: pane.id)
            }
        }
        commit(changes)
        writeUsageWhereStale()
    }

    /// One task as pk returned it after a change Heed asked for, with a line in its timeline.
    private func upsert(_ fresh: PkTask, record: String? = nil) -> WorkTask? {
        guard var task = WorkTask(fresh, keeping: fresh.id.flatMap(task)) else {
            flash = "pk returned \(fresh.title) without a task id"
            return nil
        }
        if let record { task.record(record) }
        commit(.taskUpserted(task))
        return task
    }

    /// `r` in Tasks: every task from pk again.
    private func refreshTasks() {
        Task {
            if let pkSync {
                await pkSync.refresh()
            } else if let listed = try? await pk.list() {
                applyFromPk(TaskSync.reconcile(listed.tasks, into: tasks))
            }
            flash = "tasks read from pk"
        }
    }

    /// "Kibana running" is whether the task's port listens: probed every few seconds for the listed tasks, so it
    /// shows however Kibana was started. The ports themselves are pk's.
    private func startKibanaProbe() {
        kibanaProbe?.cancel()
        kibanaProbe = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let ports = Set(list.live.compactMap(\.port))
                let listening = await PortProbe.listening(ports)
                let changes = TaskSync.running(listening: listening, probed: ports, in: tasks)
                if !changes.isEmpty { commit(changes) }
                kibanaProbed = true
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Set after the first probe: a Kibana found running at launch (or cached as running) was not started now.
    private var kibanaProbed = false

    /// Each started Kibana gets its page about 5 seconds later, as pk waited before opening Chrome.
    private func kibanaStarted(_ taskIDs: [String]) {
        for id in taskIDs {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.openKibanaPage(id)
            }
        }
    }

    /// In the background: a new tab at the end with the active tab kept, or a reload of the page already there.
    private func openKibanaPage(_ taskID: String) {
        guard let task = task(taskID), task.running, !task.status.endsTask else { return }
        switch KibanaPage.action(url: task.kibanaURL, layout: layouts[taskID]) {
        case let .open(url):
            var layout = layouts[taskID] ?? TaskLayout()
            layout.openPage(url, directory: task.directory, show: false)
            commit(.layoutChanged(task: taskID, layout))
        case let .reload(pane):
            BrowserSurfaces.shared.reload(pane)
        case nil:
            break
        }
    }

    // MARK: GitHub

    private var githubTask: Task<Void, Never>?
    private(set) var syncing = false

    private var syncSchedule = SyncSchedule()

    /// Syncs now and then every `poll_seconds`: what the window shows each time, the rest every fifth time. A failed
    /// sync keeps the cached data and marks it offline.
    private func startGitHubSync() {
        githubTask?.cancel()
        githubTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await syncGitHub(force: false)
                try? await Task.sleep(for: .seconds(syncSchedule.front))
            }
        }
    }

    /// The parts the window is showing now.
    private var frontParts: Set<GitHubPart> {
        switch view {
        case .inbox: [.inbox]
        case .issues: [.issues]
        // Tasks show their PRs' state.
        case .tasks, .prs: [.pulls]
        }
    }

    /// `force` (gr refresh, :github.sync, signing in): every part. Otherwise what is due; `parts` asks for some now.
    func syncGitHub(force: Bool = true, parts wanted: Set<GitHubPart> = []) async {
        guard !isFixture, !syncing else { return }
        syncSchedule.front = TimeInterval(config.githubPollSeconds)
        let parts = wanted.isEmpty ? syncSchedule.due(now: Date(), front: frontParts, force: force) : wanted
        guard !parts.isEmpty else {
            refreshTrackedDetails()
            return
        }
        syncing = true
        defer { syncing = false }
        let previous = github
        let tracked = Array(Set(tasks.compactMap(\.pull)))
        do {
            let state = try await GitHub.sync(parts: parts, tracked: tracked, previous: previous)
            syncSchedule.fetched(parts, at: Date())
            commit(.githubSynced(state))
            for task in ReviewReadiness.opened(before: previous.pulls, after: state.pulls, tasks: tasks) {
                if let pull = task.pull { markReady(task, pull: pull) }
            }
            refreshTrackedDetails()
            await refreshIssueInfo()
        } catch {
            var offline = previous
            offline.status = .offline("\(error)")
            commit(.githubSynced(offline))
        }
    }

    /// Switching to a view whose data is older than a poll fetches it right away instead of on the next tick.
    private func viewChangedForSync() {
        guard !isFixture, github.syncedAt != nil else { return }
        let due = syncSchedule.due(now: Date(), front: frontParts).intersection(frontParts)
        if !due.isEmpty { Task { await syncGitHub(parts: due) } }
    }

    // MARK: Resume on launch

    /// Works out what to resume (checking which Claude sessions still exist, off the main actor) and asks, resumes or
    /// does nothing, per `resumeOnLaunch`.
    /// `asked`: `:resume`, which always shows the dialog (never resuming silently) and says when there is nothing.
    private func offerResume(domain: Domain, asked: Bool = false) async {
        guard asked || settings.resumeOnLaunch != .never, !domain.tasks.isEmpty else {
            if asked { flash = "no tasks to resume" }
            return
        }
        guard !isFixture else {
            if asked { showResumeForFixture() }
            return
        }
        let settings = settings
        let integration = integration
        let found = await Task.detached(priority: .userInitiated) {
            Resume.candidates(domain: domain, settings: settings, integration: integration) { id, directory in
                AgentIntegration.hasSession(agent: "claude", id: id, directory: directory)
            }
        }.value
        // An agent whose pane's zmx session is alive never stopped: its pane reattaches, there is nothing to resume.
        let live = TerminalSurfaces.shared.livePanes
        let candidates = found.filter { candidate in !candidate.panes.allSatisfy { live.contains($0.pane) } }
        guard !candidates.isEmpty else {
            if asked { flash = "nothing to resume: every task's agents are running or gone" }
            return
        }
        if settings.resumeOnLaunch == .always, !asked {
            resumeTasks(candidates.filter(\.defaultSelected))
        } else {
            resume = ResumeForm(candidates: candidates)
        }
    }

    /// Fixture: as after a relaunch, every agent tab's agent stopped with Heed.
    func stopAgentsForFixture() {
        stoppedAgents = Resume.stoppedAgents(layouts: layouts, live: [])
    }

    /// Fixture: open on the resume dialog for the fixture's tasks, without checking any files.
    func showResumeForFixture() {
        resume = ResumeForm(candidates: Resume.candidates(
            domain: Domain(tasks: tasks, layouts: layouts, agents: agents), settings: settings,
            integration: integration
        ))
    }

    private func handleResume(_ stroke: KeyStroke) {
        guard var form = resume else { return }
        switch form.handle(stroke) {
        case .handled:
            resume = form
        case let .resume(chosen):
            resume = nil
            resumeTasks(chosen)
        case .startEmpty:
            resume = nil
        }
    }

    /// Starts each chosen task's agent tabs on their resume (or fresh) commands, now, even off screen. A tab whose
    /// zmx session is still alive is left as it is.
    private func resumeTasks(_ chosen: [ResumeCandidate]) {
        guard !isFixture else {
            flash = "fixture: no IO"
            return
        }
        let live = TerminalSurfaces.shared.livePanes
        for candidate in chosen {
            guard var layout = layouts[candidate.id], var task = task(candidate.id) else { continue }
            var changes: [DomainChange] = []
            var started: [PaneSpec] = []
            for pane in candidate.panes where !live.contains(pane.pane) {
                guard layout.contains(pane: pane.pane) else { continue }
                layout.update(pane: pane.pane) { $0.command = pane.command }
                var agent = agents[pane.pane] ?? AgentTab()
                agent.state = ObservedState(.idle, source: .guessed, reason: "resuming")
                agent.claudeSessionID = pane.claudeSessionID
                changes.append(.agentChanged(pane: pane.pane, agent))
                if let spec = layout.pane(pane.pane) { started.append(spec) }
                if let draft = pane.draft { pendingDrafts[pane.pane] = draft }
            }
            task.record(candidate.mode == .startFresh ? "relaunched · started fresh" : "resumed after restart")
            stoppedAgents.subtract(started.map(\.id))
            commit([.layoutChanged(task: task.id, layout), .taskUpserted(task)] + changes)
            for pane in started {
                TerminalSurfaces.shared.autostartPanes.insert(pane.id)
                TerminalSurfaces.shared.prepare(pane, sessionID: task.id)
            }
        }
        if !chosen.isEmpty { flash = "resumed \(chosen.count) task\(chosen.count == 1 ? "" : "s")" }
    }

    // MARK: Config

    /// Loads config.toml (writing the commented default the first time) and reloads it whenever it is saved.
    private func startConfig() {
        let watcher = ConfigWatcher(file: configFile) { [weak self] text in
            Task { @MainActor in self?.applyConfig(source: text) }
        }
        configWatcher = watcher
        applyConfig(source: watcher.start())
        if watcher.createdFile { showFirstRun() }
    }

    /// Opens the first-run screen and fills it in as gh and the agent lookups answer.
    func showFirstRun(report: FirstRunReport? = nil) {
        firstRun = report ?? FirstRunReport()
        guard report == nil, !isFixture else { return }
        // Re-checks every few seconds while the screen is open, so `gh auth login` or installing an agent in another
        // terminal shows up without a restart.
        firstRunTask?.cancel()
        firstRunTask = Task { [weak self] in
            while !Task.isCancelled, self?.firstRun != nil {
                await self?.refreshFirstRun()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var firstRunTask: Task<Void, Never>?
    private(set) var firstRunChecking = false

    /// Gathers the report again (`r`, or on its own every few seconds). Signing in to gh starts a GitHub sync now.
    func refreshFirstRun() async {
        guard firstRun != nil, !firstRunChecking else { return }
        firstRunChecking = true
        defer { firstRunChecking = false }
        let wasSignedIn = firstRun?.githubUser != nil
        let gathered = await FirstRunReport.gather(agents: settings.agents)
        guard firstRun != nil else { return }
        firstRun = gathered
        if !wasSignedIn, gathered.githubUser != nil { await syncGitHub() }
    }

    /// Every org Heed shows: Kibana's and the GitHub items'.
    private func loadAvatars() {
        guard !isFixture else { return }
        let orgs = [Kibana.repo.org] + github.pulls.map(\.ref.repo.org) + github.inbox.map(\.repo.org)
            + github.issues.map(\.repo.org)
        Avatars.shared.load(Array(Set(orgs)))
    }

    func applyConfig(source: String) {
        let (decoded, problems) = ConfigLoader.decode(source)
        configProblems = problems
        guard let decoded else { return }
        let toolsChanged = decoded.tools != config.tools
        let cutoffChanged = decoded.work.keepWarmUntil != settings.keepWarmUntil
        if decoded.pkPython != config.pkPython, !isFixture {
            pk = Self.livePk(python: decoded.pkPython)
            if pkSync != nil { Task { await startPk() } }
        }
        let pricesChanged = decoded.prices != config.prices
        config = decoded
        settings = decoded.work
        if pricesChanged { writeUsageWhereStale() }
        if !isFixture {
            TerminalSurfaces.shared.persist = ZmxHealth.decide(decoded.work.persist, health: zmxHealth)
        }
        let built = decoded.keymaps()
        engine.setKeymaps(built.keymaps, scoped: built.scoped)
        updateScope()
        keyProblems = built.problems
        if !isFixture {
            let shortcuts: [(GlobalHotKey.Name, String, () -> Void)] = [
                (.activate, decoded.globalActivate, { [weak self] in self?.activateHeed() }),
            ]
            for (name, notation, action) in shortcuts {
                if let problem = GlobalHotKey.register(name, notation, action: action) {
                    configProblems.append(ConfigProblem(path: "", message: problem))
                }
            }
        }
        updateOutsideWindow()
        if toolsChanged, !isFixture { Task { await detectTools() } }
        if cutoffChanged { planAllKeepWarm() }
    }

    /// `[tools] zmx` (a path, or a name on the search path), else zmx on the search path.
    static func locateZmx(_ configured: String, searchPath: [String]) -> String? {
        let name = configured.isEmpty ? "zmx" : (configured as NSString).expandingTildeInPath
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        return searchPath.lazy.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Finds git and gh (config, login shell PATH, usual places) and hands the search path to new panes.
    func detectTools(force: Bool = false) async {
        let report = await ToolLocator.shared.configure(config.tools, force: force)
        tools = report
        TerminalSurfaces.shared.searchPath = report.pathVariable
        // zmx is yours to install: `[tools] zmx`, or found on the search path like any tool, never shipped with heed.
        TerminalSurfaces.shared.zmxPath = Self.locateZmx(config.tools.zmx, searchPath: report.searchPath)
        // Checked the way panes use it; `persist = "auto"` uses it only when it works.
        let health = await ZmxCheck.run(zmx: TerminalSurfaces.shared.zmxPath)
        zmxHealth = health
        TerminalSurfaces.shared.persist = ZmxHealth.decide(settings.persist, health: health)
        if settings.persist == .zmx, TerminalSurfaces.shared.zmxPath == nil {
            flash = "persist = \"zmx\" but zmx is not installed: \(ZmxInstall.mac.joined(separator: "; ")) (panes stay plain shells until then)"
        }
        if force {
            flash = report.problems.first
                ?? report.tools.map { "\($0.name): \(Paths.abbreviate($0.path ?? "?"))" }.joined(separator: "  ")
        }
    }

    /// Removes a key from config.toml: a setting going back to its default.
    func unsetConfig(_ path: [String]) {
        do {
            try ConfigWatcher.remove(path, in: configFile)
        } catch {
            flash = "could not write config.toml: \(error)"
        }
    }

    /// Settings writes one value into config.toml; the watcher picks the change up like any other edit.
    func setConfig(_ path: [String], _ value: TOMLValue) {
        guard !isFixture else { return flash = "a fixture does not write config.toml" }
        do {
            try ConfigWatcher.set(path, to: value, in: configFile)
        } catch {
            flash = "could not write config.toml: \(error)"
        }
    }

    // MARK: Hooks

    private func startHooks() {
        let server = HookServer()
        do {
            try server.start()
        } catch {
            flash = "hooks: \(error)"
            return
        }
        hookServer = server
        Task {
            for await message in server.messages {
                receive(message)
            }
        }
    }

    /// One message from an agent's hook, applied to its task and to the agent tab it came from (`HEED_PANE_ID`; a
    /// message without a known pane goes to the task's first agent tab).
    func receive(_ message: HookMessage) {
        guard var task = task(message.session), let layout = layouts[task.id] else { return }
        let pane = message.pane.flatMap { id in layout.panes.contains { $0.id == id } ? id : nil }
            ?? layout.agentPane
        var changes: [DomainChange] = []
        switch message.kind {
        case let .state(state, reason):
            guard let pane else { return }
            var agent = agents[pane] ?? AgentTab()
            guard agent.applyReport(state, reason: reason, at: message.sentAt) else { return }
            task.lastActivity = message.sentAt
            events[task.id] = AgentEvent.log(
                events[task.id] ?? [], adding: AgentEvent(at: message.sentAt, state: state, reason: reason)
            )
            if state == .idle, let draft = pendingDrafts.removeValue(forKey: pane) {
                TerminalSurfaces.shared.typeText(draft, paneID: pane)
                task.record("typed “\(draft)”, not sent")
            }
            changes.append(.agentChanged(pane: pane, agent))
            if worktreeWaits[task.id]?.pane == pane {
                if state == .working {
                    worktreeWaits[task.id]?.sawWorking = true
                } else if state == .idle || state == .done, worktreeWaits[task.id]?.sawWorking == true {
                    commit([.taskUpserted(task)] + changes)
                    return createWorktree(for: task.id)
                }
            }
            if state == .idle || state == .done {
                syncPull(of: task)
                agentTurnEnded(in: task.id)
            }
            if state == .done || state == .limited || state == .exited { countUsage(of: pane, in: task.id) }
            if task.isScratch, (state == .working && reason == "prompt") || state == .done || state == .idle {
                refreshScratchTitle(of: pane, in: task.id, retry: state == .working)
            }
        case let .prAdd(url):
            // Sent by the agent's hooks when it opened a PR (or by `heed pr add`). A task has one PR; pk writes it.
            guard task.pr == nil, let pull = PullRef(url: url) else { return }
            link(task, url, record: "opened PR #\(pull.number)") { [weak self] in
                self?.fetchDetail(pull)
                // A new link is a change of the PR: one already open for review moves the task.
                self?.markReady(task, pull: pull)
            }
            return
        case let .issueAdd(url):
            guard task.issue == nil, let issue = IssueRef(url: url) else { return }
            link(task, url, record: "linked \(issue.repo.name)#\(issue.number)") { [weak self] in
                Task { await self?.refreshIssueInfo(force: [issue]) }
            }
            return
        case let .agentSession(id, _):
            guard let pane else { return }
            var agent = agents[pane] ?? AgentTab()
            agent.claudeSessionID = id
            commit(.agentChanged(pane: pane, agent))
            return
        case let .notify(text):
            flash = "\(task.title): \(text)"
            return
        case let .commandExit(code):
            if let pane = message.pane { commandResults[pane] = code }
            return
        }
        commit([.taskUpserted(task)] + changes)
        if let pane, agents[pane]?.keepWarm != nil { planKeepWarm(pane) }
    }

    /// Writes an issue or PR link into the task's note through pk, then shows what pk wrote.
    private func link(_ task: WorkTask, _ url: String, record: String, then: @escaping @MainActor () -> Void) {
        Task {
            do {
                _ = try await upsert(pk.link(task.id, url), record: record)
                then()
            } catch {
                flash = "could not link \(url) to \(task.title): \(error)"
            }
        }
    }

    /// An agent went idle in a task with a branch and no PR yet: pk looks for a PR opened from the branch. At most
    /// every two minutes per task.
    private func syncPull(of task: WorkTask) {
        guard !isFixture, task.pr == nil, let branch = task.branch, branch != "main" else { return }
        let now = Date()
        guard now.timeIntervalSince(prSyncedAt[task.id] ?? .distantPast) > 120 else { return }
        prSyncedAt[task.id] = now
        Task {
            guard let synced = try? await pk.syncPRs(task.id) else { return }
            for fresh in synced.linked {
                guard let pull = fresh.pr.flatMap(PullRef.init(url:)) else { continue }
                _ = upsert(fresh, record: "PR #\(pull.number) found for \(branch)")
                fetchDetail(pull)
                if let id = fresh.id, synced.ready.contains(id) { readyForReview(fresh, pull: pull) }
            }
        }
    }

    /// The task's PR just became open for review (newly linked, or out of draft): pk moves it from In Progress to
    /// Ready for Review if it still is In Progress and pk finds the PR open and not a draft.
    private func markReady(_ task: WorkTask, pull: PullRef) {
        Task {
            do {
                let result = try await pk.markReady(task.id)
                if result.moved { readyForReview(result.task, pull: pull) }
            } catch let error as PkError where error.code == "method_not_found" {
                // A pk older than this Heed has no task.pr.ready: the task stays where it is.
            } catch {
                flash = "could not move \(task.title) to Ready for Review: \(error)"
            }
        }
    }

    private func readyForReview(_ fresh: PkTask, pull: PullRef) {
        _ = upsert(fresh, record: "Ready for Review: PR #\(pull.number) is open")
        flash = "\(fresh.title) is Ready for Review: PR #\(pull.number) is open"
    }

    func flush() async { await store?.flush() }

    private func rebuildList() {
        // The selection is a task, not a row. A task moving between sections (In Progress to Blocked, say) reorders
        // the list; the cursor follows the task it was on, so what you look at and type into never changes under you.
        // When its row went (its section collapsed), the cursor takes the next row (`TaskList.row`). Read before the
        // rebuild: `currentTask` still indexes the old list here.
        let selected = currentTask?.id
        let before = list.ordered
        let filter = taskFilter
        let filtered = (filter.isEmpty && tagFilter.isEmpty) ? tasks : tasks.filter { task in
            tagFilter.matches(task) && (filter.isEmpty || FilterQuery.matches(
                filter,
                [task.title, task.worktreeName ?? "", task.branch ?? "", task.epic ?? ""]
                    + [task.pull.map { "#\($0.number)" } ?? ""]
                    + task.tags
            ))
        }
        list = TaskList(filtered, layouts: layouts, agents: agents, collapsed: collapsed)
        cursor = list.row(for: selected, before: before, cursor: cursor)
        pullPageFollowsTask()
        refreshTagPicker()
    }

    private func replace(with domain: Domain) {
        collapsed = domain.collapsed
        tasks = domain.tasks
        layouts = domain.layouts
        agents = domain.agents
        github = domain.github
        pullDetails = domain.pullDetails
        tagColors = domain.tagColors
        usage = domain.usage
        diffReviewed = domain.diffReviewed
        pullSeenAt = domain.pullSeenAt
        cursor = min(cursor, max(list.ordered.count - 1, 0))
    }

    /// The one way the domain changes. Only properties that actually changed are written, so only their readers redraw.
    func commit(_ changes: [DomainChange]) {
        guard !changes.isEmpty else { return }
        let before = currentDomain
        var changes = changes
        var after = before.applying(changes)
        if let opening = after.opening(sectionOf: currentTask?.id, movedFrom: before) {
            changes.append(opening)
            after.apply(opening)
        }
        // Sections first: the task you are on moving into one that opens must find its row open.
        if after.collapsed != before.collapsed { collapsed = after.collapsed }
        if after.github != before.github { github = after.github }
        if after.github.pulls != before.github.pulls { loadAvatars() }
        if after.pullDetails != before.pullDetails { pullDetails = after.pullDetails }
        if after.tagColors != before.tagColors { tagColors = after.tagColors }
        if after.tasks != before.tasks { tasks = after.tasks }
        if after.layouts != before.layouts { layouts = after.layouts }
        if after.agents != before.agents { agents = after.agents }
        if after.usage != before.usage { usage = after.usage }
        if after.diffReviewed != before.diffReviewed { diffReviewed = after.diffReviewed }
        if after.pullSeenAt != before.pullSeenAt { pullSeenAt = after.pullSeenAt }
        if let store { Task { await store.apply(changes) } }
        if kibanaProbed { kibanaStarted(KibanaPage.started(by: changes, in: before.tasks)) }
    }

    func commit(_ change: DomainChange) { commit([change]) }

    var currentDomain: Domain {
        Domain(
            tasks: tasks, layouts: layouts, agents: agents, github: github, pullDetails: pullDetails,
            collapsed: collapsed, tagColors: tagColors, usage: usage, diffReviewed: diffReviewed,
            pullSeenAt: pullSeenAt
        )
    }

    func task(_ id: String) -> WorkTask? { tasks.first { $0.id == id } }

    /// The listed task whose PR this is: a row first, else one in a collapsed section.
    func task(for pull: PullRef) -> WorkTask? {
        list.ordered.first { $0.pull == pull } ?? list.all.first { $0.pull == pull }
    }

    /// A task's most urgent agent state, for glyphs outside the sidebar.
    func agentState(of task: WorkTask) -> ObservedState? { list.rollup(of: task.id).agent }

    /// `gB` / `gR` with more than one place to go.
    private(set) var linkPicker: LinkPicker?
    /// Titles and states of the issues tasks link to (fetched, not cached on disk).
    private(set) var issueInfo: [IssueRef: IssueInfo] = [:]
    private var issueInfoFetchedAt: [IssueRef: Date] = [:]

    // MARK: Derived

    var currentTask: WorkTask? {
        let ordered = list.ordered
        return ordered.indices.contains(cursor) ? ordered[cursor] : nil
    }

    var currentLayout: TaskLayout? { currentTask.flatMap { layouts[$0.id] } }
    /// The current task's focused pane.
    var currentGroup: PaneGroup? { currentLayout?.focused }
    /// What the focused pane's active tab shows: where keys go.
    var currentPane: PaneSpec? { currentLayout?.focusedPane }

    var blockedCount: Int { list.rollups.values.count { $0.agent?.state == .blocked } }
    var askingCount: Int { list.rollups.values.count { $0.agent?.state == .asking } }
    var doneCount: Int { list.rollups.values.count { $0.agent?.state == .done } }

    /// Clears unread `.done` back to quiet `.idle` once the user actually looks at that task or agent pane.
    func acknowledgeDone(in taskID: String, pane paneID: String? = nil) {
        guard let layout = layouts[taskID] else { return }
        let targets: [String] = if let paneID {
            [paneID]
        } else {
            layout.panes.filter { $0.role == .agent }.map(\.id)
        }
        var edits: [DomainChange] = []
        for id in targets {
            guard var agent = agents[id], agent.acknowledgeDone() else { continue }
            edits.append(.agentChanged(pane: id, agent))
        }
        if !edits.isEmpty { commit(edits) }
    }

    /// Jumps to the next task whose agent is in `state` (wrapping around).
    func jumpToAgent(state: AgentState) {
        view = .tasks
        let all = list.all
        guard !all.isEmpty else { return }
        let start = currentTask.flatMap { current in all.firstIndex { $0.id == current.id } } ?? -1
        for step in 1 ... all.count {
            let task = all[(start + step + all.count) % all.count]
            if list.rollup(of: task.id).agent?.state == state {
                select(taskID: task.id)
                if state == .done { acknowledgeDone(in: task.id) }
                return
            }
        }
    }

    // MARK: Title

    struct TitleContext: Equatable {
        var lead: String?
        var main: String
        var detail: String?
    }

    /// The title bar's middle: what is open, else what the cursor is on in the current view.
    var titleContext: TitleContext? {
        if let issue = issueReader { return TitleContext(
            lead: issue.repo.name,
            main: "#\(issue.number)",
            detail: issue.title
        ) }
        if let ref = reader ?? (overlay == .pr ? overlayPull : nil) { return pullContext(ref) }
        let index = cursor(in: view)
        switch view {
        case .tasks:
            guard let task = currentTask else { return nil }
            return TitleContext(lead: nil, main: task.title, detail: task.pull.map { "#\($0.number)" })
        case .inbox:
            let rows = inboxRows
            guard rows.indices.contains(index) else { return nil }
            let item = rows[index]
            return TitleContext(
                lead: item.repo.name,
                main: item.number.map { "#\($0)" } ?? item.kind.rawValue,
                detail: item.title
            )
        case .issues:
            let rows = issueRows
            guard rows.indices.contains(index) else { return nil }
            return TitleContext(lead: rows[index].repo.name, main: "#\(rows[index].number)", detail: rows[index].title)
        case .prs:
            let rows = pullRows
            return rows.indices.contains(index) ? pullContext(rows[index].ref) : nil
        }
    }

    private func pullContext(_ ref: PullRef) -> TitleContext {
        TitleContext(
            lead: ref.repo.name,
            main: "#\(ref.number)",
            detail: github.pull(ref)?.title ?? pullDetails[ref.description]?.title
        )
    }

    /// Hint labels for every task row and every pane of the current task (its active tab), in that order.
    /// What `f` labels: in Tasks the tasks and the panes; elsewhere the rows of the view's list.
    var hintTargets: [(label: String, target: HintTarget)] {
        let targets: [HintTarget] = switch view {
        case .tasks:
            list.ordered
                .map { HintTarget.task($0.id) } +
                (currentLayout?.groups.compactMap { $0.active.map { HintTarget.pane($0.pane.id) } } ?? [])
        case .inbox, .issues, .prs: itemIDs(view).indices.map { HintTarget.row(view, $0) }
        }
        return zip(HintLabels.generate(count: targets.count), targets).map { ($0, $1) }
    }

    func hintLabel(for target: HintTarget) -> String? {
        guard mode == .hint else { return nil }
        return hintTargets.first { $0.target == target }?.label
    }

    // MARK: Keys

    /// Returns true when the key was used by the app, false when it should go on to the terminal.
    func handle(_ stroke: KeyStroke) -> Bool {
        if confirmation != nil {
            answerConfirmation(stroke)
            return true
        }
        if linkPicker != nil {
            answerLinkPicker(stroke)
            return true
        }
        if notePicker != nil {
            answerNotePicker(stroke)
            return true
        }
        if tagPicker != nil {
            answerTagPicker(stroke)
            return true
        }
        if diffBasePicker != nil {
            answerDiffBasePicker(stroke)
            return true
        }
        if fileFinder != nil {
            answerFileFinder(stroke)
            return true
        }
        if tabPicker != nil {
            answerTabPicker(stroke)
            return true
        }
        if firstRun != nil {
            if stroke == KeyStroke("CR") || stroke == KeyStroke("CR", .command) || stroke == .escape {
                firstRun = nil
                firstRunTask?.cancel()
            } else if stroke == KeyStroke("r") {
                Task { await refreshFirstRun() }
            } else if stroke == KeyStroke("e") {
                NSWorkspace.shared.open(configFile)
            }
            return true
        }
        if resume != nil {
            handleResume(stroke)
            return true
        }
        if filtering {
            typeFilter(stroke)
            return true
        }
        if newTask != nil {
            handleNewTask(stroke)
            return true
        }
        if mode == .normal, let paneID = focusedFilesPane, filesBrowsers[paneID]?.search.typing == true {
            typeSearch(stroke, paneID: paneID)
            return true
        }
        // Escape leaves a page's address field, as in a browser; a page chord (⌘R, ⌘L) leaves it and runs.
        if editingAddress != nil {
            endAddressEdit()
            if stroke == .escape { return true }
        }
        if mode == .command, stroke == KeyStroke("v", .command) {
            commandText += pastedLine()
            return true
        }
        let before = engine.mode
        engine.paneScope = activePagePane == nil ? nil : "browser"
        updateScope()
        let outcome = engine.handle(stroke)
        switch outcome {
        case .terminal:
            // Typing into a web page is not activity on the task.
            if activePagePane == nil, var task = currentTask {
                let now = Date()
                if now.timeIntervalSince(task.lastActivity) > 60 {
                    task.lastActivity = now
                    commit(.taskUpserted(task))
                }
            }
            return false
        case let .text(stroke):
            typeText(stroke)
        case .pending, .cleared:
            break
        case let .run(invocation):
            flash = nil
            perform(invocation)
        case let .unbound(keys):
            // A ⌘ shortcut Heed does not bind is the app menu's, as in any Mac app (⌘Q quits, ⌘H hides); the key
            // router keeps ⌘W from it.
            if keys.count == 1, keys[0].modifiers.contains(.command) { return false }
            flash = "\(KeyNotation.format(keys)) is not bound"
        }
        if engine.mode != before { modeChanged(from: before) }
        return true
    }

    private func modeChanged(from previous: Mode) {
        if previous == .command { commandText = "" }
        if previous == .hint { hintText = "" }
        if previous == .visual { visualAnchor = nil }
        if mode == .visual { visualAnchor = [.inbox, .issues, .prs].contains(view) ? itemCursor[view] ?? 0 : nil }
        if mode == .insert { terminalFocusRequest += 1 }
    }

    private func typeText(_ stroke: KeyStroke) {
        switch mode {
        case .command:
            if stroke.key == "BS" {
                if commandText.isEmpty { engine.enter(.normal) } else { commandText.removeLast() }
            } else if stroke.key == "Space" {
                commandText += " "
            } else if !stroke.isNamed, stroke.modifiers.isEmpty {
                commandText += stroke.key
            }
        case .hint:
            guard !stroke.isNamed, stroke.modifiers.isEmpty else { return }
            hintText += stroke.key
            let matches = hintTargets.filter { $0.label.hasPrefix(hintText) }
            if let only = matches.first, matches.count == 1, only.label == hintText {
                jump(to: only.target)
            } else if matches.isEmpty {
                engine.enter(.normal)
                hintText = ""
            }
        default:
            break
        }
    }

    // MARK: Commands

    func perform(_ command: CommandInvocation) {
        let count = command.count ?? 1
        switch command.name {
        case "row.next": moveRow(by: count)
        case "row.prev": moveRow(by: -count)
        case "row.first": setRow(command.count.map { $0 - 1 } ?? 0)
        case "row.last": setRow(command.count.map { $0 - 1 } ?? Int.max)
        case "row.halfpage.down": moveRow(by: 10 * count)
        case "row.halfpage.up": moveRow(by: -10 * count)
        case "group.next": moveGroup(forward: true)
        case "group.prev": moveGroup(forward: false)
        case "task.next": stepTask(by: count)
        case "task.prev": stepTask(by: -count)
        case "task.attention":
            view = .tasks
            if let next = list.nextNeedingYou(after: currentTask?.id) {
                select(taskID: next.id)
                acknowledgeDone(in: next.id)
            } else {
                flash = "nobody needs you"
            }
        case "task.pin": togglePin()
        case "task.back": goBack()
        case "pin.jump": jumpToPin(Int(command.arguments.first ?? "") ?? 1)
        case "scratch.new": startScratch(directory: command.arguments.joined(separator: " "))
        case "task.promote": promoteScratch(title: command.arguments.joined(separator: " "))
        case "scratch.close": closeCurrentScratch()
        case "task.new": openNewTask(title: command.arguments.joined(separator: " "))
        case "task.status": setStatus(command.arguments.joined(separator: " "))
        case "task.worktree": addWorktree()
        case "task.review": startReview(command.arguments.first)
        case "tasks.refresh": refreshTasks()
        case "kibana.run": runKibana()
        case "resume": Task { await offerResume(domain: currentDomain, asked: true) }
        case "task.open": openTask(matching: command.arguments.joined(separator: " "))
        case "tab.go":
            let tabs = currentGroup?.tabs ?? []
            if let n = command.arguments.first.flatMap(Int.init) ?? command.count, tabs.indices.contains(n - 1) {
                selectTab(n - 1)
            } else {
                flash = "no tab \(command.arguments.first ?? "") (this pane has \(tabs.count))"
            }
        case "filter.clear":
            filtering = false
            clearFilter(view)
            if view == .tasks { clearTagFilter() }
        case "issues.repo": pickIssueRepo(named: command.arguments.first)
        case "app.activate": activateHeed()
        case "pane.left": updateLayout { $0.focus(.left) }
        case "pane.right": updateLayout { $0.focus(.right) }
        case "pane.up": updateLayout { $0.focus(.up) }
        case "pane.down": updateLayout { $0.focus(.down) }
        case "pane.split.right": split(.horizontal)
        case "pane.split.below": split(.vertical)
        case "pane.zoom": updateLayout { $0.zoomed.toggle() }
        case "pane.close": closeGroup()
        case "tab.close": closeTab()
        case "tab.next": cycleTab(by: count)
        case "tab.prev": cycleTab(by: -count)
        case "tab.new": newTab()
        case "tab.open": openTabPicker()
        case "tab.agent": openAgentTab()
        case "cache.keepWarm": toggleKeepWarm(currentTask?.id, arguments: command.arguments)
        case "tab.diff": showDiffTab()
        case "browser.new": newPageTab(command.arguments.joined(separator: " "))
        case "browser.location":
            if let pane = activePagePane { beginAddressEdit(pane) } else { flash = "not on a web page" }
        case "browser.back", "browser.forward", "browser.reload", "browser.zoom.in", "browser.zoom.out",
             "browser.zoom.reset", "browser.external":
            pageCommand(command.name)
        case "view": if let target = AppView(rawValue: command.arguments.first ?? "") { view = target }
        case "view.tasks": view = .tasks
        case "view.inbox": view = .inbox
        case "view.issues": view = .issues
        case "view.prs": view = .prs
        case "overlay.help": overlay = overlay == .help ? nil : .help
        case "agents.stop": confirmStopAgents()
        case "diff.file.next", "diff.file.prev", "diff.page.down",
             "diff.page.up", "diff.scope.next", "diff.scope.prev", "diff.commit", "diff.split", "diff.group.toggle",
             "diff.ask", "diff.copy", "diff.edit", "diff.refresh",
             "diff.reviewed.toggle", "diff.tests.toggle", "diff.reviewed.hide", "diff.reviewed.clear":
            diffCommand(command.name)
        case "diff.base":
            diffBaseCommand(command.arguments)
        case "diff.reviewed.folder":
            diffFolderReviewedCommand(command.arguments)
        case "tab.files": showFilesTab(command.arguments.joined(separator: " "))
        case "files.pick": openFileFinder(query: command.arguments.joined(separator: " "))
        case "files.down", "files.up", "files.open", "files.fold", "files.page.down", "files.page.up", "files.top",
             "files.bottom", "files.search", "files.mode", "files.match.next", "files.match.prev", "files.ask",
             "files.copy", "files.refresh":
            filesCommand(command.name)
        case "note.pick":
            openNotePicker(query: command.arguments.joined(separator: " "))
        case "note.obsidian", "note.copy", "note.reload",
             "note.scroll.down", "note.scroll.up", "note.scroll.top", "note.scroll.bottom",
             "note.line.down", "note.line.up":
            noteCommand(command.name)
        case "viewer.open", "viewer.copy", "viewer.reload": viewerCommand(command.name)
        case "overlay.close": closeTopmost()
        case "inspector.toggle": inspectorVisible.toggle()
        case "sidebar.toggle": sidebarCollapsed.toggle()
        case "theme.toggle":
            if let theme = colorTheme.next(command.arguments) {
                colorTheme = theme
            } else {
                flash = "no theme \(command.arguments.joined(separator: " ")): light or dark"
            }
        case "section.toggle": toggleSection(named: command.arguments.joined(separator: " "))
        case "mode.normal", "mode.insert", "mode.visual", "mode.command", "mode.hint":
            if command.name == "mode.insert", pullPage == nil,
               view != .tasks || currentPane == nil
               || currentPane?.role == .diff || currentPane?.role == .note || currentPane?.role == .files
               || currentPane?.role == .viewer
            {
                engine.enter(.normal)
            } else if command.name == "mode.insert", pullPage == nil, currentPaneStopped {
                engine.enter(.normal)
                flash = stoppedHint
            }
            hintThenInsert = false
        case "hint.insert":
            engine.enter(.hint)
            hintThenInsert = true
        case "command.submit": submitCommandLine()
        case "command.complete": completeCommandLine()
        case "select.toggle": toggleRow()
        case "task.filter": startFilter()
        case "task.tags": handleTaskTags(command.arguments)
        case "github.sync": Task { await syncGitHub() }
        case "items.start": startFromItems()
        case "items.read": markItemsRead()
        case "items.filter":
            if view == .issues {
                issueFilter = issueFilter.next
                itemCursor[.issues] = 0
            } else {
                inboxFilter = inboxFilter.next
                itemCursor[.inbox] = 0
            }
        case "issues.repo.next": cycleIssueRepo(by: 1)
        case "issues.repo.prev": cycleIssueRepo(by: -1)
        case "open.reader": openReader()
        case "open.browser": openInBrowser()
        case "open.repo": openRepo()
        case "links.pick": pickLinks()
        case "overlay.pr": togglePullOverlay()
        case "overlay.item": toggleItemOverlay()
        case "pr.page": togglePullPage()
        case "jump.back": closeReaderOrOverlay()
        case "pr.start": startFromPull()
        case "pr.task": jumpToPullTask()
        case "app.quit": NSApp.terminate(nil)
        case "config.edit": NSWorkspace.shared.open(configFile)
        case "tools.detect": Task { await detectTools(force: true) }
        case "settings.open":
            if let name = command.arguments.first {
                guard let section = SettingsView.Section.named(name) else {
                    flash = "no Settings section \(name) (\(SettingsView.Section.allCases.map(\.name).joined(separator: ", ")))"
                    return
                }
                settingsSection = section
            }
            openSettings?()
        case "welcome": showFirstRun()
        default:
            flash = "\(command.name): not built yet"
        }
    }

    /// `<Esc>` in NORMAL: the reader, then an overlay.
    private func closeTopmost() {
        if issueReader != nil {
            issueReader = nil
        } else if reader != nil {
            reader = nil
        } else if overlay != nil {
            overlay = nil
        }
        // Never a view change: views are places of their own, not layers over Tasks.
    }

    private func submitCommandLine() {
        let line = commandText.trimmingCharacters(in: .whitespaces)
        engine.enter(.normal)
        commandText = ""
        guard !line.isEmpty else { return }
        let invocation = CommandAliases.resolve(line)
        guard Commands.spec(invocation.name) != nil else {
            flash = "unknown command: \(invocation.name)"
            return
        }
        perform(invocation)
    }

    private func completeCommandLine() {
        let query = commandText.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = Commands.complete(commandText)
        let prefixed = matches.filter { $0.name.lowercased().hasPrefix(query) }
        let chosen = prefixed.count == 1 ? prefixed[0] : (matches.count == 1 ? matches[0] : nil)
        if let chosen { commandText = chosen.name + (chosen.arguments == nil ? "" : " ") }
    }

    var commandCompletions: [CommandSpec] {
        guard mode == .command, !commandText.contains(" ") else { return [] }
        return Array(Commands.complete(commandText).prefix(8))
    }

    // MARK: Rows

    private func moveRow(by delta: Int) {
        if shownPull != nil, overlay == .pr || reader != nil { return }
        switch view {
        case .inbox, .issues, .prs: setRow((itemCursor[view] ?? 0) + delta)
        case .tasks: setCursor(cursor + delta)
        }
    }

    /// `⌘⇧]` / `⌘⇧[`: the next or previous task, as `j` / `k` in the sidebar, from any view and from INSERT. Typing
    /// goes on in the task's focused tab when it is a terminal; anything else is NORMAL, as a tab switch is.
    private func stepTask(by delta: Int) {
        let typing = mode == .insert
        view = .tasks
        setCursor(cursor + delta)
        guard typing else { return }
        if currentPane?.role.isTerminal == true {
            enterInsert()
        } else {
            let before = engine.mode
            engine.enter(.normal)
            modeChanged(from: before)
        }
    }

    /// The current list's group of each row, and the cursor: sidebar groups, repos.
    private var rowGroups: (keys: [String], cursor: Int) {
        switch view {
        case .tasks: (list.ordered.map { list.group(of: $0.id)?.rawValue ?? "" }, cursor)
        case .inbox: (inboxRows.map(\.repo.slug), cursor(in: .inbox))
        case .issues: (issueRows.map(\.repo.slug), cursor(in: .issues))
        case .prs: (pullRows.map(\.ref.repo.slug), cursor(in: .prs))
        }
    }

    private func moveGroup(forward: Bool) {
        let (keys, from) = rowGroups
        let target = forward ? RowGroups.next(keys, from: from) : RowGroups.previous(keys, from: from)
        if let target { setRow(target) }
    }

    private func setRow(_ index: Int) {
        if [.inbox, .issues, .prs].contains(view) {
            let count = itemIDs(view).count
            guard count > 0 else { return }
            itemCursor[view] = min(max(index, 0), count - 1)
        } else {
            setCursor(index)
        }
    }

    private func setCursor(_ index: Int) {
        let count = list.ordered.count
        guard count > 0 else { return }
        let clamped = min(max(index, 0), count - 1)
        if clamped != cursor { previousTaskID = currentTask?.id }
        cursor = clamped
        pullPageFollowsTask()
    }

    /// Going to a task (`'1`, `ga`, `''`, `:task`, a PR's task, the menu bar) opens its section when it is collapsed.
    private func select(taskID: String) {
        if list.isHidden(taskID), let group = list.group(of: taskID) {
            commit(.collapsedChanged(collapsed.subtracting([group])))
        }
        if let index = list.index(of: taskID) { setCursor(index) }
    }

    // MARK: Sidebar sections

    /// `za`: the cursor's section; `:section done`: that one. Collapsing the cursor's section moves it to the next row.
    private func toggleSection(named name: String) {
        let group: TaskGroup
        if name.isEmpty {
            guard let task = currentTask, let current = list.group(of: task.id) else { return flash = "no task here" }
            group = current
        } else {
            guard let named = TaskGroup.named(name) else {
                return flash = "no section \(name): pinned, todo, in progress, blocked, review, done, dropped"
            }
            group = named
        }
        view = .tasks
        toggleSection(group)
        if !list.sections.contains(where: { $0.group == group }) { flash = "no tasks in \(group.rawValue)" }
    }

    private func toggleSection(_ group: TaskGroup) {
        commit(.collapsedChanged(collapsed.symmetricDifference([group])))
    }

    /// A click on a section's header collapses or expands it.
    func clickSection(_ group: TaskGroup) {
        guard clicksReachLists else { return }
        clickedOutsideTerminal()
        toggleSection(group)
    }

    private func goBack() {
        guard let previous = previousTaskID else { return }
        select(taskID: previous)
    }

    private func jumpToPin(_ number: Int) {
        let pins = list.pins
        guard pins.indices.contains(number - 1) else {
            flash = "no pinned task \(number)"
            return
        }
        view = .tasks
        select(taskID: pins[number - 1].id)
    }

    /// Pins or unpins in the note, through pk; the cursor stays on the task as it moves group.
    private func togglePin() {
        guard let task = currentTask else { return }
        guard !task.isScratch else { return flash = "promote \(task.title) to a task first (:promote)" }
        if !task.pinned, list.pins.count >= TaskGroup.maxPins {
            flash = "already \(TaskGroup.maxPins) pins; unpin one first"
            return
        }
        Task {
            do {
                if let pinned = try await upsert(pk.pin(task.id, !task.pinned)) { select(taskID: pinned.id) }
            } catch {
                flash = "could not \(task.pinned ? "unpin" : "pin") \(task.title): \(error)"
            }
        }
    }

    // MARK: Task status

    /// `:status done`, `dd`: the status goes into the note through pk. Done and Dropped end the task: they ask first,
    /// then close its terminals (a review's worktree goes too, when nothing would be lost).
    private func setStatus(_ text: String) {
        guard let task = currentTask else { return flash = "no task here" }
        guard let status = TaskStatus.named(text) else {
            return flash = "no status \(text.isEmpty ? "given" : text): done, blocked, in progress, review, todo, dropped"
        }
        if task.isScratch {
            if status.endsTask { return closeScratch(task) }
            return flash = "promote \(task.title) to a task first (:promote)"
        }
        guard status != task.status else { return flash = "\(task.title) is already \(status)" }
        guard status.endsTask else { return applyStatus(status, to: task) }
        let agents = layouts[task.id]?.panes.count { $0.role == .agent } ?? 0
        let terminals = layouts[task.id]?.panes.count ?? 0
        ask(Confirmation(
            title: "Mark \(task.title) \(status)?",
            lines: ["It moves under \(status) in the sidebar"]
                + (terminals == 0 ? [] : [
                    agents > 0 ? "Its terminals close and \(agents == 1 ? "its agent stops" : "its \(agents) agents stop")"
                        : "Its terminals close",
                ])
                + (task.isReview && task.worktreeName != nil
                    ? ["Its review worktree is removed, unless it has uncommitted or unpushed work"] : []),
            accept: status.rawValue, destructive: agents > 0
        ) { [weak self] in self?.applyStatus(status, to: task) })
    }

    private func applyStatus(_ status: TaskStatus, to task: WorkTask) {
        Task {
            let result: PkStatusResult
            do {
                result = try await pk.setStatus(task.id, status)
            } catch {
                return flash = "could not set \(task.title) to \(status): \(error)"
            }
            // Terminals first: a task with no tabs left goes into its collapsed section without opening it, and the
            // cursor moves on to the next row.
            if status.endsTask { closeTerminals(of: task.id, onScreen: currentTask?.id == task.id) }
            _ = upsert(result.task, record: "status \(status)")
            if !result.blockers.isEmpty {
                flash = "\(task.title) is \(status); its worktree stays: \(result.blockers.joined(separator: ", "))"
            } else if let removed = result.removedWorktree {
                flash = "\(task.title) is \(status); removed \(Paths.abbreviate(removed))"
            } else {
                flash = "\(task.title) is \(status)"
            }
        }
    }

    /// A task that ended: every terminal in it closes and its tabs go. The task itself stays (it is a note).
    private func closeTerminals(of id: String, onScreen: Bool) {
        guard let layout = layouts[id], !layout.isEmpty else { return }
        if onScreen { clickedOutsideTerminal() }
        commit(.layoutChanged(task: id, TaskLayout()))
        for pane in layout.panes {
            PaneSurfaces.close(paneID: pane.id)
        }
    }

    // MARK: Worktrees and reviews

    /// `W`: the task gets a worktree. Its agent first writes what it knows into the note (the handover); the worktree
    /// follows when that agent is idle again, after three minutes, or on `W` again. Then a bootstrap tab, the pinned
    /// commands and a new agent in the worktree that reads the note.
    private func addWorktree() {
        guard let task = currentTask else { return flash = "no task here" }
        if worktreeWaits[task.id] != nil { return createWorktree(for: task.id) }
        if task.isScratch {
            guard task.worktree == nil else {
                return flash = "\(task.title) works in \(Paths.abbreviate(task.directory))"
            }
            return promoteScratch(title: "", addWorktree: true)
        }
        guard task.worktree == nil else {
            return flash = task.worktreeName.map { "\(task.title) already has the worktree \($0)" }
                ?? "\(task.title) works in the main checkout"
        }
        guard let note = task.notePath
        else { return flash = "\(task.title) has no note yet; \(keyText(for: "tasks.refresh")) reads it" }
        guard !isFixture, let pane = focusedAgentPane(of: task.id), TerminalSurfaces.shared.hasTerminal(pane) else {
            return createWorktree(for: task.id)
        }
        TerminalSurfaces.shared.typeLine(NewTask.notePrompt(note: note), paneID: pane)
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled, self?.worktreeWaits[task.id] != nil else { return }
            self?.flash = "the agent did not finish in 3 minutes; adding the worktree anyway"
            self?.createWorktree(for: task.id)
        }
        worktreeWaits[task.id] = WorktreeWait(pane: pane, timer: timer)
        var updated = task
        updated.record("asked the agent to update the note")
        commit(.taskUpserted(updated))
        flash = "the agent is writing the note; the worktree follows when it is done (\(keyText(for: "task.worktree")) again: now)"
    }

    /// The agent keys go to: the focused pane's tab when it is an agent, else the task's first agent.
    private func focusedAgentPane(of id: String) -> String? {
        guard let layout = layouts[id] else { return nil }
        if let pane = layout.focusedPane, pane.role == .agent { return pane.id }
        return layout.panes.first { $0.role == .agent }?.id
    }

    /// pk makes the worktree; then the agent that wrote the note moves there with Claude's `/cd`, keeping its
    /// conversation. Without a running agent, a new one starts there and reads the note.
    private func createWorktree(for id: String) {
        let waited = worktreeWaits.removeValue(forKey: id)
        waited?.timer.cancel()
        guard let task = task(id) else { return }
        flash = "creating the worktree for \(task.title)…"
        Task {
            do {
                let fresh = try await pk.addWorktree(id)
                guard let worktree = fresh.worktree else { return flash = "pk recorded no worktree on \(task.title)" }
                let record = "worktree \((worktree as NSString).lastPathComponent)"
                if let agent = waited?.pane ?? focusedAgentPane(of: id),
                   layouts[id]?.panes.contains(where: { $0.id == agent }) == true,
                   isFixture || TerminalSurfaces.shared.hasTerminal(agent)
                {
                    moveAgent(agent, of: fresh, to: worktree, record: record)
                } else {
                    addWorkTabs(
                        to: fresh, worktree: worktree,
                        draft: NewTask.handoverPrompt(note: fresh.notePath ?? task.notePath ?? ""), record: record
                    )
                }
            } catch {
                flash = "could not add a worktree to \(task.title): \(error)"
            }
        }
    }

    /// Types `/cd <worktree>` into the agent, records its tab as working there, and adds the setup tabs. The agent's
    /// tab is shown, and typed into when the task is still the one on screen.
    private func moveAgent(_ pane: String, of fresh: PkTask, to worktree: String, record: String) {
        guard let task = upsert(fresh, record: record) else { return }
        let added = NewTask.setupTabs(
            worktree: worktree, bootstrap: pk.commandLine(["kbn", "bootstrap"]), settings: settings
        )
        guard let layout = NewTask.movingAgent(
            pane, to: worktree, in: layouts[task.id] ?? TaskLayout(), adding: added
        ) else { return }
        if !isFixture { TerminalSurfaces.shared.typeLine(NewTask.moveCommand(to: worktree), paneID: pane) }
        autostart(added.map(\.pane))
        commit(.layoutChanged(task: task.id, layout))
        flash = "\(task.title): the agent moved to \((worktree as NSString).lastPathComponent); bootstrapping"
        guard view == .tasks, currentTask?.id == task.id else { return }
        focusPane(pane)
        enterInsert()
    }

    /// `:review 299044`: pk makes the review task and imports the PR into a worktree (a PR reviewed before starts its
    /// next round in the same task and worktree); then the same tabs as a new worktree, Kibana started after the
    /// bootstrap, and an agent offered `/cr` on the PR.
    private func startReview(_ argument: String?) {
        guard let number = argument.flatMap(NewTask.reviewNumber) else {
            return flash = ":review <number or elastic/kibana PR URL>"
        }
        flash = "importing PR \(number) for review…"
        Task {
            do {
                let fresh = try await pk.newReview(number)
                guard let worktree = fresh.worktree, let task = upsert(fresh) else { return }
                view = .tasks
                select(taskID: task.id)
                let pr = task.pr ?? PullRef(repo: Kibana.repo, number: number).url
                addWorkTabs(
                    to: fresh, worktree: worktree,
                    draft: NewTask.reviewDraft(pr: pr, note: task.notePath ?? "?"),
                    record: "review of PR \(number) in \((worktree as NSString).lastPathComponent)",
                    bootstrap: NewTask.reviewSetup(
                        bootstrap: pk.commandLine(["kbn", "bootstrap"]), kibana: pk.commandLine(["kbn"])
                    )
                )
            } catch {
                flash = "could not start the review of PR \(number): \(error)"
            }
        }
    }

    /// After the task's tabs: `pk kbn bootstrap`, the pinned commands and a new agent, all in `worktree`, every one
    /// starting at once. `draft` waits in the agent's input, not sent. The agent's tab is shown, and typed into when
    /// the task is still the one on screen.
    private func addWorkTabs(
        to fresh: PkTask, worktree: String, draft: String, record: String, bootstrap: String? = nil
    ) {
        guard let task = upsert(fresh, record: record) else { return }
        let built = NewTask.worktreeTabs(
            worktree: worktree, bootstrap: bootstrap ?? pk.commandLine(["kbn", "bootstrap"]), settings: settings,
            integration: integration
        )
        if let agent = built.agent, !draft.isEmpty { pendingDrafts[agent.pane] = draft }
        let layout = NewTask.adding(built.tabs, to: layouts[task.id] ?? TaskLayout(), focus: built.agent?.pane)
        autostart(built.tabs.map(\.pane))
        var changes: [DomainChange] = [.layoutChanged(task: task.id, layout)]
        if let agent = built.agent { changes.append(.agentChanged(pane: agent.pane, agent.tab)) }
        commit(changes)
        flash = "\(task.title): worktree \((worktree as NSString).lastPathComponent), bootstrapping"
        guard view == .tasks, currentTask?.id == task.id else { return }
        if let agent = built.agent { focusPane(agent.pane) }
        enterInsert()
    }

    /// Panes whose command should run when their terminal opens. Fixtures never start anything.
    private func autostart(_ panes: [PaneSpec]) {
        guard !isFixture else { return }
        for pane in panes where pane.command != nil {
            TerminalSurfaces.shared.autostartPanes.insert(pane.id)
        }
    }

    /// `K`: `pk kbn` in a new tab of the task's work pane, where it works. pk picks the port; the Kibana icon follows
    /// the probe.
    private func runKibana() {
        guard let task = currentTask else { return flash = "no task here" }
        if task.running, let port = task.port { return flash = "Kibana already runs on :\(port) for \(task.title)" }
        let pane = PaneSpec(role: .shell, title: "kibana", directory: task.directory, command: pk.commandLine(["kbn"]))
        autostart([pane])
        var layout = layouts[task.id] ?? TaskLayout()
        layout.add(PaneTab(title: "kibana", pane: pane), show: true)
        commit(.layoutChanged(task: task.id, layout))
        enterInsert()
    }

    // MARK: Confirmation

    /// A destructive action waiting for y (or ↩) / n (or ⎋, q).
    struct Confirmation {
        var title: String
        /// What will happen, one line each.
        var lines: [String]
        /// What will be left alone, and why.
        var kept: [String] = []
        var accept: String
        var cancel = "Cancel"
        /// Red accept button for removals; neutral for the rest.
        var destructive = true
        var action: @MainActor () -> Void
        /// A third answer, between cancel and accept: its label, its key, and what it does.
        /// Other answers besides accept and cancel, each with its own key; `destructive` ones are drawn red.
        var alternatives: [Alternative] = []

        struct Alternative {
            var label: String
            var key: String
            var destructive = false
            var action: @MainActor () -> Void
        }

        /// What cancelling does besides closing the dialog.
        var onCancel: (@MainActor () -> Void)?
    }

    private(set) var confirmation: Confirmation?

    private func ask(_ confirmation: Confirmation) {
        if mode == .insert {
            engine.enter(.normal)
            modeChanged(from: .insert)
        }
        self.confirmation = confirmation
    }

    private func answerConfirmation(_ stroke: KeyStroke) {
        switch stroke {
        case KeyStroke("y"), KeyStroke("CR"):
            let action = confirmation?.action
            confirmation = nil
            action?()
        case KeyStroke("n"), KeyStroke("q"), .escape:
            let cancel = confirmation?.onCancel
            confirmation = nil
            flash = "cancelled"
            cancel?()
        default:
            if let alternative = confirmation?.alternatives.first(where: { stroke == KeyStroke($0.key) }) {
                confirmation = nil
                alternative.action()
            }
        }
    }

    func acceptConfirmation() { answerConfirmation(KeyStroke("y")) }
    func chooseAlternative(_ key: String) {
        answerConfirmation(KeyStroke(key))
    }

    func cancelConfirmation() { answerConfirmation(.escape) }

    /// `agents.stop`: with zmx, agents outlive heed; this ends every one of them (and every shell in a pane).
    private func confirmStopAgents() {
        guard TerminalSurfaces.shared.persist == .zmx else {
            return flash = "agents stop when heed quits ([sessions] persist = \"none\")"
        }
        let running = agents.values.count { [.working, .blocked, .asking].contains($0.state.state) }
        ask(Confirmation(
            title: "Stop every agent?",
            lines: [
                running > 0 ? "\(running) agent\(running == 1 ? " is" : "s are") working and will stop" :
                    "Agents and shells in every pane stop",
                "Tasks stay; their panes reopen as shells, and resume works as after a restart",
            ],
            accept: "Stop all"
        ) { [weak self] in
            Task { @MainActor in
                let count = await TerminalSurfaces.shared.stopAll()
                self?.flash = "stopped \(count) terminal\(count == 1 ? "" : "s")"
            }
        })
    }

    /// Set once a quit was confirmed, so the second terminate goes through.
    private(set) var quitConfirmed = false

    /// ⌘Q or Quit in the menu bar with agents running: Heed comes forward and asks. True when it asked (the quit
    /// waits for the answer), false when nothing runs and quitting can go ahead.
    func confirmQuitIfAgentsRun() -> Bool {
        // With zmx, quitting leaves the agents running: heed reattaches to them on its next launch.
        if TerminalSurfaces.shared.persist == .zmx { return false }
        let running = list.all.compactMap { task -> (WorkTask, AgentState)? in
            guard let state = list.rollup(of: task.id).agent?.state, [.working, .blocked, .asking].contains(state)
            else { return nil }
            return (task, state)
        }
        guard !running.isEmpty, confirmation == nil else { return confirmation != nil }
        activateHeed()
        ask(Confirmation(
            title: "Quit Heed?",
            lines: ["\(running.count) task\(running.count == 1 ? " has" : "s have") agents running that will stop"]
                + running.prefix(5).map { "\($0.0.title) · \($0.1.rawValue)" }
                + (running.count > 5 ? ["and \(running.count - 5) more"] : [])
                + ["Tasks stay and can resume on the next launch"],
            accept: "Quit"
        ) { [weak self] in
            self?.quitConfirmed = true
            NSApp.terminate(nil)
        })
        return true
    }

    private func jump(to target: HintTarget) {
        let thenInsert = hintThenInsert
        hintThenInsert = false
        hintText = ""
        switch target {
        case let .task(id):
            select(taskID: id)
            engine.enter(.normal)
        case let .pane(id):
            focusPane(id)
            engine.enter(thenInsert ? .insert : .normal)
            if thenInsert { terminalFocusRequest += 1 }
        case let .row(view, index):
            // f moves the cursor there; F also opens it.
            engine.enter(.normal)
            itemCursor[view] = index
            if thenInsert { openReader() }
        }
    }

    // MARK: Picking rows

    private func toggleRow() {
        guard [.inbox, .issues, .prs].contains(view) else { return }
        let ids = itemIDs(view)
        let index = itemCursor[view] ?? 0
        guard ids.indices.contains(index) else { return }
        if picked[view, default: []].contains(ids[index]) {
            picked[view]?.remove(ids[index])
        } else {
            picked[view, default: []].insert(ids[index])
        }
    }

    // MARK: GitHub lists

    var inboxRows: [InboxItem] {
        let filter = filter(for: .inbox)
        return github.inbox.filter {
            inboxFilter.matches($0)
                && FilterQuery.matches(
                    filter,
                    [$0.title, $0.kind.rawValue, $0.repo.slug, $0.reason, $0.number.map { "#\($0)" } ?? ""]
                )
        }
    }

    /// Issues involving you, narrowed by the chip.
    var shownIssues: [Issue] { github.issues.filter { issueFilter.matches($0) } }

    /// The Issues repo column: repos with shown issues, most first, then by name.
    var issueRepoCounts: [(repo: Repo, count: Int)] {
        let counts = Dictionary(grouping: shownIssues, by: \.repo).mapValues(\.count)
        return counts.map { ($0.key, $0.value) }.sorted {
            $0.count != $1.count ? $0.count > $1.count
                : $0.repo.name.localizedCaseInsensitiveCompare($1.repo.name) == .orderedAscending
        }
    }

    var issueRows: [Issue] {
        let filter = filter(for: .issues)
        return shownIssues.filter {
            (issueRepo == nil || $0.repo == issueRepo)
                && FilterQuery.matches(filter, [$0.title, $0.repo.slug, "#\($0.number)", $0.author ?? ""] + $0.labels)
        }
    }

    private func cycleIssueRepo(by delta: Int) {
        let options: [Repo?] = [nil] + issueRepoCounts.map(\.repo)
        let index = options.firstIndex(of: issueRepo) ?? 0
        issueRepo = options[((index + delta) % options.count + options.count) % options.count]
        itemCursor[.issues] = 0
    }

    /// `:issues.repo docs-builder`: by name or org/name; none shows every repo.
    private func pickIssueRepo(named name: String?) {
        view = .issues
        guard let name else { return pickIssueRepo(nil) }
        let key = name.lowercased()
        guard let repo = issueRepoCounts.map(\.repo).first(where: {
            $0.slug.lowercased() == key || $0.name.lowercased() == key
        }) else {
            flash = "no issues from a repo named \(name)"
            return
        }
        pickIssueRepo(repo)
    }

    /// `:task.open upload`: the first task matching every word, as the filter matches.
    private func openTask(matching words: String) {
        guard !words.isEmpty else {
            flash = ":task.open <words> goes to the first task matching them"
            return
        }
        let matches = { (task: WorkTask) in
            FilterQuery.matches(words, [task.title, task.worktreeName ?? "", task.branch ?? ""])
        }
        guard let task = list.ordered.first(where: matches) ?? list.all.first(where: matches) else {
            return flash = "no task matches \(words)"
        }
        view = .tasks
        guard task.status == .toDo else { return select(taskID: task.id) }
        flash = "starting \(task.title)…"
        startToDo(task, select: true)
    }

    /// Opening a To Do task (`:task`, or its first agent with `gc`) starts it: In Progress, through pk. Moving the
    /// cursor onto it does not. `select` goes to it once it is In Progress, so To Do stays as it was.
    private func startToDo(_ task: WorkTask, select: Bool = false) {
        Task {
            do {
                let result = try await pk.setStatus(task.id, .inProgress)
                _ = upsert(result.task, record: "status In Progress")
                if select { self.select(taskID: task.id) }
                flash = "\(task.title) is In Progress"
            } catch {
                flash = "could not start \(task.title): \(error)"
            }
        }
    }

    /// PRs that mention this one: shown in the reader, never linked to a task.
    func suggestedLinks(for ref: PullRef) -> [PullDetail.Reference] {
        pullDetails[ref.description]?.references ?? []
    }

    func pickIssueRepo(_ repo: Repo?) {
        issueRepo = repo
        itemCursor[.issues] = 0
    }

    var pullRows: [PullRequest] {
        let filter = filter(for: .prs)
        return github.pulls.filter {
            FilterQuery.matches(filter, [$0.title, $0.ref.repo.slug, "#\($0.ref.number)", $0.headBranch])
        }
    }

    func itemIDs(_ view: AppView) -> [String] {
        switch view {
        case .inbox: inboxRows.map(\.id)
        case .issues: issueRows.map(\.id)
        case .prs: pullRows.map(\.id)
        default: []
        }
    }

    func cursor(in view: AppView) -> Int { itemCursor[view] ?? 0 }

    /// Picked ids in a list: toggled ones plus the VISUAL range.
    func pickedIDs(_ view: AppView) -> Set<String> {
        var result = picked[view] ?? []
        if mode == .visual, self.view == view, let anchor = visualAnchor {
            let ids = itemIDs(view)
            let current = cursor(in: view)
            for index in min(anchor, current) ... max(anchor, current) where ids.indices.contains(index) {
                result.insert(ids[index])
            }
        }
        return result
    }

    /// What `s`, `a`, `m` act on: the picked items, else the one under the cursor.
    private func actionIDs(_ view: AppView) -> [String] {
        let ids = itemIDs(view)
        let chosen = pickedIDs(view)
        if !chosen.isEmpty { return ids.filter(chosen.contains) }
        let index = cursor(in: view)
        return ids.indices.contains(index) ? [ids[index]] : []
    }

    private func clearPicks() {
        picked[view] = []
        if mode == .visual {
            engine.enter(.normal)
            modeChanged(from: .visual)
        }
    }

    private var itemsPrompt: String {
        let ids = actionIDs(view)
        switch view {
        case .issues: return WorkPrompt.from(issues: github.issues.filter { ids.contains($0.id) })
        case .inbox:
            let items = inboxRows.filter { ids.contains($0.id) }
            // Issues in the inbox get their full text when Issues has it.
            let issues = items.compactMap { item in
                github.issues.first { $0.repo == item.repo && $0.number == item.number }
            }
            return issues.count == items.count ? WorkPrompt.from(issues: issues) : WorkPrompt.from(inbox: items)
        default: return ""
        }
    }

    var itemsPromptPreview: String { itemsPrompt }

    /// A title for a task started from the picked items: the item's own title when there is one.
    private var itemsTitle: String {
        let ids = actionIDs(view)
        let titles: [String] = switch view {
        case .issues: issueRows.filter { ids.contains($0.id) }.map(\.title)
        case .inbox: inboxRows.filter { ids.contains($0.id) }.map(\.title)
        default: []
        }
        return titles.count == 1 ? titles[0] : ""
    }

    private func startFromItems() {
        let prompt = itemsPrompt
        guard !prompt.isEmpty else { return }
        let title = itemsTitle
        clearPicks()
        issueReader = nil
        openNewTask(title: title, context: prompt)
    }

    private func markItemsRead() {
        guard view == .inbox else { return }
        let ids = actionIDs(.inbox)
        guard !ids.isEmpty else { return }
        commit(.inboxRead(ids))
        clearPicks()
        guard !isFixture else { return }
        Task {
            for id in ids {
                try? await GitHub.markRead(threadID: id)
            }
        }
    }

    private var urlUnderCursor: String? {
        if let issue = issueReader { return issue.url }
        if let ref = shownPull { return pullDetails[ref.description].map { _ in ref.url } ?? ref.url }
        let index = cursor(in: view)
        switch view {
        case .inbox: return inboxRows.indices.contains(index) ? inboxRows[index].url : nil
        case .issues: return issueRows.indices.contains(index) ? issueRows[index].url : nil
        case .prs: return pullRows.indices.contains(index) ? pullRows[index].url : nil
        case .tasks: return currentTask?.pull?.url
        }
    }

    /// `gB`: what is under the cursor. In Tasks (outside the overlay and reader) the task's links: one opens,
    /// several offer the picker, none opens Kibana.
    private func openInBrowser() {
        if view == .tasks, issueReader == nil, shownPull == nil, let task = currentTask {
            let links = links(of: task)
            switch links.count {
            case 0: return openRepo()
            case 1: return open(links[0], browser: true)
            default: linkPicker = LinkPicker(title: "Open in the browser", links: links)
            }
            return
        }
        guard let text = urlUnderCursor else {
            flash = "nothing to open"
            return
        }
        openLink(text, from: linkSource)
    }

    // MARK: Links

    /// The task a link opened from the screen came from: the current one in Tasks (its PR card, its overlay, its
    /// inspector); none in the other views, so their links go to Kibana main.
    var linkSource: String? { view == .tasks ? currentTask?.id : nil }

    /// A URL ⌘-clicked in a terminal: a page in that terminal's task, next to its tab; a file of the task's checkout
    /// in its Files tab, at the line.
    func openLink(_ url: String, fromPane paneID: String) {
        let taskID = currentDomain.task(ofPane: paneID)
        if !LinkTarget.opensAsPage(url), let task = taskID.flatMap({ self.task($0) }) {
            return openFileLink(url, in: task, nextTo: paneID)
        }
        openLink(url, from: taskID, nextTo: paneID)
    }

    /// A path from a terminal (`src/a.ts:12`, `./a.ts`, `~/x`, `file:`; relative ones from the task's checkout): an
    /// image anywhere opens in a Viewer tab, a file inside the checkout in the task's Files tab, anything else goes
    /// to macOS as before. Whether it is a file is asked of the disk, off the main actor.
    private func openFileLink(_ url: String, in task: WorkTask, nextTo paneID: String) {
        guard let location = FileLocation.parse(url, root: task.directory) else {
            return openLink(url, from: task.id, nextTo: paneID)
        }
        if FileViewer.kind(of: location.path) != nil {
            return openViewerLink(location.path, in: task, nextTo: paneID)
        }
        guard let path = location.relative(to: task.directory) else {
            return openLink(url, from: task.id, nextTo: paneID)
        }
        if isFixture {
            guard fileLists[task.directory]?.contains(file: path) ?? Fixtures.fileList.contains(file: path) else {
                return
            }
            return openFiles(in: task, file: path, line: location.line, column: location.column)
        }
        let absolute = location.path
        Task {
            let isFile = await Task.detached {
                var folder: ObjCBool = false
                return FileManager.default.fileExists(atPath: absolute, isDirectory: &folder) && !folder.boolValue
            }.value
            guard let task = self.task(task.id) else { return }
            if isFile {
                openFiles(in: task, file: path, line: location.line, column: location.column)
            } else {
                openLink(url, from: task.id, nextTo: paneID)
            }
        }
    }

    /// Every link opened in Heed. A web link becomes a page in the task it came from, else in Kibana main, and Heed
    /// shows it, because you asked for it. Other links (`mailto:`, a file) go to the app macOS picks for them.
    func openLink(_ url: String, from source: String?, nextTo paneID: String? = nil) {
        guard LinkTarget.opensAsPage(url) else {
            let target = url.hasPrefix("/") ? URL(fileURLWithPath: url) : URL(string: url)
            if let target { NSWorkspace.shared.open(target) }
            return
        }
        guard let taskID = LinkTarget.task(from: source, in: tasks), let task = task(taskID) else {
            if let target = URL(string: url) { NSWorkspace.shared.open(target) }
            flash = "no Kibana main task to open pages in; opened in your browser"
            return
        }
        var layout = layouts[taskID] ?? TaskLayout()
        layout.openPage(url, nextTo: paneID, directory: task.directory, show: true)
        commit(.layoutChanged(task: taskID, layout))
        showOpenedTab(in: taskID)
    }

    /// A tab you asked for just opened in `taskID`: close what is over the window, go to that task and leave INSERT,
    /// so its tab is on screen and Heed's keys act on it.
    private func showOpenedTab(in taskID: String) {
        linkPicker = nil
        overlay = nil
        reader = nil
        issueReader = nil
        view = .tasks
        select(taskID: taskID)
        if mode == .insert {
            let before = engine.mode
            engine.enter(.normal)
            modeChanged(from: before)
        }
    }

    /// A task's issues: its own, then those its PR closes.
    func issues(of task: WorkTask) -> [IssueRef] {
        let closedByPull = task.pull.map { ref in
            (pullDetails[ref.description]?.closes ?? []).map { IssueRef(repo: $0.repo, number: $0.number) }
        } ?? []
        var seen: Set<IssueRef> = []
        return ([task.issueRef].compactMap(\.self) + closedByPull).filter { seen.insert($0).inserted }
    }

    /// Everything a task links to on GitHub, in the inspector's order: its PR, then its issues.
    func links(of task: WorkTask) -> [TaskLink] {
        (task.pull.map { [TaskLink.pull($0)] } ?? []) + issues(of: task).map(TaskLink.issue)
    }

    /// An issue as the reader shows it: from the issue sync when it has it, else from what was fetched for the link.
    func issue(for ref: IssueRef) -> Issue? {
        if let known = github.issues.first(where: { $0.repo == ref.repo && $0.number == ref.number }) { return known }
        guard let info = issueInfo[ref] else { return nil }
        return Issue(
            repo: ref.repo, number: ref.number, title: info.title, url: ref.url, body: info.body, labels: info.labels,
            author: info.author, updatedAt: info.updatedAt
        )
    }

    /// A link clicked or picked: a PR opens the overlay on it, an issue the reader; `browser` (⌘-click, `gB`) opens its
    /// GitHub page in Heed instead.
    func open(_ link: TaskLink, browser: Bool = false) {
        linkPicker = nil
        if browser {
            openLink(link.url, from: linkSource)
            return
        }
        switch link {
        case let .pull(ref):
            if let task = task(for: ref), view == .tasks { select(taskID: task.id) }
            overlayPull = ref
            overlay = .pr
            fetchDetail(ref)
        case let .issue(ref):
            if let issue = issue(for: ref) {
                issueReader = issue
            } else {
                flash = "fetching \(ref.repo.name)#\(ref.number)…"
                Task {
                    await refreshIssueInfo(force: [ref])
                    if let issue = issue(for: ref) { issueReader = issue } else { open(link, browser: true) }
                }
            }
        case .repo:
            open(link, browser: true)
        }
    }

    /// The repo under the cursor, for `gR`: Kibana for a task, an item's.
    private var reposUnderCursor: [Repo] {
        if let issue = issueReader { return [issue.repo] }
        if let ref = shownPull, overlay == .pr || reader != nil { return [ref.repo] }
        let index = cursor(in: view)
        switch view {
        case .tasks: return currentTask == nil ? [] : [Kibana.repo]
        case .inbox: return inboxRows.indices.contains(index) ? [inboxRows[index].repo] : []
        case .issues: return issueRows.indices.contains(index) ? [issueRows[index].repo] : []
        case .prs: return pullRows.indices.contains(index) ? [pullRows[index].ref.repo] : []
        }
    }

    /// `gR`: the repo under the cursor on GitHub.
    private func openRepo() {
        guard let repo = reposUnderCursor.first else { return flash = "no repo here" }
        open(.repo(repo), browser: true)
    }

    /// `:links.pick`: the picker over the task's links (and Kibana when it has none).
    private func pickLinks() {
        guard let task = currentTask else { return flash = "no task here" }
        let links = links(of: task)
        linkPicker = LinkPicker(title: "Open in the browser", links: links.isEmpty ? [.repo(Kibana.repo)] : links)
    }

    private func answerLinkPicker(_ stroke: KeyStroke) {
        guard var picker = linkPicker else { return }
        switch picker.handle(stroke) {
        case .handled: linkPicker = picker
        case .cancel: linkPicker = nil
        case let .open(links):
            linkPicker = nil
            for link in links {
                open(link, browser: true)
            }
        }
    }

    func cancelLinkPicker() { linkPicker = nil }

    // MARK: New tab

    /// The `⌘T` dialog, while it is open.
    private(set) var tabPicker: NewTabPicker?
    /// What `↩` in the `⌘T` dialog opens: the kind picked last, kept across launches.
    private var lastTabKind = UserDefaults.standard.string(forKey: "newTabKind").flatMap(NewTabPicker.Kind.init)
        ?? .page

    /// `tab.open` (⌘T): asks what the new tab shows.
    private func openTabPicker() {
        guard currentTask != nil else { return flash = "no task to open a tab in" }
        view = .tasks
        tabPicker = NewTabPicker(last: lastTabKind)
    }

    private func answerTabPicker(_ stroke: KeyStroke) {
        guard let picker = tabPicker else { return }
        switch picker.handle(stroke) {
        case .handled: break
        case .cancel: tabPicker = nil
        case let .open(kind): openTab(kind)
        }
    }

    /// A tab of `kind` in the focused pane, even the agent's: a shell taking your keys, or a page with its address
    /// field ready.
    func openTab(_ kind: NewTabPicker.Kind) {
        tabPicker = nil
        lastTabKind = kind
        if !isFixture { UserDefaults.standard.set(kind.rawValue, forKey: "newTabKind") }
        switch kind {
        case .terminal: newTab()
        case .page: newPageTab("")
        case .note: perform(CommandInvocation(name: "note.pick"))
        case .files: perform(CommandInvocation(name: "tab.files"))
        }
    }

    func cancelTabPicker() { tabPicker = nil }

    /// Fetches titles and states for the issues tasks link to: those not seen in ten minutes, and `force`.
    func refreshIssueInfo(force: [IssueRef] = []) async {
        guard !isFixture else { return }
        let now = Date()
        let wanted = Set(tasks.flatMap(issues(of:))).filter { ref in
            now.timeIntervalSince(issueInfoFetchedAt[ref] ?? .distantPast) > 600
        }.union(force)
        guard !wanted.isEmpty, let fetched = try? await GitHub.issueInfo(Array(wanted)) else { return }
        for ref in wanted {
            issueInfoFetchedAt[ref] = now
        }
        issueInfo.merge(fetched) { _, new in new }
    }

    private func jumpToPullTask() {
        let ref: PullRef
        if let open = shownPull, overlay == .pr || reader != nil {
            ref = open
        } else {
            let index = cursor(in: .prs)
            let rows = pullRows
            guard view == .prs, rows.indices.contains(index) else { return }
            ref = rows[index].ref
        }
        reader = nil
        overlay = nil
        if let task = task(for: ref) {
            view = .tasks
            select(taskID: task.id)
        } else {
            flash = "no task has \(ref)"
        }
    }

    // MARK: PR overlay and reader

    /// The PR the overlay or reader is about.
    var shownPull: PullRef? { reader ?? (overlay == .pr ? overlayPull : nil) }

    /// The PR under the cursor where `o` was pressed: a PRs row, a PR in the inbox, or the task's PR.
    private var pullUnderCursor: PullRef? {
        let index = cursor(in: view)
        switch view {
        case .prs: return pullRows.indices.contains(index) ? pullRows[index].ref : nil
        case .inbox:
            guard inboxRows.indices.contains(index), inboxRows[index].kind == .pr,
                  let number = inboxRows[index].number else { return nil }
            return PullRef(repo: inboxRows[index].repo, number: number)
        case .tasks: return currentTask?.pull
        case .issues: return nil
        }
    }

    private func openReader() {
        if let ref = pullUnderCursor {
            reader = ref
            fetchDetail(ref)
        } else if let issue = issueUnderCursor {
            issueReader = issue
        } else {
            openInBrowser()
        }
    }

    /// `go`: the PR or issue under the cursor, or in Tasks the task's PR page in the panel; again closes it.
    private func toggleItemOverlay() {
        if issueReader != nil || reader != nil {
            closeReaderOrOverlay()
        } else if view == .tasks {
            if overlay == .pr { overlay = nil } else { togglePullPage() }
        } else {
            openReader()
        }
    }

    // MARK: PR panel

    /// `go` in Tasks, `:pr.page`, the task menu's Pull request: the task's PR page in the panel; again closes it.
    private func togglePullPage() {
        if overlay == .pullPage { return closePullPage() }
        guard let pull = currentTask?.pull else { return flash = "this task has no PR yet" }
        showPullPage(pull)
    }

    /// A click on a row's PR pill: its task, with the panel on the PR; the same pill again closes it.
    private func clickPullTag(_ ref: PullRef, of taskID: String) {
        view = .tasks
        select(taskID: taskID)
        if overlay == .pullPage, pullPage == ref { closePullPage() } else { showPullPage(ref) }
    }

    /// The panel opens in NORMAL: keys go to the page once you click into it (or `i`).
    private func showPullPage(_ ref: PullRef) {
        for dropped in pullPages.show(ref) {
            BrowserSurfaces.shared.close(paneID: PullPages.paneID(dropped))
        }
        clickedOutsideTerminal()
        overlay = .pullPage
        pullPage = ref
        markPullSeen(ref)
    }

    /// ⎋, `go`, a click beside the panel. Its page stays loaded for next time.
    func closePullPage() {
        guard overlay == .pullPage else { return }
        clickedOutsideTerminal()
        endAddressEdit()
        overlay = nil
    }

    /// The panel shows the task on screen: another task's PR when the cursor moves there, closed when it has none.
    private func pullPageFollowsTask() {
        guard overlay == .pullPage else { return }
        guard let pull = currentTask?.pull else { return closePullPage() }
        if pull != pullPage { showPullPage(pull) }
    }

    /// The issue under the cursor: an Issues row, or an issue in the inbox (with what the inbox knows of it when it
    /// is not one assigned to you).
    private var issueUnderCursor: Issue? {
        let index = cursor(in: view)
        switch view {
        case .issues:
            let rows = issueRows
            return rows.indices.contains(index) ? rows[index] : nil
        case .inbox:
            let rows = inboxRows
            guard rows.indices.contains(index), rows[index].kind == .issue, let number = rows[index].number
            else { return nil }
            let item = rows[index]
            return github.issues.first { $0.repo == item.repo && $0.number == number }
                ?? Issue(
                    repo: item.repo, number: number, title: item.title,
                    url: item.url ?? "https://github.com/\(item.repo.slug)/issues/\(number)", body: "", labels: [],
                    author: nil, updatedAt: item.updatedAt
                )
        default: return nil
        }
    }

    private func togglePullOverlay() {
        if overlay == .pr {
            overlay = nil
            return
        }
        guard let pull = currentTask?.pull else {
            flash = "this task has no PR yet"
            return
        }
        overlayPull = pull
        overlay = .pr
        markPullSeen(pull)
        fetchDetail(pull)
    }

    private func closeReaderOrOverlay() {
        if issueReader != nil {
            issueReader = nil
        } else if reader != nil {
            reader = nil
        } else if overlay != nil {
            overlay = nil
        } else {
            goBack()
        }
    }

    /// `S`: a new task on the PR, its first prompt naming the open review threads and failing checks.
    private func startFromPull() {
        guard let ref = shownPull else { return }
        let detail = pullDetails[ref.description]
        var prompt = "Continue PR \(ref.repo.name)#\(ref.number): \(detail?.title ?? "")"
        let open = (detail?.threads.filter { !$0.isResolved } ?? [])
            .map { "\($0.location) (@\($0.author)): \($0.body)" }
            + (detail?.failingChecks ?? []).map { "check \($0.name) failed: \($0.summary)" }
        if !open.isEmpty {
            prompt += "\n" + open.map { line in
                let first = line.split(separator: "\n").first.map(String.init) ?? line
                return "- " + (first.count > 160 ? String(first.prefix(159)) + "…" : first)
            }.joined(separator: "\n")
        }
        reader = nil
        overlay = nil
        openNewTask(title: detail?.title ?? "PR \(ref.number)", context: prompt)
    }

    /// Fetches a PR's detail off the main actor. Reports checks that went from failing to passing.
    func fetchDetail(_ ref: PullRef) {
        guard !isFixture else { return }
        Task {
            guard let detail = try? await GitHub.pullDetail(ref) else { return }
            let failedBefore = pullDetails[ref.description]?.failingChecks.map(\.name) ?? []
            commit(.pullDetailFetched(detail))
            if !detail.baseBranch.isEmpty {
                refreshDiffTabsForPull(ref, baseBranch: detail.baseBranch, baseSHA: detail.baseSHA)
            }
            let fixed = failedBefore.filter { name in
                !detail.failingChecks.contains { $0.name == name } && !detail.checks.pendingNames.contains(name)
            }
            if !fixed.isEmpty { flash = "\(fixed.joined(separator: ", ")) passing now on #\(ref.number)" }
        }
    }

    /// Details for the tasks' PRs: the one on screen every time, the others only when the last sync
    /// says their checks or threads moved, or every fifth poll.
    private func refreshTrackedDetails() {
        let open = [overlay == .pr ? overlayPull : nil, reader].compactMap(\.self)
        let now = Date()
        let refs = Set(list.live.compactMap(\.pull)).filter { ref in
            open.contains(ref) || syncSchedule.needsDetail(
                pull: github.pull(ref), detail: pullDetails[ref.description], now: now
            )
        }
        for ref in Set(open).union(refs).prefix(10) {
            fetchDetail(ref)
        }
    }

    // MARK: PR status

    /// Where a PR stands, from GitHub only.
    func pullStatus(for ref: PullRef) -> PullStatus {
        PullStatus.of(pull: github.pull(ref), detail: pullDetails[ref.description])
    }

    /// The task's PR tag on its sidebar row.
    func pullTag(of task: WorkTask) -> PullTag? {
        task.pull.map { ref in
            PullTag.of(
                ref, pull: github.pull(ref), detail: pullDetails[ref.description], seenAt: pullSeenAt[ref.description]
            )
        }
    }

    /// Actionable "What's new" items scoped to live tasks and their tracked PRs.
    var activityItems: [ActivityItem] {
        ActivityFeed.items(
            tasks: tasks, layouts: layouts, agents: agents, pullDetails: pullDetails, pullSeenAt: pullSeenAt
        )
    }

    /// Records that the user viewed PR `ref` so its unread badge and feed items clear until something new arrives.
    func markPullSeen(_ ref: PullRef) {
        let now = max(Clock.now, pullDetails[ref.description]?.fetchedAt ?? .distantPast)
        commit(.pullsSeen([ref.description: now]))
    }

    /// Jumps to the task (and opens its PR panel for PR items), clearing the unread state for that item.
    func openActivity(_ item: ActivityItem) {
        view = .tasks
        select(taskID: item.taskID)
        if let ref = item.pullRef {
            markPullSeen(ref)
            showPullPage(ref)
        } else {
            acknowledgeDone(in: item.taskID)
        }
    }

    /// Marks every unread `.done` agent and every tracked PR's current activity as seen.
    func markAllActivityRead() {
        var edits: [DomainChange] = []
        for task in list.live {
            for pane in layouts[task.id]?.panes ?? [] where pane.role == .agent {
                if var agent = agents[pane.id], agent.acknowledgeDone() {
                    edits.append(.agentChanged(pane: pane.id, agent))
                }
            }
        }
        var seen: [String: Date] = [:]
        for task in list.live {
            guard let ref = task.pull else { continue }
            seen[ref.description] = max(Clock.now, pullDetails[ref.description]?.fetchedAt ?? .distantPast)
        }
        if !seen.isEmpty { edits.append(.pullsSeen(seen)) }
        commit(edits)
    }

    /// A click on a row's tag: Kibana, the PR and the issue open as a new page in that task, the note as its note tab.
    func clickTag(_ tag: TaskTag, of taskID: String) {
        guard clicksReachLists, let task = task(taskID) else { return }
        clickedOutsideTerminal()
        switch tag {
        case .kibana:
            guard let url = task.kibanaURL else { return flash = "pk has no Kibana address for this task yet" }
            openLink(url, from: taskID)
        case .pull:
            if let ref = task.pull { clickPullTag(ref, of: taskID) }
        case let .issue(ref):
            openLink(ref.url, from: taskID)
        case let .note(path, _):
            var layout = layouts[taskID] ?? TaskLayout()
            layout.showNote(path: path, title: task.title, directory: task.directory, show: true)
            commit(.layoutChanged(task: taskID, layout))
            view = .tasks
            select(taskID: taskID)
        case .cache:
            toggleKeepWarm(taskID, arguments: [])
        }
    }

    // MARK: Keep cache warm

    /// `cache.keepWarm` (`:keepwarm`, a click on the countdown, the task's menu): on or off for the task's own agent.
    func toggleKeepWarm(_ taskID: String?, arguments: [String]) {
        guard let taskID, let task = task(taskID) else { return flash = "no task here" }
        guard let pane = layouts[taskID]?.taskAgent, var agent = agents[pane] else {
            return flash = "\(task.title) has no agent to keep warm"
        }
        let on: Bool
        switch arguments.first?.lowercased() {
        case nil: on = agent.keepWarm == nil
        case "on": on = true
        case "off": on = false
        default: return flash = "keepwarm takes on or off"
        }
        guard on else {
            guard agent.keepWarm != nil else { return flash = "keep cache warm is off" }
            keepWarmTimers.removeValue(forKey: pane)?.cancel()
            agent.keepWarm = nil
            commit(.agentChanged(pane: pane, agent))
            return flash = "keep cache warm off"
        }
        guard agent.keepWarm == nil else { return flash = "already keeping the cache warm" }
        agent.keepWarm = KeepWarm(since: Clock.now)
        if case let .stop(reason) = KeepWarm.next(agent, now: Clock.now, until: settings.keepWarmUntil) {
            return flash = "can't keep the cache warm: \(reason.text)"
        }
        commit(.agentChanged(pane: pane, agent))
        flash = "keep cache warm on, until \(settings.keepWarmUntil.text)"
        planKeepWarm(pane)
    }

    /// Every agent with keep-warm on: at launch, on wake, and when the cut-off changes.
    func planAllKeepWarm() {
        for (pane, agent) in agents where agent.keepWarm != nil {
            planKeepWarm(pane)
        }
    }

    /// The next step for one agent's keep-warm: a ping now, a timer for when one is due (or the cut-off), nothing while
    /// it works, or off with the reason.
    private func planKeepWarm(_ pane: String) {
        keepWarmTimers.removeValue(forKey: pane)?.cancel()
        guard let agent = agents[pane], agent.keepWarm != nil, !pinging.contains(pane) else { return }
        switch KeepWarm.next(agent, now: Clock.now, until: settings.keepWarmUntil) {
        case .ping:
            ping(pane)
        case let .wait(until):
            let delay = max(until.timeIntervalSince(Clock.now), 1)
            keepWarmTimers[pane] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.planKeepWarm(pane)
            }
        case .waitForTurn:
            break
        case let .stop(reason):
            stopKeepWarm(pane, reason)
        }
    }

    private func stopKeepWarm(_ pane: String, _ reason: KeepWarm.StopReason) {
        keepWarmTimers.removeValue(forKey: pane)?.cancel()
        guard var agent = agents[pane], agent.keepWarm != nil else { return }
        agent.keepWarm = nil
        var changes: [DomainChange] = [.agentChanged(pane: pane, agent)]
        if let id = layouts.first(where: { $0.value.contains(pane: pane) })?.key, var task = task(id) {
            task.record("keep cache warm off: \(reason.text)")
            changes.append(.taskUpserted(task))
            flash = "keep cache warm off for \(task.title): \(reason.text)"
        }
        commit(changes)
    }

    /// The headless ping, off the main actor; a fixture's answers a hit after two seconds and runs nothing.
    private func ping(_ pane: String) {
        guard let agent = agents[pane], let session = agent.claudeSessionID,
              let directory = layouts.values.lazy.compactMap({ $0.pane(pane) }).first?.directory
        else { return }
        pinging.insert(pane)
        let started = Clock.now
        let command = settings.claude?.command ?? "claude"
        let fake = isFixture
        Task { [weak self] in
            let outcome: Result<ClaudePing.Result, ClaudePing.Failure>
            if fake {
                try? await Task.sleep(for: .seconds(2))
                outcome = .success(ClaudePing.Result(
                    read: 77394, written: 3238, cost: 0.04, seconds: 2, model: "claude-opus-5-5"
                ))
            } else {
                outcome = await Task.detached(priority: .utility) {
                    do {
                        let reply = try await ClaudePing.run(command: command, sessionID: session, directory: directory)
                        return .success(reply)
                    } catch let failure as ClaudePing.Failure {
                        return .failure(failure)
                    } catch {
                        return .failure(ClaudePing.Failure(description: "\(error)"))
                    }
                }.value
            }
            self?.pinged(pane, started: started, outcome)
        }
    }

    /// A hit starts the cache's hour again from the ping's start; a miss or a failure turns keep-warm off.
    private func pinged(_ pane: String, started: Date, _ outcome: Result<ClaudePing.Result, ClaudePing.Failure>) {
        pinging.remove(pane)
        guard var agent = agents[pane], agent.keepWarm != nil else { return }
        switch outcome {
        case let .success(reply) where KeepWarm.isHit(read: reply.read, written: reply.written):
            countPing(reply, pane: pane)
            agent.cacheWarmedAt = started
            agent.keepWarm?.lastPing = KeepWarm.Ping(
                at: started, read: reply.read, written: reply.written, cost: reply.cost
            )
            commit(.agentChanged(pane: pane, agent))
            planKeepWarm(pane)
        case let .success(reply):
            countPing(reply, pane: pane)
            stopKeepWarm(pane, .miss(read: reply.read, written: reply.written))
        case let .failure(failure):
            stopKeepWarm(pane, .failed(failure.description))
        }
    }

    // MARK: Usage

    /// A turn of the agent in `pane` ended: its session's transcript (and its subagents') is read again, off the main
    /// actor, and the task's note gets the new figures within a minute.
    private func countUsage(of pane: String, in taskID: String) {
        guard !isFixture, let session = agents[pane]?.claudeSessionID,
              let directory = layouts[taskID]?.pane(pane)?.directory
        else { return }
        let reader = transcripts
        Task {
            guard let tokens = await reader.session(session, directory: directory), let task = task(taskID) else {
                return
            }
            let counted = UsageSync.updating(usage[taskID], of: task, session: session, to: tokens)
            guard counted != usage[taskID] else { return }
            commit(.usageChanged(task: taskID, counted))
            if !task.isScratch { scheduleUsageWrite(taskID, after: .seconds(60)) }
        }
    }

    /// Reads a scratch conversation's best title from Claude's transcript (`custom-title` > `ai-title` > first user
    /// prompt), off the main actor, so the sidebar row names itself without asking for a title up front.
    private func refreshScratchTitle(of pane: String, in taskID: String, retry: Bool) {
        guard !isFixture, let session = agents[pane]?.claudeSessionID,
              let directory = layouts[taskID]?.pane(pane)?.directory
        else { return }
        let reader = transcripts
        Task {
            var found = await reader.title(of: session, directory: directory)
            if found == nil, retry {
                // `UserPromptSubmit` can fire slightly before Claude flushes the user message to the transcript.
                try? await Task.sleep(for: .milliseconds(300))
                found = await reader.title(of: session, directory: directory)
            }
            guard let title = found, var task = task(taskID), task.isScratch, task.title != title else { return }
            task.title = title
            commit(.taskUpserted(task))
        }
    }

    /// A keep-warm ping costs too, and never reaches the transcript: its reply's usage is added to the task.
    private func countPing(_ reply: ClaudePing.Result, pane: String) {
        guard let id = layouts.first(where: { $0.value.contains(pane: pane) })?.key, let task = task(id) else { return }
        var counted = usage[id] ?? .starting(from: task.noteUsage)
        counted.pings.add(reply.tokens, model: reply.model)
        commit(.usageChanged(task: id, counted))
        if !task.isScratch { scheduleUsageWrite(id, after: .seconds(60)) }
    }

    /// Notes that do not say what Heed counted (after pk read them, or the prices changed) get it written.
    private func writeUsageWhereStale() {
        for stale in UsageSync.toWrite(tasks, usage: usage, prices: config.prices) {
            scheduleUsageWrite(stale.task, after: .seconds(5))
        }
    }

    /// At most one write waiting per task, so a burst of turns writes once; it takes the figures as they are then.
    private func scheduleUsageWrite(_ taskID: String, after delay: Duration) {
        guard !isFixture, usageWrites[taskID] == nil else { return }
        usageWrites[taskID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.writeUsage(taskID)
        }
    }

    private func writeUsage(_ taskID: String) async {
        defer { usageWrites[taskID] = nil }
        guard let task = task(taskID),
              let stale = UsageSync.toWrite([task], usage: usage, prices: config.prices).first
        else { return }
        do {
            _ = try await upsert(pk.setUsage(taskID, stale.usage))
        } catch {
            flash = "could not write what \(task.title) cost: \(error)"
        }
    }

    /// The inspector's figures for a task: Heed's count, else what its note says.
    func cost(of task: WorkTask) -> (usage: NoteUsage, unpriced: [String], breakdown: [String])? {
        if let counted = usage[task.id], !counted.tokens.isEmpty {
            let note = counted.note(prices: config.prices)
            var breakdown = UsageText.breakdown(counted.tokens, prices: config.prices)
            if let base = counted.base {
                breakdown.append("before Heed counted: \(UsageText.line(base))")
            }
            return (note.usage, note.unpriced, breakdown)
        }
        return task.noteUsage.map { ($0, [], ["from the note; Heed has not counted a turn of it yet"]) }
    }

    // MARK: Diff tab

    /// The focused pane's tab when it is a Diff tab on screen: what the diff keys act on.
    var focusedDiffPane: String? {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, let pane = currentPane,
              pane.role == .diff
        else { return nil }
        return pane.id
    }

    /// `gd`: the current task's Diff tab, opened in its work pane or gone to. It reads the diff when it is drawn.
    private func showDiffTab() {
        guard let task = currentTask else { return flash = "no task here" }
        var layout = layouts[task.id] ?? TaskLayout()
        let pane = layout.showDiff(directory: task.directory)
        commit(.layoutChanged(task: task.id, layout))
        diffTabShown(pane.id)
    }

    /// A Diff tab came on screen: read the diff when it never was, or the last read is stale (a few seconds old, or
    /// its agent finished a turn since).
    func diffTabShown(_ paneID: String) {
        let review = diffReviews[paneID]
        guard let loadedAt = review?.loadedAt, Date().timeIntervalSince(loadedAt) < 2 else {
            return loadDiffTab(paneID)
        }
    }

    /// Reads the tab's scope again, off the main actor; the file you were on stays (and where you were in it).
    private func loadDiffTab(_ paneID: String) {
        guard let directory = checkout(ofPane: paneID) else { return }
        var review = diffReviews[paneID] ?? DiffReview()
        let scope = review.scope
        let owner = currentDomain.task(ofPane: paneID).flatMap { task($0) }
        let pull = owner?.pull
        let detail = pull.flatMap { pullDetails[$0.description] }
        if !isFixture, let pull, detail == nil || detail?.baseSHA == nil { fetchDetail(pull) }
        let override = review.baseOverride
        let pullBase = detail?.baseBranch
        let pullBaseSHA = detail?.baseSHA
        let pullNumber = pull?.number
        if isFixture {
            let base = DiffBase.resolve(
                override: override, pullBase: pullBase, pullNumber: pullNumber, pullBaseSHA: pullBaseSHA
            )
            review.apply(DiffSnapshot(
                scope: scope, files: Fixtures.diff, commits: Fixtures.diffCommits, mergeBase: Fixtures.diffMergeBase,
                base: base
            ), grouped: diffGrouped)
            var texts: [String: String] = [:]
            for file in review.files where !file.binary {
                let c = Fixtures.contents(of: file.path)
                if let text = c.new.text ?? c.old.text { texts[file.path] = text }
            }
            review.contexts = DiffContext.analyze(files: review.files, texts: texts)
            review.ensureVisibleSelection(
                reviewed: reviewedFiles(forPane: paneID), hideTests: diffHideTests, grouped: diffGrouped
            )
            review.loadedAt = Date()
            diffReviews[paneID] = review
            return loadDiffContents(paneID)
        }
        review.loading = true
        diffReviews[paneID] = review
        diffLoads[paneID]?.cancel()
        diffLoads[paneID] = Task {
            let upstream: String? = (override == nil && (pullBase?.isEmpty ?? true))
                ? await Git.upstreamBase(at: directory) : nil
            let base = DiffBase.resolve(
                override: override,
                pullBase: pullBase,
                pullNumber: pullNumber,
                pullBaseSHA: pullBaseSHA,
                upstreamBase: upstream
            )
            let snapshot = try? await Git.snapshot(at: directory, scope: scope, base: base, repo: Kibana.repo)
            guard !Task.isCancelled, var review = diffReviews[paneID] else { return }
            review.loading = false
            review.loadedAt = Date()
            if let snapshot, snapshot.scope == review.scope {
                review.apply(snapshot, grouped: diffGrouped)
                review.ensureVisibleSelection(
                    reviewed: reviewedFiles(forPane: paneID), hideTests: diffHideTests, grouped: diffGrouped
                )
            } else if snapshot == nil {
                flash = "couldn't read the diff in \((directory as NSString).lastPathComponent)"
            }
            diffReviews[paneID] = review
            loadDiffContents(paneID)
            if !review.files.isEmpty {
                loadDiffContexts(paneID, directory: directory, files: review.files)
            }
        }
    }

    /// Reads only the diff's changed non-binary files off the main actor to compute exported display names and in-diff
    /// `uses` / `usedBy` links. Never scans outside the diff's changed files.
    private func loadDiffContexts(_ paneID: String, directory: String, files: [FileDiff]) {
        diffContextLoads[paneID]?.cancel()
        let root = URL(fileURLWithPath: directory)
        diffContextLoads[paneID] = Task {
            let contexts: [String: DiffFileContext] = await Task.detached(priority: .utility) {
                var texts: [String: String] = [:]
                let maxBytes = 196_608
                for file in files.prefix(120) where !file.binary && file.status != .deleted {
                    if Task.isCancelled { return [:] }
                    let url = root.appendingPathComponent(file.path)
                    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                          let size = attrs[.size] as? Int, size <= maxBytes,
                          let data = try? Data(contentsOf: url),
                          let text = String(data: data, encoding: .utf8)
                    else { continue }
                    texts[file.path] = text
                }
                return DiffContext.analyze(files: files, texts: texts)
            }.value
            guard !Task.isCancelled, !contexts.isEmpty, var review = diffReviews[paneID] else { return }
            review.contexts = contexts
            diffReviews[paneID] = review
        }
    }

    /// Reloads any open Diff tab belonging to `ref` whose auto-detected base branch or PR base SHA changed.
    private func refreshDiffTabsForPull(_ ref: PullRef, baseBranch: String, baseSHA: String?) {
        for (paneID, review) in diffReviews
            where review.baseOverride == nil && (review.base.branch != baseBranch || review.base.baseSHA != baseSHA)
        {
            guard let taskID = currentDomain.task(ofPane: paneID), task(taskID)?.pull == ref else { continue }
            loadDiffTab(paneID)
        }
    }

    /// `b` / `:diff.base [branch|auto]`: opens the base-branch picker, resets to auto, or sets a branch directly.
    private func diffBaseCommand(_ arguments: [String]) {
        guard let paneID = focusedDiffPane else {
            return flash = "not on a Diff tab (\(keyText(for: "tab.diff")) opens it)"
        }
        let arg = arguments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !arg.isEmpty else { return openDiffBasePicker(paneID: paneID) }
        if arg.lowercased() == "auto" {
            setDiffBase(nil, paneID: paneID)
        } else {
            setDiffBase(arg, paneID: paneID)
        }
    }

    func openDiffBasePicker(paneID: String) {
        clickedDiff(paneID)
        guard let directory = checkout(ofPane: paneID) else { return }
        let review = diffReviews[paneID] ?? DiffReview()
        let owner = currentDomain.task(ofPane: paneID).flatMap { task($0) }
        let pullBase = owner?.pull.flatMap { pullDetails[$0.description]?.baseBranch }
        let autoBase = (pullBase?.isEmpty == false ? pullBase : nil) ?? "main"
        let preferred = [pullBase, review.base.branch, "main"].compactMap { $0 }.filter { !$0.isEmpty }
        if isFixture {
            let branches = DiffBase.parseBranches(
                ["main", "agent-builder/document-upload", "release/9.1"].joined(separator: "\n"),
                preferred: preferred
            )
            diffBasePicker = DiffBasePicker(
                paneID: paneID, current: review.base, hasOverride: review.baseOverride != nil,
                autoBase: autoBase, branches: branches, loading: false
            )
            return
        }
        diffBasePicker = DiffBasePicker(
            paneID: paneID, current: review.base, hasOverride: review.baseOverride != nil,
            autoBase: autoBase, branches: DiffBase.parseBranches("", preferred: preferred), loading: true
        )
        Task {
            let branches = await Git.baseBranches(at: directory, preferred: preferred)
            guard diffBasePicker?.paneID == paneID else { return }
            diffBasePicker?.setBranches(branches)
        }
    }

    func setDiffBase(_ branch: String?, paneID: String) {
        diffBasePicker = nil
        var review = diffReviews[paneID] ?? DiffReview()
        review.baseOverride = branch
        // Picking a base branch on a working-tree-only scope switches to All so the diff reflects it right away.
        if branch != nil, review.scope != .all, review.scope != .committed {
            review.scope = .all
        }
        review.loadedAt = nil
        diffReviews[paneID] = review
        loadDiffTab(paneID)
    }

    func cancelDiffBasePicker() { diffBasePicker = nil }

    private func answerDiffBasePicker(_ stroke: KeyStroke) {
        guard var picker = diffBasePicker else { return }
        let outcome = picker.handle(stroke)
        diffBasePicker = picker
        switch outcome {
        case .handled: break
        case let .pick(branch): setDiffBase(branch, paneID: picker.paneID)
        case .cancel: diffBasePicker = nil
        }
    }

    /// The selected file's two sides, off the main actor.
    private func loadDiffContents(_ paneID: String) {
        guard let review = diffReviews[paneID], let file = review.selectedFile,
              let directory = checkout(ofPane: paneID)
        else { return }
        if isFixture {
            diffReviews[paneID]?.contents = Fixtures.contents(of: file.path)
            return
        }
        let scope = review.scope, mergeBase = review.mergeBase
        Task {
            let contents = await Git.contents(of: file, in: directory, scope: scope, mergeBase: mergeBase)
            guard let current = diffReviews[paneID], current.selected == file.path, current.scope == scope else {
                return
            }
            diffReviews[paneID]?.contents = contents
        }
    }

    /// The tab's scope (a segment clicked, `⇥`, `c`): the files are read again.
    func setDiffScope(_ scope: DiffScope, paneID: String) {
        clickedDiff(paneID)
        guard var review = diffReviews[paneID], review.scope != scope else { return }
        review.scope = scope
        review.loadedAt = nil
        diffReviews[paneID] = review
        loadDiffTab(paneID)
    }

    /// Side by side or unified, for every Diff tab.
    func setDiffSplit(_ split: Bool) {
        diffSplit = split
    }

    /// Grouped by `plugin · Layer` or folder tree, for every Diff tab.
    func setDiffGrouped(_ grouped: Bool) {
        diffGrouped = grouped
    }

    func toggleDiffFolder(_ path: String, paneID: String) {
        clickedDiff(paneID)
        guard diffReviews[paneID] != nil else { return }
        if diffReviews[paneID]?.collapsed.remove(path) == nil { diffReviews[paneID]?.collapsed.insert(path) }
    }

    func toggleDiffGroup(_ groupID: String, paneID: String) {
        clickedDiff(paneID)
        guard diffReviews[paneID] != nil else { return }
        if diffReviews[paneID]?.collapsedGroups.remove(groupID) == nil {
            diffReviews[paneID]?.collapsedGroups.insert(groupID)
        }
    }

    func scrollDiffToLine(_ line: Int, paneID: String) {
        clickedDiff(paneID)
        DiffSurfaces.shared.scrollToLine(line, paneID: paneID)
    }

    func selectDiffFile(_ path: String, paneID: String) {
        clickedDiff(paneID)
        guard diffReviews[paneID]?.selected != path else { return }
        diffReviews[paneID]?.select(path)
        diffFocus[paneID] = .first
        loadDiffContents(paneID)
    }

    /// The web view reported the line or hunk you are on.
    func diffCursorMoved(_ cursor: DiffCursor, paneID: String) {
        guard diffReviews[paneID]?.selected == cursor.path, diffReviews[paneID]?.cursor != cursor else { return }
        diffReviews[paneID]?.cursor = cursor
    }

    /// A click in the diff: its tab takes the keys, in NORMAL (the diff is read only).
    func clickedDiff(_ paneID: String) {
        clickedOutsideTerminal()
        if currentPane?.id != paneID { focusPane(paneID) }
    }

    /// The keys of a focused Diff tab (`[keys.diff]`).
    private func diffCommand(_ name: String) {
        guard let paneID = focusedDiffPane, let review = diffReviews[paneID] else {
            return flash = "not on a Diff tab (\(keyText(for: "tab.diff")) opens it)"
        }
        switch name {
        case "diff.file.next": moveDiffFile(1, paneID: paneID)
        case "diff.file.prev": moveDiffFile(-1, paneID: paneID)
        case "diff.page.down": DiffSurfaces.shared.scrollPage(0.5, paneID: paneID)
        case "diff.page.up": DiffSurfaces.shared.scrollPage(-0.5, paneID: paneID)
        case "diff.scope.next": setDiffScope(review.scope.cycled(by: 1), paneID: paneID)
        case "diff.scope.prev": setDiffScope(review.scope.cycled(by: -1), paneID: paneID)
        case "diff.commit":
            var next = review
            guard next.cycleCommit() else { return flash = "no commits on this branch yet" }
            setDiffScope(next.scope, paneID: paneID)
        case "diff.split": setDiffSplit(!diffSplit)
        case "diff.group.toggle": setDiffGrouped(!diffGrouped)
        case "diff.ask": askAboutDiff(paneID)
        case "diff.copy": copyDiffLocation(paneID)
        case "diff.edit": openDiffFile(paneID)
        case "diff.refresh": loadDiffTab(paneID)
        case "diff.reviewed.toggle": toggleDiffFileReviewed(nil, paneID: paneID)
        case "diff.tests.toggle": toggleDiffHideTests()
        case "diff.reviewed.hide": toggleDiffHideReviewed(paneID: paneID)
        case "diff.reviewed.clear": clearDiffReviewed(paneID: paneID)
        default: break
        }
    }

    func reviewedFiles(forPane paneID: String) -> ReviewedFiles {
        guard let taskID = currentDomain.task(ofPane: paneID) else { return ReviewedFiles() }
        return ReviewedFiles(diffReviewed[taskID] ?? [:])
    }

    /// Toggles reviewed state on `path` (or the selected file). Marking the selected file reviewed advances to the
    /// next unreviewed visible file automatically.
    func toggleDiffFileReviewed(_ path: String?, paneID: String) {
        clickedDiff(paneID)
        guard var review = diffReviews[paneID],
              let taskID = currentDomain.task(ofPane: paneID)
        else { return }
        let targetPath = path ?? review.selected
        guard let targetPath, let file = review.files.first(where: { $0.path == targetPath }) else { return }
        var reviewed = ReviewedFiles(diffReviewed[taskID] ?? [:])
        let nowReviewed = reviewed.toggle(file)
        commit(.diffReviewedChanged(task: taskID, reviewed.fingerprints))
        let previous = review.selected
        if nowReviewed, targetPath == review.selected {
            if let next = review.nextUnreviewed(
                after: targetPath, reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped
            ) {
                review.select(next)
                diffFocus[paneID] = .first
            } else if review.hideReviewed {
                review.ensureVisibleSelection(reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped)
            }
        } else if review.hideReviewed {
            review.ensureVisibleSelection(reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped)
        }
        diffReviews[paneID] = review
        if review.selected != previous { loadDiffContents(paneID) }
    }

    private func diffFolderReviewedCommand(_ arguments: [String]) {
        guard let paneID = focusedDiffPane else {
            return flash = "not on a Diff tab (\(keyText(for: "tab.diff")) opens it)"
        }
        let folder = arguments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return }
        toggleDiffFolderReviewed(folder, paneID: paneID)
    }

    func toggleDiffFolderReviewed(_ folder: String, paneID: String) {
        clickedDiff(paneID)
        guard var review = diffReviews[paneID],
              let taskID = currentDomain.task(ofPane: paneID)
        else { return }
        let filesInFolder = review.files(inFolder: folder)
        guard !filesInFolder.isEmpty else { return }
        var reviewed = ReviewedFiles(diffReviewed[taskID] ?? [:])
        let allReviewed = filesInFolder.allSatisfy(reviewed.isReviewed)
        if allReviewed {
            reviewed.unmark(filesInFolder.map(\.path))
        } else {
            reviewed.markReviewed(filesInFolder)
        }
        commit(.diffReviewedChanged(task: taskID, reviewed.fingerprints))
        let previous = review.selected
        if !allReviewed, let selected = review.selected, filesInFolder.contains(where: { $0.path == selected }) {
            if let next = review.nextUnreviewed(
                after: selected, reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped
            ) {
                review.select(next)
                diffFocus[paneID] = .first
            } else if review.hideReviewed {
                review.ensureVisibleSelection(reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped)
            }
        } else {
            review.ensureVisibleSelection(reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped)
        }
        diffReviews[paneID] = review
        if review.selected != previous { loadDiffContents(paneID) }
    }

    func toggleDiffHideTests() {
        diffHideTests.toggle()
        for (paneID, var review) in diffReviews {
            let previous = review.selected
            review.ensureVisibleSelection(
                reviewed: reviewedFiles(forPane: paneID), hideTests: diffHideTests, grouped: diffGrouped
            )
            diffReviews[paneID] = review
            if review.selected != previous { loadDiffContents(paneID) }
        }
    }

    func toggleDiffHideReviewed(paneID: String) {
        clickedDiff(paneID)
        guard var review = diffReviews[paneID] else { return }
        let previous = review.selected
        review.hideReviewed.toggle()
        review.ensureVisibleSelection(
            reviewed: reviewedFiles(forPane: paneID), hideTests: diffHideTests, grouped: diffGrouped
        )
        diffReviews[paneID] = review
        if review.selected != previous { loadDiffContents(paneID) }
    }

    func clearDiffReviewed(paneID: String) {
        clickedDiff(paneID)
        guard let taskID = currentDomain.task(ofPane: paneID) else { return }
        commit(.diffReviewedChanged(task: taskID, [:]))
        if var review = diffReviews[paneID] {
            let previous = review.selected
            review.ensureVisibleSelection(reviewed: ReviewedFiles(), hideTests: diffHideTests, grouped: diffGrouped)
            diffReviews[paneID] = review
            if review.selected != previous { loadDiffContents(paneID) }
        }
    }

    func rightClickDiffFile(_ path: String, paneID: String) -> Bool {
        guard clicksReachLists else { return false }
        selectDiffFile(path, paneID: paneID)
        return true
    }

    func rightClickDiffFolder(paneID: String) -> Bool {
        guard clicksReachLists else { return false }
        clickedDiff(paneID)
        return true
    }

    func diffFileMenu(_ file: FileDiff, paneID: String) -> [MenuEntry] {
        let reviewed = reviewedFiles(forPane: paneID)
        let hideReviewed = diffReviews[paneID]?.hideReviewed ?? false
        return ContextMenus.diffFile(
            name: (file.path as NSString).lastPathComponent,
            reviewed: reviewed.isReviewed(file),
            hideTests: diffHideTests,
            hideReviewed: hideReviewed,
            anyReviewed: !reviewed.isEmpty,
            grouped: diffGrouped
        )
    }

    func diffFolderMenu(_ folder: String, label: String, paneID: String) -> [MenuEntry] {
        let reviewed = reviewedFiles(forPane: paneID)
        let review = diffReviews[paneID] ?? DiffReview()
        let members = review.files(inFolder: folder)
        let allReviewed = !members.isEmpty && members.allSatisfy(reviewed.isReviewed)
        return ContextMenus.diffFolder(
            path: folder,
            label: label,
            allReviewed: allReviewed,
            hideTests: diffHideTests,
            hideReviewed: review.hideReviewed,
            anyReviewed: !reviewed.isEmpty,
            grouped: diffGrouped
        )
    }

    /// Where a Diff tab's web view goes once it draws the next file.
    private(set) var diffFocus: [String: DiffPayload.Focus] = [:]

    /// `j` / `k`: the next or previous visible file in the active order (grouped or tree).
    private func moveDiffFile(_ delta: Int, paneID: String) {
        let reviewed = reviewedFiles(forPane: paneID)
        guard var review = diffReviews[paneID],
              review.moveVisibleFile(by: delta, reviewed: reviewed, hideTests: diffHideTests, grouped: diffGrouped)
        else { return }
        diffFocus[paneID] = .first
        diffReviews[paneID] = review
        loadDiffContents(paneID)
    }

    /// `y`: `path:line` of where you are, for pasting into a prompt or a review.
    private func copyDiffLocation(_ paneID: String) {
        guard let location = diffReviews[paneID]?.location else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(location.path):\(location.line)", forType: .string)
        flash = "copied \(location.path):\(location.line)"
    }

    /// `e`: the file in the task's Files tab, at the line you are on (on the new side; an old side's line is not the
    /// working file's).
    private func openDiffFile(_ paneID: String) {
        guard let review = diffReviews[paneID], let path = review.selectedFile?.path, let task = currentTask else {
            return
        }
        let onOld = review.cursor?.path == path && review.cursor?.side == .old
        openFiles(in: task, file: path, line: onOld ? nil : review.location?.line)
    }

    /// `a`: a question about the line you are on, typed into the task's agent pane unsent; INSERT there to finish it.
    private func askAboutDiff(_ paneID: String) {
        guard let location = diffReviews[paneID]?.location else { return }
        askAgent("About \(location.path) around line \(location.line) (the hunk in my diff): ")
    }

    /// `prompt` typed into the current task's agent pane (else a terminal of it), unsent, in INSERT there.
    private func askAgent(_ prompt: String) {
        guard let task = currentTask, let layout = layouts[task.id] else { return }
        let panes = layout.panes
        guard let target = (panes.first { $0.role == .agent } ?? panes.first { $0.role.isTerminal })?.id else {
            return flash = "no agent or terminal in \(task.title) (\(keyText(for: "tab.agent")) starts one)"
        }
        TerminalSurfaces.shared.typeText(prompt, paneID: target)
        focusPane(target)
        engine.enter(.insert)
        terminalFocusRequest += 1
    }

    /// An agent in the task finished a turn: its Diff tab reads the diff again, its Files tab the list and the open
    /// file, and its Viewer tabs their files, now when on screen, else when next shown.
    private func agentTurnEnded(in taskID: String) {
        guard let layout = layouts[taskID] else { return }
        let onScreen = { (pane: PaneSpec) in
            self.view == .tasks && self.currentTask?.id == taskID
                && layout.groups.contains { $0.active?.pane.id == pane.id }
        }
        for pane in layout.panes where pane.role == .diff && diffReviews[pane.id] != nil {
            if onScreen(pane) {
                loadDiffTab(pane.id)
            } else {
                diffReviews[pane.id]?.loadedAt = nil
            }
        }
        for pane in layout.panes where pane.role == .files && filesBrowsers[pane.id] != nil {
            if let directory = task(taskID)?.directory { fileListReadAt[directory] = nil }
            filesBrowsers[pane.id]?.readAt = nil
            if onScreen(pane) { filesTabShown(pane.id) }
        }
        for pane in layout.panes where pane.role == .viewer && viewerFiles[pane.id] != nil {
            viewerReadAt[pane.id] = nil
            if onScreen(pane) { viewerTabShown(pane.id) }
        }
    }

    /// The checkout a Diff or Files tab reads: its task's, wherever that works now.
    private func checkout(ofPane paneID: String) -> String? {
        guard let taskID = layouts.first(where: { $0.value.panes.contains { $0.id == paneID } })?.key else {
            return nil
        }
        return tasks.first { $0.id == taskID }?.directory
    }

    /// A Diff tab closed: its review goes with it.
    private func diffTabClosed(_ paneID: String) {
        diffLoads.removeValue(forKey: paneID)?.cancel()
        diffContextLoads.removeValue(forKey: paneID)?.cancel()
        diffReviews.removeValue(forKey: paneID)
        diffFocus.removeValue(forKey: paneID)
    }

    // MARK: Files tab

    /// The focused pane's tab when it is a Files tab on screen: what the files keys act on.
    var focusedFilesPane: String? {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, let pane = currentPane,
              pane.role == .files
        else { return nil }
        return pane.id
    }

    /// `:files [path[:line]]`, `⌘T f`: the current task's Files tab; with a path (relative to the checkout, or
    /// absolute inside it), that file at that line.
    private func showFilesTab(_ argument: String) {
        guard let task = currentTask else { return flash = "no task here" }
        let text = argument.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return openFiles(in: task) }
        guard let location = FileLocation.parse(text, root: task.directory, bare: true),
              let path = location.relative(to: task.directory)
        else { return flash = "\(text) is not in \((task.directory as NSString).lastPathComponent)" }
        openFiles(in: task, file: path, line: location.line, column: location.column)
    }

    /// `task`'s Files tab, opened in its work pane or gone to, showing `path` at `line` when given. Heed shows it:
    /// you asked for it (a key, a link, `e`).
    private func openFiles(in task: WorkTask, file path: String? = nil, line: Int? = nil, column: Int? = nil) {
        var layout = layouts[task.id] ?? TaskLayout()
        let pane = layout.showFiles(directory: task.directory)
        commit(.layoutChanged(task: task.id, layout))
        if filesBrowsers[pane.id] == nil { filesBrowsers[pane.id] = FilesBrowser(file: pane.path) }
        showOpenedTab(in: task.id)
        if let path { showFile(path, line: line, column: column, paneID: pane.id) }
        filesTabShown(pane.id)
        // A tab with nothing to show asks what to open.
        if path == nil, filesBrowsers[pane.id]?.file == nil { openFileFinder(query: "") }
    }

    /// A Files tab came on screen: its browser (the saved file again after a relaunch), and the list and the open
    /// file read when they never were or the last read is a few seconds old.
    func filesTabShown(_ paneID: String) {
        guard let directory = checkout(ofPane: paneID) else { return }
        if filesBrowsers[paneID] == nil {
            filesBrowsers[paneID] = FilesBrowser(file: layouts.values.lazy.compactMap { $0.pane(paneID) }.first?.path)
        }
        loadFileList(directory)
        guard let browser = filesBrowsers[paneID], browser.file != nil else { return }
        if browser.text == nil || browser.readAt.map({ Date().timeIntervalSince($0) >= 2 }) ?? true {
            loadFileText(paneID)
        }
    }

    /// `path` in the tab at `line`: its folders open, the tree on it, saved as the tab's file.
    private func showFile(_ path: String, line: Int? = nil, column: Int? = nil, paneID: String) {
        guard var browser = filesBrowsers[paneID] else { return }
        browser.show(path, line: line, column: column)
        filesBrowsers[paneID] = browser
        if let taskID = currentDomain.task(ofPane: paneID), var layout = layouts[taskID],
           layout.pane(paneID)?.path != path
        {
            layout.setFile(path, paneID: paneID)
            commit(.layoutChanged(task: taskID, layout))
        }
        if browser.text == nil || browser.readAt.map({ Date().timeIntervalSince($0) >= 2 }) ?? true {
            loadFileText(paneID)
        }
    }

    /// Lists `directory`'s files, unless a listing is under way or the last one is under two seconds old: git's
    /// tracked files first (the tree draws), then everything with the ignored files and the marks.
    private func loadFileList(_ directory: String, force: Bool = false) {
        if isFixture {
            if fileLists[directory] == nil { fileLists[directory] = Fixtures.fileList }
            return
        }
        guard fileListLoads[directory] == nil else { return }
        if !force, let readAt = fileListReadAt[directory], Date().timeIntervalSince(readAt) < 2 { return }
        fileListReadAt[directory] = Date()
        let exclude = config.fileExclusion
        let known = fileLists[directory]
        fileListLoads[directory] = Task {
            if known == nil, let tracked = try? await FileListing.tracked(at: directory, exclude: exclude),
               fileLists[directory] == nil
            {
                fileLists[directory] = tracked
                fileListChanged(directory)
            }
            do {
                fileLists[directory] = try await FileListing.full(
                    at: directory, exclude: exclude, reading: fileLists[directory]?.readFolders ?? []
                )
            } catch {
                flash = "couldn't list the files in \((directory as NSString).lastPathComponent)"
            }
            fileListLoads[directory] = nil
            fileListReadAt[directory] = Date()
            fileListChanged(directory)
            readOpenFolders(in: directory)
        }
    }

    /// A checkout's list arrived: the finder over it matches again.
    private func fileListChanged(_ directory: String) {
        guard fileFinder != nil, finderTaskID.flatMap({ task($0)?.directory }) == directory else { return }
        matchFinder()
    }

    /// Ignored folders open in a tab but not read in the current list (opened while it was listed again).
    private func readOpenFolders(in directory: String) {
        guard let list = fileLists[directory] else { return }
        for (paneID, browser) in filesBrowsers where checkout(ofPane: paneID) == directory {
            for folder in browser.open where list.isUnread(folder) {
                readFolder(folder, in: directory)
            }
        }
    }

    /// An ignored folder opened in the tree: its entries from disk, off the main actor.
    private func readFolder(_ folder: String, in directory: String) {
        guard let list = fileLists[directory], list.isUnread(folder) else { return }
        if isFixture {
            fileLists[directory] = list.readingFolder(folder, entries: Fixtures.ignoredEntries(of: folder))
            return
        }
        let exclude = config.fileExclusion
        Task {
            let read = await FileListing.reading(folder, in: directory, into: list, exclude: exclude)
            // A list listed meanwhile reads its open folders itself.
            guard fileLists[directory]?.revision == list.revision else { return }
            fileLists[directory] = read
        }
    }

    /// The open file's text, off the main actor.
    private func loadFileText(_ paneID: String) {
        guard let path = filesBrowsers[paneID]?.file, let directory = checkout(ofPane: paneID) else { return }
        if isFixture {
            filesBrowsers[paneID]?.text = Fixtures.fileText(path)
            filesBrowsers[paneID]?.readAt = Date()
            return
        }
        fileTextLoads[paneID]?.cancel()
        fileTextLoads[paneID] = Task {
            let text = await FileContents.read(path, in: directory)
            guard !Task.isCancelled, filesBrowsers[paneID]?.file == path else { return }
            if filesBrowsers[paneID]?.text != text { filesBrowsers[paneID]?.text = text }
            filesBrowsers[paneID]?.readAt = Date()
        }
    }

    /// A Files tab's list: its checkout's.
    func fileList(_ paneID: String) -> FileList? {
        checkout(ofPane: paneID).flatMap { fileLists[$0] }
    }

    /// The tree's rows for a Files tab, built again only when its list or its open folders changed.
    func fileRows(_ paneID: String) -> [FileTree.Row] {
        guard let browser = filesBrowsers[paneID], let list = fileList(paneID) else { return [] }
        if let cached = fileRowCache[paneID], cached.revision == list.revision, cached.open == browser.open {
            return cached.rows
        }
        let rows = FileTree.rows(list, open: browser.open)
        fileRowCache[paneID] = (list.revision, browser.open, rows)
        return rows
    }

    /// A click on a row of the tree: a folder folds or unfolds, a file opens.
    func clickedFileRow(_ row: FileTree.Row, paneID: String) {
        clickedFiles(paneID)
        guard var browser = filesBrowsers[paneID] else { return }
        if row.isFolder {
            let unread = browser.toggle(row)
            filesBrowsers[paneID] = browser
            if let unread, let directory = checkout(ofPane: paneID) { readFolder(unread, in: directory) }
        } else {
            showFile(row.path, paneID: paneID)
        }
    }

    /// A segment clicked: the tree, or find in files.
    func setFilesMode(_ mode: FilesBrowser.Mode, paneID: String) {
        clickedFiles(paneID)
        guard filesBrowsers[paneID]?.mode != mode else { return }
        filesBrowsers[paneID]?.mode = mode
    }

    /// A click in a Files tab: it takes the keys, in NORMAL (files are read only).
    func clickedFiles(_ paneID: String) {
        clickedOutsideTerminal()
        if currentPane?.id != paneID { focusPane(paneID) }
    }

    /// The web view reported the line you are on.
    func fileCursorMoved(path: String, line: Int, paneID: String) {
        fileCursors[paneID] = (path, line)
    }

    /// `path:line` for `a` and `y`: the line the viewer is on, else the one asked for.
    private func fileLocation(_ paneID: String) -> (path: String, line: Int)? {
        guard let location = filesBrowsers[paneID]?.location else { return nil }
        if let cursor = fileCursors[paneID], cursor.path == location.path { return cursor }
        return location
    }

    /// The keys of a focused Files tab (`[keys.files]`).
    private func filesCommand(_ name: String) {
        guard let paneID = focusedFilesPane, var browser = filesBrowsers[paneID] else {
            return flash = "not on a Files tab (\(keyText(for: "files.pick")) finds a file)"
        }
        let rows = fileRows(paneID)
        let searching = browser.mode == .search
        switch name {
        case "files.down", "files.up":
            let delta = name == "files.down" ? 1 : -1
            if searching { _ = browser.search.move(by: delta) } else { browser.moveCursor(by: delta, rows: rows) }
            filesBrowsers[paneID] = browser
        case "files.fold":
            guard !searching else { return }
            browser.fold(rows: rows)
            filesBrowsers[paneID] = browser
        case "files.mode":
            browser.mode = browser.mode.other
            browser.search.typing = false
            filesBrowsers[paneID] = browser
        case "files.search":
            browser.mode = .search
            browser.search.typing = true
            filesBrowsers[paneID] = browser
        case "files.match.next", "files.match.prev":
            guard !browser.search.matches.isEmpty else {
                return flash = "no matches (\(keyText(for: "files.search")) finds in files)"
            }
            guard let match = browser.search.move(by: name == "files.match.next" ? 1 : -1) else {
                return flash = name == "files.match.next" ? "last match" : "first match"
            }
            filesBrowsers[paneID] = browser
            showFile(match.path, line: match.line, column: match.column, paneID: paneID)
        case "files.open" where searching:
            guard let match = browser.search.current ?? browser.search.move(by: 1) else { return }
            filesBrowsers[paneID] = browser
            showFile(match.path, line: match.line, column: match.column, paneID: paneID)
        case "files.open":
            guard let row = browser.cursorRow(rows) else { return }
            guard row.isFolder else { return showFile(row.path, paneID: paneID) }
            let unread = browser.unfold(row, rows: rows)
            filesBrowsers[paneID] = browser
            if let unread, let directory = checkout(ofPane: paneID) { readFolder(unread, in: directory) }
        case "files.page.down": DiffSurfaces.shared.scrollPage(0.5, paneID: paneID)
        case "files.page.up": DiffSurfaces.shared.scrollPage(-0.5, paneID: paneID)
        case "files.top": DiffSurfaces.shared.edge(top: true, paneID: paneID)
        case "files.bottom": DiffSurfaces.shared.edge(top: false, paneID: paneID)
        case "files.copy":
            guard let location = fileLocation(paneID) else { return flash = "no file open" }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(location.path):\(location.line)", forType: .string)
            flash = "copied \(location.path):\(location.line)"
        case "files.ask":
            guard let location = fileLocation(paneID) else { return flash = "no file open" }
            askAgent("About \(location.path) around line \(location.line): ")
        case "files.refresh":
            if let directory = checkout(ofPane: paneID) { loadFileList(directory, force: true) }
            loadFileText(paneID)
        default: break
        }
    }

    // MARK: File finder

    /// The list the finder searches (its task's checkout).
    var finderList: FileList? {
        finderTaskID.flatMap { task($0) }.flatMap { fileLists[$0.directory] }
    }

    /// `gf`, `p`, `:files.pick [words]`: the finder over the current task's files; what it opens lands in the task's
    /// Files tab.
    private func openFileFinder(query: String) {
        guard let task = currentTask else { return flash = "no task to find a file in" }
        view = .tasks
        finderTaskID = task.id
        finderNarrowing = nil
        fileFinder = FileFinder(query: query)
        loadFileList(task.directory)
        matchFinder()
    }

    /// Ranks the files for the finder's query off the main actor; the next key cancels it. A longer query only
    /// searches what the shorter one matched.
    private func matchFinder() {
        guard let finder = fileFinder, let task = finderTaskID.flatMap({ task($0) }) else { return }
        let directory = task.directory
        let list = fileLists[directory] ?? .empty
        let query = finder.query
        let recent = layouts[task.id]?.filesPane.flatMap { filesBrowsers[$0.id]?.recent } ?? []
        let narrowing = finderNarrowing
        let fixture = isFixture
        finderMatching?.cancel()
        finderMatching = Task {
            let answer = await FileFinder.ranked(
                query, list: list, root: directory, recent: recent, narrowing: narrowing,
                exists: { path in
                    !fixture && FileManager.default
                        .fileExists(atPath: (directory as NSString).appendingPathComponent(path))
                }
            )
            guard !Task.isCancelled, let answer, fileFinder?.query == query else { return }
            finderNarrowing = answer.narrowing
            fileFinder?.show(answer.rows, for: query)
            if finderOpensFirst, let row = answer.rows.first {
                openFinderRow(row)
            }
            finderOpensFirst = false
        }
    }

    private func answerFileFinder(_ stroke: KeyStroke) {
        guard var finder = fileFinder else { return }
        if stroke == KeyStroke("v", .command) {
            finder.paste(pastedLine())
            fileFinder = finder
            return matchFinder()
        }
        let outcome = finder.handle(stroke)
        fileFinder = finder
        switch outcome {
        case .handled:
            if stroke == KeyStroke("CR"), finder.answered != finder.query { finderOpensFirst = true }
        case .search:
            finderOpensFirst = false
            matchFinder()
        case .cancel: cancelFileFinder()
        case let .open(row): openFinderRow(row)
        }
    }

    /// A row chosen (`↩` or a click): its file in the task's Files tab, at its line.
    func openFinderRow(_ row: FileFinder.Row) {
        let taskID = finderTaskID
        cancelFileFinder()
        guard let task = taskID.flatMap({ task($0) }) else { return }
        openFiles(in: task, file: row.path, line: row.line, column: row.column)
    }

    func cancelFileFinder() {
        finderOpensFirst = false
        finderMatching?.cancel()
        finderMatching = nil
        finderNarrowing = nil
        fileFinder = nil
    }

    // MARK: Find in files

    /// A key while the search query is typed (`/`): it edits the query, which is searched once you pause; `↩` searches
    /// now and goes to the first match, `⎋` stops typing.
    private func typeSearch(_ stroke: KeyStroke, paneID: String) {
        guard var search = filesBrowsers[paneID]?.search else { return }
        let edit: SearchResults.Edit
        if stroke == KeyStroke("v", .command) {
            let pasted = pastedLine()
            search.type(search.query + pasted)
            edit = pasted.isEmpty ? .ignored : .changed
        } else {
            edit = search.edit(stroke)
        }
        filesBrowsers[paneID]?.search = search
        switch edit {
        case .submit:
            searchOpensFirst.insert(paneID)
            if fileSearches[paneID]?.query != search.query { runSearch(paneID) } else { searchArrived(paneID) }
        case .changed:
            runSearch(paneID, after: .milliseconds(250))
        case .stop, .ignored:
            break
        }
    }

    /// Results came in: after `↩`, the first match opens.
    private func searchArrived(_ paneID: String) {
        guard searchOpensFirst.contains(paneID), let search = filesBrowsers[paneID]?.search else { return }
        guard let match = search.matches.first else {
            if !search.running { searchOpensFirst.remove(paneID) }
            return
        }
        searchOpensFirst.remove(paneID)
        guard search.cursor == nil else { return }
        filesBrowsers[paneID]?.search.cursor = 0
        showFile(match.path, line: match.line, column: match.column, paneID: paneID)
    }

    /// Runs ripgrep for the tab's query (after `delay`, unless the query changes again first), its results streaming
    /// into the tab; the search it replaces is stopped.
    private func runSearch(_ paneID: String, after delay: Duration = .zero) {
        fileSearches.removeValue(forKey: paneID)?.task?.cancel()
        guard let directory = checkout(ofPane: paneID), let query = filesBrowsers[paneID]?.search.query else { return }
        guard !query.isEmpty else {
            filesBrowsers[paneID]?.search.start()
            return
        }
        if isFixture {
            filesBrowsers[paneID]?.search.start()
            filesBrowsers[paneID]?.search.add(Fixtures.search(query))
            filesBrowsers[paneID]?.search.running = false
            fileSearches[paneID] = (query, nil)
            return searchArrived(paneID)
        }
        let exclude = config.fileExclusion
        let task = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            filesBrowsers[paneID]?.search.start()
            guard await ToolLocator.shared.report().tool("rg")?.path != nil else {
                filesBrowsers[paneID]?.search.running = false
                filesBrowsers[paneID]?.search.error = "Find in files needs ripgrep: brew install ripgrep (or set [tools] rg)"
                return
            }
            do {
                for try await batch in FileSearch.run(query, in: directory, exclude: exclude) {
                    guard !Task.isCancelled else { return }
                    filesBrowsers[paneID]?.search.add(batch)
                    searchArrived(paneID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                filesBrowsers[paneID]?.search.error = "ripgrep failed: \(error.localizedDescription)"
            }
            guard !Task.isCancelled else { return }
            filesBrowsers[paneID]?.search.running = false
            searchArrived(paneID)
        }
        fileSearches[paneID] = (query, task)
    }

    /// A click on a match in the results.
    func clickedMatch(_ index: Int, paneID: String) {
        clickedFiles(paneID)
        guard let matches = filesBrowsers[paneID]?.search.matches, matches.indices.contains(index) else { return }
        filesBrowsers[paneID]?.search.cursor = index
        filesBrowsers[paneID]?.search.typing = false
        let match = matches[index]
        showFile(match.path, line: match.line, column: match.column, paneID: paneID)
    }

    /// A click on the query field: type into it.
    func clickedSearchField(_ paneID: String) {
        clickedFiles(paneID)
        filesBrowsers[paneID]?.search.typing = true
    }

    /// A Files tab closed: its browser goes with it (the checkout's list stays for the finder).
    private func filesTabClosed(_ paneID: String) {
        fileSearches.removeValue(forKey: paneID)?.task?.cancel()
        searchOpensFirst.remove(paneID)
        fileTextLoads.removeValue(forKey: paneID)?.cancel()
        filesBrowsers.removeValue(forKey: paneID)
        fileCursors.removeValue(forKey: paneID)
        fileRowCache.removeValue(forKey: paneID)
    }

    /// A Note tab closed: cancel any in-flight load, close the web view.
    private func noteTabClosed(_ paneID: String) {
        noteLoads.removeValue(forKey: paneID)?.cancel()
        NoteSurfaces.shared.close(paneID: paneID)
    }

    // MARK: Note tab (Step 1 stubs — wired in Step 2)

    /// The focused pane when it is a Note tab: what note scope keys act on.
    var focusedNotePane: String? {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, let pane = currentPane,
              pane.role == .note
        else { return nil }
        return pane.id
    }

    /// `gN` / `:note [words]`: opens the note picker, or opens directly when the query has one clear match.
    private func openNotePicker(query: String) {
        guard currentTask != nil else { return flash = "no task to open a note in" }
        view = .tasks
        let entries = isFixture ? Fixtures.noteEntries : noteIndex
        let taskNotePath = currentTask?.notePath
        let epicTitle = currentTask?.epic
        let epicNotePath = epicTitle.flatMap { title in
            entries.first {
                $0.name.lowercased() == title.lowercased()
                    || $0.aliases.contains { $0.lowercased() == title.lowercased() }
            }?.path
        }
        var picker = NotePicker(
            allEntries: entries,
            taskNotePath: taskNotePath,
            epicNotePath: epicNotePath,
            query: query
        )
        // `:note words` with exactly one clear top match: open directly.
        if !query.isEmpty, picker.rows.count == 1 {
            openNote(picker.rows[0], show: true)
            return
        }
        notePicker = picker
    }

    private func answerNotePicker(_ stroke: KeyStroke) {
        guard var picker = notePicker else { return }
        switch picker.handle(stroke) {
        case .handled:
            notePicker = picker
        case .cancel:
            notePicker = nil
        case let .open(entry, show: show):
            notePicker = nil
            openNote(entry, show: show)
        }
    }

    private func openNote(_ entry: NoteEntry, show: Bool) {
        guard let task = currentTask else { return }
        var layout = layouts[task.id] ?? TaskLayout()
        layout.showNote(path: entry.path, title: entry.name, directory: task.directory, show: show)
        commit(.layoutChanged(task: task.id, layout))
    }

    func cancelNotePicker() { notePicker = nil }

    /// A tap on a row in `NotePickerView`: open the note and show it.
    func openNoteEntry(_ entry: NoteEntry) {
        notePicker = nil
        openNote(entry, show: true)
    }

    /// Keys for the focused Note tab.
    private func noteCommand(_ name: String) {
        guard let paneID = focusedNotePane else {
            return flash = "not on a Note tab (\(keyText(for: "note.pick")) opens one)"
        }
        switch name {
        case "note.obsidian": openNoteInObsidian(paneID)
        case "note.copy": copyNotePath(paneID)
        case "note.reload": reloadNote(paneID)
        case "note.scroll.down": noteScroll(0.5, paneID: paneID)
        case "note.scroll.up": noteScroll(-0.5, paneID: paneID)
        case "note.line.down": noteScroll(0.08, paneID: paneID)
        case "note.line.up": noteScroll(-0.08, paneID: paneID)
        case "note.scroll.top": noteScrollEdge(top: true, paneID: paneID)
        case "note.scroll.bottom": noteScrollEdge(top: false, paneID: paneID)
        default: break
        }
    }

    private func openNoteInObsidian(_ paneID: String) {
        guard let path = currentLayout?.pane(paneID)?.path,
              let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return }
        NSWorkspace.shared.open(URL(string: "obsidian://open?path=\(encoded)")!)
    }

    private func copyNotePath(_ paneID: String) {
        guard let path = currentLayout?.pane(paneID)?.path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        flash = "copied \((path as NSString).lastPathComponent)"
    }

    private func reloadNote(_ paneID: String) {
        loadNoteTab(paneID)
    }

    private func noteScroll(_ fraction: Double, paneID: String) {
        NoteSurfaces.shared.scrollPage(fraction, paneID: paneID)
    }

    private func noteScrollEdge(top: Bool, paneID: String) {
        NoteSurfaces.shared.scrollEdge(top: top, paneID: paneID)
    }

    // MARK: Note tab loading

    /// A Note tab came on screen: load its content.
    func noteTabShown(_ paneID: String) {
        guard noteLoads[paneID] == nil else { return }
        loadNoteTab(paneID)
    }

    /// Reads the note file and resolves its wikilinks, off the main actor.
    func loadNoteTab(_ paneID: String) {
        guard !isFixture else { return } // Fixtures are handled by NoteTabView directly.
        guard let path = currentLayout?.pane(paneID)?.path else { return }
        let vault = pkPaths?.vault
        let entries = noteIndex
        noteLoads[paneID]?.cancel()
        noteLoads[paneID] = Task {
            let document = await Task.detached(priority: .userInitiated) {
                NoteDocument.load(
                    path: path, entries: entries,
                    read: { try? String(contentsOfFile: $0, encoding: .utf8) },
                    findFile: { name in vault.flatMap { NoteIndex.findFile(name, notePath: path, vault: $0) } }
                )
            }.value
            guard !Task.isCancelled else { return }
            noteLoads.removeValue(forKey: paneID)
            NoteSurfaces.shared.show(NotePayload(document), paneID: paneID)
        }
    }

    /// A wikilink was clicked in a note tab.
    func noteLink(_ link: NoteLink, paneID: String) {
        switch link {
        case let .wikilink(_, path, newTab):
            guard let path else { return }
            guard let task = currentTask else { return }
            let title = ((path as NSString).deletingPathExtension as NSString).lastPathComponent
            if newTab {
                var layout = layouts[task.id] ?? TaskLayout()
                layout.showNote(path: path, title: title, directory: task.directory, show: true)
                commit(.layoutChanged(task: task.id, layout))
            } else {
                var layout = layouts[task.id] ?? TaskLayout()
                layout.replaceNote(paneID: paneID, path: path, title: title)
                commit(.layoutChanged(task: task.id, layout))
                loadNoteTab(paneID)
            }
        case let .webURL(url, _):
            openLink(url, from: linkSource)
        }
    }

    func clickedNote(_ paneID: String) {
        clickedOutsideTerminal()
        if currentPane?.id != paneID { focusPane(paneID) }
    }

    /// Live reload: when an open note's file changes, re-read.
    func noteFileChanged(_ path: String) {
        for (taskID, layout) in layouts {
            for pane in layout.panes where pane.role == .note && pane.path == path {
                let shown = view == .tasks && currentTask?.id == taskID
                    && layout.groups.contains { $0.active?.pane.id == pane.id }
                if shown {
                    loadNoteTab(pane.id)
                } else {
                    noteLoads[pane.id]?.cancel()
                    noteLoads.removeValue(forKey: pane.id)
                }
            }
        }
    }

    // MARK: Viewer tab

    /// The focused pane when it is a Viewer tab on screen: what the viewer keys act on.
    var focusedViewerPane: String? {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, let pane = currentPane,
              pane.role == .viewer
        else { return nil }
        return pane.id
    }

    /// An image ⌘-clicked in a terminal: its Viewer tab when the file is there, else the status bar says it isn't (a
    /// path an agent's output wrapped onto two lines arrives cut). Fixtures read no files: only their own image opens.
    private func openViewerLink(_ path: String, in task: WorkTask, nextTo paneID: String) {
        if isFixture {
            guard path == Fixtures.viewerImage else {
                return flash = "fixtures show no files; \((Fixtures.viewerImage as NSString).lastPathComponent) only"
            }
            return openViewer(path, in: task, nextTo: paneID)
        }
        Task {
            let isFile = await Task.detached {
                var folder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue
            }.value
            guard let task = self.task(task.id) else { return }
            if isFile {
                openViewer(path, in: task, nextTo: paneID)
            } else {
                flash = "no image at \(Paths.abbreviate(path))"
            }
        }
    }

    /// `task`'s Viewer tab on `path`, opened next to `paneID` or gone to, and read again: you clicked it, maybe
    /// because it changed.
    private func openViewer(_ path: String, in task: WorkTask, nextTo paneID: String?) {
        var layout = layouts[task.id] ?? TaskLayout()
        let pane = layout.showViewer(path: path, directory: task.directory, nextTo: paneID, show: true)
        commit(.layoutChanged(task: task.id, layout))
        showOpenedTab(in: task.id)
        loadViewerTab(pane.id)
    }

    /// A Viewer tab came on screen: read its file when it never was, or the last read is a few seconds old (an agent
    /// may have written it again).
    func viewerTabShown(_ paneID: String) {
        if let readAt = viewerReadAt[paneID], Date().timeIntervalSince(readAt) < 2 { return }
        loadViewerTab(paneID)
    }

    /// Reads the tab's file off the main actor. The old picture stays until the new one is read, and an unchanged
    /// file changes nothing.
    private func loadViewerTab(_ paneID: String) {
        guard let path = layouts.values.lazy.compactMap({ $0.pane(paneID) }).first?.path else { return }
        viewerReadAt[paneID] = Date()
        if isFixture {
            return setViewerFile(path == Fixtures.viewerImage ? .image(ViewerStill.image) : .missing, paneID: paneID)
        }
        viewerLoads[paneID]?.cancel()
        viewerLoads[paneID] = Task {
            let read = await Task.detached(priority: .userInitiated) { FileViewer.read(path) }.value
            guard !Task.isCancelled else { return }
            viewerLoads.removeValue(forKey: paneID)
            setViewerFile(read, paneID: paneID)
        }
    }

    private func setViewerFile(_ read: FileViewer.Read, paneID: String) {
        if viewerFiles[paneID] != read { viewerFiles[paneID] = read }
    }

    func clickedViewer(_ paneID: String) {
        clickedOutsideTerminal()
        if currentPane?.id != paneID { focusPane(paneID) }
    }

    /// Keys for the focused Viewer tab.
    private func viewerCommand(_ name: String) {
        guard let paneID = focusedViewerPane, let path = currentLayout?.pane(paneID)?.path else {
            return flash = "not on a Viewer tab (⌘-click an image's path in a terminal to open one)"
        }
        switch name {
        case "viewer.open":
            guard !isFixture else { return flash = "fixtures open no apps" }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case "viewer.copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
            flash = "copied \((path as NSString).lastPathComponent)"
        case "viewer.reload": loadViewerTab(paneID)
        default: break
        }
    }

    /// A Viewer tab closed: what it read goes with it.
    private func viewerTabClosed(_ paneID: String) {
        viewerLoads.removeValue(forKey: paneID)?.cancel()
        viewerReadAt.removeValue(forKey: paneID)
        viewerFiles.removeValue(forKey: paneID)
    }

    // MARK: Filter

    /// `/` in any list view: typing goes to the status bar until ↩ (keep) or ⎋ (clear).
    private func startFilter() {
        guard overlay == nil, reader == nil, issueReader == nil else { return }
        filtering = true
    }

    func clearFilter(_ view: AppView) {
        filters[view] = nil
        resetCursor(view)
    }

    // MARK: Tag filter

    /// `t` / `:tag [tag...|clear]`: no args opens the picker, `clear` resets, names toggle each tag.
    private func handleTaskTags(_ arguments: [String]) {
        guard !arguments.isEmpty else { return openTagPicker() }
        if arguments.count == 1, ["clear", "none", "reset", "all"].contains(arguments[0].lowercased()) {
            clearTagFilter()
            return
        }
        view = .tasks
        for arg in arguments {
            tagFilter.toggle(arg)
        }
    }

    func openTagPicker() {
        let options = tagOptions
        guard !options.isEmpty else { return flash = "no tags on any task yet" }
        view = .tasks
        tagPicker = TagPicker(options: options)
    }

    func closeTagPicker() { tagPicker = nil }

    func toggleTag(_ tag: String) {
        tagFilter.toggle(tag)
        tagPicker?.markInteracted()
    }

    func removeTag(_ tag: String) { tagFilter.remove(tag) }

    func clearTagFilter() { tagFilter.clear() }

    func clearAllTaskFilters() {
        filters[.tasks] = nil
        tagFilter.clear()
        resetCursor(.tasks)
    }

    func clickTaskTag(_ tag: String) {
        guard clicksReachLists else { return }
        clickedOutsideTerminal()
        tagFilter.toggle(tag)
    }

    private func refreshTagPicker() {
        tagPicker?.update(options: tagOptions)
    }

    private func answerTagPicker(_ stroke: KeyStroke) {
        guard var picker = tagPicker else { return }
        let outcome = picker.handle(stroke)
        tagPicker = picker
        switch outcome {
        case .handled: break
        case let .toggle(tag):
            tagFilter.toggle(tag)
        case let .toggleAndClose(tag):
            tagFilter.toggle(tag)
            tagPicker = nil
        case .clear:
            tagFilter.clear()
        case .close:
            tagPicker = nil
        }
    }

    private func typeFilter(_ stroke: KeyStroke) {
        var text = filter(for: view)
        switch stroke {
        case .escape:
            text = ""
            filtering = false
        case KeyStroke("CR"):
            filtering = false
        case KeyStroke("BS"):
            if text.isEmpty { filtering = false } else { text.removeLast() }
        case KeyStroke("u", .control):
            text = ""
        case KeyStroke("w", .control):
            text = FilterQuery.droppingLastWord(text)
        case KeyStroke("Space"):
            text += " "
        case KeyStroke("v", .command):
            text += pastedLine()
        default:
            guard !stroke.isNamed, stroke.modifiers.isEmpty else { return }
            text += stroke.key
        }
        guard text != filter(for: view) else { return }
        filters[view] = text.isEmpty ? nil : text
        resetCursor(view)
    }

    private func resetCursor(_ view: AppView) {
        switch view {
        case .tasks: cursor = 0
        case .inbox, .issues, .prs: itemCursor[view] = 0
        }
    }

    /// How many rows the current view's filter leaves.
    var filterMatches: Int {
        switch view {
        case .tasks: list.ordered.count
        case .inbox, .issues, .prs: itemIDs(view).count
        }
    }

    // MARK: New task

    /// `o`: the new task dialog, `title` typed in already; `context` is the agent's first prompt.
    private func openNewTask(title: String = "", context: String = "") {
        newTask = NewTaskForm(title: title, context: context)
    }

    func cancelNewTask() { newTask = nil }

    /// The clipboard's text on one line, for the command line and the filter.
    private func pastedLine() -> String {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        return text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private func handleNewTask(_ stroke: KeyStroke) {
        guard var form = newTask else { return }
        if stroke == KeyStroke("v", .command), let text = NSPasteboard.general.string(forType: .string) {
            form.paste(text)
            newTask = form
            return
        }
        switch form.handle(stroke) {
        case .handled, .ignored:
            newTask = form
        case .cancel:
            newTask = nil
        case let .create(title, context):
            newTask = nil
            switch form.purpose {
            case .newTask:
                createTask(title: title, context: context)
            case let .promote(taskID, _, addWorktree):
                performPromote(taskID: taskID, title: title, addWorktree: addWorktree)
            }
        }
    }

    /// `⌘N` / `o` / `:scratch [dir]`: starts an ephemeral conversation immediately with no dialog and no Obsidian
    /// note, ready to type into.
    private func startScratch(directory: String = "") {
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? Kibana.mainCheckout : Paths.expand(trimmed)
        if !isFixture, !trimmed.isEmpty {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else {
                return flash = "no folder at \(Paths.abbreviate(resolved))"
            }
        }
        let started = NewTask.startScratch(directory: resolved, settings: settings, integration: integration)
        var changes = started.changes
        if collapsed.contains(.scratch) {
            changes.append(.collapsedChanged(collapsed.subtracting([.scratch])))
        }
        for case let .layoutChanged(_, layout) in changes {
            autostart(layout.panes)
        }
        commit(changes)
        view = .tasks
        select(taskID: started.id)
        if let agent = currentLayout?.panes.first(where: { $0.role == .agent }) { focusPane(agent.id) }
        enterInsert()
        flash = trimmed.isEmpty ? "new scratch chat" : "new scratch chat in \(Paths.abbreviate(resolved))"
    }

    /// `:promote [title]` (or `W` on a scratch): turns a scratch conversation into a real task note in place, keeping
    /// its tabs, running Claude session and accumulated token usage.
    private func promoteScratch(title: String = "", addWorktree: Bool = false) {
        guard let task = currentTask else { return flash = "no task here" }
        guard task.isScratch else { return flash = "\(task.title) is already a task" }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            let current = task.title == NewTask.defaultScratchTitle ? nil : task.title
            newTask = NewTaskForm(purpose: .promote(
                taskID: task.id, currentTitle: current, addWorktree: addWorktree
            ))
            return
        }
        performPromote(taskID: task.id, title: trimmed, addWorktree: addWorktree)
    }

    private func performPromote(taskID: String, title: String, addWorktree: Bool) {
        guard let scratch = task(taskID), scratch.isScratch else { return }
        flash = "promoting to \(title)…"
        Task {
            let created: PkTask
            do {
                created = try await pk.new(title: title, id: taskID)
            } catch {
                return flash = "could not promote to \(title): \(error)"
            }
            guard let promoted = upsert(created, record: "promoted to task") else { return }
            view = .tasks
            select(taskID: promoted.id)
            writeUsageWhereStale()
            flash = "promoted to \(promoted.title)"
            if addWorktree, currentTask?.id == promoted.id { self.addWorktree() }
        }
    }

    /// `:close`: closes the current scratch conversation without creating a note.
    private func closeCurrentScratch() {
        guard let task = currentTask else { return flash = "no task here" }
        guard task.isScratch else { return flash = "\(task.title) is a task; use dd or :status done" }
        closeScratch(task)
    }

    private func closeScratch(_ task: WorkTask) {
        let agents = layouts[task.id]?.panes.count { $0.role == .agent } ?? 0
        let terminals = layouts[task.id]?.panes.count ?? 0
        let remove: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            closeTerminals(of: task.id, onScreen: currentTask?.id == task.id)
            commit(.taskRemoved(task.id))
            flash = "closed \(task.title)"
        }
        guard terminals > 0 else { return remove() }
        let mark = task.title.hasSuffix("?") ? "" : "?"
        ask(Confirmation(
            title: "Close “\(task.title)”\(mark)",
            lines: [
                "No note was created; it leaves the sidebar",
                agents > 0
                    ? "Its terminals close and \(agents == 1 ? "its agent stops" : "its \(agents) agents stop")"
                    : "Its terminals close",
            ],
            accept: "Close", destructive: agents > 0
        ) { remove() })
    }

    /// pk writes the note (In Progress, `context` under Notes); the task gets an agent in the main checkout, which
    /// takes your keys.
    private func createTask(title: String, context: String) {
        flash = "creating \(title)…"
        Task {
            let created: PkTask
            do {
                created = try await pk.new(title: title, context: context)
            } catch {
                return flash = "could not create \(title): \(error)"
            }
            guard let task = WorkTask(created, keeping: nil) else {
                return flash = "pk returned \(created.title) without a task id"
            }
            let changes = NewTask.start(task, context: context, settings: settings, integration: integration)
            for case let .layoutChanged(_, layout) in changes {
                autostart(layout.panes)
            }
            commit(changes)
            view = .tasks
            select(taskID: task.id)
            if let agent = currentLayout?.panes.first(where: { $0.role == .agent }) { focusPane(agent.id) }
            enterInsert()
            flash = "started \(task.title)"
        }
    }

    // MARK: Panes and tabs

    private func updateLayout(_ edit: (inout TaskLayout) -> Void) {
        guard let id = currentTask?.id, var layout = layouts[id] else { return }
        edit(&layout)
        commit(.layoutChanged(task: id, layout))
    }

    /// `⌃w v` / `⌃w s`: a new pane beside the focused one, with a shell where the focused tab works.
    private func split(_ axis: PaneTree.Axis) {
        guard let task = currentTask else { return }
        let directory = currentPane?.directory ?? task.directory
        if layouts[task.id] == nil { commit(.layoutChanged(task: task.id, TaskLayout())) }
        updateLayout { $0.split(axis, with: NewTask.shellTab(in: directory)) }
        autoInsert()
    }

    /// `⌃w q`: the focused pane closes; its tabs join the pane beside it, so nothing stops.
    private func closeGroup() {
        var closed = false
        updateLayout { closed = $0.closeFocusedGroup() }
        if !closed { flash = "this is the task's only pane" }
    }

    /// Takes a tab out of a task's layout (and its pane, when it was the pane's last).
    private func removePane(_ paneID: String, in taskID: String) {
        guard var layout = layouts[taskID], layout.removePane(paneID) else { return }
        commit(.layoutChanged(task: taskID, layout))
        PaneSurfaces.close(paneID: paneID)
        diffTabClosed(paneID)
        noteTabClosed(paneID)
        filesTabClosed(paneID)
        viewerTabClosed(paneID)
        if layout.isEmpty { taskEmptied(taskID) }
    }

    /// A pane's terminal ended (its shell exited): the pane closes, as in any terminal.
    ///
    /// Only one at a time, though. Exits arrive in a short batch first: when terminals in more than one task end
    /// together, they were lost (heed quitting or being replaced, the terminal runtime failing), not closed, and no
    /// task is touched; they come back on the next launch. And none count while heed quits.
    func paneExited(_ paneID: String) {
        guard !terminating else { return }
        exitedPanes.insert(paneID)
        guard exitedPanes.count == 1 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            let batch = exitedPanes
            exitedPanes = []
            panesEnded(batch)
        }
    }

    /// A batch of ended terminals: closed when they are all one task's, left alone when they span tasks.
    func panesEnded(_ batch: Set<String>) {
        guard !terminating else { return }
        let domain = currentDomain
        let owners = batch.compactMap { pane in domain.task(ofPane: pane).map { (pane: pane, task: $0) } }
        guard Set(owners.map(\.task)).count <= 1 else {
            NSLog(
                "heed: \(owners.count) terminals in \(Set(owners.map(\.task)).count) tasks ended at once; tasks left as they were"
            )
            flash = "\(owners.count) terminals ended at once; tasks kept, they reopen on the next launch"
            return
        }
        for owner in owners {
            removePane(owner.pane, in: owner.task)
        }
    }

    /// Panes whose terminal ended in the last moment, gathered so a mass exit is seen as one.
    private var exitedPanes: Set<String> = []
    /// Set when heed starts quitting: terminals ending then are the quit, not someone typing exit.
    private(set) var terminating = false
    func beginTerminating() { terminating = true }

    /// `tab.close` (the focused pane's tab), or a tab's ×. The agent's tab asks first.
    func closeTab(_ tabID: String? = nil) {
        guard let task = currentTask, let layout = layouts[task.id],
              let tab = tabID.flatMap({ id in layout.tabs.first { $0.id == id } }) ?? currentGroup?.active
        else { return }
        let close: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            removePane(tab.pane.id, in: task.id)
            // Closed while typing in it: the tab shown next in its pane takes the keys.
            if mode == .insert, currentPane != nil { terminalFocusRequest += 1 }
        }
        guard tab.pane.role == .agent else { return close() }
        ask(Confirmation(
            title: "Close the \(tab.title) tab?",
            lines: [
                "The agent in it stops; the task and its worktree stay",
                "\(keyText(for: "tab.agent")) brings the agent back, with its conversation",
            ],
            accept: "Close"
        ) { close() })
    }

    /// Every terminal of a task has gone. The task stays (it ends in its note, not here); `t` opens a shell in it.
    private func taskEmptied(_ id: String) {
        if mode == .insert, currentTask?.id == id { engine.enter(.normal) }
        guard let task = task(id) else { return }
        flash = "every terminal in \(task.title) has closed; \(keyText(for: "tab.new")) opens a shell"
    }

    private func cycleTab(by delta: Int) {
        updateLayout { $0.cycleTab(by: delta) }
        autoInsert()
    }

    /// A shell tab in pane `groupID` (the `+` of its strip), else in the focused pane.
    func newTab(in groupID: String? = nil) {
        guard let task = currentTask else { return }
        let layout = layouts[task.id] ?? TaskLayout()
        let group = groupID.flatMap { layout.group($0) } ?? layout.focused
        let directory = group?.active?.pane.directory ?? task.directory
        var edited = layout
        edited.add(NewTask.shellTab(in: directory), show: true, in: group?.id)
        commit(.layoutChanged(task: task.id, edited))
        autoInsert()
    }

    /// `gc`: to the task's agent, in INSERT; one closed by mistake comes back with its conversation.
    private func openAgentTab() {
        guard let task = currentTask else { return flash = "no task here" }
        view = .tasks
        let opening = NewTask.openAgent(
            in: layouts[task.id] ?? TaskLayout(), task: task, agent: settings.claude, integration: integration,
            stopped: stoppedAgents, agents: agents
        ) { [isFixture] id, directory in
            isFixture ? nil : AgentIntegration.hasSession(agent: "claude", id: id, directory: directory)
        }
        switch opening {
        case nil:
            flash = "no agent set up ([agents.claude])"
        case let .existing(pane):
            focusPane(pane)
            enterInsert()
        case let .restarted(layout, pane, agent, resumed):
            stoppedAgents.remove(pane)
            guard !isFixture else {
                focusPane(pane)
                return flash = "fixture: no IO (the agent would \(resumed ? "resume" : "start") here)"
            }
            autostart(layout.panes.filter { $0.id == pane })
            commit([.layoutChanged(task: task.id, layout), .agentChanged(pane: pane, agent)])
            focusPane(pane)
            flash = resumed ? "resumed the agent" : "Claude no longer has its session: a new agent"
            enterInsert()
        case let .opened(layout, pane, agent, resumed):
            autostart(layout.panes.filter { $0.id == pane })
            commit([.layoutChanged(task: task.id, layout), .agentChanged(pane: pane, agent)])
            flash = resumed ? "resumed the agent closed last" : "new agent in \(Paths.abbreviate(task.directory))"
            enterInsert()
            if task.status == .toDo { startToDo(task) }
        }
    }

    /// The focused pane's tab `index`.
    func selectTab(_ index: Int) {
        updateLayout { $0.selectTab(index) }
        autoInsert()
    }

    /// A tab clicked in a pane's strip: shown there, and the pane focused.
    func selectTab(_ tabID: String) {
        guard let pane = currentLayout?.tabs.first(where: { $0.id == tabID })?.pane.id else { return }
        focusPane(pane)
        autoInsert()
    }

    // MARK: Web pages

    /// The focused pane's tab when it is a web page on screen (Tasks, nothing over it): what ⌘L and the page's other
    /// keys act on.
    /// The page the page keys and the toolbar act on: the PR panel's while it is open, else the focused tab's.
    var activePagePane: String? { pullPage.map(PullPages.paneID) ?? focusedBrowserPane }

    var focusedBrowserPane: String? {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, let pane = currentPane,
              pane.role == .browser
        else { return nil }
        return pane.id
    }

    /// The page whose address field you are typing in.
    private(set) var editingAddress: String?

    /// Whether keys go to the address field: only while a text field has the keyboard and its page is the one on
    /// screen. An edit left without ↩ or ⎋ (its tab or task switched away, focus moved to a terminal) ends here, so
    /// NORMAL gets its keys back instead of passing them to whatever has focus.
    func addressFieldOwnsKeys(fieldFocused: Bool) -> Bool {
        guard let editing = editingAddress else { return false }
        if fieldFocused, editing == activePagePane { return true }
        endAddressEdit()
        return false
    }

    /// A page's own chord (`[keys.browser]`) or a ⌘ or ⌃Tab chord Heed binds (⌘T, ⌘⇧], ⌃Tab) while you type in its
    /// address field: it still reaches Heed. Other ⌘ keys (⌘A, ⌘V) are the field's.
    func isPageChord(_ stroke: KeyStroke) -> Bool {
        guard editingAddress != nil else { return false }
        if case .command = engine.scopedKeymaps["browser"]?.lookup([stroke]) { return true }
        let chord = stroke.modifiers.contains(.command) || stroke.key == "Tab" && stroke.modifiers.contains(.control)
        guard chord, case .command = engine.keymaps[.normal]?.lookup([stroke]) else {
            return false
        }
        return true
    }

    /// `browser.new`: a tab in the focused pane with a page at `text`, or an empty one with its address field ready.
    private func newPageTab(_ text: String) {
        guard let task = currentTask else {
            flash = "no task to open a page in"
            return
        }
        view = .tasks
        var layout = layouts[task.id] ?? TaskLayout()
        let url = BrowserAddress.url(from: text)
        let pane = layout.openPage(url, directory: task.directory, show: true, in: layout.focused?.id)
        commit(.layoutChanged(task: task.id, layout))
        if url == nil { beginAddressEdit(pane.id) }
    }

    /// A page asked for a new tab (a link with a target, ⌘-click): next to its own, in its task.
    func openPageTab(from paneID: String, url: String, show: Bool) {
        if PullPages.isPaneID(paneID) { return openPageTabFromPullPage(url, show: show) }
        guard let taskID = currentDomain.task(ofPane: paneID), var layout = layouts[taskID] else { return }
        let directory = layout.panes.first { $0.id == paneID }?.directory ?? task(taskID)?
            .directory ?? NSHomeDirectory()
        layout.openPage(url, nextTo: paneID, directory: directory, show: show)
        commit(.layoutChanged(task: taskID, layout))
        if !show { flash = "opened in a new tab" }
    }

    /// A link from the PR panel that asked for a new tab: a page in the task. Shown at once (the panel closes, so you
    /// see it) unless it was ⌘-clicked, which opens it behind the panel.
    private func openPageTabFromPullPage(_ url: String, show: Bool) {
        guard let task = currentTask else { return }
        if show { return openLink(url, from: task.id) }
        var layout = layouts[task.id] ?? TaskLayout()
        layout.openPage(url, directory: task.directory, show: false)
        commit(.layoutChanged(task: task.id, layout))
        flash = "opened in a new tab"
    }

    /// A page went somewhere or got a title: its tab keeps it for the next launch.
    func pageChanged(_ paneID: String, url: String, title: String) {
        guard let taskID = currentDomain.task(ofPane: paneID), let layout = layouts[taskID] else { return }
        var edited = layout
        edited.pageChanged(paneID, url: url, title: title)
        if edited != layout { commit(.layoutChanged(task: taskID, edited)) }
    }

    /// ⌘L or a click in the address field: keys go to the field until ↩ or ⎋.
    func beginAddressEdit(_ paneID: String) {
        if mode == .insert {
            let before = engine.mode
            engine.enter(.normal)
            modeChanged(from: before)
        }
        if currentPane?.id != paneID { focusPane(paneID) }
        editingAddress = paneID
    }

    func endAddressEdit() {
        editingAddress = nil
    }

    /// ↩ in the address field: go there (or search), and hand the keyboard to the page.
    func openAddress(_ text: String, in paneID: String) {
        endAddressEdit()
        guard let url = BrowserAddress.url(from: text) else { return }
        BrowserSurfaces.shared.load(url, paneID: paneID)
        clickedPane(paneID)
    }

    private func pageCommand(_ name: String) {
        guard let pane = activePagePane else {
            flash = "not on a web page"
            return
        }
        let pages = BrowserSurfaces.shared
        switch name {
        case "browser.back": pages.back(pane)
        case "browser.forward": pages.forward(pane)
        case "browser.reload": pages.reloadOrStop(pane)
        case "browser.zoom.in": pages.zoom(pane, by: 1.1)
        case "browser.zoom.out": pages.zoom(pane, by: 1 / 1.1)
        case "browser.zoom.reset": pages.zoom(pane, by: nil)
        case "browser.external":
            if let address = pages.address(of: pane), let url = URL(string: address) { NSWorkspace.shared.open(url) }
        default: break
        }
    }

    /// Going to a tab that is a terminal hands it your keys, so you can type at once.
    private func autoInsert() {
        guard view == .tasks, overlay == nil, reader == nil, issueReader == nil, confirmation == nil,
              let pane = currentPane, pane.role.isTerminal, !stoppedAgents.contains(pane.id)
        else { return }
        enterInsert()
    }

    /// The focused pane is an agent tab whose agent stopped: nothing there to type into.
    private var currentPaneStopped: Bool { currentPane.map { stoppedAgents.contains($0.id) } ?? false }

    private var stoppedHint: String {
        "the agent is not running: \(keyCap(for: "tab.agent").map { "\($0) resumes" } ?? ":tab.agent resumes") it"
    }

    /// The key bound to `command` in NORMAL (first binding), as key-cap text: what the title bar shows per view.
    func keyCap(for command: String) -> String? {
        (engine.keymaps[.normal] ?? Keymap()).keys(for: command).first.map(KeyCapText.of)
    }

    func toggleSidebar() { sidebarCollapsed.toggle() }
    func toggleInspector() { inspectorVisible.toggle() }

    /// A side column's edge dragged to `width`; `done` when the mouse is let go, which keeps it for the next launch.
    func resizeSidebar(to width: Double, done: Bool) {
        sidebarWidth = min(max(width, Self.sidebarWidths.lowerBound), Self.sidebarWidths.upperBound)
        if done, !isFixture { UserDefaults.standard.set(sidebarWidth, forKey: "sidebarWidth") }
    }

    func resizeInspector(to width: Double, done: Bool) {
        inspectorWidth = min(max(width, Self.inspectorWidths.lowerBound), Self.inspectorWidths.upperBound)
        if done, !isFixture { UserDefaults.standard.set(inspectorWidth, forKey: "inspectorWidth") }
    }

    func resizeDiffFiles(to width: Double, done: Bool) {
        let clamped = min(max(width, DiffReview.fileListWidths.lowerBound), DiffReview.fileListWidths.upperBound)
        diffFilesWidth = clamped
        if done, !isFixture { UserDefaults.standard.set(clamped, forKey: "diffFilesWidth") }
    }

    func resizeFilesTree(to width: Double, done: Bool) {
        let clamped = min(max(width, DiffReview.filesTreeWidths.lowerBound), DiffReview.filesTreeWidths.upperBound)
        filesTreeWidth = clamped
        if done, !isFixture { UserDefaults.standard.set(clamped, forKey: "filesTreeWidth") }
    }

    /// A divider between panes of the task on screen let go at `ratio`.
    func setSplitRatio(_ ratio: Double, at path: [Int]) {
        updateLayout { $0.setRatio(ratio, at: path) }
    }

    /// A tab dragged onto position `index` of pane `groupID`'s strip (its own, or another pane's).
    func moveTab(_ id: String, to index: Int, in groupID: String) {
        updateLayout { $0.moveTab(id, to: index, in: groupID) }
    }

    /// Shows the tab with `paneID` in it and gives its pane the keys.
    func focusPane(_ paneID: String) {
        // The PR panel's page is no pane of the layout.
        guard !PullPages.isPaneID(paneID) else { return }
        updateLayout { $0.focus(pane: paneID) }
        if let taskID = currentTask?.id { acknowledgeDone(in: taskID, pane: paneID) }
    }

    /// A click on a pane's empty tab strip: that pane gets the keys.
    func focusGroup(_ groupID: String) {
        updateLayout { $0.focusedGroup = groupID }
    }

    /// `:settings.open agents`: the section the Settings window turns to.
    var settingsSection: SettingsView.Section?

    /// A command's key as text for hints: as bound, else `:command` (what still runs it).
    func keyText(for command: String) -> String { keyLabel(for: command) ?? ":\(command)" }

    /// The key for a command as you have it bound: NORMAL first, then the view bindings.
    func keyLabel(for command: String) -> String? {
        if let normal = keyCap(for: command) { return normal }
        for (_, keymap) in engine.scopedKeymaps.sorted(by: { $0.key < $1.key }) {
            if let keys = keymap.keys(for: command).first { return KeyCapText.of(keys) }
        }
        return nil
    }

    // MARK: Outside the window

    /// Reopens the main window after it was closed (set by the window from SwiftUI's openWindow).
    var reopenWindow: (() -> Void)?

    /// The Dock badge and the menu bar item, from the tasks that need you.
    private func updateOutsideWindow() {
        // Fixtures stay out of the Dock and menu bar, unless HEED_OUTSIDE asks (to check them against fixture states).
        guard !isFixture || ProcessInfo.processInfo.environment["HEED_OUTSIDE"] != nil else { return }
        let attention = Attention(blocked: blockedCount, asking: askingCount, done: doneCount)
        DockState.update(attention, enabled: config.showDockState)
        MenuBarItem.shared.update(model: self, attention: attention, enabled: config.showMenuBarItem)
    }

    /// `[keys] global_activate` and Open Heed: the main window to the front, reopened if it was closed.
    func activateHeed() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier == Self.mainWindowID }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            reopenWindow?()
        }
    }

    /// A task chosen outside the window (the menu bar): Heed in front, on that task.
    func show(taskID: String) {
        view = .tasks
        select(taskID: taskID)
        acknowledgeDone(in: taskID)
        activateHeed()
    }

    // MARK: Mouse

    /// Clicking into a terminal means typing there: focus that pane and enter INSERT. Without this a click left
    /// NORMAL on, and the next letters ran as commands (dd deleted a line of the list).
    func clickedPane(_ paneID: String) {
        guard newTask == nil, resume == nil, firstRun == nil, !filtering else { return }
        if currentPane?.id != paneID { focusPane(paneID) }
        if let taskID = currentTask?.id { acknowledgeDone(in: taskID, pane: paneID) }
        if stoppedAgents.contains(paneID) { return flash = stoppedHint }
        enterInsert()
    }

    /// Whether a click on a list may act: not while a dialog or form has the keyboard.
    private var clicksReachLists: Bool {
        newTask == nil && confirmation == nil && resume == nil && firstRun == nil && linkPicker == nil
            && notePicker == nil && tagPicker == nil && diffBasePicker == nil && tabPicker == nil && fileFinder == nil
    }

    /// A click on a task in the sidebar or the rail selects it; a double-click also types into its agent pane.
    func clickTask(_ id: String, insert: Bool = false) {
        guard clicksReachLists else { return }
        clickedOutsideTerminal()
        select(taskID: id)
        acknowledgeDone(in: id)
        guard insert, let paneID = layouts[id]?.agentPane else { return }
        clickedPane(paneID)
    }

    /// A right-click on a task in the sidebar or the rail selects it as a click does, so its menu acts on the task on
    /// screen. False while a dialog is up: no menu then.
    func rightClickTask(_ id: String) -> Bool {
        guard clicksReachLists else { return false }
        clickTask(id)
        return true
    }

    func rightClickSidebar() -> Bool { clicksReachLists }

    func sidebarMenu() -> [MenuEntry] { ContextMenus.sidebar(activeTags: tagFilter) }

    func taskMenu(_ id: String) -> [MenuEntry] {
        guard let task = task(id) else { return [] }
        let agent = layouts[id]?.taskAgent.flatMap { agents[$0] }
        let warm = agent.map { agent in
            ContextMenus.KeepWarmItem(
                on: agent.keepWarm != nil,
                cacheLive: PromptCache.turnEnded(agent).flatMap { PromptCache.countdown(from: $0, now: Clock.now) }
                    != nil
            )
        }
        return ContextMenus.task(task, keepWarm: settings.claude == nil ? nil : warm, activeTags: tagFilter)
    }

    /// What a menu shows beside an item: its active scope, Tasks or NORMAL key (`x`, `dd`, `t`), else what to type.
    func menuKey(for item: MenuItem) -> String {
        let activeScope = engine.scope.flatMap { engine.scopedKeymaps[$0]?.bindings } ?? []
        let bindings = activeScope
            + (engine.scopedKeymaps["diff"]?.bindings ?? [])
            + (engine.scopedKeymaps["tasks"]?.bindings ?? [])
            + (engine.keymaps[.normal]?.bindings ?? [])
        return item.keys(in: bindings).first.map { KeyCapText.of($0) } ?? item.typed
    }

    /// A click on a list row (Inbox, Issues, PRs) moves the cursor there; a double-click opens it, as ↩ does.
    func clickRow(_ list: AppView, _ index: Int, open: Bool = false) {
        guard clicksReachLists, view == list else { return }
        clickedOutsideTerminal()
        setRow(index)
        if open { openReader() }
    }

    /// A click outside any terminal (a list, the sidebar, the title bar) hands the keyboard back to Heed.
    func clickedOutsideTerminal() {
        guard mode == .insert else { return }
        let before = engine.mode
        engine.enter(.normal)
        modeChanged(from: before)
    }

    private func enterInsert() {
        if let taskID = currentTask?.id, let paneID = currentPane?.id {
            acknowledgeDone(in: taskID, pane: paneID)
        }
        guard mode != .insert else {
            terminalFocusRequest += 1
            return
        }
        let before = engine.mode
        engine.enter(.insert)
        modeChanged(from: before)
    }
}

/// The Issues chips (`t`).
enum IssueFilter: String, CaseIterable {
    case all = "All", assigned = "Assigned", mentioned = "Mentioned"

    var next: IssueFilter {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    func matches(_ issue: Issue) -> Bool {
        switch self {
        case .all: true
        case .assigned: issue.assigned
        case .mentioned: issue.mentioned
        }
    }
}

/// The inbox chips (`t`). CI is GitHub Actions telling you a workflow run finished (failed, mostly) on your branch.
enum InboxFilter: String, CaseIterable {
    case unread = "Unread", all = "All", prs = "PRs", issues = "Issues", review = "Review requested",
         assigned = "Assigned", ci = "CI runs"

    var next: InboxFilter {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    func matches(_ item: InboxItem) -> Bool {
        switch self {
        case .unread: item.unread
        case .all: true
        case .prs: item.kind == .pr
        case .issues: item.kind == .issue
        case .review: item.reason == "review_requested"
        case .assigned: item.reason == "assign"
        case .ci: item.kind == .ci || item.reason == "ci_activity"
        }
    }
}

enum HintTarget: Hashable {
    case task(String)
    case pane(String)
    /// A row in a view's list, by position.
    case row(AppView, Int)
}
