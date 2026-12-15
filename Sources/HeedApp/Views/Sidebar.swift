import HeedCore
import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    var width: CGFloat = 330

    var body: some View {
        let list = model.list
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SectionHeader(title: "Tasks")
                Spacer()
                if model.hasTaskTags {
                    TagFilterButton(count: model.tagFilter.count, key: model.keyText(for: "task.tags")) {
                        model.openTagPicker()
                    }
                }
                FilterPill(view: .tasks)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .rightClickMenu { model.rightClickSidebar() } _: { model.sidebarMenu() }

            if !model.tagFilter.isEmpty {
                ActiveTagFilterBar(
                    tags: model.tagFilter.tags,
                    colors: model.tagColors,
                    remove: { model.removeTag($0) },
                    add: { model.openTagPicker() },
                    clear: { model.clearTagFilter() }
                )
            }

            if list.all.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.tasks.isEmpty {
                        Text("No matching tasks.").foregroundStyle(Theme.fg2)
                        Button("Clear filters") { model.clearAllTaskFilters() }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.ask)
                            .pointerStyle(.link)
                    } else {
                        Text("No tasks yet.").foregroundStyle(Theme.fg2)
                        HStack(spacing: 6) {
                            KeyCap(text: model.keyCap(for: "scratch.new") ?? "⌘N")
                            Text("new chat").foregroundStyle(Theme.fg3)
                        }
                        HStack(spacing: 6) {
                            KeyCap(text: model.keyCap(for: "task.new") ?? ":task.new")
                            Text("new task").foregroundStyle(Theme.fg3)
                        }
                    }
                }
                .font(Theme.ui(12.5))
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .rightClickMenu { model.rightClickSidebar() } _: { model.sidebarMenu() }
            } else {
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        ListScroll {
                            ListStack(alignment: .leading, spacing: 0) {
                                ForEach(list.sections, id: \.group) { section in
                                    VStack(alignment: .leading, spacing: 0) {
                                        groupHeader(section, pins: list.pins.count)
                                        ForEach(section.collapsed ? [] : section.tasks) { task in
                                            let index = list.index(of: task.id) ?? 0
                                            TaskRow(
                                                task: task,
                                                rollup: list.rollup(of: task.id),
                                                isCursor: index == model.cursor,
                                                pinNumber: list.pins.firstIndex(of: task).map { $0 + 1 },
                                                hint: model.hintLabel(for: .task(task.id)),
                                                pull: model.pullTag(of: task)
                                            )
                                            .contentShape(Rectangle())
                                            .onTapGesture { model.clickTask(task.id) }
                                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                                model.clickTask(task.id, insert: true)
                                            })
                                            .rightClickMenu { model.rightClickTask(task.id) } _: {
                                                model.taskMenu(task.id)
                                            }
                                            .id(task.id)
                                        }
                                    }
                                }
                            }
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                            .background {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .rightClickMenu { model.rightClickSidebar() } _: { model.sidebarMenu() }
                            }
                        }
                        .onChange(of: model.cursor) {
                            if let id = model.currentTask?.id { proxy.scrollTo(id) }
                        }
                    }
                }
            }
        }
        .frame(width: width)
        .background(Theme.bg2)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
    }

    /// A section's name and count, with a chevron; a click collapses or expands it.
    private func groupHeader(_ section: TaskList.Section, pins: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: section.collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Theme.fg3)
                .frame(width: 10)
            if section.group == .pinned {
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.fg3)
            } else if section.group == .scratch {
                Image(systemName: "bubble.left").font(.system(size: 9)).foregroundStyle(Theme.fg3)
            }
            let count = section.group == .pinned ? "\(pins)/\(TaskGroup.maxPins)" : "\(section.tasks.count)"
            SectionHeader(title: "\(section.group.rawValue) · \(count)")
            Spacer()
            if section.group == .scratch { KeyCap(text: "⌘N") }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { model.clickSection(section.group) }
        .rightClickMenu { model.rightClickSidebar() } _: { model.sidebarMenu() }
        .help("collapse / expand (\(model.keyCap(for: "section.toggle") ?? "za"))")
    }
}

/// One task: the most urgent agent's glyph, its title and pin, then its tags (Kibana when it runs, its PR, its note
/// and issue, the prompt cache countdown) when it has any. What the agent is doing is in the tooltip.
struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: WorkTask
    let rollup: TaskRollup
    let isCursor: Bool
    let pinNumber: Int?
    let hint: String?
    var pull: PullTag?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if let agent = rollup.agent {
                    StateGlyph(state: agent.state, guessed: agent.source == .guessed)
                } else {
                    NoAgentGlyph()
                }
            }
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(Theme.ui(13, weight: (isCursor || rollup.needsYou) ? .semibold : .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let pinNumber { KeyCap(text: "'\(pinNumber)") }
                }
                tags
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
        .background(isCursor ? Theme.selected : attentionColor.map { $0.opacity(0.06) } ?? .clear)
        .overlay(alignment: .leading) {
            if isCursor {
                CursorBar()
            } else if let color = attentionColor {
                color.opacity(0.85).frame(width: 2.5)
            }
        }
        .overlay(alignment: .topLeading) {
            if let hint { HintBadge(label: hint).padding(.leading, 8).padding(.top, 8) }
        }
        .help(activity.isEmpty ? task.title : "\(task.title)\n\(activity)")
    }

    /// The tags line. With a prompt cache counting down it redraws on its own once a minute, on the minute the
    /// countdown changes (counted from the turn), and nothing else in the list does.
    @ViewBuilder private var tags: some View {
        if let turn = rollup.cacheTurn, let cache = PromptCache.countdown(from: turn, now: Clock.now) {
            TimelineView(.periodic(from: cache.turnEndedAt, by: 60)) { _ in
                TaskTagsLine(
                    tags: tagList(now: Clock.now),
                    colors: model.tagColors,
                    activeTags: model.tagFilter,
                    open: open,
                    toggleTag: { model.clickTaskTag($0) }
                )
            }
        } else {
            TaskTagsLine(
                tags: tagList(now: Clock.now),
                colors: model.tagColors,
                activeTags: model.tagFilter,
                open: open,
                toggleTag: { model.clickTaskTag($0) }
            )
        }
    }

    private func open(_ tag: TaskTag) { model.clickTag(tag, of: task.id) }

    private func tagList(now: Date) -> [TaskTag] { TaskTag.of(task, rollup: rollup, pull: pull, now: now) }

    /// Accent color for rows waiting on you (blocked, asking, or unread done).
    private var attentionColor: Color? {
        switch rollup.agent?.state {
        case .blocked: Theme.block
        case .asking: Theme.ask
        case .done: Theme.done
        default: nil
        }
    }

    /// "2 agents · running jest · 2m"; a single agent just says what it does.
    private var activity: String {
        let count = rollup.agentCount > 1 ? "\(rollup.agentCount) agents" : nil
        return [count, rollup.activity.isEmpty ? nil : rollup.activity].compactMap(\.self).joined(separator: " · ")
    }
}

/// A row's tags; nothing at all (no line, no gap) when there are none. A click on one opens it. They sit in columns,
/// each in the same place on every row whether the task has it or not, so a note's tag is never where another row's
/// PR is: the PR pill at the left edge, the issue, the note icon, then the note's tags one under another; Kibana and
/// the countdown at the right edge, the countdown's place kept when only Kibana shows.
struct TaskTagsLine: View {
    let tags: [TaskTag]
    var colors = TagColors.none
    var activeTags = TagFilter()
    var open: (TaskTag) -> Void = { _ in }
    var toggleTag: (String) -> Void = { _ in }

    var body: some View {
        if !tags.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                ZStack(alignment: .leading) {
                    PullTagMark(tag: PullTag(number: 0, state: .merged)).hidden()
                    if let pull { TagButton { open(.pull(pull)) } label: { PullTagMark(tag: pull) } }
                }
                ZStack {
                    if let issue { TagButton { open(.issue(issue)) } label: { IssueMark(ref: issue) } }
                }
                .frame(width: 14, height: 16)
                ZStack {
                    if let note {
                        TagButton { open(.note(path: note.path, tags: note.tags)) } label: { NoteMark() }
                    }
                }
                .frame(width: 14, height: 16)
                if let note, !note.tags.isEmpty {
                    NoteTagsMark(
                        tags: note.tags,
                        colors: colors,
                        activeTags: activeTags,
                        toggle: toggleTag
                    )
                    .layoutPriority(-1)
                }
                Spacer(minLength: 4)
                if let port = kibanaPort {
                    TagButton { open(.kibana(port: port)) } label: { KibanaMark(port: port) }
                }
                if let cache {
                    switch cache {
                    case .live:
                        TagButton { open(.cache(cache)) } label: { CacheMark(status: cache) }
                    case .expired, .unknown:
                        CacheMark(status: cache)
                    }
                } else if kibanaPort != nil {
                    CacheMark(status: nil)
                }
            }
            .lineLimit(1)
            .padding(.top, 5)
        }
    }

    private var pull: PullTag? {
        tags.lazy.compactMap { if case let .pull(pull) = $0 { pull } else { nil } }.first
    }

    private var issue: IssueRef? {
        tags.lazy.compactMap { if case let .issue(ref) = $0 { ref } else { nil } }.first
    }

    private var note: (path: String, tags: [String])? {
        tags.lazy.compactMap { if case let .note(path, names) = $0 { (path, names) } else { nil } }.first
    }

    private var kibanaPort: Int? {
        tags.lazy.compactMap { if case let .kibana(port) = $0 { port } else { nil } }.first
    }

    private var cache: PromptCache.Status? {
        tags.lazy.compactMap { if case let .cache(status) = $0 { status } else { nil } }.first
    }
}

/// A tag that opens something: a plain button with the link pointer, so the click is the tag's and not the row's.
struct TagButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .pointerStyle(.link)
    }
}

/// A task's PR: its number on a softly tinted pill coloured as GitHub colours its state, with GitHub's glyph for it:
/// green Open, grey Draft, violet Merged, red Closed, all as wide as a six-digit number. The state's name is in the
/// tooltip. After it, the CI or review mark when there is something to act on (failing, conflict, threads), in a place
/// kept for it either way.
struct PullTagMark: View {
    let tag: PullTag

    var body: some View {
        HStack(spacing: 3) {
            ZStack(alignment: .leading) {
                label("#000000").hidden()
                label("#\(tag.number)")
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(background))
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
            .overlay(alignment: .topTrailing) {
                if tag.hasUnread {
                    Circle()
                        .fill(Theme.busy)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Theme.bg2, lineWidth: 1))
                        .offset(x: 1.5, y: -1.5)
                }
            }
            ZStack {
                if let alert = tag.alert {
                    PullMark(status: alert, compact: true)
                } else if tag.approved {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Theme.done)
                }
            }
            .frame(width: 10, alignment: .leading)
        }
        .fixedSize()
        .help(help)
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: 3) {
            PullGlyph(state: tag.state).frame(width: 9, height: 9)
            Text(text).font(Theme.ui(10.5, weight: .semibold)).monospacedDigit()
        }
    }

    private var accent: Color {
        switch tag.state {
        case .draft: Theme.fg3
        case .open: Theme.done
        case .merged: Theme.ask
        case .closed: Theme.err
        case nil: Theme.fg2
        }
    }

    private var foreground: Color { accent }

    private var background: Color {
        tag.state == nil ? .clear : accent.opacity(0.13)
    }

    private var border: Color {
        tag.state == nil ? Theme.line : accent.opacity(0.32)
    }

    private var help: String {
        var parts = ["PR #\(tag.number) \(tag.state?.label ?? "not synced yet")"]
        if let summary = tag.summary { parts.append(summary) }
        if let alert = tag.alert { parts.append(PullMark(status: alert).text) }
        return parts.joined(separator: " · ") + ". Click to open it."
    }
}

/// GitHub's pull request glyph for a state, drawn on a 16-point grid: two branches with rings at their ends; the right
/// one ends in an arrow (open), dots (draft) or a cross (closed); merged joins it into the left one.
struct PullGlyph: View {
    let state: PullTag.State?

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let line = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            func ring(_ x: CGFloat, _ y: CGFloat) {
                context.stroke(
                    Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)),
                    with: .foreground,
                    style: line
                )
            }
            func stroke(_ build: (inout Path) -> Void) {
                var path = Path()
                build(&path)
                context.stroke(path, with: .foreground, style: line)
            }
            ring(3.5, 3)
            if state == .merged {
                ring(12.5, 9)
                stroke {
                    $0.move(to: CGPoint(x: 3.5, y: 5))
                    $0.addLine(to: CGPoint(x: 3.5, y: 15))
                    $0.move(to: CGPoint(x: 3.5, y: 5.5))
                    $0.addQuadCurve(to: CGPoint(x: 10.5, y: 9), control: CGPoint(x: 4.5, y: 9))
                }
                return
            }
            ring(3.5, 13)
            ring(12.5, 13)
            stroke {
                $0.move(to: CGPoint(x: 3.5, y: 5))
                $0.addLine(to: CGPoint(x: 3.5, y: 11))
            }
            switch state {
            case .draft:
                for y in [3.0, 7.5] {
                    context.fill(Path(ellipseIn: CGRect(x: 11.5, y: y - 1, width: 2, height: 2)), with: .foreground)
                }
            case .closed:
                stroke {
                    $0.move(to: CGPoint(x: 10.5, y: 1.5))
                    $0.addLine(to: CGPoint(x: 14.5, y: 5.5))
                    $0.move(to: CGPoint(x: 14.5, y: 1.5))
                    $0.addLine(to: CGPoint(x: 10.5, y: 5.5))
                    $0.move(to: CGPoint(x: 12.5, y: 8))
                    $0.addLine(to: CGPoint(x: 12.5, y: 11))
                }
            default:
                stroke {
                    $0.move(to: CGPoint(x: 12.5, y: 11))
                    $0.addLine(to: CGPoint(x: 12.5, y: 5.5))
                    $0.addQuadCurve(to: CGPoint(x: 10, y: 3), control: CGPoint(x: 12.5, y: 3))
                    $0.addLine(to: CGPoint(x: 7, y: 3))
                    $0.move(to: CGPoint(x: 9, y: 1))
                    $0.addLine(to: CGPoint(x: 7, y: 3))
                    $0.addLine(to: CGPoint(x: 9, y: 5))
                }
            }
        }
    }
}

/// The task's Obsidian tags, flowing horizontally in their fixed column and wrapping only when tight: calm neutral
/// chips with a coloured dot in each tag's Kanban hue, lighting up with tint while active in the sidebar tag filter.
struct NoteTagsMark: View {
    let tags: [String]
    let colors: TagColors
    var activeTags = TagFilter()
    var toggle: (String) -> Void = { _ in }

    var body: some View {
        TagFlowLayout(spacing: 4, lineSpacing: 3) {
            ForEach(tags, id: \.self) { tag in
                let hue = colors.hue(of: tag)
                let active = activeTags.contains(tag)
                TagButton { toggle(tag) } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Theme.tagDot(hue: hue))
                            .frame(width: 5, height: 5)
                        Text(verbatim: tag)
                            .font(Theme.ui(10.5, weight: active ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(active ? Theme.tagText(hue: hue) : Theme.fg2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(active ? Theme.tagBackground(hue: hue) : Theme.chip))
                    .overlay {
                        if active {
                            Capsule().strokeBorder(Theme.tagText(hue: hue).opacity(0.55), lineWidth: 1)
                        }
                    }
                }
                .help(active
                    ? "Filtering by #\(tag). Click to remove from filter."
                    : "Filter by #\(tag). Click to show only tasks with this tag.")
            }
        }
    }
}

/// The task's note icon: a click opens it as a note tab.
struct NoteMark: View {
    var body: some View {
        Image(systemName: "doc.text")
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.fg3)
            .frame(width: 14)
            .help("The task's note. Click to open it.")
    }
}

/// The task's issue (the note's `issue:`): a click opens it on GitHub, in Heed.
struct IssueMark: View {
    let ref: IssueRef

    var body: some View {
        Image(systemName: "smallcircle.filled.circle")
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.fg3)
            .frame(width: 14)
            .help("Issue #\(ref.number). Click to open it.")
    }
}

/// The prompt cache's status, as wide as `60m` and right-aligned: minutes left (amber in the last five, flame on a
/// tinted pill when Keep cache warm is on), `0m` once expired, or `?` when an agent has no known turn time yet.
/// Without a status (no agent) it keeps its place empty when Kibana shows, so Kibana's K stays in line.
struct CacheMark: View {
    @Environment(AppModel.self) private var model
    let status: PromptCache.Status?

    var body: some View {
        HStack(spacing: 3) {
            ZStack {
                Image(systemName: "flame.fill").hidden()
                if let icon { Image(systemName: icon) }
            }
            .font(.system(size: 9.5))
            ZStack(alignment: .trailing) {
                Text(verbatim: "00m").hidden()
                Text(verbatim: label)
            }
            .font(Theme.mono(10.5))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background { if isWarm { Capsule().fill(Theme.warm.opacity(0.2)) } }
        .opacity(status == nil ? 0 : 1)
        .fixedSize()
        .help(help)
    }

    private var isWarm: Bool {
        if case let .live(_, warm) = status { return warm != nil }
        return false
    }

    private var icon: String? {
        switch status {
        case let .live(_, warm): warm == nil ? "hourglass" : "flame.fill"
        case .expired, .unknown, nil: nil
        }
    }

    private var label: String {
        switch status {
        case let .live(countdown, _): "\(countdown.minutesLeft)m"
        case .expired: "0m"
        case .unknown: "?"
        case nil: "0m"
        }
    }

    private var color: Color {
        switch status {
        case let .live(countdown, warm):
            if warm != nil { return Theme.warm }
            return countdown.isWarning ? Theme.block : Theme.fg3
        case .expired, .unknown, nil:
            return Theme.dim
        }
    }

    private var help: String {
        switch status {
        case let .live(countdown, warm):
            let left = "Prompt cache: \(countdown.minutesLeft) min left."
            guard let warm else {
                return left + " It lasts an hour from the agent's last turn; a prompt sent before then is cheaper and "
                    + "faster. Click to keep the cache warm until \(model.settings.keepWarmUntil.text)."
            }
            let ping = warm.lastPing.map { ping in
                let read = ping.read >= 1000 ? "\(ping.read / 1000)k" : "\(ping.read)"
                return " Last ping \(ping.at.formatted(date: .omitted, time: .shortened)): \(read) tokens from the "
                    + "cache, $\(String(format: "%.2f", ping.cost))."
            } ?? " No ping yet: the first goes 5 min before it expires."
            return left + " Keeping it warm until \(model.settings.keepWarmUntil.text)." + ping + " Click to stop."
        case let .expired(since):
            return "Prompt cache timed out (\(Clock.relative(since, named: true))). "
                + "The next prompt will rebuild the cache."
        case .unknown:
            return "Prompt cache: unknown (no completed turn yet, or the conversation was started, cleared, or "
                + "compacted)."
        case nil:
            return ""
        }
    }
}

/// Kibana running for a task: a K, its port in the tooltip.
struct KibanaMark: View {
    let port: Int

    var body: some View {
        Image(systemName: "k.square.fill")
            .font(.system(size: 11))
            .foregroundStyle(Theme.done)
            .help("Kibana running on localhost:\(port). Click to open it.")
    }
}

/// The cursor row's mark at the sidebar's left edge.
struct CursorBar: View {
    var body: some View {
        Theme.paneActive.frame(width: 3)
    }
}

/// HINT mode's letter badge.
struct HintBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(Theme.mono(11, weight: .bold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.modeColor(.hint)))
            .shadow(color: .black.opacity(0.4), radius: 3)
    }
}

/// The collapsed sidebar: one row per task of the open sections (the rows the cursor walks) with its number, agent
/// glyph and pin, so moving and jumping still work; a short line where a section starts.
struct TaskRail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let list = model.list
        VStack(spacing: 0) {
            ListScroll {
                VStack(spacing: 2) {
                    ForEach(Array(list.ordered.enumerated()), id: \.element.id) { index, task in
                        let isCursor = index == model.cursor
                        let agent = list.rollup(of: task.id).agent
                        if index > 0, list.group(of: task.id) != list.group(of: list.ordered[index - 1].id) {
                            Theme.line.frame(width: 24, height: 1).padding(.vertical, 4)
                        }
                        VStack(spacing: 4) {
                            Text("\(list.lineNumber(of: index, cursor: model.cursor))")
                                .font(Theme.mono(10, weight: isCursor ? .bold : .regular))
                                .foregroundStyle(isCursor ? Theme.fg : Theme.fg3)
                            if let agent {
                                StateGlyph(state: agent.state, guessed: agent.source == .guessed)
                            } else {
                                NoAgentGlyph()
                            }
                            if let pin = list.pins.firstIndex(of: task) {
                                Text("'\(pin + 1)").font(Theme.mono(9)).foregroundStyle(Theme.fg3)
                            }
                        }
                        .frame(width: 44)
                        .padding(.vertical, 8)
                        .background(isCursor ? Theme.selected : .clear)
                        .overlay(alignment: .leading) { if isCursor { CursorBar() } }
                        .overlay(alignment: .topLeading) {
                            if let hint = model.hintLabel(for: .task(task.id)) { HintBadge(label: hint) }
                        }
                        .help(task.title)
                        .contentShape(Rectangle())
                        .onTapGesture { model.clickTask(task.id) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            model.clickTask(task.id, insert: true)
                        })
                        .rightClickMenu { model.rightClickTask(task.id) } _: { model.taskMenu(task.id) }
                    }
                }
                .padding(.vertical, 6)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 48)
        .background(Theme.bg2)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
    }
}

/// Opens the Obsidian tag filter picker; lights up with the active count when filtering by tag.
private struct TagFilterButton: View {
    let count: Int
    let key: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: count > 0 ? "tag.fill" : "tag")
                    .font(.system(size: 10.5))
                if count > 0 {
                    Text("\(count)").font(Theme.mono(10.5, weight: .semibold))
                }
            }
            .foregroundStyle(count > 0 ? Theme.ask : Theme.fg3)
            .padding(.horizontal, count > 0 ? 6 : 0)
            .frame(minWidth: 22, minHeight: 18)
            .background {
                if count > 0 { Capsule().fill(Theme.ask.opacity(0.14)) }
            }
            .overlay {
                if count > 0 { Capsule().strokeBorder(Theme.ask.opacity(0.45)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(count > 0
            ? "Filtering by \(count) tag\(count == 1 ? "" : "s") (all must match). Click to change (\(key))."
            : "Filter by tags (\(key))")
    }
}

/// Active Obsidian tag filters pinned under the Tasks header: click any pill to remove it, `+` to add another,
/// or `Clear` to reset.
private struct ActiveTagFilterBar: View {
    let tags: [String]
    let colors: TagColors
    let remove: (String) -> Void
    let add: () -> Void
    let clear: () -> Void

    var body: some View {
        TagFlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(tags, id: \.self) { tag in
                let hue = colors.hue(of: tag)
                Button { remove(tag) } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: tag)
                            .font(Theme.ui(10.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .opacity(0.75)
                    }
                    .foregroundStyle(Theme.tagText(hue: hue))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.tagBackground(hue: hue)))
                    .overlay(Capsule().strokeBorder(Theme.tagText(hue: hue).opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Remove #\(tag) from filter")
            }
            Button(action: add) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.fg2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.bg3))
                    .overlay(Capsule().strokeBorder(Theme.line))
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Add another tag to filter (all selected must match)")
            if tags.count > 1 {
                Button("Clear", action: clear)
                    .font(Theme.ui(10.5))
                    .foregroundStyle(Theme.fg3)
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                    .help("Clear all tag filters")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}

/// Wrapping horizontal flow for active tag filter pills inside the sidebar width.
private struct TagFlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.init(width: maxWidth, height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(usedWidth, maxWidth), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.init(width: maxWidth, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, maxWidth), height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
