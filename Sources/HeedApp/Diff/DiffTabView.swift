import HeedCore
import SwiftUI

/// A Diff tab: the scope and the view mode on top, the changed files on the left (grouped by `plugin · Layer` or as a
/// folder tree), and the grounded file diff on the right in the web view (CodeMirror's merge view, `Resources/diff`).
/// Read only; every key is Heed's.
struct DiffTabView: View {
    @Environment(AppModel.self) private var model
    let pane: PaneSpec
    let active: Bool

    var body: some View {
        let review = model.diffReviews[pane.id] ?? DiffReview()
        VStack(spacing: 0) {
            DiffToolbar(pane: pane, review: review)
            GeometryReader { geometry in
                let width = DiffReview.fileListWidth(stored: model.diffFilesWidth, paneWidth: geometry.size.width)
                let ceiling = DiffReview.fileListCeiling(paneWidth: geometry.size.width)
                HStack(spacing: 0) {
                    DiffFileList(pane: pane, review: review, width: width)
                        .frame(width: width)
                        .overlay(alignment: .trailing) {
                            ColumnEdge(width: width) { model.resizeDiffFiles(to: min($0, ceiling), done: $1) }
                                .offset(x: 3)
                        }
                        .zIndex(1)
                        .shotRegion(.diffFiles)
                    DiffFileView(pane: pane, review: review)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
        .background(Theme.pane)
        .shotRegion(.diffTab)
        .onAppear { model.diffTabShown(pane.id) }
    }
}

private struct DiffToolbar: View {
    @Environment(AppModel.self) private var model
    let pane: PaneSpec
    let review: DiffReview

    var body: some View {
        // A narrow pane gets the scope and the mode you are on, each a click to the next.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Segments {
                    ForEach(DiffScope.cycle, id: \.self) { scope in
                        Segment(scope.title, on: review.scope == scope) { model.setDiffScope(scope, paneID: pane.id) }
                    }
                    if case let .commit(sha) = review.scope { Segment(sha, on: true) {} }
                }
                keys("diff.scope.next")
                if showsBase { baseButton }
                if let commit = model.keyLabel(for: "diff.commit") {
                    KeyCap(text: commit)
                    Text("commit").foregroundStyle(Theme.fg3)
                }
                if review.loading { Text("reading…").foregroundStyle(Theme.fg3) }
                Spacer(minLength: 8)
                Segments {
                    Segment("Side by side", on: model.diffSplit) { model.setDiffSplit(true) }
                    Segment("Unified", on: !model.diffSplit) { model.setDiffSplit(false) }
                }
                keys("diff.split")
            }
            HStack(spacing: 8) {
                Segments {
                    Segment(review.scope.title, on: true) {
                        model.setDiffScope(review.scope.cycled(by: 1), paneID: pane.id)
                    }
                }
                keys("diff.scope.next")
                if showsBase { baseButton }
                Spacer(minLength: 8)
                Segments {
                    Segment(model.diffSplit ? "Side by side" : "Unified", on: true) {
                        model.setDiffSplit(!model.diffSplit)
                    }
                }
                keys("diff.split")
            }
        }
        .font(Theme.ui(11.5))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
        .clipped()
        .background(Theme.paneHeader)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private var showsBase: Bool {
        review.scope == .all || review.scope == .committed
    }

    private var baseButton: some View {
        let nonMain = review.base.branch != "main" || review.base.source == .custom
        return HStack(spacing: 5) {
            Button { model.openDiffBasePicker(paneID: pane.id) } label: {
                HStack(spacing: 4) {
                    Text("vs").foregroundStyle(Theme.fg3).fixedSize()
                    Text(review.base.branch)
                        .font(Theme.mono(11, weight: nonMain ? .semibold : .regular))
                        .foregroundStyle(nonMain ? Theme.ask : Theme.fg2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(nonMain ? Theme.ask.opacity(0.12) : Theme.bg3))
                .overlay(Capsule().strokeBorder(nonMain ? Theme.ask.opacity(0.45) : Theme.line))
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(
                "Base branch: \(review.base.branch) (\(review.base.sourceDescription)). "
                    + "Click or press \(model.keyText(for: "diff.base")) to change."
            )
            keys("diff.base")
        }
        .layoutPriority(-1)
    }

    @ViewBuilder private func keys(_ command: String) -> some View {
        if let key = model.keyLabel(for: command) { KeyCap(text: key) }
    }
}

/// A row of segments, one on: the Diff and Files tabs' toolbars.
struct Segments<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}

struct Segment: View {
    let label: String
    let on: Bool
    let action: () -> Void

    init(_ label: String, on: Bool, action: @escaping () -> Void) {
        self.label = label
        self.on = on
        self.action = action
    }

    var body: some View {
        Text(label)
            .font(Theme.ui(11.5, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Theme.ink : Theme.fg2)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(on ? Theme.inverse : .clear)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
    }
}

/// The changed files: grouped by `plugin · Layer` with human-friendly exported names, or as a classic folder tree.
private struct DiffFileList: View {
    @Environment(AppModel.self) private var model
    let pane: PaneSpec
    let review: DiffReview
    let width: CGFloat

    var body: some View {
        let reviewed = model.reviewedFiles(forPane: pane.id)
        let hideTests = model.diffHideTests
        let relevant = review.relevantFiles(hideTests: hideTests)
        let reviewedCount = review.reviewedCount(reviewed: reviewed, hideTests: hideTests)
        let testCount = review.testFileCount()
        VStack(alignment: .leading, spacing: 0) {
            if showsCommits {
                header("Commits", key: model.keyLabel(for: "diff.commit"))
                ForEach(review.commits) { commit in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(commit.sha).foregroundStyle(Theme.fg3)
                        Text(commit.subject).lineLimit(1).truncationMode(.tail)
                    }
                    .font(Theme.mono(11))
                    .foregroundStyle(review.scope == .commit(commit.sha) ? Theme.fg : Theme.fg2)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .background(review.scope == .commit(commit.sha) ? Theme.selected : .clear)
                    .contentShape(Rectangle())
                    .onTapGesture { model.setDiffScope(.commit(commit.sha), paneID: pane.id) }
                }
            }
            filesHeader(reviewedCount: reviewedCount, total: relevant.count)
            if testCount > 0 || reviewedCount > 0 || hideTests || review.hideReviewed {
                filterBar(testCount: testCount, hideTests: hideTests, reviewedCount: reviewedCount)
            }
            ListScroll {
                ListStack(alignment: .leading, spacing: 0) {
                    if model.diffGrouped {
                        groupedRows(reviewed: reviewed, hideTests: hideTests)
                    } else {
                        treeRows(reviewed: reviewed, hideTests: hideTests)
                    }
                }
                .padding(.bottom, 8)
                .frame(width: width, alignment: .leading)
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Circle().fill(Theme.done).frame(width: 6, height: 6)
                    Text("staged")
                }
                HStack(spacing: 4) {
                    Circle().strokeBorder(Theme.done).frame(width: 6, height: 6)
                    Text("not staged")
                }
            }
            .font(Theme.ui(11))
            .foregroundStyle(Theme.fg3)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Theme.bg2)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { model.clickedDiff(pane.id) }
    }

    @ViewBuilder
    private func groupedRows(reviewed: ReviewedFiles, hideTests: Bool) -> some View {
        let groups = review.visibleGroups(reviewed: reviewed, hideTests: hideTests)
        ForEach(groups) { group in
            let open = !review.collapsedGroups.contains(group.id)
            DiffGroupHeaderRow(group: group, open: open)
                .contentShape(Rectangle())
                .onTapGesture { model.toggleDiffGroup(group.id, paneID: pane.id) }
            if open {
                ForEach(group.files) { file in
                    let ctx = review.context(for: file)
                    DiffFileItemRow(
                        file: file,
                        label: ctx.displayName,
                        depth: 0,
                        selected: file.path == review.selected,
                        reviewStatus: reviewed.status(of: file),
                        toggleReviewed: { path in model.toggleDiffFileReviewed(path, paneID: pane.id) }
                    )
                    .help(file.path)
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectDiffFile(file.path, paneID: pane.id) }
                    .rightClickMenu {
                        model.rightClickDiffFile(file.path, paneID: pane.id)
                    } _: {
                        model.diffFileMenu(file, paneID: pane.id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func treeRows(reviewed: ReviewedFiles, hideTests: Bool) -> some View {
        let visibleTree = review.visibleTree(reviewed: reviewed, hideTests: hideTests)
        ForEach(visibleTree.rows(collapsed: review.collapsed)) { row in
            switch row.kind {
            case let .folder(name, open):
                DiffFolderRow(name: name, open: open, depth: row.depth)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggleDiffFolder(row.id, paneID: pane.id) }
                    .rightClickMenu {
                        model.rightClickDiffFolder(paneID: pane.id)
                    } _: {
                        model.diffFolderMenu(row.id, label: name, paneID: pane.id)
                    }
            case let .file(file):
                DiffFileItemRow(
                    file: file,
                    label: (file.path as NSString).lastPathComponent,
                    depth: row.depth,
                    selected: file.path == review.selected,
                    reviewStatus: reviewed.status(of: file),
                    toggleReviewed: { path in model.toggleDiffFileReviewed(path, paneID: pane.id) }
                )
                .help(file.path)
                .contentShape(Rectangle())
                .onTapGesture { model.selectDiffFile(file.path, paneID: pane.id) }
                .rightClickMenu {
                    model.rightClickDiffFile(file.path, paneID: pane.id)
                } _: {
                    model.diffFileMenu(file, paneID: pane.id)
                }
            }
        }
    }

    private var showsCommits: Bool {
        switch review.scope {
        case .committed, .commit: !review.commits.isEmpty
        default: false
        }
    }

    private func filesHeader(reviewedCount: Int, total: Int) -> some View {
        let allDone = total > 0 && reviewedCount == total
        return HStack(spacing: 6) {
            SectionHeader(title: "Files")
            if reviewedCount > 0 {
                Text("\(reviewedCount)/\(total) reviewed")
                    .font(Theme.mono(10.5, weight: allDone ? .semibold : .regular))
                    .foregroundStyle(allDone ? Theme.done : Theme.fg3)
            } else {
                Text("\(total)").font(Theme.mono(10.5)).foregroundStyle(Theme.fg3)
            }
            Spacer(minLength: 4)
            groupModeToggle
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var groupModeToggle: some View {
        Button { model.setDiffGrouped(!model.diffGrouped) } label: {
            Text(model.diffGrouped ? "Grouped" : "Tree")
                .font(Theme.ui(10, weight: .medium))
                .foregroundStyle(Theme.fg2)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Theme.bg3))
                .overlay(Capsule().strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .fixedSize()
        .help("Switch between plugin · layer groups and folder tree (\(model.keyText(for: "diff.group.toggle")))")
    }

    private func filterBar(testCount: Int, hideTests: Bool, reviewedCount: Int) -> some View {
        let showTests = testCount > 0 || hideTests
        let showReviewed = reviewedCount > 0 || review.hideReviewed
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                filterChips(
                    showTests: showTests, testCount: testCount, hideTests: hideTests, showReviewed: showReviewed
                )
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                filterChips(
                    showTests: showTests, testCount: testCount, hideTests: hideTests, showReviewed: showReviewed
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func filterChips(showTests: Bool, testCount: Int, hideTests: Bool, showReviewed: Bool) -> some View {
        if showTests {
            filterChip(
                label: testCount > 0 ? "Hide tests · \(testCount)" : "Hide tests",
                on: hideTests,
                help: "Hide test files (\(model.keyText(for: "diff.tests.toggle")))"
            ) {
                model.toggleDiffHideTests()
            }
        }
        if showReviewed {
            filterChip(
                label: "Hide reviewed",
                on: review.hideReviewed,
                help: "Hide reviewed files (\(model.keyText(for: "diff.reviewed.hide")))"
            ) {
                model.toggleDiffHideReviewed(paneID: pane.id)
            }
        }
    }

    private func filterChip(label: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Theme.ui(10.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Theme.ask : Theme.fg2)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(on ? Theme.ask.opacity(0.14) : Theme.bg3))
                .overlay(Capsule().strokeBorder(on ? Theme.ask.opacity(0.45) : Theme.line))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .fixedSize()
        .help(help)
    }

    private func header(_ title: String, count: Int? = nil, key: String? = nil) -> some View {
        HStack(spacing: 6) {
            SectionHeader(title: title)
            if let count { Text("\(count)").font(Theme.mono(10.5)).foregroundStyle(Theme.fg3) }
            if let key { KeyCap(text: key) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

private struct DiffGroupHeaderRow: View {
    let group: DiffFileGroup
    let open: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(Theme.fg3)
                .frame(width: 9)
            Text(group.plugin)
                .font(Theme.ui(11, weight: .semibold))
                .foregroundStyle(Theme.fg2)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if group.layer != .other {
                LayerBadge(layer: group.layer, compact: true)
            }
            Spacer(minLength: 2)
            Text("\(group.files.count)")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.fg3)
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .padding(.top, 5)
        .padding(.bottom, 3)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 24, alignment: .leading)
    }
}

private struct DiffFolderRow: View {
    let name: String
    let open: Bool
    let depth: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(Theme.fg3)
                .frame(width: 10)
            Text(name).foregroundStyle(Theme.fg2).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
        }
        .font(Theme.mono(11.5))
        .padding(.leading, 12 + CGFloat(depth) * 12)
        .padding(.trailing, 12)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .clipped()
    }
}

private struct DiffFileItemRow: View {
    let file: FileDiff
    let label: String
    let depth: Int
    let selected: Bool
    let reviewStatus: FileReviewStatus
    var toggleReviewed: (String) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 5) {
            Button { toggleReviewed(file.path) } label: {
                Image(systemName: reviewIcon(reviewStatus))
                    .font(.system(size: 11))
                    .foregroundStyle(reviewColor(reviewStatus))
                    .frame(width: 12, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(reviewHelp(reviewStatus))
            Text(file.status.rawValue)
                .font(Theme.mono(10.5, weight: .bold))
                .foregroundStyle(statusColor(file.status))
                .frame(width: 9)
            Text(label)
                .foregroundStyle(selected ? Theme.fg : Theme.terminalText)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Circle().fill(file.staged ? Theme.done : .clear).overlay(Circle().strokeBorder(Theme.done))
                .frame(width: 6, height: 6)
            HStack(spacing: 4) {
                if file.binary {
                    Text("bin").foregroundStyle(Theme.fg3)
                } else {
                    Text("+\(file.additions)").foregroundStyle(Theme.done)
                    if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Theme.err) }
                }
            }
            .fixedSize()
        }
        .opacity(reviewStatus == .reviewed ? 0.5 : 1)
        .font(Theme.mono(11.5))
        .padding(.leading, 9 + CGFloat(depth) * 10)
        .padding(.trailing, 9)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .clipped()
        .background(selected ? Theme.selected : .clear)
    }

    private func reviewIcon(_ status: FileReviewStatus) -> String {
        switch status {
        case .reviewed: "checkmark.square.fill"
        case .changed: "exclamationmark.square.fill"
        case .unreviewed: "square"
        }
    }

    private func reviewColor(_ status: FileReviewStatus) -> Color {
        switch status {
        case .reviewed: Theme.done
        case .changed: Theme.block
        case .unreviewed: Theme.fg3.opacity(0.6)
        }
    }

    private func reviewHelp(_ status: FileReviewStatus) -> String {
        switch status {
        case .reviewed: "Reviewed. Click to mark as unreviewed."
        case .changed: "Changed since you reviewed it. Click to mark as reviewed again."
        case .unreviewed: "Mark as reviewed (x)"
        }
    }

    private func statusColor(_ status: FileDiff.Status) -> Color {
        switch status {
        case .added: Theme.done
        case .deleted: Theme.err
        case .modified, .renamed: Theme.block
        }
    }
}

private struct LayerBadge: View {
    let layer: DiffFileContext.Layer
    var compact = false

    var body: some View {
        let tint = Self.color(for: layer)
        Text(layer.label)
            .font(Theme.ui(compact ? 9.5 : 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, compact ? 1 : 2)
            .background(Capsule().fill(tint.opacity(0.12)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.32)))
            .fixedSize()
    }

    static func color(for layer: DiffFileContext.Layer) -> Color {
        switch layer {
        case .client: Theme.busy
        case .server: Theme.ask
        case .common: Theme.hint
        case .docs: Theme.done
        case .config, .other: Theme.fg2
        }
    }
}

/// The file you are on: its grounding header (human name, layer, plugin, role, sibling test, in-diff graph & changed
/// symbols) followed by its diff.
private struct DiffFileView: View {
    @Environment(AppModel.self) private var model
    let pane: PaneSpec
    let review: DiffReview

    var body: some View {
        let reviewed = model.reviewedFiles(forPane: pane.id)
        let hideTests = model.diffHideTests
        let relevant = review.relevantFiles(hideTests: hideTests)
        let reviewedCount = review.reviewedCount(reviewed: reviewed, hideTests: hideTests)
        let testCount = review.testFileCount()
        VStack(alignment: .leading, spacing: 0) {
            if let file = review.selectedFile {
                let ctx = review.context(for: file)
                let matchingContents = review.contents?.path == file.path ? review.contents : nil
                header(file, context: ctx, reviewed: reviewed, hideTests: hideTests)
                contextStrip(file, context: ctx, contents: matchingContents)
                if let contents = matchingContents {
                    if let reason = file.binary ? "Binary file" : contents.unshown {
                        message(
                            reason,
                            detail: model.keyLabel(for: "diff.edit").map { "\($0) opens it in the Files tab" }
                        )
                    } else {
                        DiffWebArea(paneID: pane.id, payload: DiffPayload(
                            contents: contents, split: model.diffSplit, focus: model.diffFocus[pane.id] ?? .first
                        ))
                        .shotRegion(.diffBody)
                    }
                } else {
                    message("Reading \((file.path as NSString).lastPathComponent)…")
                }
            } else if review.loading || review.loadedAt == nil {
                message("Reading the diff…")
            } else if !review.files.isEmpty, review.hideReviewed, reviewedCount == relevant.count, !relevant.isEmpty {
                actionMessage(
                    "All \(relevant.count) file\(relevant.count == 1 ? "" : "s") reviewed",
                    button: "Show reviewed"
                ) {
                    model.toggleDiffHideReviewed(paneID: pane.id)
                }
            } else if !review.files.isEmpty, hideTests, relevant.isEmpty {
                actionMessage(
                    "Only test files changed (\(testCount))",
                    button: "Show test files"
                ) {
                    model.toggleDiffHideTests()
                }
            } else {
                message(
                    "No changes in \(review.scope.title.lowercased())",
                    detail: model.keyLabel(for: "diff.scope.next").map { "\($0) shows another scope" }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.clickedDiff(pane.id) }
    }

    private func header(
        _ file: FileDiff, context: DiffFileContext, reviewed: ReviewedFiles, hideTests: Bool
    ) -> some View {
        let status = reviewed.status(of: file)
        let visible = review.orderedVisibleFiles(reviewed: reviewed, hideTests: hideTests, grouped: model.diffGrouped)
        let position = visible.firstIndex(where: { $0.path == file.path }).map { $0 + 1 } ?? 0
        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Text(context.displayName)
                        .font(Theme.ui(13, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                        .fixedSize()
                        .help(file.path)
                    if context.layer != .other {
                        LayerBadge(layer: context.layer)
                    }
                    if let plugin = context.plugin {
                        neutralPill(plugin)
                    }
                    if context.role != .docs, context.role != .config {
                        Text(context.role.label)
                            .font(Theme.ui(11))
                            .foregroundStyle(Theme.fg3)
                            .fixedSize()
                    }
                    if let triage = context.triage {
                        triageBadge(triage)
                    }
                    if let siblingTest = context.siblingTestPath,
                       let testFile = review.files.first(where: { $0.path == siblingTest })
                    {
                        siblingButton(
                            label: "Test +\(testFile.additions)",
                            help: "Jump to sibling test: \(siblingTest)",
                            target: siblingTest
                        )
                    } else if let siblingSource = context.siblingSourcePath {
                        let sourceName = review.files.first(where: { $0.path == siblingSource })
                            .map { review.context(for: $0).displayName } ?? "Source"
                        siblingButton(
                            label: "Source · \(sourceName)",
                            help: "Jump to source file: \(siblingSource)",
                            target: siblingSource
                        )
                    }
                }
                .frame(minHeight: 32)
            }
            .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Text("+\(file.additions)").foregroundStyle(Theme.done)
                        if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Theme.err) }
                    }
                    .font(Theme.mono(11.5))
                    if let location = review.location {
                        Text("line \(location.line)")
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.fg3)
                    }
                    if position > 0 {
                        Text("\(position)/\(visible.count)")
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.fg2)
                    }
                    reviewedButton(file: file, status: status)
                }
                .fixedSize()
                HStack(spacing: 6) {
                    if position > 0 {
                        Text("\(position)/\(visible.count)")
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.fg2)
                    }
                    reviewedButton(file: file, status: status)
                }
                .fixedSize()
                reviewedButton(file: file, status: status)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Theme.pane)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private func contextStrip(
        _ file: FileDiff, context: DiffFileContext, contents: FileContents?
    ) -> some View {
        let symbols = contents.map { DiffContext.changedSymbols(old: $0.old.text, new: $0.new.text) } ?? []
        let usedBy = context.usedBy.filter { $0 != context.siblingTestPath }
        let uses = context.uses.filter { $0 != context.siblingSourcePath }
        let hasChips = !symbols.isEmpty || !usedBy.isEmpty || !uses.isEmpty
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if !symbols.isEmpty {
                    HStack(spacing: 5) {
                        Text("Changed").font(Theme.ui(10.5, weight: .medium)).foregroundStyle(Theme.fg3)
                        ForEach(symbols) { sym in
                            Button { model.scrollDiffToLine(sym.line, paneID: pane.id) } label: {
                                HStack(spacing: 3) {
                                    Text(sym.name).foregroundStyle(Theme.fg)
                                    Text(":\(sym.line)").foregroundStyle(Theme.fg3)
                                }
                                .font(Theme.mono(10.5))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.pane))
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                            .help("Jump to \(sym.name) at line \(sym.line)")
                        }
                    }
                }
                if !usedBy.isEmpty {
                    relationChips(title: "Used by", paths: usedBy)
                }
                if !uses.isEmpty {
                    relationChips(title: "Uses", paths: uses)
                }
                if hasChips {
                    Text("·").font(Theme.ui(11)).foregroundStyle(Theme.dim)
                }
                HStack(spacing: 0) {
                    let folder = (file.path as NSString).deletingLastPathComponent
                    if !folder.isEmpty { Text(folder + "/").foregroundStyle(Theme.fg3) }
                    Text((file.path as NSString).lastPathComponent).foregroundStyle(Theme.fg2)
                    if let old = file.oldPath { Text("  from \(old)").foregroundStyle(Theme.fg3) }
                }
                .font(Theme.mono(10.5))
                .help(file.path)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 26)
        }
        .frame(height: 26)
        .background(Theme.paneHeader)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }

    private func relationChips(title: String, paths: [String]) -> some View {
        HStack(spacing: 5) {
            Text(title).font(Theme.ui(10.5, weight: .medium)).foregroundStyle(Theme.fg3)
            ForEach(paths.prefix(4), id: \.self) { target in
                let label = review.files.first(where: { $0.path == target })
                    .map { review.context(for: $0).displayName }
                    ?? (target as NSString).lastPathComponent
                Button { model.selectDiffFile(target, paneID: pane.id) } label: {
                    Text(label)
                        .font(Theme.ui(10.5, weight: .medium))
                        .foregroundStyle(Theme.busy)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Theme.busy.opacity(0.09)))
                        .overlay(Capsule().strokeBorder(Theme.busy.opacity(0.28)))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Open \(target)")
            }
            if paths.count > 4 {
                Text("+\(paths.count - 4)")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.fg3)
            }
        }
    }

    private func neutralPill(_ text: String) -> some View {
        Text(text)
            .font(Theme.mono(10.5))
            .foregroundStyle(Theme.fg2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.bg3))
            .overlay(Capsule().strokeBorder(Theme.line))
            .fixedSize()
    }

    private func triageBadge(_ triage: DiffFileContext.Triage) -> some View {
        let tint: Color = switch triage {
        case .newFile: Theme.done
        case .deletedFile: Theme.err
        case .reexportsOnly, .typesOnly, .importsOnly: Theme.block
        }
        return Text(triage.label)
            .font(Theme.ui(10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tint.opacity(0.11)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.32)))
            .fixedSize()
    }

    private func siblingButton(label: String, help: String, target: String) -> some View {
        Button { model.selectDiffFile(target, paneID: pane.id) } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(label)
                    .font(Theme.ui(10.5, weight: .medium))
            }
            .foregroundStyle(Theme.hint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.hint.opacity(0.11)))
            .overlay(Capsule().strokeBorder(Theme.hint.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .fixedSize()
        .help(help)
    }

    private func reviewedButton(file: FileDiff, status: FileReviewStatus) -> some View {
        let tint: Color = switch status {
        case .reviewed: Theme.done
        case .changed: Theme.block
        case .unreviewed: Theme.fg2
        }
        let icon = switch status {
        case .reviewed: "checkmark.square.fill"
        case .changed: "exclamationmark.square.fill"
        case .unreviewed: "square"
        }
        let label = switch status {
        case .reviewed: "Reviewed"
        case .changed: "Changed"
        case .unreviewed: "Reviewed"
        }
        return Button { model.toggleDiffFileReviewed(file.path, paneID: pane.id) } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10.5))
                Text(label).font(Theme.ui(11, weight: status == .unreviewed ? .regular : .semibold))
                if status == .unreviewed, let key = model.keyLabel(for: "diff.reviewed.toggle") {
                    KeyCap(text: key)
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(status == .unreviewed ? Theme.bg3 : tint.opacity(0.14)))
            .overlay(Capsule().strokeBorder(status == .unreviewed ? Theme.line : tint.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .fixedSize()
        .help(status == .changed
            ? "Changed since you reviewed it. Click or press \(model.keyText(for: "diff.reviewed.toggle")) to mark reviewed."
            : "Mark file as reviewed (\(model.keyText(for: "diff.reviewed.toggle")))")
    }

    private func message(_ text: String, detail: String? = nil) -> some View {
        VStack(spacing: 8) {
            Text(text).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.fg2)
            if let detail { Text(detail).font(Theme.ui(11.5)).foregroundStyle(Theme.fg3) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func actionMessage(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(text).font(Theme.ui(13, weight: .medium)).foregroundStyle(Theme.fg2)
            Button(button, action: action)
                .font(Theme.ui(12, weight: .medium))
                .foregroundStyle(Theme.ask)
                .buttonStyle(.plain)
                .pointerStyle(.link)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The web view, or in screenshots a still of it.
private struct DiffWebArea: View {
    @Environment(AppModel.self) private var model
    let paneID: String
    let payload: DiffPayload

    var body: some View {
        if DiffStills.wanted {
            GeometryReader { geometry in
                if let image = DiffStills.shared.image(payload, size: geometry.size) {
                    Image(nsImage: image).resizable().frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Theme.pane
                }
            }
        } else if DiffSurfaces.page == nil {
            Text("The diff viewer is missing from the app bundle (scripts/bundle.sh copies Resources/diff)")
                .font(Theme.ui(12))
                .foregroundStyle(Theme.err)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            DiffWebPane(paneID: paneID)
                .onAppear { DiffSurfaces.shared.show(payload, paneID: paneID) }
                .onChange(of: payload) { _, next in DiffSurfaces.shared.show(next, paneID: paneID) }
        }
    }
}
