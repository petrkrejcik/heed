import HeedCore
import SwiftUI

/// A Diff tab: the scope and the view mode on top, the changed files as a folder tree on the left, the file you are
/// on on the right in the web view (CodeMirror's merge view, `Resources/diff`). Read only; every key is Heed's.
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
            DiffFooter()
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
        .frame(maxWidth: 220, alignment: .leading)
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

/// The changed files as VS Code's source control tree: folders (a chain of single folders on one row) fold with a
/// click; each file has a reviewed checkbox, its status letter, the staged dot and its added and removed lines.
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
        let visibleTree = review.visibleTree(reviewed: reviewed, hideTests: hideTests)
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
                    ForEach(visibleTree.rows(collapsed: review.collapsed)) { row in
                        let reviewStatus: FileReviewStatus? = switch row.kind {
                        case .folder: nil
                        case let .file(file): reviewed.status(of: file)
                        }
                        DiffTreeRow(
                            row: row,
                            selected: row.id == "file:\(review.selected ?? "")",
                            reviewStatus: reviewStatus,
                            toggleReviewed: { path in model.toggleDiffFileReviewed(path, paneID: pane.id) }
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            switch row.kind {
                            case .folder: model.toggleDiffFolder(row.id, paneID: pane.id)
                            case let .file(file): model.selectDiffFile(file.path, paneID: pane.id)
                            }
                        }
                        .rightClickMenu {
                            switch row.kind {
                            case .folder: model.rightClickDiffFolder(paneID: pane.id)
                            case let .file(file): model.rightClickDiffFile(file.path, paneID: pane.id)
                            }
                        } _: {
                            switch row.kind {
                            case let .folder(name, _): model.diffFolderMenu(row.id, label: name, paneID: pane.id)
                            case let .file(file): model.diffFileMenu(file, paneID: pane.id)
                            }
                        }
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
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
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

private struct DiffTreeRow: View {
    let row: DiffTree.Row
    let selected: Bool
    var reviewStatus: FileReviewStatus?
    var toggleReviewed: (String) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 6) {
            switch row.kind {
            case let .folder(name, open):
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.fg3)
                    .frame(width: 10)
                Text(name).foregroundStyle(Theme.fg2).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
            case let .file(file):
                let status = reviewStatus ?? .unreviewed
                Button { toggleReviewed(file.path) } label: {
                    Image(systemName: reviewIcon(status))
                        .font(.system(size: 11))
                        .foregroundStyle(reviewColor(status))
                        .frame(width: 13, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(reviewHelp(status))
                Text(file.status.rawValue)
                    .font(Theme.mono(10.5, weight: .bold))
                    .foregroundStyle(statusColor(file.status))
                    .frame(width: 10)
                Text((file.path as NSString).lastPathComponent)
                    .foregroundStyle(selected ? Theme.fg : Theme.terminalText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Circle().fill(file.staged ? Theme.done : .clear).overlay(Circle().strokeBorder(Theme.done))
                    .frame(width: 6, height: 6)
                HStack(spacing: 6) {
                    if file.binary {
                        Text("bin").foregroundStyle(Theme.fg3)
                    } else {
                        Text("+\(file.additions)").foregroundStyle(Theme.done)
                        if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Theme.err) }
                    }
                }
                .fixedSize()
            }
        }
        .opacity(reviewStatus == .reviewed ? 0.5 : 1)
        .font(Theme.mono(11.5))
        .padding(.leading, 12 + CGFloat(row.depth) * 12)
        .padding(.trailing, 12)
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

/// The file you are on: its path and counts, then its diff (or why there is none).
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
                header(file, reviewed: reviewed, hideTests: hideTests)
                if let contents = review.contents, contents.path == file.path {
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

    private func header(_ file: FileDiff, reviewed: ReviewedFiles, hideTests: Bool) -> some View {
        let folder = (file.path as NSString).deletingLastPathComponent
        let status = reviewed.status(of: file)
        let visible = review.visibleFiles(reviewed: reviewed, hideTests: hideTests)
        let position = visible.firstIndex(where: { $0.path == file.path }).map { $0 + 1 } ?? 0
        return HStack(spacing: 10) {
            HStack(spacing: 0) {
                if !folder.isEmpty { Text(folder + "/").foregroundStyle(Theme.fg3) }
                Text((file.path as NSString).lastPathComponent).foregroundStyle(Theme.fg)
            }
            .lineLimit(1)
            .truncationMode(.head)
            if let old = file.oldPath { Text("from \(old)").foregroundStyle(Theme.fg3).lineLimit(1) }
            Text("+\(file.additions)").foregroundStyle(Theme.done).fixedSize()
            Text("−\(file.deletions)").foregroundStyle(Theme.err).fixedSize()
            Spacer(minLength: 8)
            if let cursor = review.cursor, cursor.path == file.path, cursor.hunks > 0 {
                Text(cursor.hunk > 0 ? "hunk \(cursor.hunk)/\(cursor.hunks)" : "\(cursor.hunks) hunks")
                    .foregroundStyle(Theme.fg3)
                    .fixedSize()
            }
            if let location = review.location {
                Text("line \(location.line)").foregroundStyle(Theme.fg3).fixedSize()
            }
            if position > 0 {
                Text("\(position)/\(visible.count)").foregroundStyle(Theme.fg2).fixedSize()
            }
            reviewedButton(file: file, status: status)
        }
        .font(Theme.mono(11.5))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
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

private struct DiffFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            hint("diff.hunk.next", "diff.hunk.prev", "hunk")
            hint("diff.file.next", "diff.file.prev", "file")
            hint("diff.reviewed.toggle", nil, "reviewed")
            hint("diff.tests.toggle", nil, "tests")
            hint("diff.ask", nil, "ask the agent")
            hint("diff.copy", nil, "copy path:line")
            hint("diff.edit", nil, "open the file")
            hint("diff.refresh", nil, "read again")
            Spacer()
        }
        .font(Theme.ui(11.5))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
        .clipped()
        .background(Theme.paneHeader)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
    }

    @ViewBuilder private func hint(_ command: String, _ other: String?, _ label: String) -> some View {
        if let key = model.keyLabel(for: command) {
            HStack(spacing: 5) {
                KeyCap(text: other.flatMap { model.keyLabel(for: $0) }.map { "\(key) \($0)" } ?? key)
                Text(label).foregroundStyle(Theme.fg3)
            }
            .fixedSize()
        }
    }
}
