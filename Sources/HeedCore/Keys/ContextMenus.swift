/// One line of a right-click menu: a command, with a short label. The menu shows the command's key beside it.
public struct MenuItem: Equatable, Sendable {
    public let title: String
    public let command: CommandInvocation
    public var enabled: Bool
    /// A check mark: the item is what the thing already is (the task's status).
    public var checked: Bool

    public init(_ title: String, _ command: CommandInvocation, enabled: Bool = true, checked: Bool = false) {
        self.title = title
        self.command = command
        self.enabled = enabled
        self.checked = checked
    }

    /// What to type for it when no key is bound: `:status todo`.
    public var typed: String {
        let name = switch command.name {
        case "task.status": "status"
        case "task.tags": "tag"
        case "task.promote": "promote"
        case "scratch.close": "close"
        case "cache.keepWarm": "keepwarm"
        default: command.name
        }
        return ":" + ([name] + command.arguments).joined(separator: " ")
    }

    /// The keys among `bindings` that run this item's command. A status matches by what it names, so a binding to
    /// `task.status wip` is In Progress's key as much as `task.status in-progress` is.
    public func keys(in bindings: [(keys: [KeyStroke], command: String)]) -> [[KeyStroke]] {
        bindings.filter { Self.same(CommandInvocation(parsing: $0.command), command) }.map(\.keys)
    }

    private static func same(_ bound: CommandInvocation, _ command: CommandInvocation) -> Bool {
        guard bound.name == command.name else { return false }
        guard command.name == "task.status" else { return bound.arguments == command.arguments }
        let status = TaskStatus.named(command.arguments.joined(separator: " "))
        return status != nil && TaskStatus.named(bound.arguments.joined(separator: " ")) == status
    }
}

public enum MenuEntry: Equatable, Sendable {
    /// The thing the menu is about, greyed at the top.
    case header(String)
    case item(MenuItem)
    /// A titled list of entries that opens beside the menu ("Status").
    case submenu(String, [MenuEntry])
    case separator
}

/// The right-click menus, from plain facts about what was clicked. Every item runs a command that has a key or a `:`
/// name, so a menu never does anything the keyboard cannot.
public enum ContextMenus {
    /// The statuses in the order of the sidebar's sections and the Kanban's columns; the two that end a task last.
    public static let statusOrder: [TaskStatus] = [.toDo, .inProgress, .blocked, .readyForReview, .done, .dropped]

    /// Keep cache warm on a task's menu: whether it is on, and whether its agent has a live cache to keep.
    public struct KeepWarmItem: Equatable, Sendable {
        public let on: Bool
        public let cacheLive: Bool

        public init(on: Bool, cacheLive: Bool) {
            self.on = on
            self.cacheLive = cacheLive
        }
    }

    /// A task in the sidebar or the rail: its title, its contextual helper actions (PR page, Add worktree, Run Kibana,
    /// Keep cache warm, Pin/Unpin, Filter by tag), then Status. A scratch row offers Promote to task…, Add worktree…,
    /// Keep cache warm and Close…. The menu selects the task first, so every command acts on the clicked row and shows
    /// its key.
    public static func task(
        _ task: WorkTask, keepWarm: KeepWarmItem? = nil, activeTags: TagFilter = TagFilter()
    ) -> [MenuEntry] {
        // Greyed without a live cache: there is nothing to keep, and a ping would rebuild it at full price.
        let warm: [MenuEntry] = keepWarm.map { item in
            [.item(MenuItem(
                "Keep cache warm", CommandInvocation(name: "cache.keepWarm"), enabled: item.on || item.cacheLive,
                checked: item.on
            ))]
        } ?? []
        if task.isScratch {
            let worktree: [MenuEntry] = task.worktree == nil ? [.item(MenuItem(
                "Add worktree…", CommandInvocation(name: "task.worktree")
            ))] : []
            return [.header(task.title), .item(MenuItem("Promote to task…", CommandInvocation(name: "task.promote")))]
                + worktree + warm
                + [.separator, .item(MenuItem("Close…", CommandInvocation(name: "task.status", arguments: ["done"])))]
        }
        var entries: [MenuEntry] = [.header(task.title)]
        if task.pull != nil {
            entries.append(.item(MenuItem("Pull request", CommandInvocation(name: "overlay.item"))))
        }
        if task.worktree == nil, !task.status.endsTask {
            entries.append(.item(MenuItem("Add worktree", CommandInvocation(name: "task.worktree"))))
        }
        if !task.running, !task.status.endsTask {
            entries.append(.item(MenuItem("Run Kibana", CommandInvocation(name: "kibana.run"))))
        }
        entries += warm
        if task.pinned || !task.status.endsTask {
            entries.append(.item(MenuItem(task.pinned ? "Unpin" : "Pin", CommandInvocation(name: "task.pin"))))
        }
        if task.tags.count == 1, let tag = task.tags.first {
            entries.append(.item(MenuItem(
                "Filter by #\(tag)",
                CommandInvocation(name: "task.tags", arguments: [tag]),
                checked: activeTags.contains(tag)
            )))
        } else if task.tags.count > 1 {
            entries.append(.submenu("Filter by tag", task.tags.map { tag in
                .item(MenuItem(
                    "#\(tag)",
                    CommandInvocation(name: "task.tags", arguments: [tag]),
                    checked: activeTags.contains(tag)
                ))
            }))
        }
        entries.append(.submenu("Status", statuses(current: task.status)))
        return entries
    }

    /// Right-clicking the sidebar header, Scratch section header, or empty space below the rows.
    public static func sidebar(activeTags: TagFilter = TagFilter()) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .item(MenuItem("New scratch chat", CommandInvocation(name: "scratch.new"))),
            .item(MenuItem("New task…", CommandInvocation(name: "task.new"))),
            .separator,
            .item(MenuItem("Filter by tags…", CommandInvocation(name: "task.tags"))),
        ]
        if !activeTags.isEmpty {
            entries.append(.item(MenuItem(
                "Clear tag filter", CommandInvocation(name: "task.tags", arguments: ["clear"])
            )))
        }
        return entries
    }

    /// Right-clicking a file in the Diff tab's file tree.
    public static func diffFile(
        name: String, reviewed: Bool, hideTests: Bool, hideReviewed: Bool, anyReviewed: Bool,
        grouped: Bool = true
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .header(name),
            .item(MenuItem(
                reviewed ? "Mark as unreviewed" : "Mark as reviewed",
                CommandInvocation(name: "diff.reviewed.toggle"),
                checked: reviewed
            )),
            .item(MenuItem("Open file", CommandInvocation(name: "diff.edit"))),
            .separator,
            .item(MenuItem(
                "Group by plugin & layer", CommandInvocation(name: "diff.group.toggle"), checked: grouped
            )),
            .item(MenuItem(
                "Hide test files", CommandInvocation(name: "diff.tests.toggle"), checked: hideTests
            )),
            .item(MenuItem(
                "Hide reviewed files", CommandInvocation(name: "diff.reviewed.hide"), checked: hideReviewed
            )),
        ]
        if anyReviewed {
            entries.append(.separator)
            entries.append(.item(MenuItem(
                "Clear all reviewed", CommandInvocation(name: "diff.reviewed.clear")
            )))
        }
        return entries
    }

    /// Right-clicking a folder in the Diff tab's file tree.
    public static func diffFolder(
        path: String, label: String, allReviewed: Bool, hideTests: Bool, hideReviewed: Bool, anyReviewed: Bool,
        grouped: Bool = true
    ) -> [MenuEntry] {
        var entries: [MenuEntry] = [
            .header(label),
            .item(MenuItem(
                allReviewed ? "Unmark folder" : "Mark folder reviewed",
                CommandInvocation(name: "diff.reviewed.folder", arguments: [path]),
                checked: allReviewed
            )),
            .separator,
            .item(MenuItem(
                "Group by plugin & layer", CommandInvocation(name: "diff.group.toggle"), checked: grouped
            )),
            .item(MenuItem(
                "Hide test files", CommandInvocation(name: "diff.tests.toggle"), checked: hideTests
            )),
            .item(MenuItem(
                "Hide reviewed files", CommandInvocation(name: "diff.reviewed.hide"), checked: hideReviewed
            )),
        ]
        if anyReviewed {
            entries.append(.separator)
            entries.append(.item(MenuItem(
                "Clear all reviewed", CommandInvocation(name: "diff.reviewed.clear")
            )))
        }
        return entries
    }

    /// Every status pk knows, the task's own checked. Done and Dropped ask first, hence the ellipsis.
    static func statuses(current: TaskStatus) -> [MenuEntry] {
        statusOrder.flatMap { status -> [MenuEntry] in
            let item = MenuItem(
                status.endsTask ? "\(status)…" : status.rawValue,
                CommandInvocation(name: "task.status", arguments: [shortName(status)]),
                checked: status == current
            )
            return status == .done ? [.separator, .item(item)] : [.item(item)]
        }
    }

    /// The name `:status` takes for it, as the default keys use them.
    static func shortName(_ status: TaskStatus) -> String {
        switch status {
        case .toDo: "todo"
        case .inProgress: "in-progress"
        case .readyForReview: "review"
        default: status.rawValue.lowercased()
        }
    }
}
