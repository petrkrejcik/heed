import Foundation
@testable import HeedCore
import Testing

struct DiffParserTests {
    private let sample = """
    diff --git a/src/RedirectFile.cs b/src/RedirectFile.cs
    index 1111111..2222222 100644
    --- a/src/RedirectFile.cs
    +++ b/src/RedirectFile.cs
    @@ -76,6 +76,7 @@ public sealed class RedirectFile
         public bool TryResolve(string page, string fragment)
         {
    -        if (!anchors.Contains(fragment))
    +        if (!anchors.Contains(slug, StringComparer.Ordinal))
    +        var slug = Slugify(fragment);
                 return false;
         }
    diff --git a/tests/AnchorTests.cs b/tests/AnchorTests.cs
    new file mode 100644
    index 0000000..3333333
    --- /dev/null
    +++ b/tests/AnchorTests.cs
    @@ -0,0 +1,2 @@
    +public class AnchorTests
    +{
    diff --git a/logo.png b/logo.png
    Binary files a/logo.png and b/logo.png differ

    """

    @Test func parsesFilesHunksAndNumbers() throws {
        let files = DiffParser.parse(sample, staged: ["tests/AnchorTests.cs"])
        #expect(files.map(\.path) == ["src/RedirectFile.cs", "tests/AnchorTests.cs", "logo.png"])
        #expect(files.map(\.status) == [.modified, .added, .modified])
        #expect(files[0].additions == 2)
        #expect(files[0].deletions == 1)
        #expect(files[1].staged)
        #expect(files[2].binary)
        let lines = try #require(files.first?.hunks.first?.lines)
        #expect(lines[0].oldNumber == 76 && lines[0].newNumber == 76)
        #expect(lines[2].kind == .deleted && lines[2].oldNumber == 78)
        #expect(lines[3].kind == .added && lines[3].newNumber == 78)
        #expect(lines[5].oldNumber == 79 && lines[5].newNumber == 80)
    }

    @Test func gitDiffScopes() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("heed-diff-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "t"]] {
            _ = try await ProcessRunner.output("git", ["-C", path] + args)
        }
        try "one\n".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.output("git", ["-C", path, "add", "."])
        _ = try await ProcessRunner.output("git", ["-C", path, "commit", "-qm", "base"])
        _ = try await ProcessRunner.output("git", ["-C", path, "checkout", "-qb", "feature"])
        try "one\ntwo\n".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.output("git", ["-C", path, "commit", "-qam", "add two"])
        try "one\ntwo\nthree\n".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)

        let committed = try await Git.diff(at: path, scope: .committed, base: "main", repo: nil)
        #expect(committed.first?.additions == 1)
        let all = try await Git.diff(at: path, scope: .all, base: "main", repo: nil)
        #expect(all.first?.additions == 2)
        let unstaged = try await Git.diff(at: path, scope: .unstaged, base: "main", repo: nil)
        #expect(unstaged.first?.additions == 1)
        let commits = try await Git.commits(at: path, base: "main")
        #expect(commits.map(\.subject) == ["add two"])
        let one = try await Git.diff(at: path, scope: .commit(commits[0].sha), base: "main", repo: nil)
        #expect(one.first?.hunks.first?.lines.contains { $0.text == "two" } == true)
    }

    @Test func stackedBranchDiffsAgainstItsFeatureBaseInsteadOfMain() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("heed-stacked-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "t"]] {
            _ = try await ProcessRunner.output("git", ["-C", path] + args)
        }
        try "base\n".write(toFile: path + "/base.txt", atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.output("git", ["-C", path, "add", "."])
        _ = try await ProcessRunner.output("git", ["-C", path, "commit", "-qm", "init"])

        // Parent feature branch adds two files.
        _ = try await ProcessRunner.output("git", ["-C", path, "checkout", "-qb", "agent-builder/document-upload"])
        try "parent1\n".write(toFile: path + "/parent1.txt", atomically: true, encoding: .utf8)
        try "parent2\n".write(toFile: path + "/parent2.txt", atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.output("git", ["-C", path, "add", "."])
        _ = try await ProcessRunner.output("git", ["-C", path, "commit", "-qm", "parent work"])

        // Child PR branch adds only one file on top of the parent feature branch.
        _ = try await ProcessRunner.output("git", ["-C", path, "checkout", "-qb", "read-pdfs"])
        try "child\n".write(toFile: path + "/child.txt", atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.output("git", ["-C", path, "add", "."])
        _ = try await ProcessRunner.output("git", ["-C", path, "commit", "-qm", "child work"])

        let vsMain = try await Git.snapshot(at: path, scope: .all, base: "main", repo: nil)
        #expect(vsMain.files.map(\.path) == ["child.txt", "parent1.txt", "parent2.txt"])

        let featureBase = DiffBase(branch: "agent-builder/document-upload", source: .pull(310_968))
        let vsFeature = try await Git.snapshot(at: path, scope: .all, base: featureBase, repo: nil)
        #expect(vsFeature.files.map(\.path) == ["child.txt"])
        #expect(vsFeature.commits.map(\.subject) == ["child work"])
        #expect(vsFeature.base == featureBase)
    }
}
