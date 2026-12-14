/// Every command the app can run. A key binding names one of these, `:` completes over them, and the `?` overlay is
/// drawn from them: one list, so a command never exists in one of those places and not the others.
public struct CommandSpec: Sendable, Equatable {
    public enum Group: String, Sendable, CaseIterable {
        case move = "Move & tasks"
        case panes = "Panes & tabs"
        case views = "Views & overlays"
        case modes = "Modes"
        case selection = "Selection"
    }

    public let name: String
    public let summary: String
    public let group: Group
    /// Argument placeholder shown in completion, e.g. `<n>` for `pin.jump`.
    public let arguments: String?

    public init(_ name: String, _ summary: String, _ group: Group, arguments: String? = nil) {
        self.name = name
        self.summary = summary
        self.group = group
        self.arguments = arguments
    }
}

public enum Commands {
    public static let all: [CommandSpec] = [
        // Move & tasks
        .init("row.next", "next task / row", .move),
        .init("row.prev", "previous task / row", .move),
        .init("row.first", "first task / row", .move),
        .init("row.last", "last task / row", .move),
        .init("row.halfpage.down", "half a page down (ten rows)", .move),
        .init("row.halfpage.up", "half a page up (ten rows)", .move),
        .init("group.next", "first row of the next group (open sidebar section, repo)", .move),
        .init("group.prev", "first row of this group, or of the one before", .move),
        .init(
            "section.toggle", "collapse / expand a sidebar section: the cursor's, or one by name", .move,
            arguments: "[pinned|scratch|todo|in progress|blocked|review|done|dropped]"
        ),
        .init("task.filter", "filter the current view (typed in the status bar)", .move),
        .init(
            "task.tags", "filter tasks by Obsidian tags (all selected must match; no args opens picker, clear resets)",
            .move, arguments: "[tag...|clear]"
        ),
        .init("filter.clear", "clear the current view's filter", .move),
        .init("task.next", "next task in the sidebar, also while you type (you keep typing in its terminal)", .move),
        .init("task.prev", "previous task in the sidebar, also while you type", .move),
        .init("task.attention", "next task needing you", .move),
        .init("task.pin", "pin / unpin task (in its note)", .move),
        .init("task.back", "back to previous task", .move),
        .init(
            "task.open", "go to the task matching these words; a To Do one becomes In Progress", .move,
            arguments: "<words>"
        ),
        .init("pin.jump", "jump to pinned task", .move, arguments: "<1-9>"),
        .init(
            "cache.keepWarm",
            "keep cache warm: ping the task's agent before its prompt cache expires, until [keepwarm] until (toggle)",
            .move, arguments: "[on|off]"
        ),
        .init("scratch.new", "new scratch conversation: no title, no note", .move, arguments: "[directory]"),
        .init("task.promote", "promote scratch conversation into a task note in place", .move, arguments: "[title]"),
        .init("scratch.close", "close scratch conversation (no note left behind)", .move),
        .init("task.new", "new task: only a title", .move, arguments: "[title]"),
        .init(
            "task.status", "set the task's status in its note (done and dropped close its terminals)", .move,
            arguments: "<done|blocked|in progress|review|todo|dropped>"
        ),
        .init(
            "task.worktree",
            "add a worktree: the agent updates the note, then the worktree, bootstrap and a new agent (again: stop waiting)",
            .move
        ),
        .init(
            "task.review", "review a PR: task, worktree, bootstrap, Kibana, agent; again: next round", .move,
            arguments: "<number>"
        ),
        .init("tasks.refresh", "read every task from pk again", .move),
        .init("kibana.run", "run Kibana for this task in a new tab (pk kbn)", .move),
        .init("resume", "pick up where you left off: the agents to resume, as on launch", .move),
        // Panes & tabs
        .init("pane.left", "focus pane left", .panes),
        .init("pane.right", "focus pane right", .panes),
        .init("pane.up", "focus pane above", .panes),
        .init("pane.down", "focus pane below", .panes),
        .init("pane.split.right", "new pane on the right, with a shell", .panes),
        .init("pane.split.below", "new pane below, with a shell", .panes),
        .init("pane.zoom", "zoom pane: it fills the task's area", .panes),
        .init("pane.close", "close the pane: its tabs join the pane beside it", .panes),
        .init("tab.close", "close the tab", .panes),
        .init("tab.next", "next tab in this pane", .panes),
        .init("tab.prev", "previous tab in this pane", .panes),
        .init("tab.new", "new tab with a shell, in this pane", .panes),
        .init("tab.open", "new tab in this pane: pick a terminal or a web page", .panes),
        .init(
            "tab.agent", "the task's agent: its tab, else the agent closed last (resumed), else a new one", .panes
        ),
        .init("tab.go", "go to tab n of this pane", .panes, arguments: "<n>"),
        .init("tab.diff", "the task's Diff tab: its changes file by file, opened in its work pane", .panes),
        .init(
            "tab.files", "the task's Files tab; with a path, that file (at :line)", .panes, arguments: "[path[:line]]"
        ),
        .init(
            "files.pick", "find a file of the task by name and open it in its Files tab", .panes, arguments: "[words]"
        ),
        .init("note.pick", "pick a note from the vault and open it in a tab (gN)", .panes, arguments: "[words]"),
        .init("note.obsidian", "note tab: open the note in Obsidian", .panes),
        .init("note.copy", "note tab: copy the note's absolute path", .panes),
        .init("note.reload", "note tab: read the note again", .panes),
        .init("note.scroll.down", "note tab: scroll half a page down", .panes),
        .init("note.scroll.up", "note tab: scroll half a page up", .panes),
        .init("note.line.down", "note tab: scroll a few lines down", .panes),
        .init("note.line.up", "note tab: scroll a few lines up", .panes),
        .init("note.scroll.top", "note tab: scroll to the top", .panes),
        .init("note.scroll.bottom", "note tab: scroll to the bottom", .panes),
        .init("viewer.open", "viewer tab: open the file in its macOS app (Preview for an image)", .panes),
        .init("viewer.copy", "viewer tab: copy the file's absolute path", .panes),
        .init("viewer.reload", "viewer tab: read the file again", .panes),
        .init("browser.new", "new tab in this pane with a web page (no address: type one)", .panes, arguments: "[url]"),
        .init("browser.back", "web page: back", .panes),
        .init("browser.forward", "web page: forward", .panes),
        .init("browser.reload", "web page: reload, or stop loading", .panes),
        .init("browser.location", "web page: type an address", .panes),
        .init("browser.zoom.in", "web page: zoom in", .panes),
        .init("browser.zoom.out", "web page: zoom out", .panes),
        .init("browser.zoom.reset", "web page: actual size", .panes),
        .init("browser.external", "web page: open it in your default browser", .panes),
        // Views & overlays
        .init("view", "switch view", .views, arguments: "<tasks|inbox|issues|prs>"),
        .init("view.tasks", "tasks", .views),
        .init("view.inbox", "inbox", .views),
        .init("view.issues", "issues", .views),
        .init("view.prs", "pull requests", .views),
        .init("overlay.pr", "the task's PR read in Heed: open threads, failing checks, green rules (toggle)", .views),
        .init(
            "overlay.item", "open the PR or issue under the cursor; in Tasks, the task's PR page in the panel (toggle)",
            .views
        ),
        .init("pr.page", "the task's PR as GitHub shows it, in a panel over the task (toggle)", .views),
        .init("overlay.help", "keys & states", .views),
        .init("overlay.close", "close overlay", .views),
        .init("pr.task", "jump from a PR to its task", .views),
        .init("jump.back", "back", .views),
        .init(
            "open.browser",
            "open as a web page in a tab: the item under the cursor; in Tasks its PR or issue (a picker when there are both, Kibana when there are none)",
            .views
        ),
        .init("open.repo", "open the repo under the cursor on GitHub, as a web page in a tab", .views),
        .init("links.pick", "pick the task's PR or issue to open in the browser", .views),
        .init("open.reader", "read inbox item, issue or PR", .views),
        .init("inspector.toggle", "collapse / expand the inspector", .views),
        .init("sidebar.toggle", "collapse / expand the tasks sidebar", .views),
        .init(
            "theme.toggle", "light / dark theme: the other one, or the one named (window, terminals, pages)", .views,
            arguments: "[light|dark]"
        ),
        .init("config.edit", "open config.toml in $EDITOR", .views),
        .init("agents.stop", "stop every agent and shell in every pane (with [sessions] persist = \"zmx\")", .views),
        .init("tools.detect", "find git and gh again (login shell PATH, usual places, [tools])", .views),
        .init("app.quit", "quit Heed", .views),
        .init(
            "settings.open", "open Settings, on a section (general, agents, keys)", .views,
            arguments: "[section]"
        ),
        .init("app.activate", "bring Heed's window to the front, as the global shortcut does", .views),
        .init("welcome", "show the getting-started checks again", .views),
        // Modes
        .init("mode.normal", "back to NORMAL", .modes),
        .init("mode.insert", "INSERT into the focused pane", .modes),
        .init("mode.visual", "VISUAL: select, then act", .modes),
        .init("mode.command", "COMMAND line", .modes),
        .init("mode.hint", "HINT: jump to anything", .modes),
        .init("hint.insert", "jump and enter INSERT", .modes),
        .init("command.submit", "run the command line", .modes),
        .init("command.complete", "complete", .modes),
        // Selection
        .init("select.toggle", "toggle row", .selection),
        .init("github.sync", "sync GitHub now", .selection),
        .init("items.start", "start one task from the picked items", .selection),
        .init("items.read", "mark read", .selection),
        .init("items.filter", "cycle the filter chips", .selection),
        .init("issues.repo.next", "next repo in the Issues repo column", .selection),
        .init("issues.repo.prev", "previous repo in the Issues repo column", .selection),
        .init("issues.repo", "show one repo's issues (no name: every repo)", .selection, arguments: "[name]"),
        .init("pr.start", "start a new task from this PR", .selection),
        .init("diff.hunk.next", "Diff tab: next hunk (past the last, the next file's first)", .selection),
        .init("diff.hunk.prev", "Diff tab: previous hunk", .selection),
        .init("diff.file.next", "Diff tab: next file", .selection),
        .init("diff.file.prev", "Diff tab: previous file", .selection),
        .init("diff.page.down", "Diff tab: scroll half a page down", .selection),
        .init("diff.page.up", "Diff tab: scroll half a page up", .selection),
        .init(
            "diff.scope.next", "Diff tab: next scope (uncommitted, all, committed, staged, unstaged)", .selection
        ),
        .init("diff.scope.prev", "Diff tab: previous scope", .selection),
        .init("diff.commit", "Diff tab: show one commit (cycles, newest first)", .selection),
        .init(
            "diff.base", "Diff tab: pick the base branch for All / Committed (no arg opens picker, auto resets)",
            .selection, arguments: "[branch|auto]"
        ),
        .init("diff.split", "Diff tab: side by side / unified", .selection),
        .init(
            "diff.reviewed.toggle",
            "Diff tab: mark the current file reviewed / unreviewed (jumps to next unreviewed)",
            .selection
        ),
        .init("diff.tests.toggle", "Diff tab: hide / show test files", .selection),
        .init("diff.reviewed.hide", "Diff tab: hide / show reviewed files", .selection),
        .init(
            "diff.reviewed.folder", "Diff tab: mark every file in a folder reviewed (or unmark when all are)",
            .selection, arguments: "<path>"
        ),
        .init("diff.reviewed.clear", "Diff tab: clear all reviewed marks for this task", .selection),
        .init("diff.ask", "Diff tab: ask the agent about this line (typed into its pane, unsent)", .selection),
        .init("diff.copy", "Diff tab: copy path:line", .selection),
        .init("diff.edit", "Diff tab: open the file in the Files tab, at that line", .selection),
        .init("diff.refresh", "Diff tab: read the diff again", .selection),
        .init("files.down", "Files tab: next row of the tree or the results", .selection),
        .init("files.up", "Files tab: previous row of the tree or the results", .selection),
        .init("files.open", "Files tab: open the file or match, or unfold the folder", .selection),
        .init("files.fold", "Files tab: fold the folder, or go up to the one you are in", .selection),
        .init("files.page.down", "Files tab: scroll the file half a page down", .selection),
        .init("files.page.up", "Files tab: scroll the file half a page up", .selection),
        .init("files.top", "Files tab: the top of the file", .selection),
        .init("files.bottom", "Files tab: the end of the file", .selection),
        .init("files.search", "Files tab: find in files (type the words; ripgrep, literal)", .selection),
        .init("files.mode", "Files tab: switch the left side between the tree and the search results", .selection),
        .init("files.match.next", "Files tab: next search match, across files", .selection),
        .init("files.match.prev", "Files tab: previous search match", .selection),
        .init("files.ask", "Files tab: ask the agent about this line (typed into its pane, unsent)", .selection),
        .init("files.copy", "Files tab: copy path:line", .selection),
        .init("files.refresh", "Files tab: read the file list and the file again", .selection),
    ]

    public static let byName: [String: CommandSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    public static func spec(_ name: String) -> CommandSpec? { byName[name] }

    /// Matches canonical commands and `:` aliases (`CommandAliases.all`) against `query`, ranked:
    /// exact name, name prefix, name substring, summary substring — deduplicated per underlying action so typing
    /// `:rev` shows `review <number>` once (and Tab completes it cleanly).
    public static func complete(_ prefix: String) -> [CommandSpec] {
        let query = prefix.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }

        var candidates: [(spec: CommandSpec, actionKey: String)] = []
        candidates.reserveCapacity(CommandAliases.all.count + all.count)
        for alias in CommandAliases.all {
            if let target = byName[alias.target] {
                candidates.append((alias.spec(for: target), alias.actionKey))
            }
        }
        for spec in all {
            candidates.append((spec, "\(spec.name)|"))
        }

        var tiers: [[(spec: CommandSpec, actionKey: String)]] = [[], [], [], []]
        for candidate in candidates {
            let name = candidate.spec.name.lowercased()
            if name == query {
                tiers[0].append(candidate)
            } else if name.hasPrefix(query) {
                tiers[1].append(candidate)
            } else if name.contains(query) {
                tiers[2].append(candidate)
            } else if candidate.spec.summary.lowercased().contains(query) {
                tiers[3].append(candidate)
            }
        }

        var seen: Set<String> = []
        var result: [CommandSpec] = []
        for tier in tiers {
            for candidate in tier where seen.insert(candidate.actionKey).inserted {
                result.append(candidate.spec)
            }
        }
        return result
    }
}
