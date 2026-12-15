import HeedCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let fullHeightSidebar = model.view == .tasks && !model.sidebarCollapsed
        VStack(spacing: 0) {
            if !fullHeightSidebar {
                TitleBar(embeddedInWorkspace: false).shotRegion(.titleBar)
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    switch model.view {
                    case .tasks:
                        if model.sidebarCollapsed {
                            TaskRail().shotRegion(.rail)
                            workspaceContent(windowWidth: geometry.size.width)
                        } else {
                            let width = geometry.size.width < 1000 ? min(model.sidebarWidth, 260) : model.sidebarWidth
                            Sidebar(width: width).shotRegion(.sidebar)
                                .overlay(alignment: .trailing) {
                                    ColumnEdge(width: width) { model.resizeSidebar(to: $0, done: $1) }.offset(x: 3)
                                }
                                // Above the center, so the edge's outer half takes the mouse too.
                                .zIndex(1)
                            VStack(spacing: 0) {
                                TitleBar(embeddedInWorkspace: true).shotRegion(.titleBar)
                                workspaceContent(windowWidth: geometry.size.width)
                            }
                        }
                    case .inbox:
                        InboxView()
                    case .issues:
                        IssuesView()
                    case .prs:
                        PullRequestsView()
                    }
                }
            }
            StatusBar().shotRegion(.statusBar)
        }
        .background(Theme.bg)
        .overlay {
            if model.overlay == .pr { PullOverlayView().shotRegion(.reader).padding(.top, 44).padding(.bottom, 28) }
        }
        .overlay { PullPagePanel().padding(.top, 44).padding(.bottom, 28) }
        .overlay {
            if model.reader != nil { ReaderView().shotRegion(.reader).padding(.top, 44).padding(.bottom, 28) }
        }
        .overlay {
            if model.issueReader != nil { IssueReaderView().shotRegion(.reader).padding(.top, 44).padding(.bottom, 28) }
        }
        .overlay {
            if let form = model.newTask { NewTaskView(form: form) }
        }
        .overlay {
            if model.resume != nil { ResumeView() }
        }
        .overlay {
            if let picker = model.linkPicker { LinkPickerView(picker: picker) }
        }
        .overlay {
            if let picker = model.notePicker { NotePickerView(picker: picker) }
        }
        .overlay {
            if let picker = model.tagPicker { TagPickerView(picker: picker) }
        }
        .overlay {
            if let picker = model.diffBasePicker { DiffBasePickerView(picker: picker) }
        }
        .overlay {
            if let finder = model.fileFinder { FileFinderView(finder: finder) }
        }
        .overlay {
            if let picker = model.tabPicker { TabPickerView(picker: picker) }
        }
        .overlay {
            if let confirmation = model.confirmation { ConfirmationView(confirmation: confirmation) }
        }
        .overlay {
            if model.firstRun != nil { FirstRunView() }
        }
        .overlay {
            if model.overlay == .help { HelpOverlay() }
        }
        .overlay(alignment: .bottom) {
            if model.mode == .command { CommandLineView().padding(.bottom, 28) }
        }
        .overlay(alignment: .bottom) {
            LeaderHints().padding(.bottom, 28)
        }
        // After the overlays, so the dialogs inherit it too.
        .foregroundStyle(Theme.fg)
        .ignoresSafeArea()
        .onAppear {
            let open = openSettings
            model.openSettings = { open() }
            let reopen = openWindow
            model.reopenWindow = { reopen(id: "main") }
        }
    }

    @ViewBuilder
    private func workspaceContent(windowWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            CenterArea().shotRegion(.center)
            // The inspector gives way first on narrow windows; `zi` hides it outright.
            if model.inspectorVisible, windowWidth >= 1180 {
                Inspector().shotRegion(.inspector)
                    .overlay(alignment: .leading) {
                        ColumnEdge(width: model.inspectorWidth, growsLeft: true) {
                            model.resizeInspector(to: $0, done: $1)
                        }
                        .offset(x: -3)
                    }
                    .zIndex(1)
            }
        }
    }
}

struct TitleBar: View {
    @Environment(AppModel.self) private var model
    var embeddedInWorkspace = false
    @State private var leftWidth: CGFloat = 0
    @State private var rightWidth: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < (embeddedInWorkspace ? 760 : 1180)
            if embeddedInWorkspace {
                HStack(spacing: 12) {
                    crumb
                    Spacer(minLength: 8)
                    HStack(spacing: compact ? 10 : 12) {
                        status(compact: compact)
                        ActivityBellButton()
                        TitleBarToggle(
                            systemImage: "sidebar.right",
                            active: model.inspectorVisible,
                            label: "Toggle inspector",
                            key: "zi"
                        ) { model.toggleInspector() }
                    }
                    .fixedSize()
                }
                .frame(maxHeight: .infinity)
            } else {
                let width = geometry.size.width
                let gap: CGFloat = 24
                let centred = width - 2 * max(leftWidth, rightWidth) - 2 * gap
                let between = width - leftWidth - rightWidth - 2 * gap
                ZStack {
                    HStack(spacing: 0) {
                        HStack(spacing: 6) {
                            // Room for the window's own traffic lights.
                            Color.clear.frame(width: 60, height: 1)
                            if model.view == .tasks {
                                TitleBarToggle(
                                    systemImage: "sidebar.left",
                                    active: !model.sidebarCollapsed,
                                    label: "Toggle sidebar",
                                    key: "zs"
                                ) { model.toggleSidebar() }
                            } else {
                                views(compact: compact)
                            }
                        }
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leftWidth = $0 }
                        Spacer(minLength: 0)
                        HStack(spacing: compact ? 10 : 12) {
                            status(compact: compact)
                            if model.view == .tasks {
                                ActivityBellButton()
                                TitleBarToggle(
                                    systemImage: "sidebar.right",
                                    active: model.inspectorVisible,
                                    label: "Toggle inspector",
                                    key: "zi"
                                ) { model.toggleInspector() }
                            }
                        }
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rightWidth = $0 }
                    }
                    if centred >= 160 {
                        crumb.frame(maxWidth: centred)
                    } else if between >= 80 {
                        crumb.frame(maxWidth: between)
                            .offset(x: (leftWidth - rightWidth) / 2)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .font(Theme.ui(12))
        .foregroundStyle(Theme.fg2)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(embeddedInWorkspace ? Theme.pane : Theme.bg2)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    @ViewBuilder private func status(compact: Bool) -> some View {
        syncStatus
        if model.blockedCount > 0 {
            statusButton(state: .blocked, count: model.blockedCount, label: "blocked", compact: compact)
        }
        if model.askingCount > 0 {
            statusButton(state: .asking, count: model.askingCount, label: "asking", compact: compact)
        }
        if model.doneCount > 0 {
            statusButton(state: .done, count: model.doneCount, label: "done", compact: compact)
        }
    }

    private func statusButton(state: AgentState, count: Int, label: String, compact: Bool) -> some View {
        Button { model.jumpToAgent(state: state) } label: {
            Label {
                Text(compact ? "\(count)" : "\(count) \(label)").fixedSize()
            } icon: {
                StateGlyph(state: state)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help("Jump to next \(label) agent (ga)")
    }

    /// Unread inbox items; PRs that need you.
    private func badge(_ view: AppView) -> Int {
        switch view {
        case .inbox: model.github.inbox.count(where: \.unread)
        case .prs: model.github.pullsNeedingAttention
        default: 0
        }
    }

    @ViewBuilder private var syncStatus: some View {
        if model.view == .inbox || model.view == .issues || model.view == .prs {
            Group {
                if model.syncing {
                    Text("syncing…")
                } else if model.github.status.isOffline {
                    Text("offline").foregroundStyle(Theme.block)
                } else if let synced = model.github.syncedAt {
                    if case let .partial(hidden, _) = model.github.status {
                        Text("synced \(Clock.relative(synced)) · \(hidden) hidden")
                            .help("Items in orgs the gh token is not authorized for (SAML).")
                    } else {
                        Text("synced \(Clock.relative(synced))")
                    }
                }
            }
            .foregroundStyle(Theme.fg3)
            .fixedSize()
        }
    }

    /// What you are looking at: the task's worktree, title and PR, or the PR or issue under the cursor (or open in a
    /// reader).
    @ViewBuilder private var crumb: some View {
        if let context = model.titleContext {
            HStack(spacing: 6) {
                // The repo and the branch or number stay whole; the title gives way.
                if let lead = context.lead {
                    Text(lead).font(Theme.mono(12)).foregroundStyle(Theme.fg2).fixedSize()
                    Text("/").font(Theme.mono(12)).foregroundStyle(Theme.dim).fixedSize()
                }
                Text(context.main)
                    .font(Theme.ui(13, weight: .medium))
                    .foregroundStyle(Theme.fg)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let detail = context.detail {
                    Text(detail)
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.fg3)
                        .truncationMode(.tail)
                }
            }
            .lineLimit(1)
            .clipped()
        }
    }

    /// The views as names with their key (`Inbox 7 gm`); narrow windows drop the keys, never the names.
    private func views(compact: Bool) -> some View {
        viewTabs(compact: compact).shotRegion(.viewTabs)
    }

    private func viewTabs(compact: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(AppView.allCases.enumerated()), id: \.element) { index, view in
                // A hairline between views: separate without boxing them in.
                if index > 0 { Theme.line.frame(width: 1, height: 14) }
                ViewTab(
                    view: view,
                    active: model.view == view,
                    count: badge(view),
                    key: compact ? nil : model.keyCap(for: view.command)
                )
                .onTapGesture { model.perform(CommandInvocation(name: view.command)) }
            }
        }
    }
}

private struct ActivityBellButton: View {
    @Environment(AppModel.self) private var model
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        let items = model.activityItems
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: items.isEmpty ? "bell" : "bell.badge")
                    .font(.system(size: 12.5))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(items.isEmpty ? Theme.fg3 : Theme.busy, items.isEmpty ? Theme.fg3 : Theme.fg2)
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(Theme.mono(11, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                }
            }
            .padding(.horizontal, items.isEmpty ? 6 : 7)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(open || hovered ? Theme.selected : (items.isEmpty ? .clear : Theme.chip))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(items.isEmpty ? "What's new — all caught up" : "What's new (\(items.count) items)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ActivityPopover(items: items) { item in
                open = false
                model.openActivity(item)
            } markAllRead: {
                model.markAllActivityRead()
                open = false
            }
        }
    }
}

private struct ActivityPopover: View {
    let items: [ActivityItem]
    let open: (ActivityItem) -> Void
    let markAllRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("What's new")
                    .font(Theme.ui(12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                if !items.isEmpty {
                    Button("Mark all read", action: markAllRead)
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.fg2)
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

            if items.isEmpty {
                VStack(spacing: 4) {
                    Text("All caught up")
                        .font(Theme.ui(13, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                    Text("Waiting agents and new PR activity on your tasks appear here.")
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.fg3)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            ActivityRow(item: item) { open(item) }
                            Theme.line.opacity(0.6).frame(height: 1)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 360)
        .background(Theme.bg2)
    }
}

private struct ActivityRow: View {
    let item: ActivityItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                glyph.padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.taskTitle)
                            .font(Theme.ui(12.5, weight: .medium))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let at = item.at, at > .distantPast {
                            Text(Clock.relative(at))
                                .font(Theme.mono(10.5))
                                .foregroundStyle(Theme.fg3)
                                .fixedSize()
                        }
                    }
                    Text(item.summary)
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.fg2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? Theme.selected : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovered = $0 }
    }

    @ViewBuilder private var glyph: some View {
        switch item.kind {
        case .agentBlocked: StateGlyph(state: .blocked, size: 12)
        case .agentAsking: StateGlyph(state: .asking, size: 12)
        case .agentDone: StateGlyph(state: .done, size: 12)
        case .prApproved:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.done)
        case .prChangesRequested:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.block)
        case .prCommented:
            Image(systemName: "bubble.left.fill").font(.system(size: 11)).foregroundStyle(Theme.busy)
        case .prFailing:
            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.err)
        case .prConflicted:
            Image(systemName: "arrow.triangle.merge").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.err)
        }
    }
}

struct TitleBarToggle: View {
    let systemImage: String
    let active: Bool
    let label: String
    let key: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundStyle(active ? Theme.fg2 : Theme.fg3)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovered ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("\(label) (\(key))")
    }
}

private struct ViewTab: View {
    let view: AppView
    let active: Bool
    let count: Int
    let key: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(view.title).foregroundStyle(active ? Theme.fg : Theme.fg2)
            if count > 0 { Text("\(count)").foregroundStyle(Theme.block) }
            if let key {
                Text(key)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.fg3)
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.keyCapBorder))
            }
        }
        .font(Theme.ui(12.5, weight: active ? .semibold : .regular))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, key == nil ? 7 : 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Theme.selected : .clear))
        .contentShape(Rectangle())
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Text(model.mode.label)
                .font(Theme.mono(11.5, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(maxHeight: .infinity)
                .background(Theme.modeColor(model.mode))
            if model.filtering {
                filterLine
            } else {
                if let branch = model.currentTask?.branch {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
                        Text(branch)
                    }
                    .padding(.horizontal, 12)
                }
                if let flash = model.flash {
                    HStack(spacing: 6) {
                        if flash.hasSuffix("…") || flash.hasSuffix("...") {
                            Spinner(size: 10, color: Theme.block)
                        }
                        Text(flash).foregroundStyle(Theme.block).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 12)
                } else if let problem = model.configProblems.first {
                    Text("config.toml: \(problem.description)").foregroundStyle(Theme.err).lineLimit(1).padding(
                        .horizontal,
                        12
                    )
                } else if let problem = model.keyProblems.first {
                    Text("config: \(problem.description)").foregroundStyle(Theme.err).padding(.horizontal, 12)
                } else if let problem = model.tools?.problems.first {
                    Text(problem).foregroundStyle(Theme.err).lineLimit(1).truncationMode(.middle).padding(
                        .horizontal,
                        12
                    )
                }
            }
            Spacer()
            Text(model.pendingKeys).foregroundStyle(Theme.fg).padding(.horizontal, 12)
            Text(hints).foregroundStyle(Theme.fg3).lineLimit(1).truncationMode(.head).padding(.horizontal, 12)
            Text(position).foregroundStyle(Theme.fg2).padding(.horizontal, 12)
        }
        .font(Theme.mono(11.5))
        .frame(height: 28)
        .background(Theme.bg2)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    private var position: String {
        switch model.view {
        case .inbox, .issues, .prs:
            let count = model.itemIDs(model.view).count
            return "\(count == 0 ? 0 : model.cursor(in: model.view) + 1)/\(count)"
        case .tasks: return "\(model.list.ordered.isEmpty ? 0 : model.cursor + 1)/\(model.list.ordered.count)"
        }
    }

    /// `/` types here, whichever view it filters; the view's pill mirrors it.
    private var filterLine: some View {
        HStack(spacing: 0) {
            Text("/").foregroundStyle(Theme.ask)
            Text(model.filter(for: model.view)).foregroundStyle(Theme.fg)
            Rectangle().fill(Theme.fg).frame(width: 7, height: 14)
            Text(
                "  \(model.view.title.lowercased()) · \(model.filterMatches) match\(model.filterMatches == 1 ? "" : "es")"
            )
            .foregroundStyle(Theme.fg3)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
    }

    /// The keys that matter right now: in a dialog, a reader, a list or a Diff tab. Plain NORMAL and INSERT have
    /// none: `?` and ⌘/ list them.
    private var hints: String {
        switch model.mode {
        case let .normal where model.confirmation.map { !$0.alternatives.isEmpty } == true:
            "y or ↩ \(model.confirmation?.accept.lowercased() ?? "confirm") · "
                + (model.confirmation?.alternatives ?? []).map { "\($0.key) \($0.label.lowercased())" }
                .joined(separator: " · ")
                + " · ⎋ \(model.confirmation?.cancel.lowercased() ?? "cancel")"
        case .normal where model.confirmation != nil: "y or ↩ confirm · n, ⎋ or q cancel"
        case .normal where model.newTask != nil: "type a title · ↩ create · ⎋ cancel"
        case .normal where model.filtering: "words match anywhere · ⌃w word · ⌃u clear · ↩ keep · ⎋ clear"
        case .normal where model.issueReader != nil: "s new task · gB browser · ⎋ back"
        case .normal where model.reader != nil || model.overlay == .pr:
            "\(model.keyText(for: "pr.start")) new task · gS task · gB browser · ⎋ back"
        case .normal where model.overlay == .pullPage:
            "⎋ or \(model.keyText(for: "overlay.item")) close · i or click to type in the page · j k next task's PR · ⌘R reload"
        case .normal where model.view == .inbox: "↩ read · space pick · v range · s new task · x mark read · t unread/all · / filter"
        case .normal where model.view == .issues: "↩ read · space pick · s new task · t filter · ⇥ repo · / filter"
        case .normal where model.view == .prs: "↩ open · v select · gS task · r sync"
        case .normal where model.focusedDiffPane != nil:
            "j k file · x reviewed · T tests · zg group · ⇥ scope · t split · a ask · y copy · e open · r refresh"
        case .normal, .insert: ""
        case .visual where model.view == .inbox:
            "\(model.pickedIDs(model.view).count) selected · space toggle · s new task · x read · ⎋ cancel"
        case .visual where model.view == .issues:
            "\(model.pickedIDs(model.view).count) selected · space toggle · s new task · ⎋ cancel"
        case .visual: "\(model.pickedIDs(model.view).count) selected · space toggle · ⎋ cancel"
        case .command: "⇥ complete · ↩ run · ⎋ cancel"
        case .hint: "type a label · ⎋ cancel"
        }
    }
}

/// Key notation as key-cap text: `<C-w>v` reads `⌃w v`.
enum KeyCapText {
    static func of(_ notation: String) -> String {
        guard let strokes = try? KeyNotation.parse(notation) else { return notation }
        return of(strokes)
    }

    /// Runs of plain characters share a cap (`gg`, `'1`); a modified or named key stands alone (`⌃w v`).
    static func of(_ strokes: [KeyStroke]) -> String {
        var parts: [String] = []
        var previousPlain = false
        for stroke in strokes {
            let plain = stroke.modifiers.isEmpty && !stroke.isNamed
            if plain, previousPlain {
                parts[parts.count - 1] += stroke.glyph
            } else {
                parts.append(stroke.glyph)
            }
            previousPlain = plain
        }
        return parts.joined(separator: " ")
    }
}

struct CommandLineView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.commandCompletions, id: \.name) { spec in
                HStack {
                    Text(spec.name).font(Theme.mono(12)).fixedSize()
                    if let args = spec.arguments {
                        Text(args).font(Theme.mono(12)).foregroundStyle(Theme.fg3).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Text(spec.summary)
                        .font(Theme.ui(11.5))
                        .foregroundStyle(Theme.fg3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            HStack(spacing: 0) {
                Text(":").foregroundStyle(Theme.ask)
                Text(model.commandText)
                Rectangle().fill(Theme.fg).frame(width: 7, height: 15)
                Spacer()
            }
            .font(Theme.mono(13))
            .padding(12)
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg2))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.5), radius: 20).shotRegion(.commandLine)
    }
}

/// Asks before anything destructive: what will happen, what is kept and why; y or ↩ goes ahead, n, ⎋ or q does not.
struct ConfirmationView: View {
    @Environment(AppModel.self) private var model
    let confirmation: AppModel.Confirmation

    var body: some View {
        ZStack {
            Theme.scrim.opacity(0.5)
            VStack(alignment: .leading, spacing: 14) {
                Text(confirmation.title).font(Theme.ui(15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(confirmation.lines, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("·").foregroundStyle(confirmation.destructive ? Theme.err : Theme.fg3)
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(Theme.ui(12.5))
                .foregroundStyle(Theme.fg2)
                if !confirmation.kept.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Kept").font(Theme.ui(11, weight: .semibold)).tracking(0.6).foregroundStyle(Theme.fg3)
                        ForEach(confirmation.kept, id: \.self) { line in
                            Text(line).font(Theme.mono(11.5)).foregroundStyle(Theme.block)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack(spacing: 10) {
                    Spacer()
                    // Cancelling that does what accepting does (Keep) needs no button of its own; ⎋ still works.
                    if confirmation.cancel != confirmation.accept {
                        HStack(spacing: 6) {
                            Text(confirmation.cancel)
                            KeyCap(text: "n")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                        .contentShape(Rectangle())
                        .onTapGesture { model.cancelConfirmation() }
                    }
                    ForEach(confirmation.alternatives, id: \.key) { alternative in
                        HStack(spacing: 6) {
                            Text(alternative.label)
                            KeyCap(text: alternative.key)
                        }
                        .foregroundStyle(alternative.destructive ? Theme.err : Theme.fg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(alternative.destructive ? Theme.err.opacity(0.6) : Theme.line))
                        .contentShape(Rectangle())
                        .onTapGesture { model.chooseAlternative(alternative.key) }
                    }
                    HStack(spacing: 6) {
                        Text(confirmation.accept).fontWeight(.semibold)
                        KeyCap(text: "↩")
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(confirmation.destructive ? Theme.err : Theme.inverse))
                    .contentShape(Rectangle())
                    .onTapGesture { model.acceptConfirmation() }
                }
                .font(Theme.ui(12.5))
            }
            .padding(22)
            .frame(width: 480)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30).shotRegion(.confirm)
        }
    }
}

/// `gB` with several places to go: the task's PR and issues, numbered.
struct LinkPickerView: View {
    @Environment(AppModel.self) private var model
    let picker: LinkPicker

    var body: some View {
        ZStack {
            Theme.scrim.opacity(0.5)
                .onTapGesture { model.cancelLinkPicker() }
            VStack(alignment: .leading, spacing: 0) {
                Text(picker.title).font(Theme.ui(15, weight: .semibold)).padding(18)
                ForEach(Array(picker.links.enumerated()), id: \.element) { index, link in
                    HStack(spacing: 10) {
                        Text(index < 9 ? "\(index + 1)" : " ").font(Theme.mono(11)).foregroundStyle(Theme.fg3)
                            .frame(width: 12)
                        Image(systemName: icon(link)).font(.system(size: 10)).foregroundStyle(Theme.fg3)
                        Text(link.label).font(Theme.mono(12.5, weight: .semibold))
                        Text(title(link)).font(Theme.ui(12.5)).foregroundStyle(Theme.fg2).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(state(link)).font(Theme.mono(11)).foregroundStyle(Theme.fg3)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(index == picker.cursor ? Theme.bg3 : .clear)
                    .overlay(alignment: .leading) { if index == picker.cursor { Theme.block.frame(width: 2) } }
                    .contentShape(Rectangle())
                    .onTapGesture { model.open(link, browser: true) }
                }
                HStack(spacing: 14) {
                    hint("1–9", "open")
                    hint("j k ↩", "move, open")
                    hint("a", "open all")
                    hint("⎋", "close")
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .frame(width: 560, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
            .shotRegion(.picker)
        }
    }

    private func icon(_ link: TaskLink) -> String {
        switch link {
        case .pull: "arrow.triangle.pull"
        case .issue: "smallcircle.filled.circle"
        case .repo: "folder"
        }
    }

    private func title(_ link: TaskLink) -> String {
        switch link {
        case let .pull(ref): model.github.pull(ref)?.title ?? ""
        case let .issue(ref): model.issue(for: ref)?.title ?? ""
        case .repo: ""
        }
    }

    private func state(_ link: TaskLink) -> String {
        switch link {
        case let .pull(ref): model.github.pull(ref).map { $0.state.rawValue.lowercased() } ?? ""
        case let .issue(ref): model.issueInfo[ref].map { $0.closed ? "closed" : "open" } ?? ""
        case .repo: ""
        }
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: keys)
            Text(text).font(Theme.ui(11.5)).foregroundStyle(Theme.fg3)
        }
    }
}

/// `⌘T`: what the new tab shows, one key each.
struct TabPickerView: View {
    @Environment(AppModel.self) private var model
    let picker: NewTabPicker

    var body: some View {
        ZStack {
            Theme.scrim.opacity(0.5)
                .onTapGesture { model.cancelTabPicker() }
            VStack(alignment: .leading, spacing: 0) {
                Text("New tab").font(Theme.ui(15, weight: .semibold)).padding(18)
                ForEach(NewTabPicker.Kind.allCases, id: \.self) { kind in
                    HStack(spacing: 10) {
                        KeyCap(text: kind.key)
                        Image(systemName: Self.icon(kind))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.fg3).frame(width: 16)
                        Text(kind.label).font(Theme.ui(13))
                        Spacer(minLength: 8)
                        if kind == picker.last { Text("↩").font(Theme.mono(11)).foregroundStyle(Theme.fg3) }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(kind == picker.last ? Theme.bg3 : .clear)
                    .overlay(alignment: .leading) { if kind == picker.last { Theme.block.frame(width: 2) } }
                    .contentShape(Rectangle())
                    .onTapGesture { model.openTab(kind) }
                }
                HStack(spacing: 5) {
                    KeyCap(text: "⎋")
                    Text("close").font(Theme.ui(11.5)).foregroundStyle(Theme.fg3)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .frame(width: 320, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
            .shotRegion(.picker)
        }
    }

    private static func icon(_ kind: NewTabPicker.Kind) -> String {
        switch kind {
        case .page: "globe"
        case .note: "doc.text"
        case .files: "folder"
        case .terminal: "terminal"
        }
    }
}

/// `gN` / `:note`: fuzzy search over vault notes.
struct NotePickerView: View {
    @Environment(AppModel.self) private var model
    let picker: NotePicker

    var body: some View {
        ZStack {
            Theme.scrim.opacity(0.5)
                .onTapGesture { model.cancelNotePicker() }
            VStack(alignment: .leading, spacing: 0) {
                // Query input row.
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 13))
                        .foregroundStyle(Theme.fg3)
                    if picker.query.isEmpty {
                        Text("Note…").font(Theme.mono(13)).foregroundStyle(Theme.fg3)
                    } else {
                        Text(picker.query).font(Theme.mono(13))
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

                // Results list.
                let rows = picker.rows
                if rows.isEmpty {
                    Text("No notes").font(Theme.ui(13)).foregroundStyle(Theme.fg3)
                        .padding(16)
                } else {
                    let first = max(0, min(picker.cursor - 11, rows.count - 12))
                    ForEach(Array(rows.enumerated().dropFirst(first).prefix(12)), id: \.element.path) { index, entry in
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text").font(.system(size: 10))
                                .foregroundStyle(Theme.fg3).frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name).font(Theme.mono(12.5, weight: .semibold)).lineLimit(1)
                                if !entry.folder.isEmpty {
                                    Text(entry.folder).font(Theme.mono(11)).foregroundStyle(Theme.fg3)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(index == picker.cursor ? Theme.bg3 : .clear)
                        .overlay(alignment: .leading) {
                            if index == picker.cursor { Theme.block.frame(width: 2) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.openNoteEntry(entry) }
                    }
                }

                // Hints footer.
                HStack(spacing: 14) {
                    hint("↩", "open")
                    hint("⌘↩", "background")
                    hint("⌃j ⌃k", "move")
                    hint("⎋", "close")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .frame(width: 480, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
            .shotRegion(.picker)
        }
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: keys)
            Text(text).font(Theme.ui(11.5)).foregroundStyle(Theme.fg3)
        }
    }
}

/// `t` / `:tag`: multi-select Obsidian tag filter picker (all selected tags must match).
struct TagPickerView: View {
    @Environment(AppModel.self) private var model
    let picker: TagPicker

    var body: some View {
        let activeCount = model.tagFilter.count
        ZStack {
            Theme.scrim.opacity(0.5)
                .onTapGesture { model.closeTagPicker() }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "tag").font(.system(size: 13))
                        .foregroundStyle(activeCount > 0 ? Theme.ask : Theme.fg3)
                    if picker.query.isEmpty {
                        Text("Filter by tags…").font(Theme.mono(13)).foregroundStyle(Theme.fg3)
                    } else {
                        Text(picker.query).font(Theme.mono(13))
                    }
                    Spacer(minLength: 8)
                    if activeCount > 0 {
                        Text("\(activeCount) selected · match all")
                            .font(Theme.ui(11))
                            .foregroundStyle(Theme.fg3)
                    }
                }
                .padding(16)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

                let rows = picker.rows
                if rows.isEmpty {
                    Text("No matching tags").font(Theme.ui(13)).foregroundStyle(Theme.fg3)
                        .padding(16)
                } else {
                    let first = max(0, min(picker.cursor - 11, rows.count - 12))
                    ForEach(Array(rows.enumerated().dropFirst(first).prefix(12)), id: \.element.tag) { index, option in
                        let hue = model.tagColors.hue(of: option.tag)
                        let dimmed = activeCount > 0 && !option.selected && option.matching == 0
                        HStack(spacing: 10) {
                            Image(systemName: option.selected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 13))
                                .foregroundStyle(option.selected ? Theme.ask : Theme.fg3)
                            Text(verbatim: option.tag)
                                .font(Theme.ui(11.5, weight: option.selected ? .semibold : .regular))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(Theme.tagText(hue: hue))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Theme.tagBackground(hue: hue)))
                                .overlay {
                                    if option.selected {
                                        Capsule().strokeBorder(Theme.tagText(hue: hue).opacity(0.6), lineWidth: 1)
                                    }
                                }
                            Spacer(minLength: 8)
                            Text("\(activeCount > 0 ? option.matching : option.total)")
                                .font(Theme.mono(11.5))
                                .foregroundStyle(Theme.fg3)
                        }
                        .opacity(dimmed ? 0.45 : 1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(index == picker.cursor ? Theme.bg3 : .clear)
                        .overlay(alignment: .leading) {
                            if index == picker.cursor { Theme.block.frame(width: 2) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.toggleTag(option.tag) }
                    }
                }

                HStack(spacing: 12) {
                    hint("␣", "toggle")
                    hint("↩", "apply")
                    hint("⎋", "close")
                    Spacer(minLength: 8)
                    if activeCount > 0 {
                        Button { model.clearTagFilter() } label: {
                            HStack(spacing: 5) {
                                KeyCap(text: "⌃x")
                                Text("Clear").font(Theme.ui(11.5)).foregroundStyle(Theme.fg2)
                            }
                            .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                    }
                    Button("Done") { model.closeTagPicker() }
                        .font(Theme.ui(11.5, weight: .medium))
                        .foregroundStyle(Theme.ask)
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .fixedSize()
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .frame(width: 440, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
            .shotRegion(.picker)
        }
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: keys)
            Text(text).font(Theme.ui(11.5)).foregroundStyle(Theme.fg3)
        }
        .fixedSize()
    }
}

/// `b` / `:diff.base`: fuzzy picker for the Diff tab's base branch.
struct DiffBasePickerView: View {
    @Environment(AppModel.self) private var model
    let picker: DiffBasePicker

    var body: some View {
        ZStack {
            Theme.scrim.opacity(0.5)
                .onTapGesture { model.cancelDiffBasePicker() }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 13))
                        .foregroundStyle(Theme.fg3)
                    if picker.query.isEmpty {
                        Text("Diff base branch…").font(Theme.mono(13)).foregroundStyle(Theme.fg3)
                    } else {
                        Text(picker.query).font(Theme.mono(13))
                    }
                    Spacer(minLength: 8)
                    if picker.loading {
                        Text("reading…").font(Theme.ui(11)).foregroundStyle(Theme.fg3)
                    } else {
                        Text(picker.current.sourceDescription)
                            .font(Theme.ui(11))
                            .foregroundStyle(Theme.fg3)
                    }
                }
                .padding(16)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }

                let rows = picker.rows
                if rows.isEmpty {
                    let typed = picker.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(typed.isEmpty ? "No branches" : "Press ↩ to diff against \(typed)")
                        .font(Theme.ui(12.5))
                        .foregroundStyle(Theme.fg3)
                        .padding(16)
                } else {
                    let first = max(0, min(picker.cursor - 11, rows.count - 12))
                    ForEach(Array(rows.enumerated().dropFirst(first).prefix(12)), id: \.element.id) { index, choice in
                        HStack(spacing: 8) {
                            Image(systemName: choice.branch == nil ? "sparkles" : "arrow.triangle.branch")
                                .font(.system(size: 10))
                                .foregroundStyle(choice.branch == picker.current.branch ? Theme.ask : Theme.fg3)
                                .frame(width: 14)
                            Text(choice.label)
                                .font(Theme.mono(
                                    12,
                                    weight: choice.branch == picker.current.branch ? .semibold : .regular
                                ))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            if let detail = choice.detail {
                                Text(detail).font(Theme.ui(11)).foregroundStyle(Theme.fg3)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(index == picker.cursor ? Theme.bg3 : .clear)
                        .overlay(alignment: .leading) {
                            if index == picker.cursor { Theme.block.frame(width: 2) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.setDiffBase(choice.branch, paneID: picker.paneID) }
                    }
                }

                HStack(spacing: 14) {
                    hint("↩", "select")
                    hint("⌃j ⌃k", "move")
                    hint("⎋", "close")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Theme.line.frame(height: 1) }
            }
            .frame(width: 480, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg2))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
            .shadow(color: .black.opacity(0.5), radius: 30)
            .shotRegion(.picker)
        }
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(text: keys)
            Text(text).font(Theme.ui(11.5)).foregroundStyle(Theme.fg3)
        }
        .fixedSize()
    }
}
