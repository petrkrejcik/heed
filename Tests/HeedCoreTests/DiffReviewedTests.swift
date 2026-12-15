import Foundation
@testable import HeedCore
import Testing

private func diffFile(_ path: String, added: String = "line") -> FileDiff {
    FileDiff(
        repo: nil,
        path: path,
        oldPath: nil,
        status: .modified,
        hunks: [Hunk(
            header: "@@ -1,1 +1,2 @@",
            oldStart: 1,
            newStart: 1,
            lines: [DiffLine(kind: .added, oldNumber: nil, newNumber: 1, text: added)]
        )],
        binary: false,
        staged: false
    )
}

struct DiffReviewedTests {
    @Test func detectsTestFilesAcrossConventionsWithoutFalsePositives() {
        let tests = [
            "x-pack/platform/plugins/shared/onechat/public/upload_image.test.ts",
            "packages/shared/agent-builder/server/validation/index.spec.tsx",
            "x-pack/platform/test/api_integration/apis/chat.ts",
            "src/__tests__/helper.ts",
            "src/__snapshots__/widget.snap",
            "Tests/HeedCoreTests/DiffTests.swift",
            "pkg/server/handler_test.go",
            "tests/test_service.py",
        ]
        for path in tests {
            #expect(DiffTestFile.matches(path), "\(path) should be detected as a test file")
        }

        let prod = [
            "packages/shared/agent-builder/common/attachments/attachment_types.ts",
            "x-pack/platform/plugins/shared/onechat/public/upload_image.ts",
            "src/utils/latest_version.ts",
            "src/security/attestation.ts",
            "x-pack/platform/plugins/shared/onechat/README.md",
            "Sources/HeedCore/Diff/Diff.swift",
        ]
        for path in prod {
            #expect(!DiffTestFile.matches(path), "\(path) should NOT be detected as a test file")
        }
    }

    @Test func fingerprintInvalidatesReviewedWhenDiffChanges() {
        let original = diffFile("src/a.ts", added: "const x = 1;")
        let modified = diffFile("src/a.ts", added: "const x = 2;")
        #expect(original.fingerprint == diffFile("src/a.ts", added: "const x = 1;").fingerprint)
        #expect(original.fingerprint != modified.fingerprint)

        var reviewed = ReviewedFiles()
        #expect(reviewed.status(of: original) == .unreviewed)
        let markedOriginal = reviewed.toggle(original)
        #expect(markedOriginal)
        #expect(reviewed.status(of: original) == .reviewed)
        #expect(reviewed.isReviewed(original))

        // After the agent edits the file, status flips to .changed and isReviewed becomes false.
        #expect(reviewed.status(of: modified) == .changed)
        #expect(!reviewed.isReviewed(modified))

        // Toggling a .changed file re-marks it reviewed at the new fingerprint.
        let markedModified = reviewed.toggle(modified)
        #expect(markedModified)
        #expect(reviewed.status(of: modified) == .reviewed)
        // Toggling again unmarks it.
        let unmarkedModified = reviewed.toggle(modified)
        #expect(!unmarkedModified)
        #expect(reviewed.status(of: modified) == .unreviewed)
    }

    @Test func reviewFiltersTestsAndReviewedAndAdvancesToNextUnreviewed() {
        let files = [
            diffFile("src/a.ts"),
            diffFile("src/b.test.ts"),
            diffFile("src/c.ts"),
            diffFile("src/d.ts"),
        ]
        var review = DiffReview()
        review.apply(DiffSnapshot(scope: .all, files: files, commits: [], mergeBase: "m"))

        #expect(review.testFileCount() == 1)
        #expect(review.relevantFiles(hideTests: true).map(\.path) == ["src/a.ts", "src/c.ts", "src/d.ts"])

        var reviewed = ReviewedFiles()
        reviewed.toggle(files[0]) // a.ts reviewed

        // Next unreviewed after a.ts skips hidden test file b.test.ts and lands on c.ts.
        #expect(review.nextUnreviewed(after: "src/a.ts", reviewed: reviewed, hideTests: true) == "src/c.ts")
        // With tests shown, b.test.ts comes next.
        #expect(review.nextUnreviewed(after: "src/a.ts", reviewed: reviewed, hideTests: false) == "src/b.test.ts")

        // Hide reviewed + hide tests leaves only c.ts and d.ts.
        review.hideReviewed = true
        #expect(review.visibleFiles(reviewed: reviewed, hideTests: true).map(\.path) == ["src/c.ts", "src/d.ts"])

        // Ensuring visible selection moves off hidden a.ts onto c.ts.
        review.select("src/a.ts")
        review.ensureVisibleSelection(reviewed: reviewed, hideTests: true)
        #expect(review.selected == "src/c.ts")

        // Moving visible files walks only c.ts -> d.ts.
        let movedNext = review.moveVisibleFile(by: 1, reviewed: reviewed, hideTests: true)
        #expect(movedNext)
        #expect(review.selected == "src/d.ts")
        let movedPastEnd = review.moveVisibleFile(by: 1, reviewed: reviewed, hideTests: true)
        #expect(!movedPastEnd)
    }

    @Test func domainPersistsAndCleansUpDiffReviewed() throws {
        var domain = Domain(tasks: [WorkTask(id: "t1", title: "Task 1")])
        domain.apply(.diffReviewedChanged(task: "t1", ["src/a.ts": "deadbeef"]))
        #expect(domain.diffReviewed["t1"] == ["src/a.ts": "deadbeef"])

        let data = try JSONEncoder().encode(domain)
        let decoded = try JSONDecoder().decode(Domain.self, from: data)
        #expect(decoded.diffReviewed == ["t1": ["src/a.ts": "deadbeef"]])

        domain.apply(.taskRemoved("t1"))
        #expect(domain.diffReviewed["t1"] == nil)
    }

    @Test func contextMenusBuildFileAndFolderEntries() {
        let fileMenu = ContextMenus.diffFile(
            name: "upload.ts", reviewed: false, hideTests: true, hideReviewed: false, anyReviewed: true
        )
        #expect(fileMenu.first == .header("upload.ts"))
        let fileCommands = fileMenu.compactMap { entry -> String? in
            if case let .item(item) = entry { return item.command.name }
            return nil
        }
        #expect(fileCommands == [
            "diff.reviewed.toggle", "diff.edit", "diff.group.toggle", "diff.tests.toggle", "diff.reviewed.hide",
            "diff.reviewed.clear",
        ])

        let folderMenu = ContextMenus.diffFolder(
            path: "src/utils", label: "utils", allReviewed: false, hideTests: false, hideReviewed: false,
            anyReviewed: false
        )
        let folderCommands = folderMenu.compactMap { entry -> String? in
            if case let .item(item) = entry { return item.command.name }
            return nil
        }
        #expect(folderCommands == [
            "diff.reviewed.folder", "diff.group.toggle", "diff.tests.toggle", "diff.reviewed.hide",
        ])
    }

    @Test func fileListSidebarWidthUsesDefaultAndRespectsStoredAndCeiling() {
        // Default before dragging: 30% clamped to 140...300.
        #expect(DiffReview.fileListWidth(stored: nil, paneWidth: 1200) == 300)
        #expect(DiffReview.fileListWidth(stored: nil, paneWidth: 700) == 210)
        #expect(DiffReview.fileListWidth(stored: nil, paneWidth: 400) == 140)

        // Stored user drag width is respected up to 640 on wide panes.
        #expect(DiffReview.fileListWidth(stored: 420, paneWidth: 1200) == 420)
        #expect(DiffReview.fileListWidth(stored: 900, paneWidth: 1200) == 640)
        #expect(DiffReview.fileListWidth(stored: 50, paneWidth: 1200) == 140)

        // On narrow panes, leaves at least 180pt for the diff editor without overwriting stored width.
        #expect(DiffReview.fileListWidth(stored: 420, paneWidth: 500) == 320)
        #expect(DiffReview.fileListWidth(stored: 420, paneWidth: 260) == 140)
    }
}
